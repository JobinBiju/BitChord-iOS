// Public playlist import adapted from BitChord's SpotifyImporter. GPL-3.0.
import Foundation
import Combine

struct SpotifyImportTrack: Sendable {
    var title: String
    var artist: String
    var duration: Double? = nil
    var album: String? = nil
    var explicit: Bool? = nil
    var target: MusicTrackMatcher.Target { .init(title: title, artist: artist, duration: duration, album: album, explicit: explicit) }
}

struct SpotifyImportPlaylist: Sendable {
    var title: String
    var tracks: [SpotifyImportTrack]
    var warning: String?
}

actor SpotifyPlaylistImporter {
    static let languages = ["No Preference", "Tamil", "Telugu", "Kannada", "Malayalam", "Hindi", "English", "Punjabi", "Marathi", "Bengali", "Bhojpuri", "Gujarati"]
    private let http: YouTubeHTTP
    init(http: YouTubeHTTP = .live()) { self.http = http }

    nonisolated static func playlistID(_ input: String) -> String? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String?
        if input.hasPrefix("spotify:playlist:") { candidate = String(input.dropFirst("spotify:playlist:".count)).components(separatedBy: CharacterSet(charactersIn: "?/")).first }
        else if let url = URL(string: input), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                let host = url.host?.lowercased(), host == "spotify.com" || host.hasSuffix(".spotify.com") {
            let components = url.pathComponents
            candidate = components.firstIndex(of: "playlist").flatMap { components.indices.contains($0 + 1) ? components[$0 + 1] : nil }
        } else { candidate = nil }
        guard let candidate, candidate.range(of: #"^[A-Za-z0-9]{22}$"#, options: .regularExpression) != nil else { return nil }
        return candidate
    }
    nonisolated static func parseEmbed(_ html: String) throws -> (playlist: SpotifyImportPlaylist, token: String?, count: Int) {
        let pattern = #"<script\b[^>]*\bid\s*=\s*["']__NEXT_DATA__["'][^>]*>(.*?)</script\s*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html), let data = String(html[range]).data(using: .utf8) else {
            throw YouTubeMusicError.unavailable("Spotify could not provide this playlist. Check that it is public and that the link opens in Spotify.")
        }
        let root = try YouTubeMusicParser.decode(data)
        let props = YTJSON.object(root, "props", "pageProps")
        let entity = YTJSON.object(props, "state", "data", "entity").isEmpty ? YTJSON.object(props, "entity") : YTJSON.object(props, "state", "data", "entity")
        let entries = entity["trackList"] as? [YTObject] ?? entity["tracks"] as? [YTObject] ?? []
        let tracks = entries.compactMap { item -> SpotifyImportTrack? in
            guard let title = item["title"] as? String ?? item["name"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let artists = (item["artists"] as? [YTObject] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
            let duration = (item["duration"] as? Double ?? item["durationMs"] as? Double).flatMap { $0 > 0 ? $0 / 1000 : nil }
            return SpotifyImportTrack(title: title.trimmingCharacters(in: .whitespacesAndNewlines), artist: item["subtitle"] as? String ?? artists,
                                      duration: duration, album: item["album"] as? String, explicit: item["isExplicit"] as? Bool)
        }
        guard !tracks.isEmpty else { throw YouTubeMusicError.unavailable("No songs were found in this public Spotify playlist.") }
        let title = entity["name"] as? String ?? entity["title"] as? String ?? "Imported Spotify Playlist"
        return (SpotifyImportPlaylist(title: title, tracks: tracks), YTJSON.object(props, "state", "settings", "session")["accessToken"] as? String, entries.count)
    }
    nonisolated static func parsePage(_ root: YTObject) throws -> (tracks: [SpotifyImportTrack], count: Int, total: Int) {
        let content = YTJSON.object(root, "data", "playlistV2", "content")
        guard let items = content["items"] as? [YTObject], let total = content["totalCount"] as? Int else { throw YouTubeMusicError.badResponse }
        let tracks = items.compactMap { item -> SpotifyImportTrack? in
            let data = YTJSON.object(item, "itemV2", "data")
            guard let title = data["name"] as? String, !title.isEmpty else { return nil }
            let artist = (YTJSON.object(data, "artists")["items"] as? [YTObject] ?? []).compactMap { YTJSON.object($0, "profile")["name"] as? String }.joined(separator: ", ")
            let duration = (YTJSON.object(data, "trackDuration")["totalMilliseconds"] as? Double ?? YTJSON.object(data, "duration")["totalMilliseconds"] as? Double).map { $0 / 1000 }
            return SpotifyImportTrack(title: title, artist: artist, duration: duration,
                                      album: YTJSON.object(data, "albumOfTrack")["name"] as? String, explicit: data["isExplicit"] as? Bool ?? (YTJSON.object(data, "contentRating")["label"] as? String).map { $0 == "EXPLICIT" })
        }
        return (tracks, items.count, total)
    }
    func fetch(_ input: String) async throws -> SpotifyImportPlaylist {
        guard let id = Self.playlistID(input) else { throw YouTubeMusicError.unavailable("Paste a Spotify playlist link, such as open.spotify.com/playlist/…") }
        var request = URLRequest(url: URL(string: "https://open.spotify.com/embed/playlist/\(id)")!)
        request.setValue(YouTubeMusicClient.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 200 else { throw YouTubeMusicError.unavailable("Spotify could not load this playlist (\(response.statusCode)). Check that it is public and try again.") }
        guard data.count <= 16 * 1024 * 1024, let html = String(data: data, encoding: .utf8) else { throw YouTubeMusicError.unavailable("Spotify returned a playlist page this version could not read.") }
        let parsed = try Self.parseEmbed(html)
        var playlist = parsed.playlist
        guard parsed.count >= 100 else { return playlist }
        guard let token = parsed.token else {
            playlist.warning = "Spotify supplied the first \(playlist.tracks.count) songs only. The remainder could not be loaded without a session."
            return playlist
        }
        var offset = parsed.count
        do {
            while true {
                try Task.checkCancellation()
                let page = try await fetchPage(id: id, token: token, offset: offset)
                playlist.tracks += page.tracks
                offset += page.count
                if offset >= page.total { break }
                guard page.count > 0 else { throw YouTubeMusicError.badResponse }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { playlist.warning = "Loaded \(playlist.tracks.count) songs. Spotify could not provide the remaining songs; you can import this portion or try again." }
        return playlist
    }
    private func fetchPage(id: String, token: String, offset: Int) async throws -> (tracks: [SpotifyImportTrack], count: Int, total: Int) {
        let variables: YTObject = ["uri": "spotify:playlist:\(id)", "offset": offset, "limit": 100, "enableWatchFeedEntrypoint": false]
        // Query revisions used by the supplied importer, library and captured
        // web player respectively. An obsolete revision fails explicitly.
        let queries = [("v1", "19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"),
                       ("v2", "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763"),
                       ("v2", "21ea11a6ac75a5f3e01fd365d29c18e0a4a8b7dc09f89bbb5d73910190c6acaf")]
        for (version, hash) in queries {
            try Task.checkCancellation()
            let extensions: YTObject = ["persistedQuery": ["version": 1, "sha256Hash": hash]]
            var components = URLComponents(string: "https://api-partner.spotify.com/pathfinder/\(version)/query")!
            var request: URLRequest
            if version == "v1" {
                components.queryItems = [URLQueryItem(name: "operationName", value: "fetchPlaylist"),
                    URLQueryItem(name: "variables", value: String(data: try JSONSerialization.data(withJSONObject: variables), encoding: .utf8)),
                    URLQueryItem(name: "extensions", value: String(data: try JSONSerialization.data(withJSONObject: extensions), encoding: .utf8))]
                request = URLRequest(url: components.url!)
            } else {
                request = URLRequest(url: components.url!); request.httpMethod = "POST"
                request.httpBody = try JSONSerialization.data(withJSONObject: ["operationName": "fetchPlaylist", "variables": variables, "extensions": extensions])
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("WebPlayer", forHTTPHeaderField: "App-Platform")
            request.setValue(YouTubeMusicClient.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await http.send(request)
            if (200...299).contains(response.statusCode), let root = try? YouTubeMusicParser.decode(data), let page = try? Self.parsePage(root) { return page }
        }
        throw YouTubeMusicError.unavailable("Spotify could not load the remaining playlist page.")
    }
    nonisolated static func match(_ candidates: [Track], source: SpotifyImportTrack, language: String) -> (track: Track?, confident: Bool) {
        let preferred: [Track]
        if language != "No Preference" {
            let other = languages.filter { $0 != "No Preference" && $0 != language }.map { $0.lowercased() }
            preferred = candidates.filter { track in
                let text = "\(track.title) \(track.artist) \(track.album)".lowercased()
                return !other.contains { text.contains("(\($0))") || text.contains("\($0) version") || text.contains("\($0) song") }
            }
        } else { preferred = candidates }
        let options = preferred.isEmpty ? candidates : preferred
        if let best = MusicTrackMatcher.best(options, target: source.target) { return (best, true) }
        return (options.first, false)
    }
}

struct SpotifyImportRow: Identifiable, Sendable {
    var id: Int
    var source: SpotifyImportTrack
    var match: Track?
    var confident = false
    var included = true
    var searched = false
    var error: String?
}

@MainActor final class SpotifyImportModel: ObservableObject {
    @Published var input = ""
    @Published var language = "No Preference"
    @Published var title = ""
    @Published var rows: [SpotifyImportRow] = []
    @Published var loading = false
    @Published var resolving = false
    @Published var completed = 0
    @Published var error: String?
    @Published var warning: String?
    private let importer: SpotifyPlaylistImporter
    private let api: YouTubeMusicClient
    private var task: Task<Void, Never>?
    private var generation = UUID()
    var selected: [Track] { rows.filter(\.included).compactMap(\.match) }
    init(api: YouTubeMusicClient, http: YouTubeHTTP) { self.api = api; importer = SpotifyPlaylistImporter(http: http) }
    func cancel() { generation = UUID(); task?.cancel(); task = nil; loading = false; resolving = false }
    func load() {
        cancel(); let generation = self.generation
        loading = true; error = nil; warning = nil; title = ""; rows = []; completed = 0
        let input = self.input, language = self.language
        task = Task {
            defer { if generation == self.generation { loading = false; resolving = false } }
            do {
                let playlist = try await importer.fetch(input)
                try Task.checkCancellation()
                guard generation == self.generation else { return }
                title = playlist.title; warning = playlist.warning
                rows = playlist.tracks.enumerated().map { SpotifyImportRow(id: $0.offset, source: $0.element) }
                loading = false; resolving = true
                try await withThrowingTaskGroup(of: SpotifyImportRow.self) { group in
                    var next = 0
                    let client = self.api
                    while next < min(4, rows.count) {
                        let index = next, source = playlist.tracks[next]
                        group.addTask { try await Self.resolveRow(index: index, source: source, api: client, language: language) }
                        next += 1
                    }
                    for try await result in group {
                        try Task.checkCancellation()
                        guard generation == self.generation else { group.cancelAll(); return }
                        rows[result.id] = result; completed += 1
                        if next < rows.count {
                            let index = next, source = playlist.tracks[next]
                            group.addTask { try await Self.resolveRow(index: index, source: source, api: client, language: language) }
                            next += 1
                        }
                    }
                }
            } catch is CancellationError { }
            catch { if generation == self.generation { self.error = error.localizedDescription } }
        }
    }
    nonisolated private static func resolveRow(index: Int, source: SpotifyImportTrack, api: YouTubeMusicClient, language: String) async throws -> SpotifyImportRow {
        var result = SpotifyImportRow(id: index, source: source)
        result.searched = true
        do {
            let suffix = language == "No Preference" ? "" : " \(language)"
            let response = try await api.search("\(source.title) \(source.artist)\(suffix)", filter: .songs)
            try Task.checkCancellation()
            let match = SpotifyPlaylistImporter.match(response.tracks, source: source, language: language)
            result.match = match.track; result.confident = match.confident
        } catch is CancellationError { throw CancellationError() }
        catch { result.error = error.localizedDescription }
        return result
    }

}
