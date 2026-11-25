import SwiftUI

struct MusicMixesPage: View {
    @EnvironmentObject private var store: MusicStore
    @ObservedObject var music: YouTubeMusicStore
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            MusicSignInBanner(sessions: store.musicSession)
            if store.musicSession.connected {
                if music.mixesLoading { CatalogLoadingView() }
                if let error = music.mixesError { CatalogErrorView(message: error) { Task { await music.loadMixes(force: true) } } }
                let items = music.mixes.items.filter { $0.browseID != nil }
                let stations = items.filter { !$0.title.hasPrefix("My Mix") && !isMood($0.title) }
                let yours = items.filter { $0.title.hasPrefix("My Mix") }
                let moods = Dictionary(grouping: items.filter { isMood($0.title) }) { $0.title.components(separatedBy: " Mix").first ?? $0.title }
                if !stations.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 200), spacing: 18, alignment: .top)], alignment: .leading, spacing: 22) {
                        ForEach(stations) { MusicItemCard(item: $0, width: nil) }
                    }
                }
                if !yours.isEmpty { MusicShelfView(shelf: .init(id: "my-mixes", title: "Your stations", items: yours)) }
                ForEach(moods.keys.sorted(), id: \.self) { mood in MusicShelfView(shelf: .init(id: mood, title: mood, items: moods[mood] ?? [])) }
                if !music.mixesLoading && music.mixesError == nil && items.isEmpty {
                    EmptyMessage(symbol: "dot.radiowaves.left.and.right", title: "Your mixes will appear here", detail: "Listen to music on this account to build your personalized stations.")
                }
            }
        }.task(id: store.musicSession.selectedID) { await music.start(); await music.loadMixes() }
    }
    private func isMood(_ title: String) -> Bool {
        ["Chill", "Focus", "Energy", "Workout", "Sleep", "Romance", "Party", "Feel Good", "Commute"].contains { title.hasPrefix($0) }
    }
}
