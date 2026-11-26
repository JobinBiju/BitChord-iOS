// Curves and presets adapted from BitChord EqualizerCurve/EqualizerPreset. GPL-3.0.
import Foundation
import AudioDSP
import AVFoundation

struct PlaybackAudioFormat: Equatable {
    let codec: String?
    let sampleRate: Double?
    let channels: Int?
    let bitDepth: Int?
    let estimatedBitrate: Double?

    static func inspect(_ asset: AVAsset) async -> Self? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let formats = try? await track.load(.formatDescriptions),
              let format = formats.first else { return nil }
        // A changing stream can describe several formats. Don't present the
        // first format as a single definitive value in that case.
        let unique = formats.allSatisfy { CMFormatDescriptionEqual($0, otherFormatDescription: format) }
        let bitrate = (try? await track.load(.estimatedDataRate)).map(Double.init)
        guard unique else {
            return Self(codec: nil, sampleRate: nil, channels: nil, bitDepth: nil,
                        estimatedBitrate: positive(bitrate))
        }
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        let preservesBitDepth = [kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(subtype)
        return Self(
            codec: codecName(subtype),
            sampleRate: positive(asbd?.mSampleRate),
            channels: asbd.map { Int($0.mChannelsPerFrame) }.flatMap { $0 > 0 ? $0 : nil },
            bitDepth: preservesBitDepth ? asbd.map { Int($0.mBitsPerChannel) }.flatMap { $0 > 0 ? $0 : nil } : nil,
            estimatedBitrate: positive(bitrate)
        )
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func codecName(_ subtype: UInt32) -> String? {
        switch subtype {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "AAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatLinearPCM: "Linear PCM"
        case kAudioFormatOpus: "Opus"
        default: nil
        }
    }
}

enum EqualizerMode: String, Codable, CaseIterable { case tone = "Tone", manual = "Manual" }

// Matches BitChord's metadata-based gain policy; unknown levels stay at unity.
struct LoudnessSettings: Codable, Equatable {
    var enabled = true
    var skipDeviceSpeaker = true
    init() { }
    private enum CodingKeys: String, CodingKey { case enabled, skipDeviceSpeaker }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? values.decode(Bool.self, forKey: .enabled)) ?? true
        skipDeviceSpeaker = (try? values.decode(Bool.self, forKey: .skipDeviceSpeaker)) ?? true
    }
    func gainDB(for loudnessDB: Double?, onDeviceSpeaker: Bool) -> Double {
        guard enabled, !(skipDeviceSpeaker && onDeviceSpeaker), let loudnessDB, loudnessDB.isFinite else { return 0 }
        // Clamp before multiplying to keep even malformed finite metadata safe.
        return floor(min(3, max(-15, -loudnessDB)) * 100 + 0.5) / 100
    }
    func gain(for loudnessDB: Double?, onDeviceSpeaker: Bool) -> Float {
        Float(pow(10, gainDB(for: loudnessDB, onDeviceSpeaker: onDeviceSpeaker) / 20))
    }
    static func blendTrim(progress: Double) -> Float {
        guard progress.isFinite else { return 1 }
        let angle = min(1, max(0, progress)) * .pi / 2
        return Float(1 / sqrt(max(1, sin(angle) + cos(angle))))
    }
}

struct EqualizerSettings: Codable, Equatable {
    var enabled = false
    var mode: EqualizerMode = .tone
    var bands = Array(repeating: 0.0, count: 7)
    var toneX = 0
    var toneY = 0
    var focused = false
    var balance = 0.0
    init() { }
    private enum CodingKeys: String, CodingKey { case enabled, mode, bands, toneX, toneY, focused, balance }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? values.decode(Bool.self, forKey: .enabled)) ?? false
        mode = (try? values.decode(EqualizerMode.self, forKey: .mode)) ?? .tone
        bands = (try? values.decode([Double].self, forKey: .bands)) ?? bands
        toneX = (try? values.decode(Int.self, forKey: .toneX)) ?? 0
        toneY = (try? values.decode(Int.self, forKey: .toneY)) ?? 0
        focused = (try? values.decode(Bool.self, forKey: .focused)) ?? false
        balance = (try? values.decode(Double.self, forKey: .balance)) ?? 0
        self = normalized
    }
    var normalized: Self {
        var result = self
        result.bands = (0..<7).map { bands.indices.contains($0) && bands[$0].isFinite ? min(12, max(-12, bands[$0])) : 0 }
        result.toneX = min(5, max(-5, toneX)); result.toneY = min(5, max(-5, toneY))
        result.balance = balance.isFinite ? min(1, max(-1, balance)) : 0
        return result
    }
    var preset: EqualizerPreset { EqualizerPreset.all.first { zip($0.bands, bands).allSatisfy { abs($0 - $1) < 0.05 } && bands.count == 7 } ?? .custom }
    var curve: EqualizerCurve { mode == .manual ? .manual(normalized.bands) : .tone(x: normalized.toneX, y: normalized.toneY, focused: focused) }
    var parameters: BCDSPParameters {
        let curve = enabled ? self.curve : .flat
        var result = BCDSPParameters()
        withUnsafeMutableBytes(of: &result.gains) { destination in
            for i in 0..<10 { destination.bindMemory(to: Float.self)[i] = Float(curve.gains[i]) }
        }
        withUnsafeMutableBytes(of: &result.qs) { destination in
            for i in 0..<10 { destination.bindMemory(to: Float.self)[i] = Float(curve.qs[i]) }
        }
        result.preamp = Float(curve.preamp)
        result.balance = enabled ? Float(normalized.balance) : 0
        result.loudnessGain = 1
        result.blendTrim = 1
        return result
    }
}

