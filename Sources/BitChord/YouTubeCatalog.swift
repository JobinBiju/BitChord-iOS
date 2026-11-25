import Foundation

/// Guest catalog browsing only. A video ID is metadata, never an AVPlayer stream URL.
protocol MusicCatalog: Sendable {
    func search(_ query: String) async throws -> [Track]
}

enum CatalogError: LocalizedError {
    case unavailable(Int), invalidResponse
    var errorDescription: String? {
        switch self {
        case .unavailable(let code): return "YouTube Music is unavailable (\(code)). Try again or search your library."
        case .invalidResponse: return "YouTube Music returned a format this version cannot read. You can still play your library."
        }
    }
}

actor YouTubeCatalog: MusicCatalog {
    private let session: URLSession
    private var clientVersion: String?
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        // WEB_REMIX serves a browser-upgrade page to URLSession's default agent.
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        session = URLSession(configuration: configuration)
    }
    func search(_ query: String) async throws -> [Track] {
        if clientVersion == nil {
            let (data, response) = try await session.data(from: URL(string: "https://music.youtube.com")!)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  let html = String(data: data, encoding: .utf8),
                  let range = html.range(of: #""INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)""#, options: .regularExpression) else {
                throw CatalogError.invalidResponse
            }
            let fragment = String(html[range])
            clientVersion = fragment.components(separatedBy: "\"").dropLast().last
        }
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "context": ["client": ["clientName": "WEB_REMIX", "clientVersion": clientVersion ?? "", "hl": "en"]],
            "query": query,
            "params": "EgWKAQIIAWoKEAkQChAFEAMQBA=="
        ])
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw CatalogError.invalidResponse }
        guard response.statusCode == 200 else { throw CatalogError.unavailable(response.statusCode) }
        try Task.checkCancellation()
        return try Self.parse(data)
    }
    nonisolated static func parse(_ data: Data) throws -> [Track] {
        let root = try JSONSerialization.jsonObject(with: data)
        guard let object = root as? [String: Any], object["contents"] != nil else {
            throw CatalogError.invalidResponse
        }
        var tracks: [Track] = []
        var seen: Set<String> = []
        func walk(_ value: Any) {
            if let array = value as? [Any] { array.forEach(walk); return }
            guard let dictionary = value as? [String: Any] else { return }
            if let renderer = dictionary["musicResponsiveListItemRenderer"] as? [String: Any],
               let columns = renderer["flexColumns"] as? [[String: Any]] {
                func runs(_ column: [String: Any]) -> [[String: Any]] {
                    let item = column["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
                    return (item?["text"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
                }
                let titleRuns = columns.first.map(runs) ?? []
                let title = titleRuns.compactMap { $0["text"] as? String }.joined()
                let endpoint = renderer["navigationEndpoint"] as? [String: Any]
                let data = renderer["playlistItemData"] as? [String: Any]
                let titleEndpoint = titleRuns.first?["navigationEndpoint"] as? [String: Any]
                let watch = (endpoint?["watchEndpoint"] ?? titleEndpoint?["watchEndpoint"]) as? [String: Any]
                if let videoID = (data?["videoId"] ?? watch?["videoId"]) as? String,
                   !title.isEmpty, seen.insert(videoID).inserted {
                    let details = columns.dropFirst().flatMap(runs).compactMap { $0["text"] as? String }
                    let artist = details.first(where: { $0 != " • " && $0 != "Song" && $0 != "Video" }) ?? "YouTube Music"
                    tracks.append(Track(id: "yt:\(videoID)", title: title, artist: artist, album: "YouTube Music", duration: 0, artwork: tracks.count % 8, videoID: videoID))
                }
                return
            }
            for key in dictionary.keys.sorted() { if let child = dictionary[key] { walk(child) } }
        }
        walk(root)
        return tracks
    }
}
