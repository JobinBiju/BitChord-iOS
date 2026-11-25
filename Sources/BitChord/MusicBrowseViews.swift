import SwiftUI

/// BitChord's artworkAt sizing, applied at the display's physical pixel size.
enum MusicArtworkSource {
    static func sized(_ address: String, pixels: Int) -> String {
        guard var url = URLComponents(string: address), let host = url.host?.lowercased() else { return address }
        let size = min(1536, max(64, pixels))
        if ["googleusercontent.com", "ggpht.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return address.replacingOccurrences(of: #"w\d+-h\d+"#, with: "w\(size)-h\(size)", options: .regularExpression)
                .replacingOccurrences(of: #"=s\d+"#, with: "=s\(size)", options: .regularExpression)
        }
        guard host == "ytimg.com" || host.hasSuffix(".ytimg.com") || host == "img.youtube.com",
              let range = url.path.range(of: #"/(default|mqdefault|hqdefault|sddefault|hq720|maxresdefault)\."#, options: .regularExpression) else { return address }
        let current = String(url.path[range].dropFirst().dropLast())
        let target = size >= 480 ? "maxresdefault" : size >= 240 ? "sddefault" : ["sddefault", "hq720", "maxresdefault"].contains(current) ? "hqdefault" : current
        guard target != current else { return address }
        url.path.replaceSubrange(range, with: "/\(target).")
        // YouTube signs the original rendition; renamed copies use the bare URL.
        url.query = nil
        return url.string ?? address
    }
    static func candidates(_ address: String, pixels: Int) -> [String] {
        let upgraded = sized(address, pixels: pixels)
        return upgraded == address ? [address] : [upgraded, address]
    }
}

struct MusicArtwork: View {
    @Environment(\.displayScale) private var displayScale
    var url: String?
    var symbol = "music.note"
    var fallback: Image?
    var body: some View {
        GeometryReader { geometry in
            let pixels = Int((max(geometry.size.width, geometry.size.height) * displayScale / 64).rounded(.up)) * 64
            let source = url.map { MusicArtworkSource.sized($0, pixels: pixels) }
            AsyncImage(url: FixtureCatalog.enabled ? nil : source.flatMap(URL.init(string:))) { phase in
                if let image = phase.image { image.resizable().interpolation(.high).scaledToFill() }
                else if phase.error != nil, source != url {
                    AsyncImage(url: url.flatMap(URL.init(string:))) { original in
                        if let image = original.image { image.resizable().interpolation(.high).scaledToFill() }
                        else { placeholder(size: geometry.size) }
                    }
                } else { placeholder(size: geometry.size) }
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }.accessibilityHidden(true)
    }
    @ViewBuilder private func placeholder(size: CGSize) -> some View {
        if let fallback { fallback.resizable().interpolation(.high).scaledToFill() }
        else {
            ZStack {
                LinearGradient(colors: [Color.bitChord.opacity(0.16), Color.secondary.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: symbol).font(.system(size: max(14, min(size.width, size.height) * 0.28))).foregroundStyle(.secondary)
                }
        }
    }
}

struct TrackArtwork: View {
    @EnvironmentObject private var store: MusicStore
    let track: Track
    var highResolution = false
    private var localImage: Image? {
        guard let file = track.artworkFile ?? store.snapshot.downloads?.first(where: { $0.id == track.id })?.artworkFile,
              let url = store.storage.localURL(file) else { return nil }
        return LocalArtworkCache.image(at: url)
    }
    var body: some View {
        if highResolution, track.artworkURL != nil { MusicArtwork(url: track.artworkURL, fallback: localImage) }
        else if let image = localImage { image.resizable().interpolation(.high).scaledToFill().clipped() }
        else if track.artworkURL != nil || track.isYouTube { MusicArtwork(url: track.artworkURL) }
        else { Artwork(index: track.artwork) }
    }
}

struct PlaylistArtwork: View {
    let tracks: [Track]
    var body: some View {
        GeometryReader { geometry in
            if tracks.count >= 4 {
                VStack(spacing: 1) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 1) {
                            ForEach(0..<2, id: \.self) { column in
                                TrackArtwork(track: tracks[row * 2 + column])
                            }
                        }
                    }
                }.frame(width: geometry.size.width, height: geometry.size.height)
            } else if let track = tracks.first { TrackArtwork(track: track) }
            else { MusicArtwork(symbol: "music.note.list") }
        }.accessibilityHidden(true)
    }
}

struct MusicSignInBanner: View {
    @EnvironmentObject private var store: MusicStore
    @ObservedObject var sessions: YouTubeSessionStore
    var body: some View {
        if !sessions.connected {
            Button { store.showsYouTube = true } label: {
                HStack(spacing: 14) {
                    Image(systemName: "person.crop.circle.badge.plus").font(.title)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your music, made for you").font(.headline)
                        Text("Sign in for your library, mixes, and recommendations.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.padding(18).background(Color.bitChord.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain).accessibilityIdentifier("connect-youtube-music")
        }
    }
}

struct MusicFeedPage: View {
    @EnvironmentObject private var store: MusicStore
    @ObservedObject var music: YouTubeMusicStore
    var explore = false
    var body: some View {
        let page = explore ? music.explore : music.home
        let loading = explore ? music.exploreLoading : music.homeLoading
        let error = explore ? music.exploreError : music.homeError
        VStack(alignment: .leading, spacing: 30) {
            if !explore { MusicSignInBanner(sessions: store.musicSession) }
            if loading && page.shelves.isEmpty { CatalogLoadingView() }
            if let error {
                CatalogErrorView(message: error) { Task { if explore { await music.loadExplore(force: true) } else { await music.loadHome(force: true) } } }
            }
            ForEach(page.shelves) { shelf in MusicShelfView(shelf: shelf) }
            if page.shelves.isEmpty && !page.items.isEmpty { CatalogRows(items: page.items) }
            if !loading && error == nil && page.items.isEmpty && page.shelves.isEmpty {
                EmptyMessage(symbol: "music.note", title: "Find your next favorite", detail: "Search YouTube Music or sign in to see your recommendations.")
                Button("Search Music") { store.selectTab(.search) }.buttonStyle(.borderedProminent)
            }
            if !explore && page.continuation != nil {
                Button(music.loadingMore ? "Loading…" : "More recommendations") { Task { await music.moreHome() } }.disabled(music.loadingMore).buttonStyle(.bordered)
            }
        }.task { if explore { await music.loadExplore() } else { await music.start(); await music.loadHome() } }
    }
}

struct MusicShelfView: View {
    @EnvironmentObject private var store: MusicStore
    let shelf: MusicShelf
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    if !shelf.subtitle.isEmpty { Text(shelf.subtitle).font(.caption).foregroundStyle(.secondary) }
                    Text(shelf.title).font(.title2.bold())
                }
                Spacer()
                if let browseID = shelf.browseID {
                    Button("Show all") { Task { await store.music.open(MusicItem(id: browseID, title: shelf.title, subtitle: shelf.subtitle, browseID: browseID, params: shelf.params, kind: "Collection")) } }
                        .font(.subheadline)
                }
            }
            ScrollView(.horizontal) {
                if shelf.rows {
                    HStack(alignment: .top, spacing: 24) {
                        ForEach(0..<(shelf.items.count + 3) / 4, id: \.self) { column in
                            VStack(spacing: 0) {
                                ForEach(Array(shelf.items.dropFirst(column * 4).prefix(4).enumerated()), id: \.offset) { _, item in
                                    CatalogItemRow(item: item, context: shelf.items.compactMap(\.track))
                                }
                            }.frame(width: 320)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(Array(shelf.items.enumerated()), id: \.offset) { _, item in MusicItemCard(item: item, context: shelf.items.compactMap(\.track)) }
                    }
                }
            }.scrollIndicators(.hidden)
        }
    }
}

struct MusicItemCard: View {
    @EnvironmentObject private var store: MusicStore
    let item: MusicItem
    var context: [Track] = []
    // Shelves use a fixed card width; grids supply their own column width.
    var width: CGFloat? = 170
    var body: some View {
        Button { activate() } label: {
            VStack(alignment: .leading, spacing: 8) {
                MusicArtwork(url: item.artworkURL, symbol: item.kind == "Artist" ? "person.fill" : "music.note")
                    .aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: item.kind == "Artist" ? 85 : 12))
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2).foregroundStyle(.primary)
                Text(item.subtitle.isEmpty ? item.kind : item.subtitle).font(.caption).lineLimit(2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .frame(width: width, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .contextMenu { if let track = item.track { MusicTrackActions(track: track) } }
    }
    private func activate() {
        if let track = item.track { store.play(track, among: context.isEmpty ? [track] : context) }
        else { Task { await store.music.open(item) } }
    }
}

struct CatalogItemRow: View {
    @EnvironmentObject private var store: MusicStore
    let item: MusicItem
    var context: [Track] = []
    var contextIndex: Int?
    var playAction: (() -> Void)? = nil
    var body: some View {
        if let track = item.track { TrackRow(track: track, context: context, contextIndex: contextIndex, playAction: playAction) }
        else {
            Button { Task { await store.music.open(item) } } label: {
                HStack(spacing: 12) {
                    MusicArtwork(url: item.artworkURL, symbol: item.kind == "Artist" ? "person.fill" : "music.note.list")
                        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: item.kind == "Artist" ? 24 : 7))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                        Text(item.subtitle.isEmpty ? item.kind : item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.padding(.vertical, 9).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

struct CatalogRows: View {
    let items: [MusicItem]
    var play: ((Int) -> Void)? = nil
    var body: some View {
        let tracks = items.compactMap(\.track)
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let trackIndex = items.prefix(index).compactMap(\.track).count
                CatalogItemRow(item: item, context: tracks, contextIndex: item.track != nil ? trackIndex : nil,
                               playAction: play.map { action in { action(trackIndex) } })
            }
        }
    }
}

struct MusicSearchPage: View {
    @EnvironmentObject private var store: MusicStore
    @ObservedObject var music: YouTubeMusicStore
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Songs, artists, albums, and playlists", text: $store.query)
                    .textFieldStyle(.plain).autocorrectionDisabled().accessibilityLabel("Search music")
                    .focused($editing).submitLabel(.search).onSubmit { store.rememberSearch(store.query); editing = false }
                if !store.query.isEmpty { Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel("Clear search") }
            }.padding(13).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            if editing && !store.query.isEmpty && !music.suggestions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(music.suggestions.prefix(6), id: \.self) { suggestion in
                        Button { store.query = suggestion; store.rememberSearch(suggestion); editing = false } label: {
                            HStack { Image(systemName: "magnifyingglass"); Text(suggestion); Spacer(); Image(systemName: "arrow.up.left") }
                                .font(.subheadline).padding(.vertical, 9).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(MusicSearchFilter.allCases) { filter in
                        Button { music.searchFilter = filter } label: {
                            Text(filter.rawValue).font(.subheadline.weight(.medium)).padding(.horizontal, 17).padding(.vertical, 9)
                                .background(music.searchFilter == filter ? Color.bitChord : Color.secondary.opacity(0.09), in: Capsule())
                                .foregroundStyle(music.searchFilter == filter ? Color.paper : Color.primary)
                        }.buttonStyle(.plain)
                    }
                }
            }.scrollIndicators(.hidden)
            if music.searchLoading { CatalogLoadingView(style: .rows) }
            if let error = music.searchError { CatalogErrorView(message: error) { Task { await music.search(store.query) } } }
            CatalogRows(items: music.search.items)
            if music.search.continuation != nil {
                Button(music.loadingMore ? "Loading…" : "Load more") { Task { await music.search(store.query, more: true) } }.disabled(music.loadingMore).buttonStyle(.bordered)
            }
            if store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !(store.snapshot.searchHistory ?? []).isEmpty {
                    HStack { Text("Recent searches").font(.headline); Spacer(); Button("Clear") { store.snapshot.searchHistory = []; store.persist() }.buttonStyle(.plain) }
                    ForEach(store.snapshot.searchHistory ?? [], id: \.self) { term in
                        Button { store.query = term } label: { Label(term, systemImage: "clock").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6) }.buttonStyle(.plain)
                    }
                }
                EmptyMessage(symbol: "magnifyingglass", title: "Find your music", detail: "Search the YouTube Music catalog for songs, albums, artists, and playlists.")
            } else if !music.searchLoading && music.searchError == nil && music.search.items.isEmpty {
                EmptyMessage(symbol: "music.note", title: "No results", detail: "Try another search or choose a different category.")
            }
        }.task(id: "\(music.searchFilter.rawValue):\(store.query)") { await music.search(store.query) }
            .task(id: store.query) { await music.loadSuggestions(store.query) }
    }
}

