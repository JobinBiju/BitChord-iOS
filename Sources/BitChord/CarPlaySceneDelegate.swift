#if os(iOS)
import CarPlay
import Combine
import SwiftUI
import UIKit

@MainActor final class BitChordApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Returning session.configuration reuses SwiftUI's own delegate wrapper
        // and recursively forwards responds(to:) on a physical iPhone.
        guard session.role == .carTemplateApplication else {
            return UISceneConfiguration(name: nil, sessionRole: session.role)
        }
        let configuration = UISceneConfiguration(name: "CarPlay", sessionRole: session.role)
        configuration.sceneClass = CPTemplateApplicationScene.self
        configuration.delegateClass = CarPlaySceneDelegate.self
        return configuration
    }
}

/// Uses only Apple's audio templates. Catalog links that require opening YouTube
/// on the phone are deliberately absent from the car's playable library.
@MainActor final class CarPlaySceneDelegate: NSObject, CPTemplateApplicationSceneDelegate, CPNowPlayingTemplateObserver {
    private enum Source {
        case songs, favorites, playlists, collections, playlist(UUID), collection(String), queue
    }
    private let store = AppEnvironment.sharedStore
    private var controller: CPInterfaceController?
    private var subscriptions = Set<AnyCancellable>()
    private var roots: [(CPListTemplate, Source)] = []
    private var details: [(CPListTemplate, Source)] = []

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        controller = interfaceController
        roots = [
            (makeList("Songs", symbol: "music.note", empty: "Import music in BitChord on your iPhone."), .songs),
            (makeList("Favorites", symbol: "heart.fill", empty: "Favorite a song on your iPhone or in Now Playing."), .favorites),
            (makeList("Playlists", symbol: "music.note.list", empty: "Save your queue as a playlist on your iPhone."), .playlists),
            (makeList("Sessions", symbol: "square.stack.fill", empty: "No sessions available."), .collections)
        ]
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.add(self)
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.upNextTitle = "Queue"
        nowPlaying.isAlbumArtistButtonEnabled = false
        refresh()
        interfaceController.setRootTemplate(CPTabBarTemplate(templates: roots.map(\.0)), animated: false, completion: nil)

