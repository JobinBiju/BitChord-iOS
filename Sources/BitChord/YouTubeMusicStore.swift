import Foundation
import Combine

@MainActor final class YouTubeMusicStore: ObservableObject {
    let api: YouTubeMusicClient
    let sessions: YouTubeSessionStore
    @Published var home = MusicPage()
    @Published var explore = MusicPage()
    @Published var mixes = MusicPage()
    @Published var mixesLoading = false
    @Published var mixesError: String?
    @Published var search = MusicPage()
    @Published var searchFilter: MusicSearchFilter = .all
    @Published var suggestions: [String] = []
    @Published var suggestionItems: [MusicItem] = []
    @Published var libraryPages: [String: MusicPage] = [:]
    @Published var detail: MusicPage?
    @Published var detailItem: MusicItem?
    @Published var homeLoading = false
    @Published var exploreLoading = false
    @Published var libraryLoading = false
    @Published var detailLoading = false
    @Published var searchLoading = false
    @Published var loadingMore = false
    @Published var homeError: String?
    @Published var exploreError: String?
    @Published var libraryError: String?
    @Published var detailError: String?
    @Published var searchError: String?
    @Published var likedIDs = Set<String>()
    @Published private(set) var pendingLikes = Set<String>()
    private var likeOverrides: [String: Bool] = [:]
    private var removedPlaylistEntries: [String: Set<String>] = [:]
    private var pendingRemovals = Set<String>()
    private var suggestionQuery = ""
    private var suggestionRequest = UUID()
    private var searchRequest = UUID()
    private var personalizedSearch = false
    private var identityTask: Task<Void, Never>?
    private var subscription: AnyCancellable?
    private var generation = UUID()
    private var currentQuery = ""
    private var detailHistory: [(MusicItem, MusicPage)] = []
    private var active = false
    private(set) var homeLoaded = false
    private(set) var exploreLoaded = false
    private var mixesLoaded = false
    static let libraryFeeds = [("Playlists", "FEmusic_liked_playlists"), ("Songs", "FEmusic_liked_videos"), ("Albums", "FEmusic_liked_albums"), ("Artists", "FEmusic_library_corpus_track_artists"), ("Liked Songs", "VLLM")]
    init(api: YouTubeMusicClient, sessions: YouTubeSessionStore) {
        self.api = api; self.sessions = sessions
        subscription = sessions.$selectedID.sink { [weak self] _ in
            // Read the new published value after the store has committed it.
            Task { @MainActor [weak self] in self?.identityChanged() }
        }
    }
    func start() async {
        guard !active else { return }
        active = true
        await api.setSession(sessions.current)
        await loadHome()
        if sessions.connected { await loadLibrary() }
    }
    private func identityChanged() {
        generation = UUID(); let generation = generation
        identityTask?.cancel()
        let session = sessions.current
        home = MusicPage(); explore = MusicPage(); search = MusicPage(); suggestions = []; suggestionItems = []
        mixes = MusicPage(); mixesLoaded = false; mixesLoading = false; mixesError = nil
        libraryPages = [:]; likedIDs = []; detail = nil; detailItem = nil; detailHistory = []
        likeOverrides = [:]; pendingLikes = []
        removedPlaylistEntries = [:]; pendingRemovals = []
        homeLoaded = false; exploreLoaded = false
        homeLoading = false; exploreLoading = false; libraryLoading = false; detailLoading = false; searchLoading = false; loadingMore = false
        identityTask = Task { [weak self] in
            guard let self else { return }
            await api.setSession(session)
            guard generation == self.generation else { return }
            guard active else { return }
            await loadHome(force: true)
            if session != nil { await loadLibrary() }
        }
    }
    func loadHome(force: Bool = false) async {
        guard !homeLoading, force || !homeLoaded else { return }
        let generation = generation
        homeLoading = true; homeError = nil
        defer { if generation == self.generation { homeLoading = false } }
        do {
            await api.setSession(sessions.current)
            guard generation == self.generation else { throw CancellationError() }
            let page = try await api.browse("FEmusic_home")
            try Task.checkCancellation()
            guard generation == self.generation else { return }
            home = page; homeLoaded = true
        } catch is CancellationError { }
        catch { if generation == self.generation { homeError = error.localizedDescription } }
    }
    func loadExplore(force: Bool = false) async {
        guard !exploreLoading, force || !exploreLoaded else { return }
        let generation = generation
        exploreLoading = true; exploreError = nil
        defer { if generation == self.generation { exploreLoading = false } }
        do {
            await api.setSession(sessions.current)
            guard generation == self.generation else { throw CancellationError() }
            let page = try await api.browse("FEmusic_explore")
            try Task.checkCancellation()
            guard generation == self.generation else { return }
            explore = page; exploreLoaded = true
        } catch is CancellationError { }
        catch { if generation == self.generation { exploreError = error.localizedDescription } }
    }
    func loadMixes(force: Bool = false) async {
        guard sessions.connected, !mixesLoading, force || !mixesLoaded else { return }
        let generation = generation
        mixesLoading = true; mixesError = nil
        defer { if generation == self.generation { mixesLoading = false } }
        do {
            await api.setSession(sessions.current)
            guard generation == self.generation else { throw CancellationError() }
            let page = try await api.browse("FEmusic_mixed_for_you")
            try Task.checkCancellation()
            guard generation == self.generation else { return }
            mixes = page; mixesLoaded = true
        } catch is CancellationError { }
        catch { if generation == self.generation { mixesError = error.localizedDescription } }
    }
    func search(_ query: String, more: Bool = false, personalized: Bool = false) async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = searchFilter
        let generation = generation
        if more && (loadingMore || term != currentQuery || search.continuation == nil) { return }
        if !more { searchRequest = UUID(); personalizedSearch = personalized }
        let request = searchRequest
        let personalized = personalizedSearch
        currentQuery = term
        if !more { search = MusicPage(); searchError = nil }
        guard !term.isEmpty else { searchLoading = false; return }
        if more { loadingMore = true } else { searchLoading = true }
        defer {
            if request == searchRequest && generation == self.generation { searchLoading = false; loadingMore = false }
        }
        do {
            if !more { try await Task.sleep(for: .milliseconds(300)) }
            await api.setSession(sessions.current)
            guard generation == self.generation else { throw CancellationError() }
            let page = try await api.search(term, filter: filter, continuation: more ? search.continuation : nil, personalized: personalized)
            try Task.checkCancellation()
            guard request == searchRequest, currentQuery == term, generation == self.generation, filter == searchFilter else { return }
            if more {
                var seen = Set(search.items.map(\.id))
                search.items += page.items.filter { seen.insert($0.id).inserted }
                search.continuation = page.continuation == search.continuation ? nil : page.continuation
            } else { search = page }
        } catch is CancellationError { }
        catch { if request == searchRequest && generation == self.generation && filter == searchFilter { searchError = error.localizedDescription } }
    }
    func loadSuggestions(_ query: String) async {
        let generation = generation
        suggestionRequest = UUID()
        let request = suggestionRequest
        if suggestionQuery != query { suggestions = []; suggestionItems = [] }
        suggestionQuery = query
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { suggestions = []; suggestionItems = []; return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            await api.setSession(sessions.current)
            guard generation == self.generation else { return }
            let values = try await api.suggestions(query)
            try Task.checkCancellation()
            if generation == self.generation && request == suggestionRequest {
                suggestions = values.queries; suggestionItems = values.items
            }
        } catch {
            if generation == self.generation && request == suggestionRequest { suggestions = []; suggestionItems = [] }
        }
    }
    func loadLibrary() async {
        guard sessions.connected, !libraryLoading else { return }
        let generation = generation
        libraryLoading = true; libraryError = nil
        defer { if generation == self.generation { libraryLoading = false } }
        await api.setSession(sessions.current)
        guard generation == self.generation else { return }
        for (name, id) in Self.libraryFeeds {
            do {
                let page = try await api.browse(id)
                try Task.checkCancellation()
                guard generation == self.generation else { return }
                libraryPages[name] = page
                if name == "Liked Songs" { try await syncLikes(firstPage: page, generation: generation) }
            } catch is CancellationError { return }
            catch { if generation == self.generation { libraryError = error.localizedDescription } }
        }
    }
    private func syncLikes(firstPage: MusicPage, generation: UUID) async throws {
        var page = firstPage
        var combined = firstPage
        var tokens = Set<String>()
        while let token = page.continuation {
            guard tokens.insert(token).inserted else { throw YouTubeMusicError.refused("YouTube repeated a library page. Refresh to finish syncing your likes.") }
            try Task.checkCancellation()
            page = try await api.browse("VLLM", continuation: token)
            guard generation == self.generation else { throw CancellationError() }
            combined.items += page.items
            combined.continuation = page.continuation == token ? nil : page.continuation
        }
        guard generation == self.generation else { throw CancellationError() }
        let remote = Set(combined.tracks.compactMap(\.videoID))
        // A refresh started before a like must not undo that change. Retain
        // overrides until the server has acknowledged the same state.
        likeOverrides = likeOverrides.filter { pendingLikes.contains($0.key) || remote.contains($0.key) != $0.value }
        likedIDs = Self.applyingLikes(likeOverrides, to: remote)
        var seen = Set<String>()
        combined.items = combined.items.filter { seen.insert($0.id).inserted && ($0.track?.videoID.map { likedIDs.contains($0) } ?? true) }
        for item in libraryPages["Liked Songs"]?.items ?? [] {
            if let id = item.track?.videoID, likeOverrides[id] == true, seen.insert(item.id).inserted { combined.items.insert(item, at: 0) }
        }
        combined.continuation = nil
        libraryPages["Liked Songs"] = combined
    }
    nonisolated static func applyingLikes(_ changes: [String: Bool], to remote: Set<String>) -> Set<String> {
        var result = remote
        for (id, liked) in changes { if liked { result.insert(id) } else { result.remove(id) } }
        return result
    }
    func setLiked(_ track: Track, liked: Bool) async throws {
        guard let id = track.videoID, !pendingLikes.contains(id) else { return }
        let generation = generation
        let previous = likedIDs.contains(id)
        let previousOverride = likeOverrides[id]
        pendingLikes.insert(id); likeOverrides[id] = liked
        likedIDs = Self.applyingLikes([id: liked], to: likedIDs)
        defer { if generation == self.generation { pendingLikes.remove(id) } }
        do {
            await api.setSession(sessions.current)
            guard generation == self.generation else { throw CancellationError() }
            try await api.rate(id, liked: liked)
            guard generation == self.generation else { throw CancellationError() }
            func update(_ page: inout MusicPage) {
                if liked {
                    if !page.items.contains(where: { $0.track?.videoID == id }) { page.items.insert(.song(track), at: 0) }
                } else { page.items.removeAll { $0.track?.videoID == id } }
            }
            if var page = libraryPages["Liked Songs"] { update(&page); libraryPages["Liked Songs"] = page }
            updateDetailPages(in: "LM", update)
        } catch {
            if generation == self.generation {
                likeOverrides[id] = previousOverride
                likedIDs = Self.applyingLikes([id: previous], to: likedIDs)
            }
            throw error
        }
    }
    /// Commit a removal to every cached copy of this playlist, even if the user
    /// navigates while the request is in flight. Other occurrences stay intact.
    func removeTrack(_ track: Track, from playlistID: String) async throws {
        guard let entryID = track.playlistEntryID else { throw YouTubeMusicError.refused("Refresh this playlist before removing the song.") }
        let id = YouTubeMusicClient.rawPlaylistID(playlistID)
        let key = "\(id):\(entryID)"
        guard pendingRemovals.insert(key).inserted else { return }
        let generation = generation
        defer { if generation == self.generation { pendingRemovals.remove(key) } }
        await api.setSession(sessions.current)
        guard generation == self.generation else { throw CancellationError() }
        try await api.removeTrack(track, from: id)
        guard generation == self.generation else { throw CancellationError() }
        removedPlaylistEntries[id, default: []].insert(entryID)
        updateDetailPages(in: id) { page in
            page.items.removeAll { $0.track?.playlistEntryID == entryID }
        }
    }

    private func updateDetailPages(in playlistID: String, _ update: (inout MusicPage) -> Void) {
        func matches(_ item: MusicItem) -> Bool {
            item.browseID.map(YouTubeMusicClient.rawPlaylistID) == playlistID
        }
        if let item = detailItem, matches(item), var page = detail {
            update(&page); detail = page
        }
        for index in detailHistory.indices where matches(detailHistory[index].0) {
            update(&detailHistory[index].1)
        }
    }

    private func applyingDetailChanges(to page: MusicPage, for item: MusicItem) -> MusicPage {
        guard let browseID = item.browseID else { return page }
        let id = YouTubeMusicClient.rawPlaylistID(browseID)
        let removed = removedPlaylistEntries[id] ?? []
        var page = page
        page.items.removeAll { item in
            guard let track = item.track else { return false }
            if let entry = track.playlistEntryID, removed.contains(entry) { return true }
            if id == "LM", let videoID = track.videoID, !pendingLikes.contains(videoID), likeOverrides[videoID] == false { return true }
            return false
        }
        return page
    }

    func allDetailTracks(for item: MusicItem) async throws -> [Track] {
        guard let id = item.browseID else { return [] }
        let generation = generation
        let tracks = try await api.allTracks(id, params: item.params)
        guard generation == self.generation else { throw CancellationError() }
        return applyingDetailChanges(to: MusicPage(items: tracks.map(MusicItem.song)), for: item).tracks
    }
    var userPlaylists: [MusicItem] {
        (libraryPages["Playlists"]?.items ?? []).filter { item in
            guard let id = item.browseID, id.hasPrefix("VL") else { return false }
            return !["LM", "SE", "RD", "OLAK", "MPRE"].contains { id.hasPrefix("VL" + $0) }
        }
    }
    func moreLibrary(_ name: String) async {
        guard !loadingMore, let token = libraryPages[name]?.continuation, let id = Self.libraryFeeds.first(where: { $0.0 == name })?.1 else { return }
        let generation = generation
        loadingMore = true
        defer { if generation == self.generation { loadingMore = false } }
        do {
            let page = try await api.browse(id, continuation: token)
            guard generation == self.generation else { return }
            var seen = Set(libraryPages[name]?.items.map(\.id) ?? [])
            libraryPages[name]?.items += page.items.filter { seen.insert($0.id).inserted }
            libraryPages[name]?.continuation = page.continuation == token ? nil : page.continuation
            if name == "Liked Songs" { likedIDs.formUnion(page.tracks.compactMap(\.videoID)) }
        } catch { if generation == self.generation { libraryError = error.localizedDescription } }
    }
    func open(_ item: MusicItem) async {
        guard let id = item.browseID else { return }
        if let previous = detailItem, previous.id != item.id, let detail { detailHistory.append((previous, detail)) }
        detailItem = item; detail = nil; detailError = nil; detailLoading = true
        let generation = generation
        defer { if generation == self.generation && detailItem?.id == item.id { detailLoading = false } }
        do {
            await api.setSession(sessions.current)
            guard generation == self.generation else { throw CancellationError() }
            var page = try await api.browse(id, params: item.params)
            guard generation == self.generation, detailItem?.id == item.id else { return }
            if page.title.isEmpty { page.title = item.title }
            if page.subtitle.isEmpty { page.subtitle = item.subtitle }
            if page.artworkURL == nil { page.artworkURL = item.artworkURL }
            detail = applyingDetailChanges(to: page, for: item)
        } catch is CancellationError { }
        catch { if generation == self.generation && detailItem?.id == item.id { detailError = error.localizedDescription } }
    }
    func back() {
        if let previous = detailHistory.popLast() { detailItem = previous.0; detail = previous.1 }
        else { detailItem = nil; detail = nil }
        detailLoading = false; detailError = nil
    }
    func closeDetail() { detailItem = nil; detail = nil; detailHistory = []; detailLoading = false }
    func moreDetail() async {
        guard !loadingMore, let item = detailItem, let id = item.browseID, let token = detail?.continuation else { return }
        let generation = generation
        loadingMore = true
        defer { if generation == self.generation { loadingMore = false } }
        do {
            let page = try await api.browse(id, params: item.params, continuation: token)
            guard generation == self.generation, detailItem?.id == item.id else { return }
            detail?.items += applyingDetailChanges(to: page, for: item).items
            detail?.continuation = page.continuation == token ? nil : page.continuation
        } catch { if generation == self.generation { detailError = error.localizedDescription } }
    }
    func moreHome() async {
        guard !loadingMore, let token = home.continuation else { return }
        let generation = generation
        loadingMore = true
        defer { if generation == self.generation { loadingMore = false } }
        do {
            let page = try await api.browse("FEmusic_home", continuation: token)
            guard generation == self.generation else { return }
            let offset = home.shelves.count
            home.shelves += page.shelves.enumerated().map { index, shelf in var shelf = shelf; shelf.id = "more:\(offset + index):\(shelf.title)"; return shelf }
            home.continuation = page.continuation == token ? nil : page.continuation
        } catch { if generation == self.generation { homeError = error.localizedDescription } }
    }
}
