import Foundation
import AVFoundation

enum FragmentedAudioChecks {
    static func run(root: URL) async -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) {
            results.append(.init(step: name, passed: passed, detail: detail))
        }
        do {
            let data = try Data(contentsOf: root.appendingPathComponent("audio/fragmented-aac.m4a"))
            let ranges = FragmentedAudioInitialization.durationRanges(in: data)
            let normalized = FragmentedAudioInitialization.normalized(data, offset: 0, durationRanges: ranges)
            let unchanged = data.indices.allSatisfy { index in
                ranges.contains(where: { $0.contains(Int64(index)) }) ? normalized[index] == 0 : normalized[index] == data[index]
            }
            check("fragmented AAC initialization", ranges.count == 3 && normalized != data && unchanged && normalized.count == data.count,
                  "Only the three initialization durations change; sample bytes and offsets are preserved")

            var progressive = data
            let mvex = data.range(of: Data("mvex".utf8))!
            progressive.replaceSubrange(mvex, with: Data("free".utf8))
            var sampled = data
            let stsz = data.range(of: Data("stsz".utf8))!.lowerBound
            sampled[stsz + 15] = 1
            check("progressive audio untouched", FragmentedAudioInitialization.durationRanges(in: progressive).isEmpty && FragmentedAudioInitialization.durationRanges(in: sampled).isEmpty,
                  "Nonfragmented movies and initialization tracks containing samples are excluded")

            var malformed = data
            let moov = data.range(of: Data("moov".utf8))!.lowerBound
            malformed.replaceSubrange(moov - 4..<moov, with: [255, 255, 255, 255])
            check("incomplete initialization untouched", FragmentedAudioInitialization.durationRanges(in: Data(data.prefix(64))).isEmpty && FragmentedAudioInitialization.durationRanges(in: malformed).isEmpty,
                  "Truncated or oversized boxes never produce patch offsets")

            func u32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
            func box(_ name: String, _ payload: Data, extended: Bool = false) -> Data {
                if extended { return u32(1) + Data(name.utf8) + u32(0) + u32(UInt32(payload.count + 16)) + payload }
                return u32(UInt32(payload.count + 8)) + Data(name.utf8) + payload
            }
            var mvhd = Data(repeating: 0, count: 36); mvhd[0] = 1; mvhd[31] = 2
            var tkhd = Data(repeating: 0, count: 40); tkhd[0] = 1; tkhd[35] = 2
            let hdlr = Data(repeating: 0, count: 8) + Data("soun".utf8)
            let stbl = box("stbl", box("stts", Data(repeating: 0, count: 8)) + box("stsz", Data(repeating: 0, count: 12)))
            let media = box("mdia", box("mdhd", mvhd) + box("hdlr", hdlr) + box("minf", stbl))
            let version1 = box("moov", box("mvhd", mvhd) + box("mvex", box("trex", Data(repeating: 0, count: 24))) + box("trak", box("tkhd", tkhd) + media), extended: true)
            let wideRanges = FragmentedAudioInitialization.durationRanges(in: version1)
            check("64-bit fragmented durations", wideRanges.count == 3 && wideRanges.allSatisfy { $0.count == 8 },
                  "Version-one duration fields and extended-size boxes are bounded correctly")

            let field = ranges[1]
            let start = field.lowerBound + 1, end = field.upperBound + 2
            let chunk = Data(data[Int(start)...Int(end)])
            let http = YouTubeHTTP { request in
                (chunk, HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil,
                    headerFields: ["Content-Range": "bytes \(start)-\(end)/\(data.count)"])!)
            }
            let stream = ResolvedAudio(videoID: "silent-fixture", url: URL(string: "https://r1.googlevideo.com/videoplayback")!, headers: [:], mimeType: "audio/mp4", bitrate: 96000,
                length: Int64(data.count), expires: .distantFuture, client: "fixture", initializationDurationRanges: ranges)
            let fetched = try await YouTubeResourceLoader.fetch(stream: stream, start: start, end: end, http: http)
            check("partial audio range normalization", fetched == Data(normalized[Int(start)...Int(end)]),
                  "A seek starting inside a duration field receives the correct bytes")

            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("bitchord-duration-\(UUID()).m4a")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try data.write(to: temporary)
            try FragmentedAudioInitialization.normalizeDownloadedFile(at: temporary)
            try FragmentedAudioInitialization.normalizeDownloadedFile(at: temporary)
            check("download initialization migration", try Data(contentsOf: temporary) == normalized,
                  "Downloaded files are repaired idempotently without moving media data")
            let duration = try await AVURLAsset(url: temporary).load(.duration).seconds
            check("native fragmented AAC duration", abs(duration - 2) < 0.05,
                  "AVFoundation reports \(duration) seconds for two seconds of silence, within two AAC frames of encoder priming")
            let aacDetails = await PlaybackAudioFormat.inspect(AVURLAsset(url: temporary))
            check("playback diagnostics identify actual AAC without a PCM bit depth",
                  aacDetails?.codec == "AAC" && aacDetails?.sampleRate == 44_100 && aacDetails?.channels == 2 && aacDetails?.bitDepth == nil,
                  "The compressed fixture describes AAC stereo at 44.1 kHz and does not claim a decoded or source bit depth")
            let pcm = URL(fileURLWithPath: "Resources/Audio/first-light.wav")
            let pcmDetails = await PlaybackAudioFormat.inspect(AVURLAsset(url: pcm))
            check("playback diagnostics read local PCM format",
                  pcmDetails?.codec == "Linear PCM" && pcmDetails?.sampleRate == 22_050 &&
                  pcmDetails?.channels == 1 && pcmDetails?.bitDepth == 16,
                  "The bundled local WAV reports its real 16-bit mono format")

            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord-partial-\(UUID())")
            defer { try? FileManager.default.removeItem(at: staging) }
            var rendition = stream
            rendition.contentIdentity = "140:123456"
            let partial = AudioDownloadPartial(directory: staging, videoID: stream.videoID)
            let initial = try partial.open(for: rendition)
            let split = data.count / 2
            try initial.handle.write(contentsOf: normalized.prefix(split))
            try initial.handle.close()

            let reopened = AudioDownloadPartial(directory: staging, videoID: stream.videoID)
            rendition.url = URL(string: "https://r2.googlevideo.com/videoplayback")!
            let resumed = try reopened.open(for: rendition)
            let offset = resumed.offset
            let lastByte = rendition.length - 1
            let continuation = YouTubeHTTP { request in
                guard request.value(forHTTPHeaderField: "Range") == "bytes=\(split)-\(lastByte)" else {
                    throw URLError(.badServerResponse)
                }
                return (Data(data.dropFirst(split)), HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil,
                    headerFields: ["Content-Range": "bytes \(split)-\(lastByte)/\(data.count)"])!)
            }
            let remainder = try await YouTubeResourceLoader.fetch(stream: rendition, start: offset, end: lastByte, http: continuation)
            try resumed.handle.write(contentsOf: remainder)
            try resumed.handle.close()
            let joined = try Data(contentsOf: reopened.audioURL)
            check("partial audio resumes with a renewed URL",
                  initial.offset == 0 && offset == Int64(split) && joined == normalized,
                  "Reopening the saved rendition requests only missing bytes and produces the original normalized audio")

            for replacement in ["140:654321", nil] as [String?] {
                rendition.contentIdentity = replacement
                let fresh = try reopened.open(for: rendition)
                let empty = try Data(contentsOf: reopened.audioURL).isEmpty
                check(replacement == nil ? "unidentified audio restarts" : "changed rendition restarts",
                      fresh.offset == 0 && empty,
                      "Bytes from an unverified rendition cannot be appended to the replacement")
                try fresh.handle.write(contentsOf: normalized.prefix(split))
                try fresh.handle.close()
            }
            try reopened.discard()
            try reopened.discard()
            check("discarding an incomplete download removes its checkpoint",
                  !FileManager.default.fileExists(atPath: reopened.audioURL.path),
                  "Cancelling can safely remove staged audio even after earlier cleanup")
        } catch {
            check("fragmented AAC regression", false, error.localizedDescription)
        }
        return results
    }
}
