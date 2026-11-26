import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

struct ContentView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var playerTransition
    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760
            layout(wide: wide)
            .overlay(alignment: .bottom) {
                if let notice = store.notice {
                    Text(notice).font(.subheadline.weight(.medium)).foregroundStyle(Color.paper)
                        .padding(.horizontal, 20).padding(.vertical, 12).background(Color.ink, in: Capsule())
                        .padding(.bottom, wide ? 100 : 155).allowsHitTesting(false)
                }
            }
        }
        .background(Color.paper).foregroundStyle(Color.ink)
        #if os(macOS)
        .tint(Color.bitChord)
        #endif
        .modifier(PlayerPresentation(isPresented: $store.showsPlayer, namespace: playerTransition))
        .sheet(isPresented: $store.showsQueue) { QueueSheet().environmentObject(store) }
        .preferredColorScheme(store.appearance == "System" ? nil : store.appearance == "Dark" ? .dark : .light)
        .sheet(isPresented: $store.showsSettings) { MusicSettingsView().environmentObject(store) }
        .sheet(isPresented: $store.showsYouTube) { MusicAccountView(sessions: store.musicSession).environmentObject(store) }
        .sheet(isPresented: $store.showsSpotifyImport) { MusicSpotifyImportView(api: store.music.api, http: store.http).environmentObject(store) }
        .sheet(isPresented: $store.showsReplay) { MusicReplayView().environmentObject(store) }
        .sheet(item: $store.playlistTrack) { track in MusicPlaylistPicker(music: store.music, track: track).environmentObject(store) }
        .fileImporter(isPresented: $store.showsImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await store.importAudio(urls) }
            case .failure(let error): store.message = error.localizedDescription
            }
        }
        .alert("BitChord", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
        .onReceive(store.music.objectWillChange) { _ in store.objectWillChange.send() }
        .onReceive(store.musicSession.objectWillChange) { _ in store.objectWillChange.send() }
        .task { await store.music.start() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { store.persist() } }
    }

    @ViewBuilder private func layout(wide: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *), !wide {
            TabView(selection: Binding(get: { store.tab }, set: { store.selectTab($0) })) {
                ForEach(AppTab.allCases.filter { $0 != .search }) { tab in
                    Tab(tab.rawValue, systemImage: tab.symbol, value: tab) {
                        if store.tab == tab { page(wide: false) }
                    }
                }
                Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                    if store.tab == .search { page(wide: false) }
                }
            }
            .tabViewBottomAccessory(isEnabled: store.queue.current != nil) {
                NativeMiniPlayer(namespace: playerTransition)
            }
            .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            classicLayout(wide: wide)
        }
        #else
        classicLayout(wide: wide)
        #endif
    }

    @ViewBuilder private func page(wide: Bool) -> some View {
        Group {
        #if os(iOS)
        if !wide, store.music.detailItem?.kind == "Playlist" {
            MusicDetailPage(music: store.music, compactPlaylist: true)
                .id(store.music.detailItem?.id)
        } else { standardPage(wide: wide) }
        #else
        standardPage(wide: wide)
        #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .id(store.music.detailItem?.id ?? store.collection?.id ?? store.tab.rawValue)
        .modifier(BrowseBackGesture(enabled: store.music.detailItem != nil || store.collection != nil) {
            if store.music.detailItem != nil { store.music.back() }
            else { store.collection = nil }
        })
    }

    private func standardPage(wide: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 27) {
                PageHeader(wide: wide)
                if store.music.detailItem != nil { MusicDetailPage(music: store.music) }
                else if let collection = store.collection { CollectionPage(collection: collection) }
                else {
                    switch store.tab {
                    case .home: MusicFeedPage(music: store.music)
                    case .explore: MusicFeedPage(music: store.music, explore: true)
                    case .radio: MusicMixesPage(music: store.music)
                    case .library: MusicLibraryPage(music: store.music)
                    case .search: MusicSearchPage(music: store.music)
                    }
                }
            }.padding(.horizontal, wide ? 34 : 22).padding(.top, wide ? 16 : 14).padding(.bottom, pageBottomPadding)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background {
            Color.paper
            #if os(macOS)
            if let url = store.music.detail?.artworkURL ?? store.music.detailItem?.artworkURL {
                MusicArtwork(url: url).blur(radius: 85).scaleEffect(1.3).opacity(colorScheme == .dark ? 0.2 : 0.1)
            }
            #endif
        }
    }

    private var pageBottomPadding: CGFloat {
        #if os(macOS)
        store.queue.current == nil ? 32 : 110
        #else
        32
        #endif
    }

    private func classicLayout(wide: Bool) -> some View {
        #if os(macOS)
        HStack(spacing: 0) {
            if wide { Sidebar().frame(width: 240) }
            page(wide: wide).frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if store.queue.current != nil {
                        DesktopPlayer().frame(maxWidth: 800)
                            .padding(.horizontal, 28).padding(.bottom, 24)
                    }
                }
        }
        #else
        VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if wide { Sidebar().frame(width: 205); Divider().overlay(Color.line) }
                    VStack(spacing: 0) {
                        page(wide: wide)
                        if !wide && store.queue.current != nil {
                            CompactPlayer().modifier(PlayerTransitionSource(namespace: playerTransition))
                                .padding(.horizontal, 12).padding(.vertical, 6).background(Color.paper)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if wide {
                    if store.queue.current != nil { DesktopPlayer().modifier(PlayerTransitionSource(namespace: playerTransition)) }
                } else { BottomTabs() }
        }
        #endif
    }
}