struct MusicDetailPage: View {
    @EnvironmentObject private var store: MusicStore
    @ObservedObject var music: YouTubeMusicStore
    var compactPlaylist = false
    @ViewState private var newTitle = ""
    @ViewState private var renaming = false
    @ViewState private var deleting = false
    @ViewState private var preparing = false
    @ViewState private var mutating = false
    @ViewState private var reordering = false
    var body: some View {
        Group {
            if compactPlaylist {
                MusicPlaylistDetail(music: music, preparing: preparing,
                    play: { page, shuffle in play(page, shuffle: shuffle) },
                    playTrack: { page, index in play(page, shuffle: false, selected: index) },
                    download: download) {
                        if let page = music.detail { playlistActions(page) }
                    }
            } else { standardDetail }
        }.alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $newTitle)
            Button("Cancel", role: .cancel) { }
            Button("Save") { rename() }.disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.confirmationDialog("Delete this playlist from YouTube Music?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { remove() }
        }
        .sheet(isPresented: $reordering) { MusicPlaylistOrderView(music: music).environmentObject(store) }
    }
    private var standardDetail: some View {
        VStack(alignment: .leading, spacing: 24) {
            if music.detailLoading { CatalogLoadingView(style: .detail) }
            if let error = music.detailError { CatalogErrorView(message: error) { if let item = music.detailItem { Task { await music.open(item) } } } }
            if let page = music.detail {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 25) { art(page).frame(width: 220, height: 220); heading(page) }
                    VStack(alignment: .leading, spacing: 18) { art(page).frame(height: 260); heading(page) }
                }
                if !page.description.isEmpty { Text(page.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(6) }
                CatalogRows(items: page.items) { index in play(page, shuffle: false, selected: index) }
                if page.continuation != nil {
                    Button(music.loadingMore ? "Loading…" : "Load more songs") { Task { await music.moreDetail() } }.disabled(music.loadingMore).buttonStyle(.bordered)
                }
                ForEach(page.shelves) { MusicShelfView(shelf: $0) }
            }
        }
    }
    private func art(_ page: MusicPage) -> some View { MusicArtwork(url: page.artworkURL).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: music.detailItem?.kind == "Artist" ? 130 : 14)) }
    private func heading(_ page: MusicPage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(music.detailItem?.kind.uppercased() ?? "COLLECTION").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(page.title).font(.largeTitle.bold())
            Text(page.subtitle).font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if !page.tracks.isEmpty {
                    Button { play(page, shuffle: false) } label: { Label(preparing ? "Loading…" : "Play", systemImage: "play.fill") }.buttonStyle(.borderedProminent).disabled(preparing)
                    Button { play(page, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(.bordered).disabled(preparing)
                    Button { download(page) } label: { Image(systemName: "arrow.down.circle").font(.title2) }.buttonStyle(.plain).disabled(preparing).accessibilityLabel("Download all songs")
                }
                if let subscription = page.subscription {
                    Button(subscription.subscribed ? "Subscribed" : "Subscribe") { subscribe(subscription) }.buttonStyle(.bordered).disabled(mutating)
                }
                if page.libraryState != nil || page.editable {
                    Menu {
                        playlistActions(page)
                    } label: { Image(systemName: "ellipsis.circle").font(.title2) }.menuStyle(.borderlessButton).fixedSize().disabled(mutating)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private func playlistActions(_ page: MusicPage) -> some View {
        if let state = page.libraryState {
            Button(state.saved ? "Remove from Library" : "Save to Library", systemImage: state.saved ? "bookmark.fill" : "bookmark") { saveRelease(state) }.disabled(mutating)
        }
        if !page.tracks.isEmpty {
            Button("Download all songs", systemImage: "arrow.down.circle") { download(page) }.disabled(preparing)
        }
        if page.editable {
            Button("Reorder Songs", systemImage: "arrow.up.arrow.down") { reordering = true }
            Button("Rename", systemImage: "pencil") { newTitle = page.title; renaming = true }
            Button("Delete Playlist", systemImage: "trash", role: .destructive) { deleting = true }
        }
    }
    private func play(_ page: MusicPage, shuffle: Bool, selected: Int = 0) {
        guard let item = music.detailItem, !preparing else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let tracks: [Track]
                if page.continuation != nil, let id = item.browseID { tracks = try await music.api.allTracks(id, params: item.params) }
                else { tracks = page.tracks }
                guard music.detailItem?.id == item.id else { return }
                store.play(shuffle ? tracks.shuffled() : tracks, at: shuffle ? 0 : selected)
            } catch { store.message = error.localizedDescription }
        }
    }
    private func saveRelease(_ state: MusicLibraryState) {
        let itemID = music.detailItem?.id
        mutating = true
        Task {
            defer { mutating = false }
            do {
                await music.api.setSession(store.musicSession.current)
                try await music.api.savePlaylist(state.playlistID, saved: !state.saved)
                if music.detailItem?.id == itemID { music.detail?.libraryState?.saved = !state.saved }
                store.toast(state.saved ? "Removed from library" : "Saved to library")
            } catch { store.message = error.localizedDescription }
        }
    }
    private func download(_ page: MusicPage) {
        guard let item = music.detailItem, !preparing else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let tracks: [Track]
                if page.continuation != nil, let id = item.browseID { tracks = try await music.api.allTracks(id, params: item.params) }
                else { tracks = page.tracks }
                store.download(tracks); store.toast("Songs added to downloads")
            } catch { store.message = error.localizedDescription }
        }
    }
    private func subscribe(_ state: MusicSubscription) {
        let itemID = music.detailItem?.id
        mutating = true
        Task {
            defer { mutating = false }
            do {
                await music.api.setSession(store.musicSession.current)
                try await music.api.subscribe(state.channelID, subscribed: !state.subscribed)
                if music.detailItem?.id == itemID { music.detail?.subscription?.subscribed = !state.subscribed }
            } catch { store.message = error.localizedDescription }
        }
    }
    private func rename() {
        guard let id = music.detailItem?.browseID else { return }
        Task { do { try await music.api.renamePlaylist(id, title: newTitle); music.detail?.title = newTitle } catch { store.message = error.localizedDescription } }
    }
    private func remove() {
        guard let id = music.detailItem?.browseID else { return }
        Task { do { try await music.api.deletePlaylist(id); music.back(); await music.loadLibrary() } catch { store.message = error.localizedDescription } }
    }
}

