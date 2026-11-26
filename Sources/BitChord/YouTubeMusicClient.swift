// Native adaptation of BitChord's Innertube and YtMusicRepository. GPL-3.0.
import Foundation

enum YouTubeMusicError: LocalizedError {
    case signInRequired, badResponse, service(Int), refused(String), unavailable(String)
    var errorDescription: String? {
        switch self {
        case .signInRequired: return "Sign in to YouTube Music to use your library."
        case .badResponse: return "YouTube Music returned a response this version could not read."
        case .service(let status): return "YouTube Music could not complete the request (\(status)). Try again."
        case .refused(let reason), .unavailable(let reason): return reason
        }
    }
}

struct YouTubeHTTP: @unchecked Sendable {
    var send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    func unmeteredOnly() -> Self {
        Self { request in
            var allowed = request
            allowed.allowsExpensiveNetworkAccess = false
            return try await send(allowed)
        }
    }
    static func live() -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration)
        return Self { request in
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw YouTubeMusicError.badResponse }
            return (data, response)
        }
    }
}

actor YouTubeMusicClient {
    static let origin = "https://music.youtube.com"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"
    private let http: YouTubeHTTP
    private var account: YouTubeMusicSession?
    private var clientVersion: String?
    private var visitorData: String?
    private var bootstrapTask: Task<(String, String?), Error>?
    private var identityGeneration = 0
    init(http: YouTubeHTTP = .live()) { self.http = http }
    func setSession(_ session: YouTubeMusicSession?) {
        if account?.id == session?.id, account?.cookieHeader == session?.cookieHeader, account?.pageID == session?.pageID, account?.authUser == session?.authUser { return }
        identityGeneration += 1
        bootstrapTask?.cancel(); bootstrapTask = nil
        account = session; clientVersion = session?.clientVersion; visitorData = session?.visitorData
    }
    func session() -> YouTubeMusicSession? { account }
    func identity() -> String { account?.id ?? "guest" }
    func bootstrap() async throws -> (version: String, visitor: String?) {
        if let clientVersion, !clientVersion.isEmpty { return (clientVersion, visitorData) }
        if let bootstrapTask { return try await bootstrapTask.value }
        let generation = identityGeneration
        let http = http
        let cookie = account?.cookieHeader
        let task = Task<(String, String?), Error> {
            var request = URLRequest(url: URL(string: Self.origin)!)
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
            let (data, response) = try await http.send(request)
            guard response.statusCode == 200, let html = String(data: data, encoding: .utf8) else { throw YouTubeMusicError.service(response.statusCode) }
            guard let version = Self.configurationString("INNERTUBE_CLIENT_VERSION", in: html) else { throw YouTubeMusicError.badResponse }
            return (version, Self.configurationString("VISITOR_DATA", in: html))
        }
        bootstrapTask = task
        do {
            let value = try await task.value
            guard generation == identityGeneration else { throw CancellationError() }
            clientVersion = value.0; visitorData = account?.visitorData ?? value.1; bootstrapTask = nil
            return (value.0, visitorData)
        } catch { if generation == identityGeneration { bootstrapTask = nil }; throw error }
    }
    nonisolated static func configurationString(_ key: String, in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\"\(NSRegularExpression.escapedPattern(for: key))\"\\s*:\\s*(\"(?:[^\"\\\\]|\\\\.)*\")"),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let data = String(html[range]).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(String.self, from: data)
    }
    func post(_ endpoint: String, body: YTObject = [:], signed: Bool = true, continuation: String? = nil) async throws -> YTObject {
        let generation = identityGeneration
        let config = try await bootstrap()
        try Task.checkCancellation()
        guard generation == identityGeneration else { throw CancellationError() }
        let identity = signed ? account : nil
        var url = URLComponents(string: "\(Self.origin)/youtubei/v1/\(endpoint)")!
        url.queryItems = [.init(name: "prettyPrint", value: "false")]
        if let continuation { url.queryItems?.append(.init(name: "continuation", value: continuation)); url.queryItems?.append(.init(name: "ctoken", value: continuation)) }
        var request = URLRequest(url: url.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(Self.origin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(Self.origin)/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(config.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor = identity?.visitorData ?? config.visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let identity {
            guard let authorization = identity.authorization(origin: Self.origin) else { throw YouTubeMusicError.signInRequired }
            request.setValue(identity.cookieHeader, forHTTPHeaderField: "Cookie")
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            request.setValue(identity.authUser, forHTTPHeaderField: "X-Goog-AuthUser")
            if let pageID = identity.pageID { request.setValue(pageID, forHTTPHeaderField: "X-Goog-PageId") }
        }
        var client: YTObject = ["clientName": "WEB_REMIX", "clientVersion": config.version, "hl": "en", "gl": Locale.current.region?.identifier ?? "US"]
        if let visitor = identity?.visitorData ?? config.visitor { client["visitorData"] = visitor }
        var user: YTObject = [:]
        if let dataSyncID = identity?.dataSyncID { user["onBehalfOfUser"] = dataSyncID }
        var payload = body
        payload["context"] = ["client": client, "user": user, "request": ["useSsl": true]]
        if let continuation { payload["continuation"] = continuation }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await http.send(request)
        guard generation == identityGeneration else { throw CancellationError() }
        if response.statusCode == 401 { throw YouTubeMusicError.signInRequired }
        guard (200...299).contains(response.statusCode) else { throw YouTubeMusicError.service(response.statusCode) }
        let result = try YouTubeMusicParser.decode(data)
        if let error = result["error"] as? YTObject { throw YouTubeMusicError.refused(error["message"] as? String ?? "YouTube Music refused this request.") }
        return result
    }
    func browse(_ browseID: String, params: String? = nil, continuation: String? = nil) async throws -> MusicPage {
        var body: YTObject = [:]
        if continuation == nil { body["browseId"] = browseID }
        if let params { body["params"] = params }
        let response = try await post("browse", body: body, continuation: continuation)
        return YouTubeMusicParser.page(response, browseID: browseID)
    }
    func search(_ query: String, filter: MusicSearchFilter = .all, continuation: String? = nil, personalized: Bool = false) async throws -> MusicPage {
        if filter == .library && account == nil { throw YouTubeMusicError.signInRequired }
        var body: YTObject = ["query": query]
        if let params = filter.params { body["params"] = params }
        let response = try await post("search", body: body, signed: personalized || filter == .library, continuation: continuation)
        return YouTubeMusicParser.searchPage(response, filter: filter)
    }
    func suggestions(_ input: String) async throws -> MusicSearchSuggestions {
        let response = try await post("music/get_search_suggestions", body: ["input": input])
        return YouTubeMusicParser.searchSuggestions(response)
    }
    func radio(_ videoID: String) async throws -> MusicPage {
        let response = try await post("next", body: ["videoId": videoID, "playlistId": "RDAMVM\(videoID)", "enablePersistentPlaylistPanel": true, "isAudioOnly": true])
        // Only the actual watch queue belongs in Up Next. The response can
        // also contain unrelated browse shelves and alternate video versions.
        return YouTubeMusicParser.watchQueue(response)
    }
    func allTracks(_ browseID: String, params: String? = nil) async throws -> [Track] {
        var page = try await browse(browseID, params: params)
        var result = page.tracks
        var seen = Set<String>()
        while let token = page.continuation {
            guard seen.insert(token).inserted else { throw YouTubeMusicError.refused("YouTube repeated a playlist page. Refresh the playlist and try again.") }
            try Task.checkCancellation()
            page = try await browse(browseID, params: params, continuation: token)
            result += page.tracks
        }
        return result
    }
    func profile() async throws -> (name: String, avatar: String?)? {
        let response = try await post("account/account_menu")
        guard let header = YTJSON.renderers(response, named: "activeAccountHeaderRenderer").first else { return nil }
        let name = YTJSON.text(header["accountName"])
        return name.isEmpty ? nil : (name, YTJSON.thumbnail(header["accountPhoto"]))
    }
    private func requireSession() throws { guard account != nil else { throw YouTubeMusicError.signInRequired } }
    func rate(_ videoID: String, liked: Bool) async throws {
        try requireSession()
        _ = try await post(liked ? "like/like" : "like/removelike", body: ["target": ["videoId": videoID]])
    }
    func savePlaylist(_ playlistID: String, saved: Bool) async throws {
        try requireSession()
        _ = try await post(saved ? "like/like" : "like/removelike", body: ["target": ["playlistId": Self.rawPlaylistID(playlistID)]])
    }
    func subscribe(_ channelID: String, subscribed: Bool) async throws {
        try requireSession()
        _ = try await post(subscribed ? "subscription/subscribe" : "subscription/unsubscribe", body: ["channelIds": [channelID]])
    }
    func moveTrack(_ entryID: String, before successorID: String?, in playlistID: String) async throws {
        var action: YTObject = ["action": "ACTION_MOVE_VIDEO_BEFORE", "setVideoId": entryID]
        if let successorID { action["movedSetVideoIdSuccessor"] = successorID }
        try await editPlaylist(playlistID, actions: [action])
    }
    func createPlaylist(_ title: String, videoIDs: [String]) async throws -> String {
        try requireSession()
        let response = try await post("playlist/create", body: ["title": title, "privacyStatus": "PRIVATE", "description": "", "videoIds": videoIDs])
        guard let id = YTJSON.firstString(response, key: "playlistId") else { throw YouTubeMusicError.badResponse }
        return id
    }
    func editPlaylist(_ playlistID: String, actions: [YTObject]) async throws {
        try requireSession()
        let response = try await post("browse/edit_playlist", body: ["playlistId": Self.rawPlaylistID(playlistID), "actions": actions])
        if let status = response["status"] as? String, status != "STATUS_SUCCEEDED" { throw YouTubeMusicError.refused("YouTube Music did not accept the playlist change.") }
    }
    func addTracks(_ videoIDs: [String], to playlistID: String) async throws {
        try await editPlaylist(playlistID, actions: videoIDs.map { ["action": "ACTION_ADD_VIDEO", "addedVideoId": $0] })
    }
    func removeTrack(_ track: Track, from playlistID: String) async throws {
        guard let entry = track.playlistEntryID, let video = track.videoID else { throw YouTubeMusicError.refused("Refresh this playlist before removing the song.") }
        try await editPlaylist(playlistID, actions: [["action": "ACTION_REMOVE_VIDEO", "setVideoId": entry, "removedVideoId": video]])
    }
    func renamePlaylist(_ playlistID: String, title: String) async throws {
        try await editPlaylist(playlistID, actions: [["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": title]])
    }
    func deletePlaylist(_ playlistID: String) async throws {
        try requireSession()
        _ = try await post("playlist/delete", body: ["playlistId": Self.rawPlaylistID(playlistID)])
    }
    nonisolated static func rawPlaylistID(_ id: String) -> String { id.hasPrefix("VL") ? String(id.dropFirst(2)) : id }
}
