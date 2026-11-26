import SwiftUI

struct MusicLibraryPage: View {
    @EnvironmentObject private var store: MusicStore
    @ObservedObject var music: YouTubeMusicStore
    @ViewState private var source = "YouTube Music"
    @ViewState private var category = "Playlists"
    @ViewState private var creating = false
    @ViewState private var title = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MusicReplayLibraryCards()
            HStack {
                Picker("Library source", selection: $source) {
                    Text("YouTube Music").tag("YouTube Music")
                    Text("On This Device").tag("On This Device")
                }.pickerStyle(.segmented).frame(maxWidth: 400)
                Spacer()
                Menu {
                    if store.musicSession.connected { Button("Create YouTube playlist", systemImage: "plus") { creating = true } }
                    Button("Import Spotify playlist", systemImage: "music.note.list") { store.showsSpotifyImport = true }
                    Button("Import audio files", systemImage: "square.and.arrow.down") { store.showsImporter = true }
                } label: { Image(systemName: "plus.circle").font(.title2) }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Add to library")
            }
            if source == "YouTube Music" {
                MusicSignInBanner(sessions: store.musicSession)
                if store.musicSession.connected {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(YouTubeMusicStore.libraryFeeds.map(\.0), id: \.self) { name in
                                Button { category = name } label: {
                                    Text(name).font(.subheadline.weight(.medium)).padding(.horizontal, 15).padding(.vertical, 9)
                                        .background(category == name ? Color.bitChord : Color.secondary.opacity(0.09), in: Capsule())
                                        .foregroundStyle(category == name ? Color.paper : Color.primary)
                                }.buttonStyle(.plain)
                            }
                        }
                    }.scrollIndicators(.hidden)
                    if music.libraryLoading && music.libraryPages[category] == nil { CatalogLoadingView(style: .rows) }
                    if let error = music.libraryError { CatalogErrorView(message: error) { Task { await music.loadLibrary() } } }
                    CatalogRows(items: music.libraryPages[category]?.items ?? [])
                    if music.libraryPages[category]?.continuation != nil {
                        Button(music.loadingMore ? "Loading…" : "Load more") { Task { await music.moreLibrary(category) } }.disabled(music.loadingMore)
                    }
                    if !music.libraryLoading && music.libraryError == nil && music.libraryPages[category]?.items.isEmpty == true {
                        EmptyMessage(symbol: "music.note.list", title: "Your \(category.lowercased())", detail: "Music saved to this YouTube account will appear here.")
                    }
                }
            } else {
                LibraryPage(wide: false)
            }
        }
        .task {
            if store.musicSession.connected {
                if store.libraryFilter == "Favorites" { category = "Liked Songs" }
                await music.loadLibrary()
            } else { source = "On This Device" }
        }
        .onChange(of: store.libraryFilter) { _, filter in
            if filter == "Favorites" && store.musicSession.connected { source = "YouTube Music"; category = "Liked Songs" }
            else { source = "On This Device" }
        }
        .alert("New YouTube playlist", isPresented: $creating) {
            TextField("Playlist name", text: $title)
            Button("Cancel", role: .cancel) { }
            Button("Create") {
                Task {
                    do { _ = try await music.api.createPlaylist(title, videoIDs: []); title = ""; await music.loadLibrary() }
                    catch { store.message = error.localizedDescription }
                }
            }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("The playlist will be private in your YouTube Music account.") }
    }
}

