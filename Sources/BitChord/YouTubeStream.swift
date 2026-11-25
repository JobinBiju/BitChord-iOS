// Stream selection, probing and bounded range delivery adapted from BitChord. GPL-3.0.
import Foundation
import AVFoundation
import UniformTypeIdentifiers

struct ResolvedAudio: Sendable {
    var videoID: String
    var url: URL
    var headers: [String: String]
    var mimeType: String
    var bitrate: Int
    var length: Int64
    var expires: Date
    var client: String
    var contentIdentity: String? = nil
    var initializationDurationRanges: [Range<Int64>] = []
    var loudnessDB: Double? = nil
    var isHLS: Bool { mimeType.contains("mpegurl") }
}

actor YouTubeStreamResolver {
    private let api: YouTubeMusicClient
    private let http: YouTubeHTTP
    private var cache: [String: ResolvedAudio] = [:]
    private let cipher: YouTubeCipher
    private let tokens: YouTubePoTokenProvider
    init(api: YouTubeMusicClient, http: YouTubeHTTP = .live()) {
        self.api = api; self.http = http
        cipher = YouTubeCipher(http: http); tokens = YouTubePoTokenProvider(http: http)
    }
    func reset() { cache.removeAll() }
    func resolve(_ videoID: String, maxBitrate: Int = 320_000, excluding: Set<String> = []) async throws -> ResolvedAudio {
        let identity = await api.identity()
        let key = "\(identity):\(videoID):\(maxBitrate)"
        if let cached = cache[key], cached.expires > Date().addingTimeInterval(90), !excluding.contains(cached.client) { return cached }
        let config = try await api.bootstrap()
        let session = await api.session()
        var profiles: [(id: String, context: YTObject, headers: [String: String])] = [
            ("VISIONOS_0_1", ["clientName": "VISIONOS", "clientVersion": "0.1", "deviceMake": "Apple", "deviceModel": "RealityDevice14,1", "osName": "VISION_OS", "osVersion": "1.0", "platform": "MOBILE"], ["User-Agent": "com.google.ios.youtube/0.1 (RealityDevice14,1; U; CPU iPhone OS 17_5_1 like Mac OS X)"]),
            ("VISIONOS_1_02", ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple", "deviceModel": "RealityDevice14,1", "osName": "visionOS", "osVersion": "1.3", "platform": "MOBILE"], ["User-Agent": "com.google.ios.youtube/1.02 (RealityDevice14,1; U; CPU iPhone OS 17_5_1 like Mac OS X)"]),
            ("IOS", ["clientName": "IOS", "clientVersion": "21.29.1", "deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.5.0", "platform": "MOBILE"], ["User-Agent": "com.google.ios.youtube/21.29.1 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X;)"])
        ]
        let web = (id: "WEB_REMIX", context: ["clientName": "WEB_REMIX", "clientVersion": config.version] as YTObject,
                   headers: ["User-Agent": YouTubeMusicClient.userAgent, "Origin": YouTubeMusicClient.origin, "Referer": YouTubeMusicClient.origin + "/"])
        if session != nil { profiles.insert(web, at: 0) } else { profiles.append(web) }
        var reason = "YouTube did not return a playable audio stream."
        var networkFailure: Error?
        for profile in profiles where !excluding.contains(profile.id) {
            try Task.checkCancellation()
            do {
                var signatureTimestamp: Int?
                var poTokens: YouTubePoTokens?
                if profile.id == "WEB_REMIX" {
                    signatureTimestamp = try? await cipher.prepare(videoID: videoID)
                    if let visitor = config.visitor { poTokens = try? await tokens.tokens(videoID: videoID, visitor: visitor, identity: identity) }
                    try Task.checkCancellation()
                }
                var client = profile.context
                client["hl"] = "en"; client["gl"] = Locale.current.region?.identifier ?? "US"
                if let visitor = config.visitor { client["visitorData"] = visitor }
                var user: YTObject = [:]
                var request = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false")!)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                for (key, value) in profile.headers { request.setValue(value, forHTTPHeaderField: key) }
                if let visitor = config.visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
                if profile.id == "WEB_REMIX", let session {
                    request.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
                    request.setValue(session.authorization(origin: YouTubeMusicClient.origin), forHTTPHeaderField: "Authorization")
                    request.setValue(session.authUser, forHTTPHeaderField: "X-Goog-AuthUser")
                    if let pageID = session.pageID { request.setValue(pageID, forHTTPHeaderField: "X-Goog-PageId") }
                    if let dataSyncID = session.dataSyncID { user["onBehalfOfUser"] = dataSyncID }
                }
                var playbackContext: YTObject = ["html5Preference": "HTML5_PREF_WANTS"]
                if let signatureTimestamp { playbackContext["signatureTimestamp"] = signatureTimestamp }
                var payload: YTObject = [
                    "context": ["client": client, "user": user], "videoId": videoID,
                    "playbackContext": ["contentPlaybackContext": playbackContext]
                ]
                if let poTokens { payload["serviceIntegrityDimensions"] = ["poToken": poTokens.player] }
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)
                let (data, response) = try await http.send(request)
                guard response.statusCode == 200 else { throw YouTubeMusicError.service(response.statusCode) }
                var root = try YouTubeMusicParser.decode(data)
                let status = YTJSON.object(root, "playabilityStatus")
                guard status["status"] as? String == "OK" else {
                    reason = status["reason"] as? String ?? "This track is not available to this account."
                    continue
                }
                if profile.id == "WEB_REMIX", signatureTimestamp != nil {
                    root = try await cipher.decipher(root, videoID: videoID)
                }
                var candidates = Self.audioFormats(root, videoID: videoID, headers: profile.headers, client: profile.id, maxBitrate: maxBitrate)
                if let poTokens {
                    for index in candidates.indices where !candidates[index].isHLS {
                        var url = URLComponents(url: candidates[index].url, resolvingAgainstBaseURL: false)!
                        url.queryItems = (url.queryItems ?? []).filter { $0.name != "pot" } + [.init(name: "pot", value: poTokens.streaming)]
                        candidates[index].url = url.url!
                    }
                }
                for candidate in candidates {
                    try Task.checkCancellation()
                    do {
                        let stream = try await probe(candidate)
                        guard identity == (await api.identity()) else { throw CancellationError() }
                        if cache.count > 64 { cache.removeAll() }
                        cache[key] = stream
                        return stream
                    } catch is CancellationError { throw CancellationError() }
                    catch { reason = "YouTube returned an audio stream that could not be opened. Try again." }
                }
                if candidates.isEmpty { reason = "YouTube did not supply an Apple-compatible audio stream for this track." }
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError { networkFailure = error }
            catch { reason = error.localizedDescription }
        }
        if let networkFailure { throw networkFailure }
        throw YouTubeMusicError.unavailable(reason)
    }
    nonisolated static func audioFormats(_ root: YTObject, videoID: String, headers: [String: String], client: String, maxBitrate: Int) -> [ResolvedAudio] {
        let streaming = YTJSON.object(root, "streamingData")
        let audioConfig = YTJSON.object(YTJSON.object(root, "playerConfig"), "audioConfig")
        let trackLoudness = finiteLoudness(audioConfig["loudnessDb"])
        let perFormatLoudness = audioConfig["enablePerFormatLoudness"] as? Bool == true
        let expires = Date().addingTimeInterval(Double(streaming["expiresInSeconds"] as? String ?? "3600") ?? 3600)
        let formats = (streaming["adaptiveFormats"] as? [YTObject] ?? [])
        let audio = formats.compactMap { format -> ResolvedAudio? in
            guard let mime = format["mimeType"] as? String, mime.hasPrefix("audio/mp4"),
                  let address = format["url"] as? String, let url = URL(string: address), validMediaURL(url) else { return nil }
            return ResolvedAudio(videoID: videoID, url: url, headers: headers, mimeType: mime,
                bitrate: format["bitrate"] as? Int ?? 0, length: Int64(format["contentLength"] as? String ?? "0") ?? 0,
                expires: expires, client: client,
                contentIdentity: (format["itag"] as? Int).flatMap { itag in (format["lastModified"] as? String).map { "\(itag):\($0)" } },
                loudnessDB: perFormatLoudness ? (finiteLoudness(format["loudnessDb"]) ?? trackLoudness) : (trackLoudness ?? finiteLoudness(format["loudnessDb"])))
        }.sorted {
            let aFits = $0.bitrate <= maxBitrate, bFits = $1.bitrate <= maxBitrate
            if aFits != bFits { return aFits }
            return aFits ? $0.bitrate > $1.bitrate : $0.bitrate < $1.bitrate
        }
        if !audio.isEmpty { return audio }
        if let address = streaming["hlsManifestUrl"] as? String, let url = URL(string: address), validMediaURL(url) {
            return [ResolvedAudio(videoID: videoID, url: url, headers: headers, mimeType: "application/vnd.apple.mpegurl", bitrate: 0, length: 0, expires: expires, client: client, loudnessDB: trackLoudness)]
        }
        return []
    }
    private nonisolated static func finiteLoudness(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }
    nonisolated static func validMediaURL(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host else { return false }
        return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }
    private func probe(_ candidate: ResolvedAudio) async throws -> ResolvedAudio {
        var request = URLRequest(url: candidate.url)
        for (key, value) in candidate.headers { request.setValue(value, forHTTPHeaderField: key) }
        if !candidate.isHLS { request.setValue("bytes=0-65535", forHTTPHeaderField: "Range") }
        let (data, response) = try await http.send(request)
        guard [200, 206].contains(response.statusCode), !data.isEmpty else { throw YouTubeMusicError.service(response.statusCode) }
        if candidate.isHLS {
            guard String(data: data.prefix(128), encoding: .utf8)?.contains("#EXTM3U") == true else { throw YouTubeMusicError.badResponse }
        } else {
            guard response.mimeType?.contains("text/") != true else { throw YouTubeMusicError.badResponse }
        }
        var result = candidate
        if !candidate.isHLS {
            if response.statusCode == 206 {
                guard response.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes 0-") == true else { throw YouTubeMusicError.badResponse }
            }
            result.initializationDurationRanges = FragmentedAudioInitialization.durationRanges(in: data)
        }
        if let total = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }) { result.length = total }
        if result.length == 0 && response.statusCode == 200 { result.length = response.expectedContentLength }
        if !result.isHLS && result.length <= 0 { throw YouTubeMusicError.badResponse }
        // Some URLs deliver their first MiB and then refuse the rest. Validate
        // a later range before giving the URL to AVFoundation or Downloads.
        if !result.isHLS && result.length > 1024 {
            let start = min(1_048_576, result.length - 1024)
            _ = try await YouTubeResourceLoader.fetch(stream: result, start: start, end: min(start + 1023, result.length - 1), http: http)
        }
        return result
    }
}