struct EqualizerPreset: Identifiable, Hashable {
    var name: String
    var bands: [Double]
    var id: String { name }
    static let custom = Self(name: "Custom", bands: [])
    static let all: [Self] = [
        .init(name: "Flat", bands: [0, 0, 0, 0, 0, 0, 0]),
        .init(name: "Acoustic", bands: [3, 1.5, 0, 1.5, 2.5, 2, 1]),
        .init(name: "Bass Boost", bands: [6, 4, 1.5, 0, 0, 0, 0]),
        .init(name: "Bass Cut", bands: [-6, -4, -1.5, 0, 0, 0, 0]),
        .init(name: "Vocal", bands: [-3, -1.5, 1, 3.5, 3, 1, -1]),
        .init(name: "Treble Boost", bands: [0, 0, 0, 0, 1.5, 3.5, 5]),
        .init(name: "Treble Cut", bands: [0, 0, 0, 0, -1.5, -3.5, -5]),
        .init(name: "Loudness", bands: [6, 3.5, 0, -1.5, -1, 2, 5]),
        .init(name: "Spoken Word", bands: [-5, -2.5, 1.5, 4, 3.5, 1.5, -2]),
        .init(name: "Electronic", bands: [5, 3, -1, 0, 1, 3, 4]),
        .init(name: "Rock", bands: [4, 2.5, -1, -1.5, 1, 3, 3.5]),
        .init(name: "Hip-Hop", bands: [6, 4, 0.5, -1, 0.5, 2, 2.5]),
        .init(name: "Jazz", bands: [3, 1.5, 0, 1, 1.5, 2, 2.5]),
        .init(name: "Classical", bands: [3, 2, 0, 0, 1, 2.5, 3]),
        .init(name: "Small Speakers", bands: [5, 4, 2, 0.5, 0, -1, -2]),
        .init(name: "Late Night", bands: [3, 1, 0, 1.5, 1, -1, -3])
    ]
}

struct EqualizerCurve {
    static let frequencies: [Double] = [60, 150, 400, 1_000, 2_500, 6_000, 14_000, 250, 1_000, 4_000]
    var gains = Array(repeating: 0.0, count: 10)
    var qs = Array(repeating: 0.707, count: 10)
    var preamp = 0.0
    static let flat = Self()
    static func manual(_ bands: [Double]) -> Self {
        var result = Self()
        for i in 0..<7 { result.gains[i] = bands.indices.contains(i) ? min(12, max(-12, bands[i])) : 0; result.qs[i] = 1 }
        result.adjustHeadroom(); return result
    }
    static func tone(x: Int, y: Int, focused: Bool) -> Self {
        var result = Self()
        result.gains[7] = -Double(min(5, max(-5, x))) * 1.2
        result.gains[8] = Double(min(5, max(-5, y))) * 1.2
        result.gains[9] = -result.gains[7]
        result.qs[7] = focused ? 0.9 : 0.5; result.qs[9] = result.qs[7]; result.qs[8] = focused ? 2.2 : 0.7
        result.adjustHeadroom(); return result
    }
    func response(at hz: Double) -> Double { (0..<10).reduce(0) { $0 + section($1, at: hz) } }
    private mutating func adjustHeadroom() {
        preamp = -(0..<96).map { response(at: 20 * pow(1_000, Double($0) / 95)) }.reduce(0, max) / 2
    }
    private func section(_ index: Int, at hz: Double) -> Double {
        guard abs(gains[index]) >= 0.01 else { return 0 }
        let a = pow(10, gains[index] / 40), a2 = a * a
        let x = hz / Self.frequencies[index], x2 = x * x, qq = qs[index] * qs[index]
        let magnitude: Double
        if index == 0 || index == 7 {
            let common = x2 * a / qq
            magnitude = a * sqrt((pow(a - x2, 2) + common) / (pow(1 - a * x2, 2) + common))
        } else if index == 6 || index == 9 {
            let common = x2 * a / qq
            magnitude = a * sqrt((pow(1 - a * x2, 2) + common) / (pow(a - x2, 2) + common))
        } else {
            let flat = pow(1 - x2, 2)
            magnitude = sqrt((flat + x2 * a2 / qq) / (flat + x2 / (a2 * qq)))
        }
        return 20 * log10(magnitude)
    }
}

