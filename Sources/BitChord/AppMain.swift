import SwiftUI
#if os(macOS)
import AppKit
#endif

@MainActor enum AppEnvironment {
    // CarPlay can launch before the phone window. Both scenes must own the same player.
    static let sharedStore = makeStore(isolated: CommandLine.arguments.contains("--ui-screenshots"))

    static func makeStore(isolated: Bool = false) -> MusicStore {
        let directory: URL
        if isolated || CommandLine.arguments.contains("--ui-screenshots") || FixtureCatalog.enabled {
            // A test may reuse its own isolated library across app relaunches.
            let session = ProcessInfo.processInfo.environment["BITCHORD_UI_TEST_SESSION"].flatMap(UUID.init(uuidString:))
            let identifier = session?.uuidString ?? String(ProcessInfo.processInfo.processIdentifier)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord-check-\(identifier)")
        } else if let override = ProcessInfo.processInfo.environment["BITCHORD_DATA_DIR"] {
            directory = URL(fileURLWithPath: override)
        } else {
            directory = LibraryStorage.defaultDirectory()
        }
        let resources = Bundle.main.resourceURL!
        let args = CommandLine.arguments
        let fixtureDirectory = args.firstIndex(of: "--fixture-catalog").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
            ?? resources.appendingPathComponent("Fixtures/BitChord")
        // Isolated UI fixtures can mute their own player without changing the
        // device's volume. Normal playback always uses the iOS system control.
        let store = MusicStore(storage: LibraryStorage(directory: directory), resources: resources,
            http: FixtureCatalog.enabled ? FixtureCatalog.http(directory: fixtureDirectory) : .live(),
            usesSystemVolume: !args.contains("--ui-screenshots") || args.contains("--ui-system-volume"))
        if args.contains("--ui-screenshots") && store.snapshot.imported.isEmpty {
            var tracks = DemoCatalog.tracks
            if args.contains("--ui-long-title") { tracks[0].title = "A Long Song Title That Still Fits Inside the Full Screen Player" }
            if args.contains("--ui-normalization") {
                tracks[0].videoID = "fixture-loudness"
                store.snapshot.loudnessByVideoID = ["fixture-loudness": 6]
                store.autoplayEnabled = false
            }
            store.snapshot.imported = tracks
            store.queue.start(tracks)
            store.volume = 0
            store.persist()
        }
        if args.contains("--fixture-catalog"), store.queue.current == nil,
           let data = try? Data(contentsOf: fixtureDirectory.appendingPathComponent("innertube/search-songs.json")),
           let root = try? YouTubeMusicParser.decode(data) {
            store.queue.start(YouTubeMusicParser.page(root).tracks)
        }
        if args.contains("--ui-screenshots"), args.contains("--ui-replay"), store.replayHistory.isEmpty {
            var history = ReplayHistory()
            let calendar = ReplayHistory.calendar(), now = Date()
            for (index, track) in DemoCatalog.tracks.enumerated() {
                history.record(track, sample: .init(milliseconds: Int64((8 - index) * 180_000), countsAsPlay: true), at: now, calendar: calendar)
            }
            if let data = try? Data(contentsOf: fixtureDirectory.appendingPathComponent("innertube/next-radio.json")),
               let root = try? YouTubeMusicParser.decode(data), let track = YouTubeMusicParser.page(root).tracks.first {
                history.record(track, sample: .init(milliseconds: 600_000, countsAsPlay: true), at: now, calendar: calendar)
            }
            history.record(DemoCatalog.tracks[0], sample: .init(milliseconds: 600_000, countsAsPlay: true), at: calendar.date(byAdding: .year, value: -1, to: now)!, calendar: calendar)
            var backup = store.makeBackup(); backup.listening = history.buckets
            do { try store.restoreBackup(backup) } catch { store.message = "Replay fixture could not load: \(error.localizedDescription)" }
        }
        if args.contains("--ui-screenshots"), args.contains("--ui-navigation") {
            Task { @MainActor in
                await store.music.start()
                store.collection = MusicCollection.curated[0]
                await store.music.open(MusicItem(id: "album", title: "OK Computer", subtitle: "Radiohead", browseID: "MPREfixture", kind: "Album"))
                await store.music.open(MusicItem(id: "artist", title: "Radiohead", subtitle: "", browseID: "UCfixture", kind: "Artist"))
            }
        }
        if args.contains("--ui-screenshots"), args.contains("--ui-collection-style") {
            Task { @MainActor in
                await store.music.start()
                let tracks = [DemoCatalog.tracks[0], DemoCatalog.tracks[1], DemoCatalog.tracks[0]]
                let playlist = SavedPlaylist(name: "Saved for later", trackIDs: tracks.map(\.id))
                store.snapshot.playlists = [playlist]
                store.collection = MusicCollection(id: playlist.id.uuidString, title: playlist.name, subtitle: "Your playlist · 3 songs", artwork: 0, trackIDs: playlist.trackIDs)
                await store.music.open(MusicItem(id: "album", title: "OK Computer", subtitle: "Radiohead", browseID: "MPREfixture", kind: "Album"))
                store.music.detail?.title = "An album with a long title that stays readable on every screen"
            }
        }
        if args.contains("--ui-screenshots"), args.contains("--ui-search") {
            // Exercise catalog selection and recommendation queues using local
            // fixture audio, independently of stream signing or connectivity.
            do {
                let downloads = directory.appendingPathComponent("downloads")
                try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                let audio = downloads.appendingPathComponent("ui-search.wav")
                if !FileManager.default.fileExists(atPath: audio.path) {
                    try FileManager.default.copyItem(at: resources.appendingPathComponent("Audio/first-light.wav"), to: audio)
                }
                var seen = Set<String>()
                store.snapshot.downloads = try ["search-all", "search-suggestions", "next-radio"].flatMap { name in
                    let root = try YouTubeMusicParser.decode(Data(contentsOf: fixtureDirectory.appendingPathComponent("innertube/\(name).json")))
                    return YouTubeMusicParser.page(root).tracks.filter { seen.insert($0.id).inserted }.map { track in
                        var track = track; track.file = "downloads/ui-search.wav"; return track
                    }
                }
            } catch { store.message = "Search fixture could not load: \(error.localizedDescription)" }
        }
        if args.contains("--ui-screenshots"), args.contains("--ui-playlist") {
            Task { @MainActor in
                await store.music.start()
                let tracks = DemoCatalog.tracks + [DemoCatalog.tracks[0]]
                store.music.detailItem = MusicItem(id: "ui-playlist", title: "Coffee Shop Indie", subtitle: "BitChord Sessions", browseID: "VLui-playlist", kind: "Playlist")
                store.music.detail = MusicPage(title: "Coffee Shop Indie", subtitle: "Playlist • 9 songs",
                    description: "A quiet corner, a warm cup, and songs to spend the morning with. Unhurried melodies and familiar favorites for a slower start to your day. Stay a little longer and find something new to love.",
                    items: tracks.map(MusicItem.song), editable: true, creator: "BitChord Sessions")
            }
        }
        return store
    }
}

