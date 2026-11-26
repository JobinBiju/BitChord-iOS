import SwiftUI

struct MusicReplayLibraryCards: View {
    @EnvironmentObject private var store: MusicStore
    @ViewState private var summary = ReplaySummary(period: .all, label: "All time")
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { open(nil) } label: {
                HStack { Text("Replay").font(.title2.bold()); Image(systemName: "chevron.right").font(.headline); Spacer() }
            }.buttonStyle(.plain).accessibilityIdentifier("replay-open")
            if summary.isEmpty {
                Button { open(nil) } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "chart.bar.fill").font(.title2).foregroundStyle(Color.bitChord)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Your music, in numbers").font(.headline)
                            Text("Listen to music to discover your top songs, artists and albums.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(18).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
            } else { ReplayCards(summary: summary, holder: store.musicSession.current?.name ?? "Your Replay", onSelect: open) }
        }
        .task(id: store.replayRevision) {
            let history = store.replayHistory
            let updated = await Task.detached(priority: .userInitiated) { history.summary(.all) }.value
            if !Task.isCancelled { summary = updated }
        }
    }
    private func open(_ chart: ReplayChart?) { store.replayLanding = chart; store.showsReplay = true }
}

private struct ReplayCards: View {
    let summary: ReplaySummary
    let holder: String
    let onSelect: (ReplayChart?) -> Void
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                card("Minutes listened", value: summary.minutes.formatted(), detail: "\(summary.plays.formatted()) plays · \(summary.label)", artwork: summary.songs.first?.artworkURL, chart: nil)
                if let row = summary.songs.first { card("Top song", value: row.title, detail: row.subtitle, artwork: row.artworkURL, chart: .songs) }
                if let row = summary.artists.first { card("Top artist", value: row.title, detail: ReplaySummary.time(row.milliseconds), artwork: row.artworkURL, chart: .artists) }
                if let row = summary.albums.first { card("Top album", value: row.title, detail: row.subtitle, artwork: row.artworkURL, chart: .albums) }
            }.padding(.vertical, 3)
        }.scrollIndicators(.hidden)
    }
    private func card(_ label: String, value: String, detail: String, artwork: String?, chart: ReplayChart?) -> some View {
        Button { onSelect(chart) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack { BitChordMark().frame(width: 25, height: 22); Text("REPLAY").font(.caption.bold()).tracking(2); Spacer() }
                Spacer(minLength: 5)
                Text(label.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                Text(value).font(.system(size: 28, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
                Text(detail).font(.caption).lineLimit(1).foregroundStyle(.white.opacity(0.8))
                Spacer(minLength: 5)
                HStack {
                    Text(holder).lineLimit(1)
                    Spacer(minLength: 8)
                    if let since = summary.since { Text(since).monospacedDigit() }
                }.font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.65))
            }.padding(20).frame(width: 260, height: 214).foregroundStyle(.white)
                .background {
                    GeometryReader { geometry in
                        ZStack {
                            LinearGradient(colors: [.purple.opacity(0.8), .indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                            if artwork != nil { MusicArtwork(url: artwork).blur(radius: 25).opacity(0.45) }
                            LinearGradient(colors: [.black.opacity(0.12), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                        }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 19))
                .overlay(RoundedRectangle(cornerRadius: 19).stroke(.white.opacity(0.12), lineWidth: 1))
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }
}

struct MusicReplayView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var period = ReplayPeriod.all
    @ViewState private var summary = ReplaySummary(period: .all, label: "All time")
    @ViewState private var loaded = false
    @ViewState private var landed = false
    @ViewState private var path: [MusicItem] = []
    @ViewState private var unavailable = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        Picker("Replay period", selection: $period) {
                            ForEach(ReplayPeriod.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).accessibilityIdentifier("replay-period")
                        if !loaded { ProgressView("Loading Replay…").frame(maxWidth: .infinity).padding(40) }
                        else if summary.isEmpty {
                            EmptyMessage(symbol: "chart.bar.fill", title: "Your Replay starts here", detail: "Music you listen to in BitChord will appear here. Try another period or restore your listening history from a backup.")
                                .accessibilityIdentifier("replay-empty")
                        } else {
                            Text(summary.label).font(.title.bold())
                            ReplayCards(summary: summary, holder: store.musicSession.current?.name ?? "Your Replay") { chart in
                                if let chart { withAnimation { proxy.scrollTo(chart, anchor: .top) } }
                            }
                            if summary.usesLegacyWeeklyTotals {
                                Text("Older history without daily details uses whole-month totals in this weekly view.").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(ReplayChart.allCases) { chart in
                                if !summary.entries(chart).isEmpty { ranking(chart).id(chart) }
                            }
                            habits
                            ShareLink(item: summary.shareText) { Label("Share my Replay", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 8) }
                                .buttonStyle(.bordered).accessibilityIdentifier("replay-share")
                        }
                    }.padding(22).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity)
                }
                .task(id: "\(period.rawValue):\(store.replayRevision)") {
                    let history = store.replayHistory, selected = period
                    let updated = await Task.detached(priority: .userInitiated) { history.summary(selected) }.value
                    guard !Task.isCancelled else { return }
                    summary = updated; loaded = true
                    if !landed {
                        landed = true
                        if let chart = store.replayLanding { await Task.yield(); proxy.scrollTo(chart, anchor: .top) }
                    }
                }
            }
            .navigationTitle("Replay")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: MusicItem.self) { item in ReplayBrowsePage(item: item, api: store.music.api).environmentObject(store) }
            .alert("This song is on another device", isPresented: $unavailable) { Button("OK", role: .cancel) { } }
                message: { Text("Import the audio file on this device to play it from Replay.") }
        }.background(Color.paper).tint(Color.bitChord)
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 860, minHeight: 650, idealHeight: 800)
        #endif
    }

    private func ranking(_ chart: ReplayChart) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(chart.rawValue).font(.title2.bold())
            ForEach(Array(summary.entries(chart).prefix(5).enumerated()), id: \.element.id) { index, row in
                Button { open(row, chart: chart) } label: {
                    HStack(spacing: 12) {
                        Text("\(index + 1)").font(.headline).foregroundStyle(.secondary).frame(width: 20)
                        MusicArtwork(url: row.artworkURL, symbol: chart == .artists ? "person.fill" : "music.note")
                            .frame(width: 50, height: 50).clipShape(RoundedRectangle(cornerRadius: chart == .artists ? 25 : 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title).font(.headline).lineLimit(2)
                            if !row.subtitle.isEmpty { Text(row.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(ReplaySummary.time(row.milliseconds)).font(.subheadline.monospacedDigit())
                            Text(row.plays == 1 ? "1 play" : "\(row.plays.formatted()) plays").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 7).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("replay-\(chart.id)-\(index)")
                if index < min(4, summary.entries(chart).count - 1) { Divider().padding(.leading, 82) }
            }
        }
    }
    private func open(_ row: ReplayEntry, chart: ReplayChart) {
        if chart == .songs {
            if let track = store.playableReplayTrack(row) {
                store.play(track, among: summary.songs.compactMap { store.playableReplayTrack($0) })
            } else { unavailable = true }
        } else {
            path.append(MusicItem(id: "replay:\(chart.id):\(row.id)", title: row.title, subtitle: row.subtitle, artworkURL: row.artworkURL, browseID: row.browseID, kind: chart == .artists ? "Artist" : "Album"))
        }
    }
    private var habits: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your listening shape").font(.title2.bold())
            HStack(spacing: 12) {
                stat("Songs", summary.songs.count); stat("Artists", summary.artists.count); stat("Albums", summary.albums.count)
            }
            if let hour = summary.peakHour {
                Text("You listen most around \(hourLabel(hour)).").font(.subheadline).foregroundStyle(.secondary)
            }
            if let day = summary.busiestDay {
                Text("Your biggest day was \(day.date), with \(ReplaySummary.time(day.milliseconds)) of music.").font(.subheadline).foregroundStyle(.secondary)
            }
        }.accessibilityIdentifier("replay-habits")
    }
    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 5) { Text(value.formatted()).font(.title2.bold()); Text(title).font(.caption).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity).padding(.vertical, 15).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
    private func hourLabel(_ hour: Int) -> String {
        if hour == 0 { return "midnight" }; if hour == 12 { return "midday" }
        return "\(hour % 12) \(hour < 12 ? "am" : "pm")"
    }
}