struct CatalogErrorView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
            Text(message).font(.callout).multilineTextAlignment(.center)
            Button("Try Again", action: retry).buttonStyle(.bordered)
        }.frame(maxWidth: .infinity).padding(25)
    }
}

struct MusicTrackActions: View {
    @EnvironmentObject private var store: MusicStore
    let track: Track
    var body: some View {
        Button(store.favorite(track) ? "Remove from Favorites" : "Favorite", systemImage: "heart") { store.toggleFavorite(track) }
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(track, next: true) }
        Button("Add to Queue", systemImage: "text.append") { store.enqueue(track) }
        if track.isYouTube {
            if store.snapshot.downloads?.contains(where: { $0.id == track.id }) == true {
                Button("Remove Download", systemImage: "trash", role: .destructive) { store.removeDownload(track) }
            } else if store.snapshot.pendingDownloads?.contains(where: { $0.id == track.id }) == true {
                Button("Cancel Download", systemImage: "xmark.circle") { store.cancelDownload(track.id) }
            } else {
                Button("Download", systemImage: "arrow.down.circle") { store.remember(track); store.download(track) }
            }
            Button("Create Station", systemImage: "dot.radiowaves.left.and.right") { store.startRadio(track) }
            Button("Add to Playlist", systemImage: "text.badge.plus") { store.playlistTrack = track }
            if let id = track.artistID { Button("Go to Artist", systemImage: "person") { Task { await store.music.open(MusicItem(id: id, title: track.artist, subtitle: "", browseID: id, kind: "Artist")) } } }
            if let id = track.albumID { Button("Go to Album", systemImage: "square.stack") { Task { await store.music.open(MusicItem(id: id, title: track.album, subtitle: track.artist, artworkURL: track.artworkURL, browseID: id, kind: "Album")) } } }
            if store.music.detail?.editable == true, let playlistID = store.music.detailItem?.browseID, track.playlistEntryID != nil {
                Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                    Task { do { try await store.music.api.removeTrack(track, from: playlistID); store.music.detail?.items.removeAll { $0.track?.playlistEntryID == track.playlistEntryID } } catch { store.message = error.localizedDescription } }
                }
            }
        }
    }
}