#if os(macOS)
@main struct BitChordEntry {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = DesktopDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor final class DesktopDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var store: MusicStore?
    private func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = argument("--self-test") {
            Task {
                let passed = await CoreChecks.run(output: URL(fileURLWithPath: path), resources: Bundle.main.resourceURL!)
                exit(passed ? 0 : 1)
            }
            return
        }
        let screenshot = argument("--screenshot")
        let store = AppEnvironment.makeStore(isolated: screenshot != nil)
        self.store = store
        let screen = argument("--screen") ?? "home"
        if let tab = AppTab.allCases.first(where: { String(describing: $0) == screen }) { store.tab = tab }
        if let query = argument("--query") { store.query = query }
        let width = Double(argument("--width") ?? "1180") ?? 1180
        let height = Double(argument("--height") ?? "820") ?? 820
        let root: AnyView
        if screen == "youtube" { root = AnyView(MusicAccountView(sessions: store.musicSession).environmentObject(store)) }
        else if screen == "player" { root = AnyView(PlayerPage().environmentObject(store)) }
        else { root = AnyView(ContentView().environmentObject(store)) }
        let hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hostingView.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = FixtureCatalog.enabled ? "BitChord — Fixture preview" : "BitChord"
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Color.paper)
        window.contentView = hostingView
        window.minSize = NSSize(width: 360, height: 600)
        window.center()
        self.window = window
        configureMenu()
        if screenshot == nil {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderFront(nil)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let path = screenshot else { return }
                do {
                    let url = URL(fileURLWithPath: path)
                    try self.savePicture(hostingView, to: url)
                    self.window?.orderOut(nil)
                    NSApp.terminate(nil)
                } catch { fputs("Screenshot failed: \(error)\n", stderr); exit(1) }
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { store?.persist() }
    private func savePicture(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
        print("Saved screenshot: \(url.path)")
    }
    private func configureMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit BitChord", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem)
        let fileItem = NSMenuItem(); let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Import Music…", action: #selector(importMusic), keyEquivalent: "o")
        fileItem.submenu = fileMenu; menu.addItem(fileItem)
        let editItem = NSMenuItem(); let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu; menu.addItem(editItem)
        NSApp.mainMenu = menu
    }
    @objc private func showAbout() { store?.showsSettings = true }
    @objc private func importMusic() { store?.showsImporter = true }
}
#else
@main struct BitChordApp: App {
    @UIApplicationDelegateAdaptor(BitChordApplicationDelegate.self) private var delegate
    @StateObject private var store = AppEnvironment.sharedStore
    var body: some Scene { WindowGroup { ContentView().environmentObject(store) } }
}
#endif
