// Explicit diagnostic mode only. Production requests always use YouTubeHTTP.live.
import Foundation

enum FixtureCatalog {
    static var enabled: Bool {
        let args = CommandLine.arguments
        return args.contains("--fixture-catalog") || (args.contains("--ui-screenshots") && !args.contains("--ui-live-network"))
    }
    static func http(directory: URL) -> YouTubeHTTP {
        YouTubeHTTP { request in
            let url = request.url!
            if url.host == "lyrics-api.boidu.dev" {
                let data = try Data(contentsOf: directory.appendingPathComponent("lyrics/player-sweep.ttml"))
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/ttml+xml"])!)
            }
            if url.path == "/" || url.path.isEmpty {
                return (Data(#"{"INNERTUBE_CLIENT_VERSION":"1.fixture","VISITOR_DATA":"fixture"}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"text/html"])!)
            }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? YTObject } ?? [:]
            let file: String
            if url.path.hasSuffix("/search") {
                let params = body["params"] as? String
                file = params == MusicSearchFilter.albums.params ? "search-albums" : params == MusicSearchFilter.songs.params ? "search-songs" : "search-all"
            } else if url.path.hasSuffix("/browse") {
                let id = body["browseId"] as? String ?? ""
                if id.hasPrefix("MPRE") { file = "browse-album" }
                else if id.hasPrefix("UC") { file = "browse-artist" }
                else if id.hasPrefix("VL") { file = "browse-playlist" }
                else {
                    switch id {
                    case "FEmusic_home": file = "browse-home"
                    case "FEmusic_explore": file = "browse-explore"
                    case "FEmusic_moods_and_genres", "FEmusic_moods_and_genres_category": file = "browse-moods-and-genres"
                    case "FEmusic_new_releases_albums": file = "browse-new-releases"
                    default: throw URLError(.notConnectedToInternet)
                    }
                }
            } else if url.path.hasSuffix("/get_search_suggestions") { file = "search-suggestions" }
            else if url.path.hasSuffix("/next") { file = "next-radio" }
            else { throw URLError(.notConnectedToInternet) }
            let data = try Data(contentsOf: directory.appendingPathComponent("innertube/\(file).json"))
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"application/json"])!)
        }
    }
}
