import SwiftUI

/// The phone playlist keeps navigation separate from its scrolling cover and
/// songs, so Back and Share remain reachable even in a long playlist.
struct MusicPlaylistDetail<Actions: View>: View {
    @ObservedObject var music: YouTubeMusicStore
    let preparing: Bool
    let play: (MusicPage, Bool) -> Void
    let playTrack: (MusicPage, Int) -> Void
    let download: (MusicPage) -> Void
    @ViewBuilder let actions: () -> Actions
    @ViewState private var expandedDescription = false

    private var artworkURL: String? { music.detail?.artworkURL ?? music.detailItem?.artworkURL }
    private var shareURL: URL? {
        guard let id = music.detailItem?.browseID else { return nil }
        var url = URLComponents(string: "https://music.youtube.com/playlist")!
        url.queryItems = [URLQueryItem(name: "list", value: id.hasPrefix("VL") ? String(id.dropFirst(2)) : id)]
        return url.url
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                if music.detailLoading { ProgressView("Loading playlist…").padding(.vertical, 80) }
                if let error = music.detailError {
                    CatalogErrorView(message: error) {
                        if let item = music.detailItem { Task { await music.open(item) } }
                    }
                }
                if let page = music.detail {
                    header(page)
                    if !page.description.isEmpty { description(page.description) }
                    songs(page)
                    if page.continuation != nil {
                        Button(music.loadingMore ? "Loading…" : "Load more songs") { Task { await music.moreDetail() } }
                            .buttonStyle(.bordered).disabled(music.loadingMore)
                    }
                    if page.creator != nil, !page.subtitle.isEmpty {
                        Text(page.subtitle).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(page.shelves) { MusicShelfView(shelf: $0) }
                }
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 32)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) { navigation.padding(.horizontal, 16).padding(.vertical, 10) }
        .background {
            GeometryReader { geometry in
                ZStack {
                    Color(hex: 0x242020)
                    cover.frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 85).scaleEffect(1.5).opacity(0.55)
                    Color.black.opacity(0.58)
                }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }.ignoresSafeArea()
        }
        .foregroundStyle(.white).tint(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("playlist-detail")
    }

    private var navigation: some View {
        HStack {
            Button { music.back() } label: {
                Image(systemName: "chevron.left").font(.system(size: 22, weight: .medium)).frame(width: 44, height: 44)
            }.buttonStyle(.plain).modifier(PlaylistGlass()).accessibilityLabel("Back")
            Spacer()
            HStack(spacing: 4) {
                if let shareURL {
                    ShareLink(item: shareURL) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 21)).frame(width: 48, height: 44)
                    }.accessibilityLabel("Share playlist")
                }
                Menu { actions() } label: {
                    Image(systemName: "ellipsis").font(.system(size: 23, weight: .semibold)).frame(width: 48, height: 44)
                }.menuIndicator(.hidden).menuStyle(.borderlessButton)
                    .accessibilityLabel("Playlist actions").disabled(music.detail == nil)
            }.buttonStyle(.plain).modifier(PlaylistGlass())
        }
    }

    @ViewBuilder private var cover: some View {
        if FixtureCatalog.enabled { Artwork(index: 1) }
        else { MusicArtwork(url: artworkURL, symbol: "music.note.list") }
    }

    private func header(_ page: MusicPage) -> some View {
        VStack(spacing: 22) {
            cover.aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
                .padding(.horizontal, 48)
                .frame(maxWidth: 416)
                .accessibilityElement(children: .ignore).accessibilityLabel("Playlist artwork")
                .accessibilityIdentifier("playlist-artwork")
            VStack(spacing: 8) {
                Text(page.title).font(.title2.bold()).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("playlist-title")
                if let creator = page.creator, !creator.isEmpty {
                    Text(creator).font(.title3).multilineTextAlignment(.center)
                } else if !page.subtitle.isEmpty {
                    Text(page.subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            if !page.tracks.isEmpty {
                HStack(spacing: 14) {
                    Button { play(page, true) } label: {
                        Image(systemName: "shuffle").font(.system(size: 22, weight: .medium))
                            .frame(width: 48, height: 48).background(.white.opacity(0.09), in: Circle())
                    }.accessibilityLabel("Shuffle playlist")
                    Button { play(page, false) } label: {
                        HStack(spacing: 7) {
                            if preparing { ProgressView().tint(Color(hex: 0x242020)) }
                            else { Image(systemName: "play.fill") }
                            Text(preparing ? "Loading…" : "Play")
                        }.font(.headline).frame(maxWidth: .infinity).frame(minHeight: 48)
                            .foregroundStyle(Color(hex: 0x242020)).background(.white, in: Capsule())
                    }.accessibilityLabel("Play playlist")
                    Button { download(page) } label: {
                        Image(systemName: "arrow.down").font(.system(size: 23, weight: .medium))
                            .frame(width: 48, height: 48).background(.white.opacity(0.09), in: Circle())
                    }.accessibilityLabel("Download all songs")
                }.buttonStyle(.plain).disabled(preparing).frame(maxWidth: 288)
            }
        }.frame(maxWidth: .infinity).padding(.bottom, 2)
    }

    private func description(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(expandedDescription ? nil : 3).frame(maxWidth: .infinity, alignment: .leading)
            Button(expandedDescription ? "Less" : "More") { expandedDescription.toggle() }
                .font(.caption.weight(.semibold)).buttonStyle(.plain)
                .accessibilityLabel(expandedDescription ? "Show less description" : "Show full description")
        }
    }

    private func songs(_ page: MusicPage) -> some View {
        LazyVStack(spacing: 0) {
            Rectangle().fill(.white.opacity(0.16)).frame(height: 0.5)
            ForEach(Array(page.tracks.enumerated()), id: \.offset) { index, track in
                TrackRow(track: track, context: page.tracks, contextIndex: index,
                    playAction: { playTrack(page, index) }, playlistStyle: true)
            }
        }
    }
}

private struct PlaylistGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else { content.background(.ultraThinMaterial, in: Capsule()) }
    }
}
