// GPL-3.0. Protocol and session lifetime ported from BitChord's PoTokenGenerator,
// PoTokenWebView and JavaScriptUtil. The browser owns no account session.
import Foundation

struct YouTubePoTokens: Sendable { var player: String; var streaming: String }

enum YouTubeChallengeParser {
    static func base64(_ text: String) -> Data? {
        var source = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: ".", with: "=")
        source += String(repeating: "=", count: (4 - source.count % 4) % 4)
        return Data(base64Encoded: source)
    }
    static func challenge(_ data: Data) throws -> YTObject {
        guard let outer = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw YouTubeMusicError.badResponse }
        let values: [Any]
        if outer.count > 1, let encoded = outer[1] as? String, let decoded = base64(encoded),
           let inner = try JSONSerialization.jsonObject(with: Data(decoded.map { $0 &+ 97 })) as? [Any] { values = inner }
        else if let inner = outer.first as? [Any] { values = inner }
        else { throw YouTubeMusicError.badResponse }
        guard values.count >= 8, let program = values[4] as? String, let name = values[5] as? String,
              let script = (values[1] as? [Any])?.compactMap({ $0 as? String }).first else { throw YouTubeMusicError.badResponse }
        return ["program": program, "globalName": name, "interpreterJavascript": ["privateDoNotAccessOrElseSafeScriptWrappedValue": script]]
    }
    static func integrity(_ data: Data) throws -> (Data, Double) {
        guard let values = try JSONSerialization.jsonObject(with: data) as? [Any], values.count >= 2,
              let encoded = values[0] as? String, let bytes = base64(encoded), !bytes.isEmpty,
              let lifetime = values[1] as? Double, lifetime > 0 else { throw YouTubeMusicError.badResponse }
        return (bytes, lifetime)
    }
}

actor YouTubePoTokenProvider {
    private let http: YouTubeHTTP
    private var runtime: MusicScriptRuntime?
    private var expires = Date.distantPast
    private var sessionID: String?
    private var streamingSessionToken: String?
    private var loading: Task<(MusicScriptRuntime, Date, String), Error>?
    // Public service identifiers from BitChord, not user credentials.
    private static let requestKey = "O43z0dpjhgX20SCx4KAo"
    init(http: YouTubeHTTP = .live()) { self.http = http }
    func tokens(videoID: String, visitor: String, identity: String) async throws -> YouTubePoTokens {
        let key = "\(identity):\(visitor)"
        if sessionID != key {
            loading?.cancel(); loading = nil
            if let runtime { await runtime.close() }
            runtime = nil; streamingSessionToken = nil; sessionID = key
        }
        let runtimeAvailable = await runtime?.available ?? false
        if runtime == nil || expires <= Date() || !runtimeAvailable {
            if loading == nil { loading = Task { try await self.create(visitor: visitor) } }
            guard let loading else { throw YouTubeMusicError.badResponse }
            do {
                let value = try await loading.value
                guard sessionID == key else { await value.0.close(); throw CancellationError() }
                runtime = value.0; expires = value.1; streamingSessionToken = value.2; self.loading = nil
            } catch { if sessionID == key { self.loading = nil }; throw error }
        }
        guard let runtime, let sessionToken = streamingSessionToken else { throw YouTubeMusicError.badResponse }
        let videoToken = try await mint(videoID, runtime: runtime)
        guard sessionID == key else { throw CancellationError() }
        // BitChord's current provider binds the player request to the visitor,
        // and the media URL token to the video ID.
        return YouTubePoTokens(player: sessionToken, streaming: videoToken)
    }
    private func request(_ method: String, values: [String]) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/api/jnn/v1/\(method)")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: values)
        request.setValue(YouTubeMusicClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw", forHTTPHeaderField: "x-goog-api-key")
        request.setValue("grpc-web-javascript/0.1", forHTTPHeaderField: "x-user-agent")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 200 else { throw YouTubeMusicError.service(response.statusCode) }
        return data
    }
    private func create(visitor: String) async throws -> (MusicScriptRuntime, Date, String) {
        let challenge = try YouTubeChallengeParser.challenge(await request("Create", values: [Self.requestKey]))
        try Task.checkCancellation()
        let runtime = await MusicScriptRuntime()
        do {
            try await runtime.load(script: YouTubeChallengeScript.source)
            guard let snapshot = try await runtime.call("const result = await runBotGuard(challenge); window.webPoSignalOutput = result.webPoSignalOutput; return result.botguardResponse;", arguments: ["challenge": challenge]) as? String else { throw YouTubeMusicError.badResponse }
            let (token, lifetime) = try YouTubeChallengeParser.integrity(await request("GenerateIT", values: [Self.requestKey, snapshot]))
            _ = try await runtime.call("await createPoTokenMinter(window.webPoSignalOutput, new Uint8Array(bytes)); return true;", arguments: ["bytes": Array(token)])
            let sessionToken = try await mint(visitor, runtime: runtime)
            return (runtime, Date().addingTimeInterval(max(1, lifetime - min(600, lifetime / 10))), sessionToken)
        } catch { await runtime.close(); throw error }
    }
    private func mint(_ input: String, runtime: MusicScriptRuntime) async throws -> String {
        guard let bytes = try await runtime.call("return Array.from(await obtainPoToken(new Uint8Array(bytes)));", arguments: ["bytes": Array(input.utf8)], timeout: 8) as? [Int],
              !bytes.isEmpty, bytes.allSatisfy({ (0...255).contains($0) }) else { throw YouTubeMusicError.badResponse }
        return Data(bytes.map(UInt8.init)).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }
}
