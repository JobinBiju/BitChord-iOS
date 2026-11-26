import SwiftUI

/// Catalog and local collections share one presentation at every window size.
/// Navigation stays outside the scrolling cover, description, and songs.
struct MusicCollectionDetail<Cover: View, Actions: View, Contents: View>: View {
    @EnvironmentObject private var store: MusicStore
    let title: String
    let subtitle: String
    var kind = "Playlist"
    var description = ""
    var shareURL: URL?
    var showsNavigation = true
    var showsHeader = true
    var showsArtwork = true
    var hasActions = false
    var canPlay = true
    var preparing = false
    var mutating = false
    var subscriptionTitle: String?
    let back: () -> Void
    let play: (Bool) -> Void
    var download: (() -> Void)?
    var subscribe: (() -> Void)?
    @ViewBuilder let cover: () -> Cover
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let contents: () -> Contents
    @ViewState private var expandedDescription = false

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 700
            ScrollView {
                VStack(spacing: 26) {
                    if showsHeader { header(wide: wide, width: geometry.size.width) }
                    if !description.isEmpty { descriptionText }
                    contents()
                }.padding(.horizontal, wide ? 34 : 20).padding(.top, 18).padding(.bottom, bottomPadding)
                    .frame(maxWidth: wide ? 1000 : 600).frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsNavigation { navigation.padding(.horizontal, 16).padding(.vertical, 10) }
            }
        }
        .background {
            GeometryReader { geometry in
                ZStack {
                    Color(hex: 0x242020)
                    cover().frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 85).scaleEffect(1.5).opacity(0.55)
                    Color.black.opacity(0.58)
                }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }.ignoresSafeArea().allowsHitTesting(false)
        }
        .foregroundStyle(.white).tint(.white).environment(\.colorScheme, .dark)
    }

    private var bottomPadding: CGFloat {
        #if os(macOS)
        store.queue.current == nil ? 32 : 110
        #else
        32
        #endif
    }

    private var navigation: some View {
        HStack {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 22, weight: .medium)).frame(width: 44, height: 44)
            }.buttonStyle(.plain).modifier(CollectionGlass()).accessibilityLabel("Back")
            Spacer()
            if shareURL != nil || hasActions {
                HStack(spacing: 4) {
                    if let shareURL {
                        ShareLink(item: shareURL) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 21)).frame(width: 48, height: 44)
                        }.accessibilityLabel("Share \(kind.lowercased())")
                    }
                    if hasActions {
                        Menu { actions() } label: {
                            Image(systemName: "ellipsis").font(.system(size: 23, weight: .semibold)).frame(width: 48, height: 44)
                        }.menuIndicator(.hidden).menuStyle(.borderlessButton)
                            .accessibilityLabel("\(kind) actions").disabled(mutating)
                    }
                }.buttonStyle(.plain).modifier(CollectionGlass())
            }
        }
    }

    @ViewBuilder private func header(wide: Bool, width: CGFloat) -> some View {
        if wide {
            HStack(spacing: 34) {
                if showsArtwork { artwork.frame(width: 240, height: 240) }
                identity(wide: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 22) {
                if showsArtwork {
                    artwork.frame(width: min(max(0, width - 136), 320), height: min(max(0, width - 136), 320))
                }
                identity(wide: false)
            }.frame(maxWidth: .infinity)
        }
    }

    private var artwork: some View {
        let shape = RoundedRectangle(cornerRadius: kind == "Artist" ? 1000 : 12)
        return cover().aspectRatio(1, contentMode: .fit).clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(kind) artwork")
            .accessibilityIdentifier("\(kind.lowercased())-artwork")
    }

    private func identity(wide: Bool) -> some View {
        VStack(alignment: wide ? .leading : .center, spacing: 22) {
            VStack(alignment: wide ? .leading : .center, spacing: 8) {
                Text(title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(kind.lowercased())-title")
                if !subtitle.isEmpty { Text(subtitle).font(.title3).foregroundStyle(.secondary) }
            }.multilineTextAlignment(wide ? .leading : .center)
            if canPlay { playbackActions }
            if let subscriptionTitle, let subscribe {
                Button(subscriptionTitle, action: subscribe).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .background(.white.opacity(0.1), in: Capsule()).buttonStyle(.plain).disabled(mutating)
            }
        }.frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
    }

    private var playbackActions: some View {
        HStack(spacing: 14) {
            Button { play(true) } label: {
                Image(systemName: "shuffle").font(.system(size: 22, weight: .medium))
                    .frame(width: 48, height: 48).background(.white.opacity(0.09), in: Circle())
            }.accessibilityLabel("Shuffle \(kind.lowercased())")
            Button { play(false) } label: {
                HStack(spacing: 7) {
                    if preparing { ProgressView().tint(Color(hex: 0x242020)) }
                    else { Image(systemName: "play.fill") }
                    Text(preparing ? "Loading…" : "Play")
                }.font(.headline).frame(maxWidth: .infinity).frame(minHeight: 48)
                    .foregroundStyle(Color(hex: 0x242020)).background(.white, in: Capsule())
            }.accessibilityLabel("Play \(kind.lowercased())")
            if let download {
                Button(action: download) {
                    Image(systemName: "arrow.down").font(.system(size: 23, weight: .medium))
                        .frame(width: 48, height: 48).background(.white.opacity(0.09), in: Circle())
                }.accessibilityLabel("Download all songs")
            }
        }.buttonStyle(.plain).disabled(preparing).frame(maxWidth: 288)
    }

    private var descriptionText: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(description).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(expandedDescription ? nil : 3).frame(maxWidth: .infinity, alignment: .leading)
            Button(expandedDescription ? "Less" : "More") { expandedDescription.toggle() }
                .font(.caption.weight(.semibold)).buttonStyle(.plain)
                .accessibilityLabel(expandedDescription ? "Show less description" : "Show full description")
        }
    }
}

