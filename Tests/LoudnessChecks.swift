import Foundation
import AudioDSP
import AVFoundation

enum LoudnessChecks {
    static func run() -> [CoreChecks.Step] {
        var checks: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) { checks.append(.init(step: name, passed: passed, detail: detail)) }
        var policy = LoudnessSettings()
        check("normalization defaults and routes", policy.enabled && policy.skipDeviceSpeaker && policy.gain(for: 6, onDeviceSpeaker: true) == 1 && abs(policy.gain(for: 6, onDeviceSpeaker: false) - 0.5011872) < 0.000001,
              "Enabled by default, except the device speaker; +6 dB metadata becomes -6 dB gain on other outputs")
        check("normalization unknown and malformed levels", [nil, Double.nan, Double.infinity, -Double.infinity].allSatisfy { policy.gain(for: $0, onDeviceSpeaker: false) == 1 }, "Missing or nonfinite figures leave samples unchanged")
        check("normalization gain limits and rounding", policy.gainDB(for: 99, onDeviceSpeaker: false) == -15 && policy.gainDB(for: -99, onDeviceSpeaker: false) == 3 && policy.gainDB(for: 1.125, onDeviceSpeaker: false) == -1.12,
              "Original -15/+3 dB bounds and millibel rounding (ties toward positive infinity)")
        policy.enabled = false
        check("normalization disabled policy", policy.gain(for: -3, onDeviceSpeaker: false) == 1, "Off means unity even with a boost figure")
        do {
            policy.skipDeviceSpeaker = false
            let restored = try JSONDecoder().decode(LoudnessSettings.self, from: JSONEncoder().encode(policy))
            let defaults = try JSONDecoder().decode(LoudnessSettings.self, from: Data("{}".utf8))
            check("normalization settings coding", restored == policy && defaults == LoudnessSettings(), "Both choices round-trip; missing fields retain original defaults")
        } catch { check("normalization settings coding", false, error.localizedDescription) }

        func formats(_ audio: YTObject, _ config: YTObject) -> [ResolvedAudio] {
            YouTubeStreamResolver.audioFormats(["streamingData": audio, "playerConfig": ["audioConfig": config]], videoID: "fixture", headers: [:], client: "test", maxBitrate: 320_000)
        }
        let format: YTObject = ["mimeType": "audio/mp4", "url": "https://r1.googlevideo.com/audio", "loudnessDb": -2.25]
        let audio: YTObject = ["adaptiveFormats": [format]]
        check("normalization stream metadata", formats(audio, ["loudnessDb": 7.5]).first?.loudnessDB == 7.5 && formats(audio, ["loudnessDb": 7.5, "enablePerFormatLoudness": true]).first?.loudnessDB == -2.25 && formats(audio, [:]).first?.loudnessDB == -2.25,
              "Track metadata wins by default; selected-format metadata wins when requested, with a missing-track fallback")
        let hls: YTObject = ["hlsManifestUrl": "https://manifest.googlevideo.com/playlist.m3u8"]
        check("normalization HLS metadata", formats(hls, ["loudnessDb": -1.5]).first?.loudnessDB == -1.5, "The HLS fallback retains the same level")
        check("normalization rejects non-level metadata", [true, "6", Double.nan, Double.infinity].allSatisfy { formats(hls, ["loudnessDb": $0]).first?.loudnessDB == nil } && formats(hls, ["perceptualLoudnessDb": -14]).first?.loudnessDB == nil,
              "Booleans, text, nonfinite numbers and absolute perceptual loudness are not treated as relative gain")

        let samples: [Float] = [-1, -0.7, -0.01, 0, 0.25, 1]
        check("normalization unity is bit-exact", process(samples, gain: 1) == samples, "Unity leaves full-scale PCM untouched, including values above the limiter's active ceiling")
        let cut = process(samples, gain: 0.5)
        check("normalization first frame and attenuation", zip(cut, samples).allSatisfy { abs($0 - $1 * 0.5) < 0.000001 }, "A new stream begins at its requested -6.02 dB level; it does not start loud and glide down")
        let boost = process([1, 0.5, -1, -0.5], gain: pow(10, 3 / 20), channels: 2)
        check("normalization linked peak protection", boost.count == 4 && abs(boost[0] - 0.985) < 0.000001 && abs(boost[1] - 0.4925) < 0.000001 && boost.allSatisfy { $0.isFinite && abs($0) <= 0.985001 },
              "+3 dB is peak-limited after scaling; both channels receive identical reduction")
        let trim = LoudnessSettings.blendTrim(progress: 0.5)
        let trimmed = process(samples, gain: 1, trim: trim)
        check("normalization crossfade trim", abs(trim - 0.8408964) < 0.000001 && LoudnessSettings.blendTrim(progress: 0) == 1 && LoudnessSettings.blendTrim(progress: 1) == 1 && zip(trimmed, samples).allSatisfy { abs($0 - $1 * trim) < 0.000001 },
              "Equal-power midpoint headroom is a linear -1.505 dB trim, with no waveform reshaping")