@MainActor final class MusicAudioProcessing {
    private var contexts: [OpaquePointer] = []
    private var tuning = EqualizerSettings().parameters
    private var videoID: String?
    private(set) var loudnessDB: Double?
    private(set) var warning: String?
    private init() { }
    deinit { contexts.forEach { BCDSPRelease($0) } }
    var framesProcessed: UInt64 { contexts.reduce(0) { $0 + BCDSPGetStatistics($1).frames } }
    var formatUnsupported: Bool { contexts.contains { BCDSPGetStatistics($0).formatSupported < 0 } }
    var statistics: [BCDSPStatistics] { contexts.map { BCDSPGetStatistics($0) } }
    func update(_ settings: EqualizerSettings) {
        let gain = tuning.loudnessGain, trim = tuning.blendTrim
        tuning = settings.parameters
        tuning.loudnessGain = gain; tuning.blendTrim = trim
        applyTuning()
    }
    func updateLoudness(_ settings: LoudnessSettings, onDeviceSpeaker: Bool, blendTrim: Float = 1) {
        let gain = settings.gain(for: loudnessDB, onDeviceSpeaker: onDeviceSpeaker)
        guard tuning.loudnessGain != gain || tuning.blendTrim != blendTrim else { return }
        tuning.loudnessGain = gain; tuning.blendTrim = blendTrim
        applyTuning()
    }
    func rememberLoudness(videoID: String, decibels: Double) {
        if self.videoID == videoID && decibels.isFinite { loudnessDB = decibels }
    }
    private func applyTuning() { contexts.forEach { BCDSPSetParameters($0, &tuning) } }
    static func attach(to item: AVPlayerItem, settings: EqualizerSettings, isHLS: Bool,
                       videoID: String? = nil, loudnessDB: Double? = nil, loudness: LoudnessSettings = LoudnessSettings(),
                       onDeviceSpeaker: Bool = false) async -> MusicAudioProcessing {
        let processor = MusicAudioProcessing()
        processor.videoID = videoID
        processor.loudnessDB = loudnessDB.flatMap { $0.isFinite ? $0 : nil }
        processor.tuning = settings.parameters
        processor.updateLoudness(loudness, onDeviceSpeaker: onDeviceSpeaker)
        do {
            let parameters: [AVMutableAudioMixInputParameters]
            let wholeMix: Bool
            if #available(macOS 27, iOS 27, *), isHLS {
                wholeMix = true
                let parameter = AVMutableAudioMixInputParameters()
                // The default track ID is the SDK's track-mix ID (zero).
                parameters = [parameter]
            } else {
                guard !isHLS else {
                    processor.warning = "Audio processing requires iOS 27 or macOS 27 for this streaming format. Downloaded audio and AAC streams work on earlier versions."
                    return processor
                }
                wholeMix = false
                parameters = try await item.asset.loadTracks(withMediaType: .audio).map { AVMutableAudioMixInputParameters(track: $0) }
            }
            try Task.checkCancellation()
            guard !parameters.isEmpty else { throw YouTubeMusicError.unavailable("This track does not expose audio for processing.") }
            for parameter in parameters {
                guard let context = BCDSPCreate() else { throw YouTubeMusicError.unavailable("Audio processing could not allocate its buffers.") }
                processor.contexts.append(context)
                BCDSPSetParameters(context, &processor.tuning)
                var status: OSStatus = noErr
                guard let tap = BCDSPCreateTap(context, wholeMix, &status) else { throw YouTubeMusicError.unavailable("Audio processing could not start (\(status)).") }
                parameter.audioTapProcessor = tap
            }
            let mix = AVMutableAudioMix(); mix.inputParameters = parameters
            item.audioMix = mix
        } catch is CancellationError { }
        catch { processor.warning = error.localizedDescription }
        return processor
    }
}