        // Observe durable changes, not the 4 Hz playback clock. Scheduling on the
        // main run loop also lets @Published finish writing before we read state.
        Publishers.MergeMany([
            store.$snapshot.map { _ in () }.eraseToAnyPublisher(),
            store.$queue.map { _ in () }.eraseToAnyPublisher(),
            store.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            store.$shuffleEnabled.map { _ in () }.eraseToAnyPublisher()
        ])
        .throttle(for: .milliseconds(150), scheduler: RunLoop.main, latest: true)
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.refresh() }
        .store(in: &subscriptions)

        store.$message.dropFirst().compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] message in self?.showError(message) }
            .store(in: &subscriptions)
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        CPNowPlayingTemplate.shared.remove(self)
        subscriptions.removeAll()
        roots.removeAll()
        details.removeAll()
        controller = nil
        // The shared player survives. AVAudioSession's route-change handler
        // pauses if the car's output actually becomes unavailable.
    }

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor [weak self] in self?.showList("Queue", source: .queue) }
    }

    private func makeList(_ title: String, symbol: String? = nil, empty: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = symbol.flatMap { UIImage(systemName: $0) }
        template.emptyViewTitleVariants = ["No \(title.lowercased()) yet"]
        template.emptyViewSubtitleVariants = [empty]
        return template
    }

    private func playable(_ tracks: [Track]) -> [Track] {
        tracks.filter { track in
            !track.isYouTube && store.mediaURL(for: track).map { FileManager.default.fileExists(atPath: $0.path) } == true
        }
    }

    private func refresh() {
        guard let controller else { return }
        details.removeAll { detail in !controller.templates.contains(where: { $0 === detail.0 }) }
        for (template, source) in roots + details { update(template, source: source) }
        let favorite = CPNowPlayingImageButton(image: UIImage(systemName: "heart")!) { [weak self] _ in
            guard let self else { return }
            self.store.toggleFavorite(self.store.current)
        }
        favorite.isSelected = store.favorite(store.current)
        let shuffle = CPNowPlayingShuffleButton { [weak self] _ in self?.store.toggleShuffle() }
        let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in
            guard let self else { return }
            self.store.queue.repeatMode = self.store.queue.repeatMode.next
        }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([favorite, shuffle, repeatButton])
        CPNowPlayingTemplate.shared.isUpNextButtonEnabled = !store.queue.entries.isEmpty
    }

    private func update(_ template: CPListTemplate, source: Source) {
        template.trailingNavigationBarButtons = store.player.currentItem == nil ? [] : [
            CPBarButton(title: "Now Playing") { [weak self] _ in self?.showNowPlaying() }
        ]
        let items: [CPListItem]
        switch source {
        case .songs: items = songItems(playable(store.tracks))
        case .favorites: items = songItems(playable(store.favorites))
        case .playlist(let id):
            let ids = store.snapshot.playlists.first(where: { $0.id == id })?.trackIDs ?? []
            items = songItems(playable(ids.compactMap { id in store.tracks.first { $0.id == id } }))
        case .collection(let id):
            let collection = MusicCollection.curated.first { $0.id == id }
            items = songItems(playable(collection.map { store.tracks(in: $0) } ?? []))
        case .playlists:
            items = store.snapshot.playlists.prefix(CPListTemplate.maximumItemCount).map { playlist in
                let ids = playlist.trackIDs
                let count = playable(ids.compactMap { id in store.tracks.first { $0.id == id } }).count
                return folder(playlist.name, detail: "\(count) songs", source: .playlist(playlist.id))
            }
        case .collections:
            items = MusicCollection.curated.map { folder($0.title, detail: $0.subtitle, source: .collection($0.id)) }
        case .queue:
            items = store.queue.entries.dropFirst(store.queue.index).prefix(CPListTemplate.maximumItemCount).map { entry in
                let item = songItem(entry.track)
                item.isPlaying = store.queue.entries[store.queue.index].id == entry.id && store.isPlaying
                item.handler = { [weak self] _, completion in
                    defer { completion() }
                    guard let self, self.store.queue.entries.contains(where: { $0.id == entry.id }) else { return }
                    self.store.selectQueue(entry)
                    self.showNowPlaying()
                }
                return item
            }
        }
        template.updateSections(items.isEmpty ? [] : [CPListSection(items: items)])
    }

    private func songItems(_ songs: [Track]) -> [CPListItem] {
        songs.prefix(CPListTemplate.maximumItemCount).enumerated().map { index, track in
            let item = songItem(track)
            item.handler = { [weak self] _, completion in
                defer { completion() }
                guard let self else { return }
                self.store.play(songs, at: index)
                self.showNowPlaying()
            }
            return item
        }
    }

    private func songItem(_ track: Track) -> CPListItem {
        let item = CPListItem(text: track.title, detailText: track.artist,
                              image: PlaybackArtwork.image(index: track.artwork, size: 64))
        item.isPlaying = store.current.id == track.id && store.isPlaying
        item.isEnabled = !playable([track]).isEmpty
        return item
    }

    private func folder(_ title: String, detail: String, source: Source) -> CPListItem {
        let item = CPListItem(text: title, detailText: detail)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            defer { completion() }
            self?.showList(title, source: source)
        }
        return item
    }

    private func showList(_ title: String, source: Source) {
        guard let controller else { return }
        let template = makeList(title, empty: "Add songs in BitChord on your iPhone.")
        update(template, source: source)
        details.append((template, source))
        controller.pushTemplate(template, animated: true, completion: nil)
    }

    private func showNowPlaying() {
        guard let controller else { return }
        let template = CPNowPlayingTemplate.shared
        guard controller.topTemplate !== template else { return }
        if controller.templates.contains(where: { $0 === template }) {
            controller.pop(to: template, animated: true, completion: nil)
        } else {
            controller.pushTemplate(template, animated: true, completion: nil)
        }
    }

    private func showError(_ message: String) {
        guard let controller, controller.presentedTemplate == nil else { return }
        let dismiss = CPAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.store.message = nil
            self?.controller?.dismissTemplate(animated: true, completion: nil)
        }
        controller.presentTemplate(CPAlertTemplate(titleVariants: [message], actions: [dismiss]), animated: true, completion: nil)
    }
}

@MainActor enum PlaybackArtwork {
    private static var cache: [String: UIImage] = [:]
    static func image(index: Int, size: CGFloat = 256) -> UIImage? {
        let key = "\(index % 8)-\(size)"
        if let cached = cache[key] { return cached }
        let renderer = ImageRenderer(content: Artwork(index: index).frame(width: size, height: size))
        renderer.scale = 1
        guard let image = renderer.uiImage else { return nil }
        cache[key] = image
        return image
    }
}
#endif
