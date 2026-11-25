// GPL-3.0. Native adaptation of the Zemer player-config tier used by BitChord's
// InnerTubeXResolver. https://github.com/ZemerTeam/zemer-cipher
import Foundation

struct YouTubePlayerConfig: Sendable {
    var signature: String
    var nClass: String
    var timestamp: Int
    static func parse(_ root: YTObject) throws -> [String: Self] {
        guard let version = root["schemaVersion"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(), version.intValue == 1,
              let players = root["players"] as? [String: YTObject] else { throw YouTubeMusicError.badResponse }
        var result: [String: Self] = [:]
        for (hash, entry) in players {
            guard matches(hash, #"^[a-f0-9]{8}$"#), let signature = entry["sig"] as? String,
                  matches(signature, #"^[A-Za-z_$][A-Za-z0-9_$]{0,7}\([0-9]+,[0-9]+,INPUT\)$"#),
                  let name = entry["nClass"] as? String, matches(name, #"^[A-Za-z_$][A-Za-z0-9_$]{0,7}$"#),
                  let timestamp = entry["sts"] as? NSNumber, CFGetTypeID(timestamp) != CFBooleanGetTypeID(), timestamp.intValue > 0 else { continue }
            let aliases = entry["aliases"] as? [String] ?? []
            guard aliases.allSatisfy({ matches($0, #"^[a-f0-9]{8}$"#) }) else { continue }
            let keys = [hash] + aliases
            guard Set(keys).count == keys.count, keys.allSatisfy({ result[$0] == nil }) else { throw YouTubeMusicError.badResponse }
            let config = Self(signature: signature, nClass: name, timestamp: timestamp.intValue)
            for key in keys { result[key] = config }
        }
        return result
    }
    private static func matches(_ value: String, _ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
    func instrument(_ source: String) throws -> String {
        guard let closure = source.range(of: "})(_yt_player);", options: .backwards) else { throw YouTubeMusicError.unavailable("This YouTube player version needs an extractor update.") }
        let expression = signature.replacingOccurrences(of: "INPUT", with: "input")
        let exports = """
        ;window.bitchordSignature=function(input){return \(expression);};
        window.bitchordN=function(input){var parsed=new g.\(nClass)('https://x.googlevideo.com/videoplayback?n='+encodeURIComponent(input),true);return parsed.get('n');};
        """
        var result = source
        result.insert(contentsOf: exports, at: closure.lowerBound)
        return result
    }
}

actor YouTubeCipher {
    private let http: YouTubeHTTP
    private var configurations: [String: YouTubePlayerConfig] = [:]
    private var configurationsLoaded = Date.distantPast
    private var player: (url: URL, config: YouTubePlayerConfig, runtime: MusicScriptRuntime)?
    private var preparation: Task<(URL, YouTubePlayerConfig, MusicScriptRuntime), Error>?
    init(http: YouTubeHTTP = .live()) { self.http = http }

    func prepare(videoID: String) async throws -> Int {
        if let player, await player.runtime.available { return player.config.timestamp }
        if let preparation {
            let value = try await preparation.value
            player = (value.0, value.1, value.2)
            return value.1.timestamp
        }
        let task = Task { try await self.loadPlayer(videoID: videoID) }
        preparation = task
        do {
            let value = try await task.value
            player = (value.0, value.1, value.2); preparation = nil
            return value.1.timestamp
        } catch { preparation = nil; throw error }
    }
    private func text(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(YouTubeMusicClient.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 200, data.count < 20_000_000, let value = String(data: data, encoding: .utf8) else { throw YouTubeMusicError.badResponse }
        return value
    }
    private func loadPlayer(videoID: String) async throws -> (URL, YouTubePlayerConfig, MusicScriptRuntime) {
        let html = try await text(URL(string: "https://www.youtube.com/embed/\(videoID)")!)
        let path = YouTubeMusicClient.configurationString("PLAYER_JS_URL", in: html)
            ?? YouTubeMusicClient.configurationString("jsUrl", in: html)
            ?? YouTubeMusicClient.configurationString("JS_URL", in: html)
        guard let path, let url = URL(string: path, relativeTo: URL(string: "https://www.youtube.com"))?.absoluteURL,
              url.scheme == "https", url.host == "www.youtube.com", let hashRange = url.path.range(of: #"(?<=/s/player/)[a-f0-9]{8}(?=/)"#, options: .regularExpression) else { throw YouTubeMusicError.badResponse }
        let hash = String(url.path[hashRange])
        if configurations[hash] == nil || Date().timeIntervalSince(configurationsLoaded) > 6 * 3600 {
            let source = try await text(URL(string: "https://raw.githubusercontent.com/ZemerTeam/zemer-cipher/master/library/src/main/assets/player_configs.json")!)
            configurations = try YouTubePlayerConfig.parse(YouTubeMusicParser.decode(Data(source.utf8)))
            configurationsLoaded = Date()
        }
        guard let config = configurations[hash] else { throw YouTubeMusicError.unavailable("This YouTube player version needs an extractor update.") }
        let script = try config.instrument(await text(url))
        let runtime = await MusicScriptRuntime()
        do { try await runtime.load(script: script) }
        catch { await runtime.close(); throw error }
        return (url, config, runtime)
    }
    func decipher(_ root: YTObject, videoID: String) async throws -> YTObject {
        _ = try await prepare(videoID: videoID)
        guard let runtime = player?.runtime else { throw YouTubeMusicError.badResponse }
        var root = root, streaming = YTJSON.object(root, "streamingData")
        var formats = streaming["adaptiveFormats"] as? [YTObject] ?? []
        for index in formats.indices {
            guard (formats[index]["mimeType"] as? String)?.hasPrefix("audio/mp4") == true else { continue }
            var address = formats[index]["url"] as? String
            formats[index].removeValue(forKey: "url")
            if let encoded = formats[index]["signatureCipher"] as? String ?? formats[index]["cipher"] as? String,
               let cipher = URLComponents(string: "https://cipher.invalid/?" + encoded) {
                let query = cipher.queryItems ?? []
                address = query.first { $0.name == "url" }?.value
                if let signature = query.first(where: { $0.name == "s" })?.value, let raw = address,
                   var url = URLComponents(string: raw) {
                    let result = try await runtime.call("return window.bitchordSignature(input);", arguments: ["input": signature]) as? String
                    guard let result, !result.isEmpty, result != signature else { continue }
                    let parameter = query.first { $0.name == "sp" }?.value ?? "signature"
                    guard ["sig", "signature", "lsig"].contains(parameter) else { continue }
                    url.queryItems = (url.queryItems ?? []).filter { $0.name != parameter } + [.init(name: parameter, value: result)]
                    address = url.url?.absoluteString
                }
            }
            guard let address, var url = URLComponents(string: address), let mediaURL = url.url, YouTubeStreamResolver.validMediaURL(mediaURL) else { continue }
            if let input = url.queryItems?.first(where: { $0.name == "n" })?.value {
                let result = try await runtime.call("return window.bitchordN(input);", arguments: ["input": input]) as? String
                guard let result, !result.isEmpty, result != input, !result.hasPrefix("enhanced_except_") else { continue }
                url.queryItems = (url.queryItems ?? []).filter { $0.name != "n" } + [.init(name: "n", value: result)]
            }
            formats[index]["url"] = url.url?.absoluteString
        }
        streaming["adaptiveFormats"] = formats; root["streamingData"] = streaming
        return root
    }
}
