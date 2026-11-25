import Foundation
import AVFoundation
import AudioDSP

enum EqualizerChecks {
    private static let rate = 48_000.0
    static func run() -> [CoreChecks.Step] {
        var checks: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) { checks.append(.init(step: name, passed: passed, detail: detail)) }
        func tuning(_ bands: [Double]) -> EqualizerSettings {
            var value = EqualizerSettings(); value.enabled = true; value.mode = .manual; value.bands = bands; return value
        }
        var deviations: [Double] = []
        for band in 1...5 { for gain in [-6.0, 6.0] {
            var bands = Array(repeating: 0.0, count: 7); bands[band] = gain
            let setting = tuning(bands)
            deviations.append(abs(measure(setting, hz: EqualizerCurve.frequencies[band]) - setting.curve.preamp - gain))
        } }
        check("equalizer measured bell gain", deviations.allSatisfy { $0 < 0.15 }, "All five bell centers reproduce ±6 dB; maximum error \(deviations.max() ?? .infinity) dB")
        let bass = tuning([6, 0, 0, 0, 0, 0, 0]), treble = tuning([0, 0, 0, 0, 0, 0, 6])
        let bassCorner = measure(bass, hz: 60) - bass.curve.preamp
        let bassShelf = measure(bass, hz: 20) - bass.curve.preamp
        let trebleCorner = measure(treble, hz: 14_000) - treble.curve.preamp
        check("equalizer measured shelves", abs(bassCorner - 3) < 0.2 && abs(bassShelf - 6) < 0.8 && abs(trebleCorner - 3) < 0.2, "60 Hz corner=\(bassCorner), 20 Hz shelf=\(bassShelf), 14 kHz corner=\(trebleCorner) dB")
        var bright = EqualizerSettings(); bright.enabled = true; bright.toneX = 5
        let low = measure(bright, hz: 60) - bright.curve.preamp, high = measure(bright, hz: 12_000) - bright.curve.preamp
        check("equalizer measured tone tilt", abs(low + 6) < 1 && abs(high - 6) < 1, "Bright corner cuts bass by \(low) dB and lifts treble by \(high) dB")
        var broad = EqualizerSettings(); broad.enabled = true; broad.toneY = 5
        var focused = broad; focused.focused = true
        let center = measure(focused, hz: 1_000) - focused.curve.preamp
        let broadSkirt = measure(broad, hz: 500) - broad.curve.preamp
        let focusedSkirt = measure(focused, hz: 500) - focused.curve.preamp
        check("equalizer focused bandwidth", abs(center - 6) < 0.15 && broadSkirt > focusedSkirt + 1.5, "Mid center=\(center) dB; octave skirt broad=\(broadSkirt), focused=\(focusedSkirt) dB")
        var left = tuning(Array(repeating: 0, count: 7)); left.balance = -1
        let leftOutput = process(left, samples: sine(1_000))
        let rightPeak = stride(from: 1, to: leftOutput.count, by: 2).map { abs(leftOutput[$0]) }.max() ?? 1
        let leftPeak = stride(from: 0, to: leftOutput.count, by: 2).map { abs(leftOutput[$0]) }.max() ?? 0
        check("equalizer stereo balance", rightPeak == 0 && leftPeak > 0.1, "Hard left mutes only the right channel")
        let mono = sine(1_000, channels: 1)
        check("equalizer mono balance", process(left, samples: mono, channels: 1) == mono, "Mono remains unchanged at hard-left balance")
        let boost = tuning(Array(repeating: 12, count: 7))
        let loud = process(boost, samples: sine(400, amplitude: 0.9))
        let peak = loud.map { abs($0) }.max() ?? 2
        check("equalizer peak limiter", loud.allSatisfy(\.isFinite) && peak <= 0.98501, "Every band at +12 dB remains below the linked limiter ceiling; peak=\(peak)")
        let preamp = tuning([0, 0, 0, 12, 0, 0, 0]).curve.preamp
        check("equalizer headroom and presets", abs(preamp + 6) < 0.1 && EqualizerPreset.all.count == 16 && EqualizerPreset.all.allSatisfy { $0.bands.count == 7 && EqualizerCurve.manual($0.bands).preamp <= 0 }, "All 16 original curves have seven bands and attenuation-only headroom")
        var disabled = boost; disabled.enabled = false; disabled.balance = 0.7
        let original = sine(1_000)
        check("equalizer disabled exact bypass", process(disabled, samples: original) == original, "Disabled tuning leaves every PCM sample unchanged")
        if let dsp = make(boost) {
            defer { BCDSPRelease(dsp) }
            var chunk = sine(1_000, frames: 4_096); run(dsp, samples: &chunk)
            var off = disabled.parameters; BCDSPSetParameters(dsp, &off)
            for _ in 0..<12 { chunk = original; run(dsp, samples: &chunk) }
            chunk = original; run(dsp, samples: &chunk)
            check("equalizer disable glide settles", chunk == original, "Switching off a running curve returns to exact bypass after the gain glide")
        }
        check("equalizer planar float PCM", planarBalance(left), "Noninterleaved stereo buffers apply the same channel trim")
        check("equalizer integer PCM", integerBalance(left), "Signed 16-bit interleaved audio applies balance without corrupting frame layout")
        let custom = tuning(Array(repeating: 7, count: 7))
        check("equalizer preset identity", tuning(EqualizerPreset.all[10].bands).preset.name == "Rock" && custom.preset == .custom, "Matching preset is derived from all seven gains")
        do {
            var settings = focused; settings.balance = 0.25; settings.bands = EqualizerPreset.all[10].bands
            let data = try JSONEncoder().encode(settings)
            let restored = try JSONDecoder().decode(EqualizerSettings.self, from: data)
            let bounded = try JSONDecoder().decode(EqualizerSettings.self, from: Data(#"{"mode":"future","bands":[99,-99],"toneX":25,"toneY":-25,"balance":2}"#.utf8))
            check("equalizer settings restoration", settings == restored && bounded.mode == .tone && bounded.bands == [12, -12, 0, 0, 0, 0, 0] && bounded.toneX == 5 && bounded.toneY == -5 && bounded.balance == 1, "Settings round-trip; incomplete or future settings retain safe defaults without losing the library")
        } catch { check("equalizer settings restoration", false, error.localizedDescription) }
        return checks
    }
    @MainActor static func nativeTap(directory: URL) async -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        let file = directory.appendingPathComponent("equalizer-native-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: file) }
        let player = AVPlayer()
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240_000)!
            buffer.frameLength = buffer.frameCapacity
            for c in 0..<2 { for f in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][f] = Float(sin(Double(f) * 2 * .pi * 1_000 / rate)) * 0.12 } }
            do { let output = try AVAudioFile(forWriting: file, settings: format.settings); try output.write(from: buffer) }
            var settings = EqualizerSettings(); settings.enabled = true; settings.mode = .manual; settings.bands[3] = 6
            let item = AVPlayerItem(url: file)
            let processing = await MusicAudioProcessing.attach(to: item, settings: settings, isHLS: false)
            player.replaceCurrentItem(with: item); player.volume = 0.0001; player.playImmediately(atRate: 1)
            for _ in 0..<70 where processing.framesProcessed < 48_000 { try await Task.sleep(for: .milliseconds(100)) }
            let statistic = processing.statistics.first
            let measured = statistic.map { 20 * log10(Double($0.outputRMS / $0.inputRMS)) } ?? .infinity
            let expected = 6 + settings.curve.preamp
            results.append(.init(step: "native equalizer audio tap", passed: processing.framesProcessed >= 48_000 && abs(measured - expected) < 0.25,
                                 detail: "Decoded \(processing.framesProcessed) frames; measured \(measured) dB vs \(expected) dB expected; PCM support=\(statistic?.formatSupported ?? 0); warning=\(processing.warning ?? "none")"))
            settings.enabled = false; processing.update(settings)
            try await Task.sleep(for: .milliseconds(600))
            let off = processing.statistics.first
            let delta = off.map { abs(Double($0.outputRMS - $0.inputRMS)) } ?? .infinity
            results.append(.init(step: "native equalizer live bypass", passed: processing.framesProcessed > 48_000 && delta < 0.000001 && player.currentTime().seconds > 0,
                                 detail: "Disabling the live tap restores equal input/output RMS; difference=\(delta)"))
        } catch { results.append(.init(step: "native equalizer audio tap", passed: false, detail: error.localizedDescription)) }
        return results
    }
    private static func format(channels: UInt32 = 2, planar: Bool = false, integer: Bool = false) -> AudioStreamBasicDescription {
        let bytes: UInt32 = integer ? 2 : 4, stride = bytes * (planar ? 1 : channels)
        return AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: (integer ? kAudioFormatFlagIsSignedInteger : kAudioFormatFlagIsFloat) | kAudioFormatFlagIsPacked | (planar ? kAudioFormatFlagIsNonInterleaved : 0),
            mBytesPerPacket: stride, mFramesPerPacket: 1, mBytesPerFrame: stride, mChannelsPerFrame: channels, mBitsPerChannel: bytes * 8, mReserved: 0)
    }
    private static func make(_ settings: EqualizerSettings, channels: UInt32 = 2) -> OpaquePointer? {
        guard let dsp = BCDSPCreate() else { return nil }
        var parameters = settings.parameters, description = format(channels: channels)
        BCDSPSetParameters(dsp, &parameters); _ = BCDSPConfigure(dsp, &description)
        return dsp
    }
    private static func run(_ dsp: OpaquePointer, samples: inout [Float], channels: UInt32 = 2) {
        let frames = UInt32(samples.count) / channels
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            BCDSPProcess(dsp, &list, frames)
        }
    }
    private static func process(_ settings: EqualizerSettings, samples: [Float], channels: UInt32 = 2) -> [Float] {
        guard let dsp = make(settings, channels: channels) else { return [] }; defer { BCDSPRelease(dsp) }
        var result = samples; run(dsp, samples: &result, channels: channels); return result
    }
    private static func sine(_ hz: Double, amplitude: Float = 0.12, frames: Int = 48_000, channels: Int = 2) -> [Float] {
        (0..<frames * channels).map { Float(sin(Double($0 / channels) * 2 * .pi * hz / rate)) * amplitude }
    }
    private static func measure(_ settings: EqualizerSettings, hz: Double) -> Double {
        let output = process(settings, samples: sine(hz))
        guard output.count == 96_000 else { return .infinity }
        var real = 0.0, imaginary = 0.0
        for i in 24_000..<48_000 {
            let angle = Double(i) * 2 * .pi * hz / rate
            real += Double(output[i * 2]) * sin(angle); imaginary += Double(output[i * 2]) * cos(angle)
        }
        return 20 * log10(2 * hypot(real, imaginary) / 24_000 / 0.12)
    }
    private static func planarBalance(_ settings: EqualizerSettings) -> Bool {
        guard let dsp = make(settings) else { return false }; defer { BCDSPRelease(dsp) }
        var description = format(planar: true); _ = BCDSPConfigure(dsp, &description)
        var left = sine(1_000, channels: 1), right = left
        let list = AudioBufferList.allocate(maximumBuffers: 2); defer { list.unsafeMutablePointer.deallocate() }
        list.unsafeMutablePointer.pointee.mNumberBuffers = 2
        left.withUnsafeMutableBytes { l in right.withUnsafeMutableBytes { r in
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(l.count), mData: l.baseAddress)
            list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(r.count), mData: r.baseAddress)
            BCDSPProcess(dsp, list.unsafeMutablePointer, 48_000)
        } }
        return right.allSatisfy { $0 == 0 } && (left.map { abs($0) }.max() ?? 0) > 0.1
    }
    private static func integerBalance(_ settings: EqualizerSettings) -> Bool {
        guard let dsp = make(settings) else { return false }; defer { BCDSPRelease(dsp) }
        var description = format(integer: true); _ = BCDSPConfigure(dsp, &description)
        var samples = sine(1_000).map { Int16($0 * 32_768) }
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            BCDSPProcess(dsp, &list, 48_000)
        }
        return stride(from: 1, to: samples.count, by: 2).allSatisfy { samples[$0] == 0 } && samples.contains { $0 > 3_000 }
    }
}
