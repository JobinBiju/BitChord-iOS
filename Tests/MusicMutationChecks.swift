import Foundation

@MainActor enum MusicMutationChecks {
    private final class Vault: MusicSessionVault {
        var values: [String: Data] = [:]
        func read(key: String) throws -> Data? { values[key] }
        func write(_ data: Data, key: String) throws { values[key] = data }
        func legacyEntries() throws -> [(key: String, data: Data, modified: Date)] { [] }
    }
    private actor Server {
        let browse: Data
        var hold = false
        var gate: CheckedContinuation<Bool, Never>?
        var started: CheckedContinuation<Void, Never>?
        init(browse: Data) { self.browse = browse }
        func pauseMutation() { hold = true }
        func waitForMutation() async {
            if gate != nil { return }
            await withCheckedContinuation { started = $0 }
        }
        func finish(success: Bool) { gate?.resume(returning: success); gate = nil }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? YTObject }
            let mutation = url.path.contains("/like/") || url.path.hasSuffix("/browse/edit_playlist")
            if mutation && hold {
                hold = false
                let success = await withCheckedContinuation { gate = $0; started?.resume(); started = nil }
                if !success { throw URLError(.notConnectedToInternet) }
            }
            return (url.path.hasSuffix("/browse") && body?["continuation"] == nil ? browse : Data("{}".utf8),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
    static func run(root: URL) async -> [CoreChecks.Step] {
        var checks: [CoreChecks.Step] = []
        func check(_ name: String, _ pass: Bool, _ detail: String) { checks.append(.init(step: name, passed: pass, detail: detail)) }
        do {
            let data = try Data(contentsOf: root.appendingPathComponent("innertube/browse-playlist.json"))
            let page = YouTubeMusicParser.page(try YouTubeMusicParser.decode(data))
            let track = page.tracks[0], second = page.tracks[1]
            let server = Server(browse: data)
            let sessions = YouTubeSessionStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), vault: Vault())
            let cookie = HTTPCookie(properties: [.name: "SAPISID", .value: "test-only", .domain: ".youtube.com", .path: "/"])!
            try sessions.add(YouTubeMusicSession(id: "fixture", name: "Fixture", cookies: [YouTubeCookie(cookie)], authUser: "0", clientVersion: "1.fixture"))
            let music = YouTubeMusicStore(api: YouTubeMusicClient(http: YouTubeHTTP { try await server.send($0) }), sessions: sessions)
            await music.start()
            let liked = MusicItem(id: "liked", title: "Liked Music", subtitle: "", browseID: "VLLM", kind: "Playlist")
            let playlist = MusicItem(id: "playlist", title: "Playlist", subtitle: "", browseID: "VLplaylist", kind: "Playlist")
            let album = MusicItem(id: "album", title: "Album", subtitle: "", browseID: "MPREalbum", kind: "Album")
            music.detailItem = liked; music.detail = page
            music.libraryPages["Liked Songs"] = page
            music.likedIDs = Set(page.tracks.compactMap(\.videoID))
            try await music.setLiked(track, liked: false)
            check("unfavorite updates the open liked list", music.detail?.tracks.contains(where: { $0.videoID == track.videoID }) == false && music.libraryPages["Liked Songs"]?.tracks.contains(where: { $0.videoID == track.videoID }) == false,
                "The open detail and library cache change without navigating away")
            await music.open(liked)
            check("stale liked response cannot restore a removed song", music.detail?.tracks.contains(where: { $0.videoID == track.videoID }) == false, "The server snapshot predates the successful unlike")
            try await music.setLiked(track, liked: true)
            check("favorite adds to the open liked list once", music.detail?.tracks.filter { $0.videoID == track.videoID }.count == 1, "Re-liking inserts exactly one row")
            await music.open(album)
            try await music.setLiked(track, liked: false)
            check("unfavorite leaves an open album intact", music.detail?.tracks.contains(where: { $0.videoID == track.videoID }) == true, "Likes do not remove album songs")
            music.back()
            check("back restores an updated liked page", music.detailItem?.id == liked.id && music.detail?.tracks.contains(where: { $0.videoID == track.videoID }) == false, "Cached navigation history cannot resurrect an unliked row")

            await server.pauseMutation()
            let failedLike = Task { try await music.setLiked(second, liked: false) }
            await server.waitForMutation()
            await server.finish(success: false)
            do { try await failedLike.value; check("failed unlike keeps row and favorite", false, "Unexpected success") }
            catch { check("failed unlike keeps row and favorite", music.likedIDs.contains(second.videoID!) && music.detail?.tracks.contains(where: { $0.videoID == second.videoID }) == true, "A failed request restores the favorite without losing the row") }

            var duplicate = track; duplicate.playlistEntryID = "another-occurrence"
            music.detailItem = playlist; music.detail = MusicPage(items: [track, duplicate, second].map(MusicItem.song), editable: true)
            await server.pauseMutation()
            let removal = Task { try await music.removeTrack(track, from: "VLplaylist") }
            await server.waitForMutation()
            await music.open(album)
            await server.finish(success: true)
            try await removal.value
            check("playlist removal respects navigation during request", music.detailItem?.id == album.id && music.detail?.tracks.contains(where: { $0.playlistEntryID == track.playlistEntryID }) == true, "A late response cannot mutate the newly opened album")
            music.back()
            check("playlist removal updates history by occurrence", music.detail?.tracks.map(\.playlistEntryID) == [duplicate.playlistEntryID, second.playlistEntryID], "Only the selected duplicate is removed from the cached playlist")
            await music.open(playlist)
            let all = try await music.allDetailTracks(for: playlist)
            check("stale playlist responses preserve removals", music.detail?.tracks.contains(where: { $0.playlistEntryID == track.playlistEntryID }) == false && !all.contains(where: { $0.playlistEntryID == track.playlistEntryID }), "Detail refresh and full-queue loading both exclude the removed occurrence")
            await server.pauseMutation()
            let failedRemoval = Task { try await music.removeTrack(second, from: "VLplaylist") }
            await server.waitForMutation()
            await server.finish(success: false)
            do { try await failedRemoval.value; check("failed playlist removal keeps the song", false, "Unexpected success") }
            catch { check("failed playlist removal keeps the song", music.detail?.tracks.contains(where: { $0.playlistEntryID == second.playlistEntryID }) == true, "Failed server edits leave the playlist unchanged") }
        } catch { check("music mutation regression setup", false, error.localizedDescription) }
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord-local-mutation-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let storage = LibraryStorage(directory: directory)
            let first = DemoCatalog.tracks[0], second = DemoCatalog.tracks[1]
            let playlist = SavedPlaylist(name: "Duplicates", trackIDs: ["missing-file", first.id, second.id, first.id])
            var snapshot = LibrarySnapshot()
            snapshot.imported = [first, second]; snapshot.playlists = [playlist]
            snapshot.queueTracks = [first, second, first]; snapshot.queueIndex = 1
            try storage.save(snapshot)
            let store = MusicStore(storage: storage, resources: directory,
                http: YouTubeHTTP { _ in throw URLError(.notConnectedToInternet) }, systemIntegration: false)
            let collection = MusicCollection(id: playlist.id.uuidString, title: playlist.name, subtitle: "", artwork: 0, trackIDs: playlist.trackIDs)
            store.collection = collection
            let queueBefore = store.queue.entries
            store.removeTrack(at: 2, from: collection)
            check("local playlist removes the selected occurrence", store.snapshot.playlists[0].trackIDs == ["missing-file", first.id, second.id] && store.tracks(in: collection).map(\.id) == [first.id, second.id],
                "Missing files and duplicate songs do not shift the requested removal; stale collection values read the current list")
            let persisted = try storage.load()
            check("local playlist removal persists without changing playback", persisted.playlists[0].trackIDs == store.snapshot.playlists[0].trackIDs && store.collection?.trackIDs == persisted.playlists[0].trackIDs && store.queue.entries.map(\.id) == queueBefore.map(\.id) && store.queue.index == 1,
                "The visible collection and disk update together while the playing queue keeps its occurrences")
            store.removeTrack(at: 99, from: collection)
            store.removeTrack(at: 0, from: MusicCollection.curated[0])
            check("local playlist rejects invalid removal targets", store.snapshot.playlists[0].trackIDs == persisted.playlists[0].trackIDs,
                "Out-of-range rows and curated collections cannot remove another playlist's songs")
        } catch { check("local mutation regression setup", false, error.localizedDescription) }
        return checks
    }
}