/// AVFoundation asks for ranges as it seeks. Bounded reads keep the CDN and the
/// player in agreement; a server ignoring Range is never spliced into the middle.
@MainActor final class YouTubeResourceLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    let stream: ResolvedAudio
    private let http: YouTubeHTTP
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    init(stream: ResolvedAudio, http: YouTubeHTTP = .live()) { self.stream = stream; self.http = http }
    func makeAsset() -> AVURLAsset {
        var url = URLComponents(); url.scheme = "bitchord-audio"; url.host = "stream"; url.path = "/\(stream.videoID).m4a"
        let asset = AVURLAsset(url: url.url!)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        requests[key] = Task { [weak self] in
            guard let self else { return }
            defer { requests[key] = nil }
            do {
                if let info = loadingRequest.contentInformationRequest {
                    info.contentType = UTType.mpeg4Audio.identifier
                    info.contentLength = stream.length
                    info.isByteRangeAccessSupported = true
                }
                if let dataRequest = loadingRequest.dataRequest {
                    var position = max(dataRequest.requestedOffset, dataRequest.currentOffset)
                    let requestedEnd = dataRequest.requestsAllDataToEndOfResource && stream.length > 0
                        ? stream.length : dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                    let end = stream.length > 0 ? min(requestedEnd, stream.length) : requestedEnd
                    while position < end {
                        try Task.checkCancellation()
                        let rangeEnd = min(end, position + 512 * 1024) - 1
                        let data = try await Self.fetch(stream: stream, start: position, end: rangeEnd, http: http)
                        try Task.checkCancellation()
                        guard !loadingRequest.isCancelled else { return }
                        dataRequest.respond(with: data)
                        position += Int64(data.count)
                    }
                }
                if !loadingRequest.isCancelled { loadingRequest.finishLoading() }
            } catch is CancellationError { }
            catch { if !loadingRequest.isCancelled { loadingRequest.finishLoading(with: error) } }
        }
        return true
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }
    func cancel() { requests.values.forEach { $0.cancel() }; requests.removeAll() }
    nonisolated static func fetch(stream: ResolvedAudio, start: Int64, end: Int64, http: YouTubeHTTP) async throws -> Data {
        var request = URLRequest(url: stream.url)
        for (key, value) in stream.headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 206 || (response.statusCode == 200 && start == 0) else { throw YouTubeMusicError.service(response.statusCode) }
        if response.statusCode == 206 {
            guard let range = response.value(forHTTPHeaderField: "Content-Range"), range.hasPrefix("bytes \(start)-") else { throw YouTubeMusicError.badResponse }
        }
        guard !data.isEmpty else { throw YouTubeMusicError.badResponse }
        return FragmentedAudioInitialization.normalized(Data(data.prefix(Int(end - start + 1))),
            offset: start, durationRanges: stream.initializationDurationRanges)
    }
}