/// Catalog navigation keeps its own history across tabs. Give every detail
/// route the same edge gesture, without taking over ordinary list scrolling.
private struct BrowseBackGesture: ViewModifier {
    let enabled: Bool
    let back: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func goBack() { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22), back) }
    func body(content: Content) -> some View {
        #if os(iOS)
        Group {
            if #available(iOS 18, *) {
                content.gesture(NativeBrowseBackGesture(enabled: enabled, back: goBack))
            } else {
                content.simultaneousGesture(
                    DragGesture(minimumDistance: 16).onEnded { gesture in
                        guard enabled, gesture.startLocation.x < 28,
                              gesture.translation.width > 40,
                              gesture.translation.width > abs(gesture.translation.height) * 1.5,
                              gesture.translation.width > 80 || gesture.predictedEndTranslation.width > 160 else { return }
                        goBack()
                    }, including: enabled ? .all : .subviews
                )
            }
        }.accessibilityAction(.escape) { if enabled { goBack() } }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// A native edge recognizer cooperates with nested scroll views. A broad
/// SwiftUI drag can be cancelled by a song list's pan recognizer on iOS 26.
@available(iOS 18, *)
private struct NativeBrowseBackGesture: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let back: () -> Void
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let gesture = UIScreenEdgePanGestureRecognizer()
        gesture.edges = .left
        gesture.delegate = context.coordinator
        gesture.isEnabled = enabled
        return gesture
    }
    func updateUIGestureRecognizer(_ gesture: UIScreenEdgePanGestureRecognizer, context: Context) { gesture.isEnabled = enabled }
    func handleUIGestureRecognizerAction(_ gesture: UIScreenEdgePanGestureRecognizer, context: Context) {
        guard enabled, gesture.state == .ended else { return }
        let translation = gesture.translation(in: gesture.view)
        guard translation.x > 40, translation.x > abs(translation.y) * 1.5,
              translation.x > 80 || gesture.velocity(in: gesture.view).x > 350 else { return }
        back()
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}
#endif

