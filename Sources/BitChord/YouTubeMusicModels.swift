// Native adaptation of BitChord's catalog models and renderer parsing. GPL-3.0.
import Foundation

enum MusicSearchFilter: String, CaseIterable, Identifiable {
    case all = "All", songs = "Songs", videos = "Videos", albums = "Albums", artists = "Artists", playlists = "Playlists", library = "Library"
    var id: String { rawValue }
    var params: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoKEAkQChAFEAMQBA=="
        case .videos: return "EgWKAQIQAWoKEAkQChAFEAMQBA=="
        case .albums: return "EgWKAQIYAWoKEAkQChAFEAMQBA=="
        case .artists: return "EgWKAQIgAWoKEAkQChAFEAMQBA=="
        case .playlists: return "EgWKAQIoAWoKEAkQChAFEAMQBA=="
        case .library: return "agIYBA=="
        }
    }
}

struct MusicItem: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var artworkURL: String?
    var browseID: String?
    var params: String?
    var kind: String
    var track: Track?
    static func song(_ track: Track) -> Self {
        Self(id: track.id, title: track.title, subtitle: track.artist, artworkURL: track.artworkURL, kind: "Song", track: track)
    }
}

struct MusicShelf: Identifiable, Codable, Sendable {
    var id: String
    var title: String
    var subtitle: String = ""
    var items: [MusicItem]
    var browseID: String?
    var params: String?
    var rows = false
}

struct MusicPage: Codable, Sendable {
    var title = ""
    var subtitle = ""
    var description = ""
    var artworkURL: String?
    var items: [MusicItem] = []
    var shelves: [MusicShelf] = []
    var continuation: String?
    var editable = false
    var libraryState: MusicLibraryState?
    var subscription: MusicSubscription?
    var creator: String?
    var tracks: [Track] { items.compactMap(\.track) }
}

struct MusicSearchSuggestions: Sendable {
    var queries: [String] = []
    var items: [MusicItem] = []
}

struct MusicLibraryState: Codable, Sendable {
    var playlistID: String
    var saved: Bool
}

struct MusicSubscription: Codable, Sendable {
    var channelID: String
    var subscribed: Bool
}

typealias YTObject = [String: Any]

enum YTJSON {
    static func object(_ value: Any?, _ path: String...) -> YTObject {
        var node: Any? = value
        for key in path { node = (node as? YTObject)?[key] }
        return node as? YTObject ?? [:]
    }
    static func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        guard let object = value as? YTObject else { return "" }
        if let text = object["simpleText"] as? String { return text }
        if let text = object["content"] as? String { return text }
        return (object["runs"] as? [YTObject] ?? []).compactMap { $0["text"] as? String }.joined()
    }
    static func renderers(_ value: Any?, named name: String) -> [YTObject] {
        guard let value else { return [] }
        if let array = value as? [Any] { return array.flatMap { renderers($0, named: name) } }
        guard let object = value as? YTObject else { return [] }
        var result = (object[name] as? YTObject).map { [$0] } ?? []
        for key in object.keys.sorted() where key != name { result += renderers(object[key], named: name) }
        return result
    }
    static func firstString(_ value: Any?, key: String) -> String? {
        guard let value else { return nil }
        if let object = value as? YTObject {
            if let string = object[key] as? String { return string }
            for child in object.keys.sorted() {
                if let string = firstString(object[child], key: key) { return string }
            }
        } else if let array = value as? [Any] {
            for item in array { if let string = firstString(item, key: key) { return string } }
        }
        return nil
    }
    static func thumbnail(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let object = value as? YTObject {
            if let thumbs = object["thumbnails"] as? [YTObject] {
                return thumbs.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }?["url"] as? String
            }
            for key in ["thumbnail", "thumbnailRenderer", "musicThumbnailRenderer", "croppedSquareThumbnailRenderer", "background", "foregroundThumbnail"] {
                if let url = thumbnail(object[key]) { return url }
            }
        }
        return nil
    }
    static func duration(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (2...3).contains(parts.count), parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + Double($1)! }
    }
}