/// Some YouTube fragmented AAC files declare the complete duration in their
/// empty initialization tracks. AVFoundation adds it to the fragments again.
/// Zero only those duration fields, preserving every byte offset and sample.
enum FragmentedAudioInitialization {
    static let maximumHeaderLength = 65_536
    private struct Box {
        let kind: String
        let payload: Range<Int>
    }
    static func durationRanges(in data: Data) -> [Range<Int64>] {
        let bytes = Array(data.prefix(maximumHeaderLength))
        func uint32(_ offset: Int) -> UInt64? {
            guard offset >= 0, offset <= bytes.count - 4 else { return nil }
            return bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        func box(at start: Int, limit: Int) -> (Box, Int)? {
            guard start >= 0, start <= limit - 8, let size32 = uint32(start) else { return nil }
            var size = size32, header = 8
            if size == 1 {
                guard start <= limit - 16, let high = uint32(start + 8), let low = uint32(start + 12) else { return nil }
                size = high << 32 | low; header = 16
            }
            // Open-ended/oversized boxes cannot establish a complete init segment.
            guard size >= UInt64(header), size <= UInt64(limit - start) else { return nil }
            let end = start + Int(size)
            let kind = String(decoding: bytes[start + 4..<start + 8], as: UTF8.self)
            return (Box(kind: kind, payload: start + header..<end), end)
        }
        func children(_ parent: Box) -> [Box]? {
            var result: [Box] = [], offset = parent.payload.lowerBound
            while offset < parent.payload.upperBound {
                guard result.count < 256, let (child, end) = box(at: offset, limit: parent.payload.upperBound) else { return nil }
                result.append(child); offset = end
            }
            return result
        }
        func only(_ kind: String, in boxes: [Box]) -> Box? {
            let matches = boxes.filter { $0.kind == kind }
            return matches.count == 1 ? matches[0] : nil
        }
        func duration(_ box: Box) -> Range<Int64>? {
            let start = box.payload.lowerBound
            guard !box.payload.isEmpty, [0, 1].contains(bytes[start]) else { return nil }
            let version1 = bytes[start] == 1
            let field = start + (box.kind == "tkhd" ? (version1 ? 28 : 20) : (version1 ? 24 : 16))
            let end = field + (version1 ? 8 : 4)
            guard end <= box.payload.upperBound else { return nil }
            return Int64(field)..<Int64(end)
        }
        var offset = 0
        while offset < bytes.count {
            guard let (top, end) = box(at: offset, limit: bytes.count) else { return [] }
            offset = end
            if top.kind != "moov" { continue }
            guard let movie = children(top), let mvex = only("mvex", in: movie),
                  let extensions = children(mvex), extensions.contains(where: { $0.kind == "trex" }),
                  let mvhd = only("mvhd", in: movie), let movieDuration = duration(mvhd) else { return [] }
            let tracks = movie.filter { $0.kind == "trak" }
            guard !tracks.isEmpty else { return [] }
            var ranges = [movieDuration]
            for track in tracks {
                guard let trackBoxes = children(track), let tkhd = only("tkhd", in: trackBoxes),
                      let trackDuration = duration(tkhd), let mdia = only("mdia", in: trackBoxes),
                      let media = children(mdia), let mdhd = only("mdhd", in: media),
                      let mediaDuration = duration(mdhd), let hdlr = only("hdlr", in: media),
                      hdlr.payload.count >= 12,
                      String(decoding: bytes[hdlr.payload.lowerBound + 8..<hdlr.payload.lowerBound + 12], as: UTF8.self) == "soun",
                      let minf = only("minf", in: media), let info = children(minf),
                      let stbl = only("stbl", in: info), let samples = children(stbl),
                      let stts = only("stts", in: samples), stts.payload.count >= 8,
                      uint32(stts.payload.lowerBound + 4) == 0,
                      let stsz = only("stsz", in: samples), stsz.payload.count >= 12,
                      uint32(stsz.payload.lowerBound + 8) == 0 else { return [] }
                ranges.append(contentsOf: [trackDuration, mediaDuration])
            }
            return ranges
        }
        return []
    }
    static func normalized(_ data: Data, offset: Int64, durationRanges: [Range<Int64>]) -> Data {
        guard offset >= 0, offset <= Int64.max - Int64(data.count), !durationRanges.isEmpty else { return data }
        var result = data
        let end = offset + Int64(data.count)
        for range in durationRanges {
            let lower = max(offset, range.lowerBound), upper = min(end, range.upperBound)
            if lower < upper { result.resetBytes(in: Int(lower - offset)..<Int(upper - offset)) }
        }
        return result
    }
    static func normalizeDownloadedFile(at url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: maximumHeaderLength) else { return }
        for range in durationRanges(in: header) {
            let indices = Int(range.lowerBound)..<Int(range.upperBound)
            guard header[indices].contains(where: { $0 != 0 }) else { continue }
            try handle.seek(toOffset: UInt64(range.lowerBound))
            try handle.write(contentsOf: Data(repeating: 0, count: indices.count))
        }
    }
}