struct Sidebar: View {
    @EnvironmentObject private var store: MusicStore
    private var navigationTabs: [AppTab] {
        #if os(macOS)
        [.search, .home, .explore, .radio, .library]
        #else
        AppTab.allCases
        #endif
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            HStack(spacing: 9) {
                BitChordMark().fill(Color.primary).frame(width: 32, height: 22)
                Text("BitChord").font(.system(size: 27, weight: .bold, design: .rounded)).tracking(-1.1)
            }.padding(.top, 31).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 5) {
                Text("MUSIC").font(.system(size: 10, weight: .bold)).tracking(1.6).foregroundStyle(Color.quiet).padding(.leading, 12).padding(.bottom, 7)
                ForEach(navigationTabs) { tab in
                    Button { store.selectTab(tab) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: tab.symbol).font(.system(size: 16)).frame(width: 19)
                            Text(tab.rawValue).font(.system(size: 14, weight: store.tab == tab ? .semibold : .medium))
                            Spacer()
                        }.foregroundStyle(store.tab == tab ? Color.bitChord : Color.ink.opacity(0.8))
                            .padding(.horizontal, 12).padding(.vertical, 11)
                            .background(store.tab == tab ? Color.bitChord.opacity(0.085) : .clear, in: Capsule())
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Library").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.quiet).padding(.leading, 12)
                Button { store.selectTab(.library); store.libraryFilter = "Favorites" } label: {
                    Label("Favorite Songs", systemImage: "heart").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.buttonStyle(.plain)
                Button { store.showsImporter = true } label: {
                    Label("Import Music", systemImage: "plus.circle").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
                }.buttonStyle(.plain)
                ForEach(store.snapshot.playlists.prefix(5)) { playlist in
                    Button { store.collection = .init(id: playlist.id.uuidString, title: playlist.name, subtitle: "Your playlist · \(playlist.trackIDs.count) songs", artwork: 3, trackIDs: playlist.trackIDs) } label: {
                        HStack(spacing: 10) {
                            PlaylistArtwork(tracks: playlist.trackIDs.compactMap { id in store.tracks.first { $0.id == id } })
                                .frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 4))
                            Text(playlist.name).font(.system(size: 13)).lineLimit(1)
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 12).padding(.vertical, 5)
                    }.buttonStyle(.plain)
                }
            }.foregroundStyle(Color.quiet)
            Spacer()
            Button { store.showsYouTube = true } label: {
                HStack(spacing: 10) {
                    MusicArtwork(url: store.musicSession.current?.avatarURL, symbol: "person.fill")
                        .frame(width: 32, height: 32).clipShape(Circle())
                    Text(store.musicSession.current?.name ?? "YouTube Music").font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }.foregroundStyle(Color.bitChord).padding(.leading, 12)
            }.buttonStyle(.plain).accessibilityLabel("YouTube Music")
            Button { store.showsSettings = true } label: {
                Label("Settings", systemImage: "gearshape").font(.system(size: 12)).foregroundStyle(Color.quiet).padding(.leading, 12)
            }.buttonStyle(.plain).padding(.bottom, 22)
        }.padding(.horizontal, 14).background(.ultraThinMaterial)
    }
}

struct PageHeader: View {
    @EnvironmentObject private var store: MusicStore
    let wide: Bool
    var body: some View {
        HStack {
            if store.music.detailItem != nil {
                Button { store.music.back() } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.plain)
            } else if store.collection != nil {
                Button { store.collection = nil } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.plain)
            } else if store.music.detailItem == nil {
                if store.tab == .home {
                    HStack(spacing: 11) { BitChordMark().fill(Color.primary).frame(width: 39, height: 26); Text("BitChord").font(.system(size: 31, weight: .bold)).tracking(-0.6) }
                } else { Text(store.tab.rawValue).font(.system(size: 34, weight: .bold)).tracking(-0.5) }
            }
            Spacer()
            if !wide {
                Button { store.showsSettings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 21)).frame(width: 40, height: 40)
                }.buttonStyle(.plain).accessibilityLabel("Settings")
            }
            Button { store.showsYouTube = true } label: {
                if let avatar = store.musicSession.current?.avatarURL {
                    MusicArtwork(url: avatar, symbol: "person.fill").frame(width: 34, height: 34).clipShape(Circle())
                } else { Image(systemName: "person.crop.circle").font(.system(size: 29)).frame(width: 40, height: 40) }
            }.buttonStyle(.plain).accessibilityLabel("YouTube Music account")
        }
    }
}

struct SectionTitle: View {
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 21, weight: .bold)).tracking(-0.45)
                if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.quiet) }
            }
            Spacer()
            if let actionTitle, let action {
                Button(action: action) { HStack(spacing: 4) { Text(actionTitle); Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)) }.font(.system(size: 12, weight: .medium)).foregroundStyle(Color.bitChord) }.buttonStyle(.plain)
            }
        }
    }
}