struct MusicCatalogDetail<Actions: View>: View {
    @ObservedObject var music: YouTubeMusicStore
    let preparing: Bool
    let mutating: Bool
    let play: (MusicPage, Bool) -> Void
    let playTrack: (MusicPage, Int) -> Void
    let download: (MusicPage) -> Void
    let subscribe: (MusicSubscription) -> Void
    @ViewBuilder let actions: () -> Actions

    private var kind: String { music.detailItem?.kind ?? "Collection" }
    private var artworkURL: String? { music.detail?.artworkURL ?? music.detailItem?.artworkURL }
    private var shareURL: URL? { music.detailItem.flatMap { MusicCollectionLink.url(for: $0, page: music.detail) } }

    var body: some View {
        let page = music.detail
        MusicCollectionDetail(title: page?.title ?? music.detailItem?.title ?? "", subtitle: page?.creator ?? page?.subtitle ?? "",
            kind: kind, description: page?.description ?? "", shareURL: shareURL, showsHeader: page != nil,
            showsArtwork: artworkURL != nil || ["Album", "Playlist", "Artist"].contains(kind),
            hasActions: page.map { $0.libraryState != nil || $0.editable || !$0.tracks.isEmpty } ?? false,
            canPlay: !(page?.tracks.isEmpty ?? true), preparing: preparing, mutating: mutating,
            subscriptionTitle: page?.subscription.map { $0.subscribed ? "Subscribed" : "Subscribe" },
            back: { music.back() }, play: { shuffle in if let page { play(page, shuffle) } },
            download: page.flatMap { page in page.tracks.isEmpty ? nil : { download(page) } },
            subscribe: page?.subscription.map { state in { subscribe(state) } }) {
                if FixtureCatalog.enabled { Artwork(index: 1) }
                else { MusicArtwork(url: artworkURL, symbol: kind == "Artist" ? "person.fill" : "music.note.list") }
            } actions: { actions() } contents: {
                if music.detailLoading { ProgressView("Loading…").padding(.vertical, 80) }
                if let error = music.detailError {
                    CatalogErrorView(message: error) { if let item = music.detailItem { Task { await music.open(item) } } }
                }
                if let page {
                    VStack(spacing: 0) {
                        if !page.items.isEmpty { Rectangle().fill(.white.opacity(0.16)).frame(height: 0.5) }
                        CatalogRows(items: page.items, detailStyle: true) { index in playTrack(page, index) }
                    }
                    if page.continuation != nil {
                        Button(music.loadingMore ? "Loading…" : "Load more") { Task { await music.moreDetail() } }
                            .buttonStyle(.bordered).disabled(music.loadingMore)
                    }
                    if page.creator != nil, !page.subtitle.isEmpty {
                        Text(page.subtitle).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(page.shelves) { MusicShelfView(shelf: $0) }
                }
            }
    }
}

enum MusicCollectionLink {
    static func url(for item: MusicItem, page: MusicPage?) -> URL? {
        guard let id = item.browseID else { return nil }
        if id.hasPrefix("UC") { return URL(string: "https://music.youtube.com/channel/\(id)") }
        if let playlistID = page?.libraryState?.playlistID ?? (item.kind == "Playlist" || id.hasPrefix("VL") ? id : nil) {
            var url = URLComponents(string: "https://music.youtube.com/playlist")!
            url.queryItems = [URLQueryItem(name: "list", value: YouTubeMusicClient.rawPlaylistID(playlistID))]
            return url.url
        }
        return URL(string: "https://music.youtube.com/browse/\(id)")
    }

}

private struct CollectionGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) { content.glassEffect(.regular, in: Capsule()) }
        else { content.background(.ultraThinMaterial, in: Capsule()) }
    }
}