enum YouTubeMusicParser {
    static func decode(_ data: Data) throws -> YTObject {
        guard let result = try JSONSerialization.jsonObject(with: data) as? YTObject else { throw CatalogError.invalidResponse }
        return result
    }
    // Search has a promoted result on the card itself, followed by ordered
    // shelves. A generic row scan loses that result and mixes in podcast/video
    // uploads. Use the server's ranking and content types, not title heuristics.
    static func searchPage(_ root: YTObject, filter: MusicSearchFilter = .all) -> MusicPage {
        var result: [MusicItem] = []
        func accepts(_ row: YTObject, item: MusicItem) -> Bool {
            let endpoint = row["onTap"] ?? row["navigationEndpoint"]
            let pageType = YTJSON.firstString(endpoint, key: "pageType") ?? ""
            if pageType.contains("NON_MUSIC_AUDIO") || pageType.contains("PODCAST") || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" { return false }
            guard item.track != nil else { return filter != .songs && filter != .videos }
            let columns = row["flexColumns"] as? [YTObject] ?? []
            let title = columns.first.map { YTJSON.object($0, "musicResponsiveListItemFlexColumnRenderer", "text") }
            let type = YTJSON.firstString(endpoint, key: "musicVideoType")
                ?? YTJSON.firstString(title, key: "musicVideoType")
                ?? YTJSON.firstString(row["overlay"], key: "musicVideoType")
            if type == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" { return false }
            let subtitle = row["subtitle"].map(YTJSON.text) ?? columns.dropFirst().map { YTJSON.text(YTJSON.object($0, "musicResponsiveListItemFlexColumnRenderer", "text")) }.joined(separator: " • ")
            let category = subtitle.components(separatedBy: " • ").first?.lowercased()
            if category == "episode" || category == "podcast" { return false }
            let video = type.map { $0 != "MUSIC_VIDEO_TYPE_ATV" } ?? (category == "video")
            return filter == .videos ? video : !video
        }
        func append(_ row: YTObject, artist: MusicItem? = nil) {
            guard var item = responsive(row, artist: artist?.title ?? ""), accepts(row, item: item) else { return }
            if item.track != nil, item.track?.artistID == nil { item.track?.artistID = artist?.browseID }
            result.append(item)
        }
        func walk(_ value: Any, artist: MusicItem? = nil) {
            if let array = value as? [Any] { array.forEach { walk($0, artist: artist) }; return }
            guard let object = value as? YTObject else { return }
            if let card = object["musicCardShelfRenderer"] as? YTObject {
                // Adapt the card's own identity and credits to the same parser
                // as rows. Its play overlay may point at a song on an album;
                // the browse endpoint must keep precedence over that overlay.
                var row = card
                row["navigationEndpoint"] = card["onTap"]
                row["flexColumns"] = [card["title"], card["subtitle"]].map {
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": $0 ?? [:]]]
                }
                row["badges"] = card["subtitleBadges"]
                let promoted = responsive(row)
                if let promoted, accepts(card, item: promoted) { result.append(promoted) }
                walk(card["contents"] ?? [], artist: promoted?.kind == "Artist" ? promoted : nil)
                return
            }
            if let row = object["musicResponsiveListItemRenderer"] as? YTObject { append(row, artist: artist); return }
            if let row = object["musicTwoRowItemRenderer"] as? YTObject {
                if let item = twoRow(row), accepts(row, item: item) { result.append(item) }; return
            }
            for key in object.keys.sorted() where !["menu", "buttons", "header", "background", "navigationEndpoint", "trackingParams"].contains(key) {
                if let child = object[key] { walk(child, artist: artist) }
            }
        }
        // Ignore unselected search tabs (e.g. Library) when present.
        let tabs = YTJSON.renderers(root, named: "tabRenderer")
        let scope = tabs.first { $0["selected"] as? Bool == true }?["content"] ?? root
        walk(scope)
        var seen = Set<String>()
        return MusicPage(items: result.filter { seen.insert($0.id).inserted }, continuation: continuation(scope))
    }
    static func searchSuggestions(_ root: YTObject) -> MusicSearchSuggestions {
        var seen = Set<String>()
        let queries = YTJSON.renderers(root, named: "searchSuggestionRenderer").compactMap {
            YTJSON.object($0, "navigationEndpoint", "searchEndpoint")["query"] as? String ?? YTJSON.text($0["suggestion"])
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return MusicSearchSuggestions(queries: queries, items: searchPage(root).items)
    }
    static func watchQueue(_ root: YTObject) -> MusicPage {
        let container = YTJSON.renderers(root, named: "playlistPanelRenderer").first
            ?? YTJSON.renderers(root, named: "playlistPanelContinuation").first
        let rows = container?["contents"] as? [YTObject] ?? []
        var seen = Set<String>()
        let items = rows.compactMap { value -> MusicItem? in
            var row = value["playlistPanelVideoRenderer"] as? YTObject
            if let wrapper = value["playlistPanelVideoWrapperRenderer"] as? YTObject {
                let primary = YTJSON.object(wrapper, "primaryRenderer", "playlistPanelVideoRenderer")
                let versions = [primary] + (wrapper["counterpart"] as? [YTObject] ?? []).map {
                    YTJSON.object($0, "counterpartRenderer", "playlistPanelVideoRenderer")
                }
                row = versions.first { YTJSON.firstString($0["navigationEndpoint"], key: "musicVideoType") == "MUSIC_VIDEO_TYPE_ATV" } ?? primary
            }
            guard let row, let item = panel(row), seen.insert(item.id).inserted else { return nil }
            return item
        }
        return MusicPage(items: items)
    }
    static func continuation(_ root: Any) -> String? {
        if let item = YTJSON.renderers(root, named: "continuationItemRenderer").first {
            let endpoint = YTJSON.object(item, "continuationEndpoint")
            if let token = YTJSON.object(endpoint, "continuationCommand")["token"] as? String { return token }
            for command in YTJSON.object(endpoint, "commandExecutorCommand")["commands"] as? [YTObject] ?? [] {
                if let token = YTJSON.object(command, "continuationCommand")["token"] as? String { return token }
            }
        }
        return YTJSON.renderers(root, named: "nextContinuationData").first?["continuation"] as? String
    }
    static func responsive(_ row: YTObject, artist fallbackArtist: String = "", album fallbackAlbum: String = "") -> MusicItem? {
        let columns = row["flexColumns"] as? [YTObject] ?? []
        let texts = columns.map { YTJSON.object($0, "musicResponsiveListItemFlexColumnRenderer", "text") }
        let title = YTJSON.text(texts.first)
        guard !title.isEmpty else { return nil }
        let endpoint = YTJSON.object(row, "navigationEndpoint")
        let browse = YTJSON.object(endpoint, "browseEndpoint")
        let subtitle = texts.dropFirst().map { YTJSON.text($0) }.filter { !$0.isEmpty }.joined(separator: " • ")
        if let browseID = browse["browseId"] as? String {
            return MusicItem(id: "browse:\(browseID)", title: title, subtitle: subtitle, artworkURL: YTJSON.thumbnail(row), browseID: browseID,
                             params: browse["params"] as? String, kind: kind(browse))
        }
        let itemData = YTJSON.object(row, "playlistItemData")
        let titleEndpoint = (texts.first?["runs"] as? [YTObject])?.first?["navigationEndpoint"]
        let video = itemData["videoId"] as? String
            ?? YTJSON.object(endpoint, "watchEndpoint")["videoId"] as? String
            ?? YTJSON.object(titleEndpoint, "watchEndpoint")["videoId"] as? String
            ?? YTJSON.firstString(row["overlay"], key: "videoId")
        guard let video else { return nil }
        let parts = subtitle.components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespaces) }
        let runs = texts.dropFirst().flatMap { $0["runs"] as? [YTObject] ?? [] }
        let artistRun = runs.first { (YTJSON.object($0, "navigationEndpoint", "browseEndpoint")["browseId"] as? String ?? "").hasPrefix("UC") }
        let albumRun = runs.first { (YTJSON.object($0, "navigationEndpoint", "browseEndpoint")["browseId"] as? String ?? "").hasPrefix("MPRE") }
        let artistText = parts.first { !["Song", "Video", "Album", "Single", "EP", "Episode"].contains($0) && YTJSON.duration($0) == nil && !$0.isEmpty && !$0.contains(" plays") && !$0.contains(" views") }
        let artist = artistRun?["text"] as? String ?? artistText ?? (fallbackArtist.isEmpty ? "Unknown artist" : fallbackArtist)
        let duration = parts.compactMap(YTJSON.duration).last
            ?? (row["fixedColumns"] as? [YTObject] ?? []).compactMap { YTJSON.duration(YTJSON.text(YTJSON.object($0, "musicResponsiveListItemFixedColumnRenderer", "text"))) }.first ?? 0
        let track = Track(id: "yt:\(video)", title: title, artist: artist, album: albumRun?["text"] as? String ?? fallbackAlbum,
                          duration: duration, artwork: 0, videoID: video, artworkURL: YTJSON.thumbnail(row),
                          artistID: YTJSON.object(artistRun, "navigationEndpoint", "browseEndpoint")["browseId"] as? String,
                          albumID: YTJSON.object(albumRun, "navigationEndpoint", "browseEndpoint")["browseId"] as? String,
                          playlistEntryID: itemData["playlistSetVideoId"] as? String,
                          explicit: YTJSON.firstString(row["badges"], key: "iconType") == "MUSIC_EXPLICIT_BADGE")
        return .song(track)
    }
    static func twoRow(_ row: YTObject) -> MusicItem? {
        let title = YTJSON.text(row["title"])
        guard !title.isEmpty else { return nil }
        let subtitle = YTJSON.text(row["subtitle"])
        let endpoint = YTJSON.object(row, "navigationEndpoint")
        let browse = YTJSON.object(endpoint, "browseEndpoint")
        if let browseID = browse["browseId"] as? String {
            if browseID.hasPrefix("MPED") {
                let video = String(browseID.dropFirst(4))
                return .song(Track(id: "yt:\(video)", title: title, artist: subtitle.components(separatedBy: " • ").first ?? subtitle, album: "", duration: 0, artwork: 0, videoID: video, artworkURL: YTJSON.thumbnail(row)))
            }
            return MusicItem(id: "browse:\(browseID)", title: title, subtitle: subtitle, artworkURL: YTJSON.thumbnail(row), browseID: browseID,
                             params: browse["params"] as? String, kind: kind(browse))
        }
        guard let video = YTJSON.object(endpoint, "watchEndpoint")["videoId"] as? String else { return nil }
        return .song(Track(id: "yt:\(video)", title: title, artist: subtitle.components(separatedBy: " • ").first ?? subtitle,
                           album: "", duration: 0, artwork: 0, videoID: video, artworkURL: YTJSON.thumbnail(row)))
    }
    static func panel(_ row: YTObject) -> MusicItem? {
        guard let video = row["videoId"] as? String else { return nil }
        let title = YTJSON.text(row["title"])
        guard !title.isEmpty else { return nil }
        let byline = YTJSON.text(row["longBylineText"] ?? row["shortBylineText"])
        let runs = YTJSON.object(row, "longBylineText")["runs"] as? [YTObject] ?? []
        let artist = runs.first { (YTJSON.object($0, "navigationEndpoint", "browseEndpoint")["browseId"] as? String ?? "").hasPrefix("UC") }
        let album = runs.first { (YTJSON.object($0, "navigationEndpoint", "browseEndpoint")["browseId"] as? String ?? "").hasPrefix("MPRE") }
        return .song(Track(id: "yt:\(video)", title: title, artist: byline.components(separatedBy: " • ").first ?? byline,
                           album: album?["text"] as? String ?? "", duration: YTJSON.duration(YTJSON.text(row["lengthText"])) ?? 0, artwork: 0,
                           videoID: video, artworkURL: YTJSON.thumbnail(row),
                           artistID: YTJSON.object(artist, "navigationEndpoint", "browseEndpoint")["browseId"] as? String,
                           albumID: YTJSON.object(album, "navigationEndpoint", "browseEndpoint")["browseId"] as? String))
    }
    static func kind(_ browse: YTObject) -> String {
        let type = YTJSON.firstString(browse, key: "pageType") ?? ""
        if type.contains("ARTIST") || (browse["browseId"] as? String ?? "").hasPrefix("UC") { return "Artist" }
        if type.contains("ALBUM") || (browse["browseId"] as? String ?? "").hasPrefix("MPRE") { return "Album" }
        if type.contains("PODCAST") { return "Podcast" }
        return "Playlist"
    }
    static func items(_ root: Any, deduplicate: Bool = true, artist: String = "", album: String = "") -> [MusicItem] {
        var result: [MusicItem] = []
        func walk(_ value: Any) {
            if let array = value as? [Any] { array.forEach(walk); return }
            guard let object = value as? YTObject else { return }
            if let row = object["musicResponsiveListItemRenderer"] as? YTObject {
                if let item = responsive(row, artist: artist, album: album) { result.append(item) }; return
            }
            if let row = object["musicTwoRowItemRenderer"] as? YTObject {
                if let item = twoRow(row) { result.append(item) }; return
            }
            if let row = object["musicNavigationButtonRenderer"] as? YTObject {
                let browse = YTJSON.object(row, "clickCommand", "browseEndpoint")
                if let id = browse["browseId"] as? String {
                    let params = browse["params"] as? String
                    result.append(MusicItem(id: "browse:\(id):\(params ?? "")", title: YTJSON.text(row["buttonText"]), subtitle: "", browseID: id, params: params, kind: "Mood"))
                }
                return
            }
            if let row = object["musicMultiRowListItemRenderer"] as? YTObject {
                let endpoint = YTJSON.object(row, "onTap", "watchEndpoint")
                if let id = endpoint["videoId"] as? String {
                    let track = Track(id: "yt:\(id)", title: YTJSON.text(row["title"]), artist: YTJSON.text(row["strapline"]), album: "", duration: 0, artwork: 0, videoID: id, artworkURL: YTJSON.thumbnail(row))
                    result.append(.song(track))
                }
                return
            }
            if let row = object["playlistPanelVideoRenderer"] as? YTObject {
                if let item = panel(row) { result.append(item) }; return
            }
            for key in object.keys.sorted() where !["menu", "buttons", "trackingParams", "header", "background", "navigationEndpoint"].contains(key) { if let child = object[key] { walk(child) } }
        }
        walk(root)
        if !deduplicate { return result }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }
    static func page(_ root: YTObject, browseID: String? = nil) -> MusicPage {
        var page = MusicPage()
        var artist = ""
        var artistID: String?
        let headerNames = ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer", "musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"]
        for name in headerNames {
            guard let header = YTJSON.renderers(root, named: name).first else { continue }
            page.title = YTJSON.text(header["title"])
            let strapline = header["straplineTextOne"] ?? header["straplineText"]
            artist = YTJSON.text(strapline)
            let owner = YTJSON.text(YTJSON.object(header, "facepile", "avatarStackViewModel")["text"])
            page.creator = !artist.isEmpty ? artist : owner.isEmpty ? nil : owner
            artistID = YTJSON.firstString(strapline, key: "browseId")
            page.subtitle = [artist, YTJSON.text(header["subtitle"]), YTJSON.text(header["secondSubtitle"])].filter { !$0.isEmpty }.joined(separator: " • ")
            page.description = YTJSON.text(header["description"])
            page.artworkURL = YTJSON.thumbnail(header)
            page.libraryState = libraryState(header)
            for key in ["subscriptionButton2", "subscriptionButton"] {
                let button = YTJSON.object(header[key], "subscribeButtonRenderer")
                guard let subscribed = button["subscribed"] as? Bool else { continue }
                let channels = YTJSON.renderers(button["serviceEndpoints"], named: "subscribeEndpoint").compactMap { ($0["channelIds"] as? [String])?.first }
                if let channelID = button["channelId"] as? String ?? channels.first {
                    page.subscription = MusicSubscription(channelID: channelID, subscribed: subscribed); break
                }
            }
            break
        }
        page.editable = !YTJSON.renderers(root, named: "playlistEditorEndpoint").isEmpty
            || !YTJSON.renderers(root, named: "playlistEditEndpoint").isEmpty
            || !YTJSON.renderers(root, named: "musicEditablePlaylistDetailHeaderRenderer").isEmpty
        if browseID?.hasPrefix("VL") == true, let header = YTJSON.renderers(root, named: "musicResponsiveHeaderRenderer").first {
            page.editable = page.editable || YTJSON.renderers(header, named: "menuNavigationItemRenderer").contains { ["DELETE", "EDIT"].contains(YTJSON.object($0, "icon")["iconType"] as? String ?? "") }
        }
        // Playlist suggestions are separate shelves and must never enter its queue.
        let playlistScope = YTJSON.renderers(root, named: "musicPlaylistShelfRenderer").first
            ?? YTJSON.renderers(root, named: "musicPlaylistShelfContinuation").first
            ?? YTJSON.renderers(root, named: "appendContinuationItemsAction").first
        let songShelf = YTJSON.renderers(root, named: "musicShelfRenderer").first
        let hasHeader = !page.title.isEmpty
        let scope: Any = playlistScope ?? (hasHeader ? songShelf : nil) ?? root
        let isAlbum = browseID?.hasPrefix("MPRE") == true || YTJSON.text(YTJSON.renderers(root, named: "musicResponsiveHeaderRenderer").first?["subtitle"]).hasPrefix("Album")
        page.items = items(scope, deduplicate: playlistScope == nil, artist: artist, album: isAlbum ? page.title : "")
        if hasHeader {
            for index in page.items.indices where page.items[index].track != nil {
                if page.items[index].track?.artworkURL == nil { page.items[index].track?.artworkURL = page.artworkURL; page.items[index].artworkURL = page.artworkURL }
                if page.items[index].track?.artistID == nil { page.items[index].track?.artistID = artistID }
                if browseID?.hasPrefix("MPRE") == true { page.items[index].track?.albumID = browseID }
            }
        }
        let outerToken = YTJSON.renderers(root, named: "sectionListRenderer").compactMap { $0["continuations"].flatMap(continuation) }.first
        page.continuation = playlistScope.flatMap(continuation) ?? outerToken ?? continuation(scope)
        for (index, shelf) in YTJSON.renderers(root, named: "musicCarouselShelfRenderer").enumerated() {
            let header = YTJSON.object(shelf, "header", "musicCarouselShelfBasicHeaderRenderer")
            let title = YTJSON.text(header["title"])
            let entries = items(shelf["contents"] ?? [])
            guard !entries.isEmpty else { continue }
            let browse = YTJSON.renderers(header["title"], named: "browseEndpoint").first ?? [:]
            page.shelves.append(MusicShelf(id: "shelf:\(index):\(title)", title: title, subtitle: YTJSON.text(header["strapline"]), items: entries,
                                          browseID: browse["browseId"] as? String, params: browse["params"] as? String,
                                          rows: !(YTJSON.renderers(shelf["contents"], named: "musicResponsiveListItemRenderer")).isEmpty))
        }
        return page
    }

    // Only the header's save and play controls identify this release. Row and
    // recommendation controls can point to entirely different albums.
    static func libraryState(_ header: YTObject) -> MusicLibraryState? {
        let buttons = header["buttons"] as? [YTObject] ?? []
        guard let save = YTJSON.renderers(buttons, named: "toggleButtonRenderer").first(where: {
            YTJSON.object($0, "defaultIcon")["iconType"] as? String == "BOOKMARK_BORDER" || YTJSON.object($0, "toggledIcon")["iconType"] as? String == "BOOKMARK"
        }), save["isDisabled"] as? Bool != true else { return nil }
        let play = YTJSON.renderers(buttons, named: "musicPlayButtonRenderer").first
        let endpoint = YTJSON.object(play, "playNavigationEndpoint")
        guard let id = YTJSON.object(endpoint, "watchPlaylistEndpoint")["playlistId"] as? String ?? YTJSON.object(endpoint, "watchEndpoint")["playlistId"] as? String else { return nil }
        return MusicLibraryState(playlistID: id, saved: save["isToggled"] as? Bool ?? false)
    }
}