struct MusicPlaylistPicker: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var music: YouTubeMusicStore
    let tracks: [Track]
    var onSaved: () -> Void = {}
    @ViewState private var title = ""
    @ViewState private var busy = false
    @ViewState private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack { Text("Add to Playlist").font(.title2.bold()); Spacer(); Button("Done") { dismiss() }.disabled(busy) }
            Text(tracks.count == 1 ? tracks[0].title : "\(tracks.count) songs").foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                TextField("New playlist name", text: $title).textFieldStyle(.roundedBorder)
                Menu("Create") {
                    Button("On This Device") {
                        store.createLocalPlaylist(title.trimmingCharacters(in: .whitespacesAndNewlines), tracks: tracks)
                        finish()
                    }
                    if canSaveToYouTube { Button("On YouTube Music") { create() } }
                }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
            if busy { ProgressView() }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if !store.snapshot.playlists.isEmpty {
                        Text("On This Device").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(store.snapshot.playlists) { playlist in
                            Button {
                                if store.addToLocalPlaylist(playlist.id, tracks: tracks) { finish() }
                            } label: {
                                Label(playlist.name, systemImage: "music.note.list")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 9).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(busy)
                        }
                    }
                    if canSaveToYouTube && !music.userPlaylists.isEmpty {
                        Text("YouTube Music").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(music.userPlaylists) { playlist in
                        if canSaveToYouTube, let id = playlist.browseID {
                            Button { add(to: id) } label: {
                                HStack(spacing: 12) {
                                    MusicArtwork(url: playlist.artworkURL).frame(width: 45, height: 45).clipShape(RoundedRectangle(cornerRadius: 7))
                                    Text(playlist.title).frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "plus")
                                }.padding(.vertical, 9).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(busy)
                        }
                    }
                }
                if canSaveToYouTube && music.libraryPages["Playlists"]?.continuation != nil {
                    Button("More playlists") { Task { await music.moreLibrary("Playlists") } }
                }
            }
        }.padding(24).task { if canSaveToYouTube { await music.loadLibrary() } }
        #if os(macOS)
        .frame(width: 480, height: 550)
        #endif
    }
    private var videoIDs: [String] { tracks.compactMap(\.videoID) }
    private var canSaveToYouTube: Bool { store.musicSession.connected && !tracks.isEmpty && tracks.count == videoIDs.count }
    private func finish() {
        onSaved()
        dismiss()
    }
    private func create() {
        guard canSaveToYouTube else { return }
        let ids = videoIDs
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { _ = try await music.api.createPlaylist(name, videoIDs: ids); store.toast("Playlist created"); finish() }
            catch { self.error = error.localizedDescription }
        }
    }
    private func add(to id: String) {
        guard canSaveToYouTube else { return }
        let ids = videoIDs
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await music.api.addTracks(ids, to: id); store.toast("Added to playlist"); finish() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct MusicAccountView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var sessions: YouTubeSessionStore
    @ViewState private var login = false
    @ViewState private var initial: YouTubeMusicSession?
    @ViewState private var removing: YouTubeMusicSession?
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack { Text("YouTube Music").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }
            if sessions.sessions.isEmpty {
                Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 52)).foregroundStyle(Color.bitChord).frame(maxWidth: .infinity).padding(.top, 25)
                Text("All your music. All together.").font(.title.bold())
                Text("Sign in to see your recommendations, library, liked songs, and playlists.").foregroundStyle(.secondary)
            } else {
                Text("Accounts & channels").font(.headline)
                ForEach(sessions.sessions) { session in
                    HStack(spacing: 12) {
                        MusicArtwork(url: session.avatarURL, symbol: "person.fill").frame(width: 42, height: 42).clipShape(Circle())
                        Button { sessions.select(session.id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.name).font(.headline)
                                Text(session.pageID == nil ? "Personal channel" : "Brand channel").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        if sessions.selectedID == session.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.bitChord) }
                        Menu {
                            Button("Choose another channel") { initial = session; login = true }
                            Button("Remove account", role: .destructive) { removing = session }
                        } label: { Image(systemName: "ellipsis").frame(width: 30, height: 36) }.menuStyle(.borderlessButton).fixedSize()
                    }
                }
            }
            if let error = sessions.error { Text(error).font(.callout).foregroundStyle(.red) }
            Button { initial = nil; login = true } label: {
                Label(sessions.sessions.isEmpty ? "Sign in with Google" : "Add Google account", systemImage: "person.crop.circle")
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.borderedProminent).accessibilityIdentifier("youtube-sign-in")
            Text("Your session is kept in this device’s Keychain. Choose your YouTube channel before confirming sign-in.").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }.padding(26)
        .sheet(isPresented: $login) { YouTubeLoginSheet(sessions: sessions, initial: initial) }
        .confirmationDialog("Remove this account from BitChord?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove Account", role: .destructive) { if let removing { sessions.remove(removing.id) }; removing = nil }
        }
        #if os(macOS)
        .frame(width: 480, height: 510)
        #endif
    }
}