        if let dsp = make(gain: 1) {
            defer { BCDSPRelease(dsp) }
            var first: [Float] = [0.25]; run(dsp, &first)
            var tuning = EqualizerSettings().parameters; tuning.loudnessGain = 0.5
            BCDSPSetParameters(dsp, &tuning)
            var transition = Array(repeating: Float(0.25), count: 1920); run(dsp, &transition)
            let expected = Float(0.25 * (0.5 + 0.5 / exp(1)))
            check("normalization late metadata glide", transition[0] > 0.249 && abs(transition.last! - expected) < 0.00002 && zip(transition, transition.dropFirst()).allSatisfy { $0 >= $1 },
                  "A late figure approaches the target exponentially over 40 ms without a discontinuity")
            tuning.loudnessGain = 1; BCDSPSetParameters(dsp, &tuning)
            var settle = Array(repeating: Float(1), count: 48_000); run(dsp, &settle)
            var exact = samples; run(dsp, &exact)
            check("normalization disable parks exactly", exact == samples, "After a live disable glide, even full-scale audio returns to exact bypass")
            tuning.loudnessGain = 0.25; BCDSPSetParameters(dsp, &tuning); BCDSPReset(dsp)
            var boundary: [Float] = [0.8]; run(dsp, &boundary)
            check("normalization stream boundary", abs(boundary[0] - 0.2) < 0.000001, "A stream boundary snaps to the next track's figure on its first sample")
        } else { check("normalization DSP allocation", false, "Could not allocate the processor") }

        if let outgoing = make(gain: 0.5), let incoming = make(gain: 1.25) {
            defer { BCDSPRelease(outgoing); BCDSPRelease(incoming) }
            var a: [Float] = [0.2], b = a; run(outgoing, &a); run(incoming, &b)
            var tuning = EqualizerSettings().parameters; tuning.loudnessGain = 0.75
            BCDSPSetParameters(incoming, &tuning)
            var more = Array(repeating: Float(0.2), count: 24_000); run(incoming, &more)
            a = [0.2]; run(outgoing, &a)
            check("normalization independent crossfade decks", abs(a[0] - 0.1) < 0.000001 && abs(b[0] - 0.25) < 0.000001 && abs(more.last! - 0.15) < 0.00002,
                  "Changing the incoming gain cannot re-level the outgoing song")
        } else { check("normalization independent crossfade decks", false, "Could not allocate both processors") }

        var eq = EqualizerSettings(); eq.enabled = true; eq.mode = .manual; eq.bands[3] = 12
        if let dsp = make(gain: 0.25, equalizer: eq) {
            defer { BCDSPRelease(dsp) }
            let step: Double = 2 * Double.pi * 1000 / 48_000
            var wave: [Float] = (0..<48_000).map { Float(0.9 * sin(Double($0) * step)) }
            run(dsp, &wave)
            let energy: Double = wave.suffix(24_000).reduce(0.0) { $0 + Double($1) * Double($1) }
            let rms = sqrt(energy / 24_000)
            let expected = 0.9 / sqrt(2) * pow(10, (12 + eq.curve.preamp) / 20) * 0.25
            check("normalization limiter follows equalizer", abs(rms - expected) < 0.001 && BCDSPGetStatistics(dsp).limiterGain == 1,
                  "EQ boost followed by attenuation is not needlessly limited; RMS=\(rms), expected=\(expected)")
        }
        return checks
    }
    private static func make(gain: Float, trim: Float = 1, channels: UInt32 = 1, equalizer: EqualizerSettings = EqualizerSettings()) -> OpaquePointer? {
        guard let dsp = BCDSPCreate() else { return nil }
        var tuning = equalizer.parameters; tuning.loudnessGain = gain; tuning.blendTrim = trim
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        BCDSPSetParameters(dsp, &tuning); _ = BCDSPConfigure(dsp, &format)
        return dsp
    }
    private static func run(_ dsp: OpaquePointer, _ samples: inout [Float], channels: UInt32 = 1) {
        let frames = UInt32(samples.count) / channels
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            BCDSPProcess(dsp, &list, frames)
        }
    }
    private static func process(_ samples: [Float], gain: Float, trim: Float = 1, channels: UInt32 = 1) -> [Float] {
        guard let dsp = make(gain: gain, trim: trim, channels: channels) else { return [] }
        defer { BCDSPRelease(dsp) }
        var result = samples; run(dsp, &result, channels: channels); return result
    }
}