/// Browsing stays on Replay's navigation stack, so Back retains its period and
/// scroll position. Missing IDs present catalog search results to choose from.
private struct ReplayBrowsePage: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    let item: MusicItem
    let api: YouTubeMusicClient
    @ViewState private var page: MusicPage?
    @ViewState private var failure: String?
    @ViewState private var loading = false
    @ViewState private var preparing = false
    private var shareURL: URL? { MusicCollectionLink.url(for: item, page: page) }
    var body: some View {
        MusicCollectionDetail(title: page?.title.isEmpty == false ? page!.title : item.title,
            subtitle: page?.creator ?? page?.subtitle ?? item.subtitle, kind: item.kind,
            description: page?.description ?? "", showsNavigation: false,
            showsHeader: item.browseID != nil && page != nil, canPlay: !(page?.tracks.isEmpty ?? true), preparing: preparing,
            back: { dismiss() }, play: { shuffle in
                withTracks { tracks in store.play(shuffle ? tracks.shuffled() : tracks, at: 0) }
            }, download: { withTracks { store.download($0) } }) {
                if FixtureCatalog.enabled { Artwork(index: 1) }
                else { MusicArtwork(url: page?.artworkURL ?? item.artworkURL, symbol: item.kind == "Artist" ? "person.fill" : "music.note.list") }
            } actions: { EmptyView() } contents: {
                if let page {
                    if item.browseID == nil { Text("Choose a matching \(item.kind.lowercased())").font(.headline) }
                    rows(page.items, tracks: page.tracks)
                    ForEach(page.shelves) { shelf in
                        Text(shelf.title).font(.title2.bold())
                        rows(shelf.items, tracks: shelf.items.compactMap(\.track))
                    }
                    if page.items.isEmpty && page.shelves.isEmpty && !loading { Text("No matching music found.").foregroundStyle(.secondary) }
                    if page.continuation != nil { Button("Load more") { Task { await load(more: true) } }.disabled(loading) }
                }
                if loading { ProgressView().frame(maxWidth: .infinity) }
                if let failure { CatalogErrorView(message: failure) { Task { await load(more: page != nil) } } }
            }
            .navigationTitle(item.browseID == nil ? item.title : "")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if let shareURL { ShareLink(item: shareURL) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share \(item.kind.lowercased())") }
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            #endif
            .preferredColorScheme(.dark)
            .task { await load() }
    }
    private func rows(_ items: [MusicItem], tracks: [Track]) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(.white.opacity(0.16)).frame(height: 0.5)
            ForEach(Array(items.enumerated()), id: \.offset) { index, row in
                if let track = row.track {
                    Button { store.play(tracks, at: items.prefix(index).compactMap(\.track).count) } label: { label(row) }.buttonStyle(.plain)
                        .accessibilityLabel("Play \(track.title)")
                } else if row.browseID != nil {
                    NavigationLink(value: row) { label(row) }.buttonStyle(.plain)
                }
            }
        }
    }
    private func label(_ row: MusicItem) -> some View {
        HStack(spacing: 12) {
            MusicArtwork(url: row.artworkURL).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) { Text(row.title).font(.body).lineLimit(1); Text(row.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: row.track == nil ? "chevron.right" : "play.fill").font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 5).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.16)).frame(height: 0.5).padding(.leading, 60) }
    }
    private func withTracks(_ action: @escaping ([Track]) -> Void) {
        guard let page, !preparing else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let tracks = page.continuation != nil && item.browseID != nil ? try await store.music.allDetailTracks(for: item) : page.tracks
                try Task.checkCancellation()
                action(tracks)
            } catch { failure = error.localizedDescription }
        }
    }
    private func load(more: Bool = false) async {
        guard !loading else { return }
        loading = true; failure = nil; defer { loading = false }
        do {
            let token = more ? page?.continuation : nil
            let response: MusicPage
            if let id = item.browseID { response = try await api.browse(id, params: item.params, continuation: token) }
            else { response = try await api.search([item.title, item.subtitle].filter { !$0.isEmpty }.joined(separator: " "), filter: item.kind == "Artist" ? .artists : .albums, continuation: token) }
            try Task.checkCancellation()
            if more { page?.items += response.items; page?.shelves += response.shelves; page?.continuation = response.continuation }
            else { page = response }
        } catch is CancellationError { }
        catch { failure = error.localizedDescription }
    }
}