struct TrackRow: View {
    @EnvironmentObject private var store: MusicStore
    let track: Track
    var context: [Track]? = nil
    var contextIndex: Int? = nil
    var playAction: (() -> Void)? = nil
    var showAlbum = false
    var playlistStyle = false
    var removeFromPlaylist: (() -> Void)? = nil
    var active: Bool { store.current.id == track.id && (store.isPlaying || store.isBuffering) }
    var body: some View {
        HStack(spacing: 12) {
                Button {
                    if let playAction { playAction() }
                    else if let context, let contextIndex { store.play(context, at: contextIndex) }
                    else { store.play(track, among: context) }
                } label: { rowLabel }
                .buttonStyle(.plain)
                .accessibilityIdentifier(contextIndex.map { "collection-track-\($0)" } ?? "track-\(track.id)")
            if showAlbum { Text(track.album).font(.system(size: 12)).foregroundStyle(Color.quiet).frame(maxWidth: 170, alignment: .leading).lineLimit(1) }
                if track.duration > 0 && !playlistStyle { Text(track.timeLabel).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.quiet) }
                Menu {
                    MusicTrackActions(track: track)
                    if let removeFromPlaylist {
                        Divider()
                        Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive, action: removeFromPlaylist)
                    }
                } label: { Image(systemName: "ellipsis").font(.system(size: 17)).frame(width: 34, height: 44).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More actions for \(track.title)")
        }.padding(.vertical, playlistStyle ? 5 : 8).overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(playlistStyle ? 0.16 : 0.08)).frame(height: 0.5)
                .padding(.leading, playlistStyle ? 60 : 58)
        }
    }
    private var rowLabel: some View {
        HStack(spacing: 12) {
            TrackArtwork(track: track).frame(width: playlistStyle ? 48 : 46, height: playlistStyle ? 48 : 46).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay { if active { Image(systemName: "waveform").font(.system(size: 20, weight: .medium)).foregroundStyle(.white) } }
            VStack(alignment: .leading, spacing: 5) {
                Text(track.title).font(playlistStyle ? .body : .system(size: 13, weight: .medium)).foregroundStyle(active ? Color.bitChord : Color.ink).lineLimit(1)
                Text(track.artist).font(playlistStyle ? .subheadline : .system(size: 11)).foregroundStyle(Color.quiet).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct CollectionPage: View {
    @EnvironmentObject private var store: MusicStore
    let collection: MusicCollection
    private var editable: Bool { store.snapshot.playlists.contains { $0.id.uuidString == collection.id } }
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 28) { art.frame(width: 225, height: 225); heading }
                VStack(alignment: .leading, spacing: 22) { art.frame(height: 275); heading }
            }
            Divider()
            VStack(spacing: 0) {
                ForEach(Array(store.tracks(in: collection).enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track, context: store.tracks(in: collection), contextIndex: index,
                        removeFromPlaylist: editable ? { store.removeTrack(at: index, from: collection) } : nil)
                }
            }
            Text("\(store.tracks(in: collection).count) songs").font(.footnote).foregroundStyle(Color.quiet)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("local-collection-detail")
    }
    private var art: some View { PlaylistArtwork(tracks: store.tracks(in: collection)).clipShape(RoundedRectangle(cornerRadius: 15)) }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PLAYLIST").font(.system(size: 10, weight: .bold)).tracking(1.5).foregroundStyle(Color.bitChord)
            Text(collection.title).font(.system(size: 30, weight: .bold)).tracking(-0.8)
            Text(collection.subtitle).font(.subheadline).foregroundStyle(Color.quiet)
            HStack(spacing: 12) {
                Button { store.playCollection(collection) } label: { Label("Play", systemImage: "play.fill").frame(minWidth: 80).padding(12).background(Color.bitChord, in: Capsule()).foregroundStyle(Color.paper) }.buttonStyle(.plain)
                Button { store.playCollection(collection, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle").padding(12).background(Color.bitChord.opacity(0.09), in: Capsule()).foregroundStyle(Color.bitChord) }.buttonStyle(.plain)
            }.font(.system(size: 13, weight: .semibold)).padding(.top, 6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LibraryPage: View {
    @EnvironmentObject private var store: MusicStore
    let wide: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            HStack {
                Text("A home for every song you love.").font(.subheadline).foregroundStyle(Color.quiet)
                Spacer()
                Button { store.showsImporter = true } label: { Label("Import", systemImage: "plus").font(.subheadline.weight(.semibold)) }.buttonStyle(.plain).foregroundStyle(Color.bitChord)
            }
            Picker("Library filter", selection: $store.libraryFilter) {
                ForEach(["All Songs", "Favorites", "Downloads", "Imported", "Playlists"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            DownloadJobsView()
            if store.importing { ProgressView("Importing your music…").padding() }
            if store.libraryFilter == "Playlists" {
                if store.snapshot.playlists.isEmpty {
                    EmptyMessage(symbol: "music.note.list", title: "Your next great playlist", detail: "Open the queue and choose Save Playlist to keep your selection here.")
                }
                ForEach(store.snapshot.playlists) { playlist in
                    HStack {
                        Button {
                            store.collection = .init(id: playlist.id.uuidString, title: playlist.name, subtitle: "Your playlist · \(playlist.trackIDs.count) songs", artwork: 3, trackIDs: playlist.trackIDs)
                        } label: {
                            Label { VStack(alignment: .leading, spacing: 5) { Text(playlist.name).font(.headline); Text("\(playlist.trackIDs.count) songs").font(.caption).foregroundStyle(Color.quiet) } } icon: { Image(systemName: "music.note.list").font(.title2).foregroundStyle(Color.bitChord).padding(10) }
                        }.buttonStyle(.plain)
                        Spacer()
                        Menu { Button("Delete Playlist", role: .destructive) { store.snapshot.playlists.removeAll { $0.id == playlist.id }; store.persist() } } label: { Image(systemName: "ellipsis").padding(12) }.menuStyle(.borderlessButton).fixedSize()
                    }.padding(.vertical, 8)
                }
            } else if store.visibleLibrary.isEmpty {
                EmptyMessage(symbol: store.libraryFilter == "Favorites" ? "heart" : "square.and.arrow.down", title: store.libraryFilter == "Favorites" ? "Keep the good ones close" : "Bring your music along", detail: store.libraryFilter == "Favorites" ? "Tap a song’s menu or the heart in the player to save a favorite." : "Import audio files to listen here, even when you’re offline.")
                if store.libraryFilter == "Imported" { Button("Choose Audio Files") { store.showsImporter = true }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity) }
            } else {
                HStack { Text("\(store.visibleLibrary.count) SONGS").font(.system(size: 10, weight: .bold)).tracking(1.4).foregroundStyle(Color.quiet); Spacer(); Button("Play All", systemImage: "play.fill") { if let song = store.visibleLibrary.first { store.play(song, among: store.visibleLibrary) } }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.bitChord) }
                VStack(spacing: 0) { ForEach(store.visibleLibrary) { TrackRow(track: $0, context: store.visibleLibrary, showAlbum: wide) } }
            }
        }
    }
}

struct BottomTabs: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    var body: some View {
        HStack(spacing: 6) {
            ForEach(AppTab.allCases) { tab in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.72)) { store.selectTab(tab) }
                } label: {
                    VStack(spacing: 1) {
                        Image(systemName: tab.symbol).font(.system(size: 24, weight: .medium)).frame(height: 28)
                        Text(tab.rawValue).font(.system(size: 10, weight: .medium)).tracking(0.3)
                    }.foregroundStyle(store.tab == tab ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 6.5)
                        .background {
                            if store.tab == tab { Capsule().fill(Color.primary.opacity(0.09)).matchedGeometryEffect(id: "selected", in: selection) }
                        }.contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityLabel(tab.rawValue)
                    .accessibilityAddTraits(store.tab == tab ? .isSelected : [])
            }
        }.padding(4).background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.07)))
            .padding(.horizontal, 19).padding(.top, 4).padding(.bottom, 6)
    }
}
