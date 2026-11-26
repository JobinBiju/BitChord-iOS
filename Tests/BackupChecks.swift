import Foundation

@MainActor enum BackupChecks {
    static func run() async -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) { results.append(.init(step: name, passed: passed, detail: detail)) }
        func encoded(_ snapshot: LibrarySnapshot) throws -> Data { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return try e.encode(snapshot) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bitchord-backup-checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Shape and preference types from Backup.kt/AppSettings.kt, with
            // synthetic values (including an integer beyond Double precision).
            let android = Data(#"""
            {
              "app":"bitchord", "version":1, "versionName":"1.10", "exportedAt":"2026-11-01T12:00:00Z",
              "settings": {
                "theme_mode":{"type":"string","value":"LIGHT"},
                "playback_speed":{"type":"float","value":"1.25"},
                "crossfade_seconds":{"type":"int","value":"7"},
                "autoplay":{"type":"bool","value":"false"},
                "repeat_mode":{"type":"int","value":"1"},
                "shuffle_enabled":{"type":"bool","value":"true"},
                "audio_quality_wifi":{"type":"string","value":"LOSSLESS"},
                "audio_quality_cellular":{"type":"string","value":"LOW"},
                "audio_quality_download":{"type":"string","value":"STANDARD"},
                "wifi_only_downloads":{"type":"bool","value":"false"},
                "equalizer_enabled":{"type":"bool","value":"true"},
                "equalizer_mode":{"type":"string","value":"MANUAL"},
                "equalizer_bands":{"type":"string","value":"6,4,1.5,0,0,0,0"},
                "equalizer_balance":{"type":"float","value":"-0.25"},
                "loudness_normalization":{"type":"bool","value":"false"},
                "pinned_playlists":{"type":"stringSet","values":["PL-synthetic-one","PL-synthetic-two"]},
                "future_preference":{"type":"long","value":"9007199254740993"},
                "lastfm_session_key":{"type":"string","value":"synthetic-secret"},
                "downloaded_tracks":{"type":"string","value":"synthetic-device-file"}
              },
              "listening":[{"version":1,"month":"2026-10","tracks":[{"id":"synthetic-song","title":"Track","ms":9007199254740993,"plays":3,"days":{"2026-10-15":{"ms":5000,"plays":1}}}],"artists":[],"albums":[],"hours":[1,2,3],"days":{"15":5000},"future_counter":42}]
            }
            """#.utf8)
            let imported = try BitChordBackup.decode(android)
            let mapped = imported.restoring(into: LibrarySnapshot())
            check("Android backup preference mapping", mapped.appearance == "Light" && mapped.playbackRate == 1.25 && mapped.crossfadeSeconds == 7 && mapped.autoplayEnabled == false && mapped.queueRepeat == .one && mapped.queueShuffle == true,
                  "Typed Android playback, appearance and queue preferences map to Apple settings")
            check("Android backup equalizer mapping", mapped.equalizer?.enabled == true && mapped.equalizer?.mode == .manual && mapped.equalizer?.bands == [6,4,1.5,0,0,0,0] && mapped.equalizer?.balance == -0.25 && mapped.loudness?.enabled == false,
                  "Original seven-band comma-separated curves, balance and normalization retain their meanings")
            let exported = try BitChordBackup.decode(BitChordBackup.export(mapped).encoded())
            check("backup retains unported preferences and Replay", exported.listening == imported.listening && exported.settings["future_preference"] == imported.settings["future_preference"] && exported.settings["pinned_playlists"] == imported.settings["pinned_playlists"],
                  "Unknown preferences, string sets, future fields and exact 64-bit listening counters survive import/export")
            check("backup preserves Android connection quality", exported.settings["audio_quality_wifi"]?.text == "LOSSLESS" && exported.settings["audio_quality_cellular"]?.text == "LOW",
                  "Distinct Android Wi-Fi and cellular choices survive export, including the source preference")
            let preferences = mapped.streamingPreferences
            check("connection quality uses the metered preference",
                  preferences.bitrate(metered: false) == 320_000 && preferences.bitrate(metered: true) == 64_000,
                  "A metered network selects cellular quality while Wi-Fi and Ethernet use the other preference")
            check("download preferences round trip independently of streaming",
                  mapped.downloadQuality == .standard && mapped.wifiOnlyDownloads == false &&
                  exported.settings["audio_quality_download"]?.text == "STANDARD" &&
                  exported.settings["wifi_only_downloads"]?.boolean == false,
                  "The backup retains download quality and network policy in their own settings")
            let encodedBackup = String(decoding: try exported.encoded(), as: UTF8.self)
            check("backup excludes credentials and device records", imported.settings["lastfm_session_key"] == nil && imported.settings["downloaded_tracks"] == nil && !encodedBackup.contains("synthetic-secret") && !encodedBackup.contains("synthetic-device-file"),
                  "Source credential and device-local exclusions are enforced on import and export")

            var native = mapped
            native.volume = 0.35; native.searchHistory = ["ഹൃദയം", "Music, with \"quotes\""]
            native.appearance = "System"; native.streamingQualityWiFi = .normal
            let nativeFile = try BitChordBackup.decode(BitChordBackup.export(native).encoded())
            let nativeRestored = nativeFile.restoring(into: LibrarySnapshot())
            check("Apple backup query and volume roundtrip", nativeRestored.searchHistory == native.searchHistory && nativeRestored.volume == native.volume && nativeRestored.appearance == "System" && nativeRestored.audioQuality == 128_000,
                  "Apple-only query history and app volume roundtrip without conflating Android entity history")
            check("changing Wi-Fi quality preserves cellular quality",
                  nativeFile.settings["audio_quality_wifi"]?.text == "MEDIUM" && nativeFile.settings["audio_quality_cellular"]?.text == "LOW" &&
                  nativeRestored.streamingPreferences == .init(wifi: .normal, cellular: .low),
                  "The two native preferences round trip independently")
            let oldNative = LibrarySnapshot(audioQuality: 128_000).streamingPreferences
            check("legacy single quality migrates to both connections",
                  oldNative == .init(wifi: .normal, cellular: .normal),
                  "An existing Apple library keeps its selected quality on both networks")

            var wrongTypes = imported
            wrongTypes.settings["autoplay"] = .string("false")
            wrongTypes.settings["playback_speed"] = .init(type: "float", value: "NaN")
            wrongTypes.settings["crossfade_seconds"] = .init(type: "int", value: "9999999999999999999")
            let defaulted = wrongTypes.restoring(into: native)
            check("backup preferences respect their declared types", defaulted.autoplayEnabled == true && defaulted.playbackRate == 1 && defaulted.crossfadeSeconds == 0,
                  "Invalid typed values reset to defaults rather than coercing strings or nonfinite/out-of-range numbers")

            let storage = LibraryStorage(directory: directory.appendingPathComponent("library"))
            var local = native
            local.imported = [DemoCatalog.tracks[0]]
            local.downloads = [DemoCatalog.tracks[1]]
            local.pendingDownloads = [DemoCatalog.tracks[2]]
            local.downloadErrors = [DemoCatalog.tracks[2].id:"offline"]
            local.favorites = [DemoCatalog.tracks[0].id]
            local.playlists = [.init(name: "Keep me", trackIDs: [DemoCatalog.tracks[0].id])]
            local.queueTracks = [DemoCatalog.tracks[0],DemoCatalog.tracks[1],DemoCatalog.tracks[0]]
            local.queueIndex = 2; local.queuePosition = 14; local.queueDuration = 36
            // Avoid starting queued downloads in this isolated restore check.
            var initial = local; initial.pendingDownloads = []
            try storage.save(initial)
            let http = YouTubeHTTP { _ in throw URLError(.notConnectedToInternet) }
            let store = MusicStore(storage: storage, resources: directory, http: http, systemIntegration: false)
            store.snapshot.pendingDownloads = local.pendingDownloads
            let occurrences = store.queue.entries.map(\.id)
            let libraryBefore = store.snapshot
            try store.restoreBackup(imported)
            check("restore preserves local library and queue", store.snapshot.imported == libraryBefore.imported && store.snapshot.downloads == libraryBefore.downloads && store.snapshot.pendingDownloads == libraryBefore.pendingDownloads && store.snapshot.downloadErrors == libraryBefore.downloadErrors && store.snapshot.favorites == libraryBefore.favorites && store.snapshot.playlists.map(\.id) == libraryBefore.playlists.map(\.id) && store.queue.entries.map(\.id) == occurrences && store.position == 14 && store.queue.index == 2,
                  "Settings restore preserves imported/downloaded files, pending jobs, favorites, playlists and duplicate queue occurrences")
            let saved = try storage.load()
            check("restore commits settings and history together", store.appearance == "Light" && store.equalizer == mapped.equalizer && saved.appearance == "Light" && saved.backupArchive?.listening == imported.listening && saved.queuePosition == 14,
                  "Live settings and the atomic on-disk snapshot agree after restore")
            let deck = store.player
            store.updateStreamingNetwork(metered: true)
            let onCellular = store.streamingBitrate
            store.updateStreamingNetwork(metered: false)
            check("changing connections updates stream choice without replacing playback",
                  onCellular == 64_000 && store.streamingBitrate == 320_000 && store.player === deck &&
                  store.position == 14 && store.queue.entries.map(\.id) == occurrences,
                  "The active quality follows the connection while the player and queue stay in place")
            let recorder = RequestRecorder()
            let simulated = YouTubeHTTP { request in
                await recorder.record(request)
                throw URLError(.notConnectedToInternet)
            }
            let downloadStorage = LibraryStorage(directory: directory.appendingPathComponent("DownloadPolicy"))
            let downloadStore = MusicStore(storage: downloadStorage, resources: directory, http: simulated, systemIntegration: false)
            downloadStore.updateStreamingNetwork(metered: true)
            let song = Track(id: "download-policy", title: "Fixture audio", artist: "", album: "", duration: 60,
                             artwork: 0, videoID: "abcdefghijk")
            downloadStore.download(song)
            let waiting = downloadStore.downloadTasks.isEmpty && downloadStore.snapshot.pendingDownloads?.first?.id == song.id
            downloadStore.updateStreamingNetwork(metered: false)
            let active = downloadStore.downloadTasks[song.id]
            if let active { await active.value }
            let requests = await recorder.requests
            check("Wi-Fi-only jobs wait and resume with unmetered requests",
                  waiting && active != nil && !requests.isEmpty && requests.allSatisfy { !$0.allowsExpensiveNetworkAccess },
                  "No job starts on a metered network and every resumed request opts out of metered access")
            let completed = Track(id: "completed-download", title: "Completed fixture", artist: "", album: "",
                                  duration: 60, artwork: 0, file: "downloads/fixture.m4a", videoID: "bcdefghijkl")
            let pending = Track(id: "pending-download", title: "Pending fixture", artist: "", album: "",
                                duration: 60, artwork: 0, videoID: "cdefghijklm")
            downloadStore.updateStreamingNetwork(metered: true)
            downloadStore.snapshot.downloads = [completed]
            downloadStore.snapshot.downloadActivityOrder = [completed.id, song.id]
            downloadStore.download(pending)
            let summary = DownloadActivity(snapshot: downloadStore.snapshot, running: [pending.id: 0.5], networkAllowed: true)
            check("download activity keeps batch order and outcomes",
                  summary.rows.map(\.id) == [completed.id, song.id, pending.id] &&
                  summary.finished == 1 && summary.failed == 1 && summary.pending == 1 &&
                  abs(summary.progress - 2.5 / 3) < 0.00001,
                  "Completed and failed rows remain beside new work and contribute to overall progress")
            downloadStore.cancelPendingDownloads()
            let settled = downloadStore.downloadActivity.rows.map(\.id)
            downloadStore.clearDownloadActivity()
            let cleared = try downloadStorage.load()
            check("clearing download activity leaves offline songs intact",
                  settled == [completed.id, song.id] && downloadStore.downloadActivity.rows.isEmpty &&
                  cleared.pendingDownloads?.isEmpty == true && cleared.downloads == [completed],
                  "Cancel All affects pending jobs, and clearing settled rows keeps the downloaded library")
            let before = try Data(contentsOf: storage.stateURL)
            var future = imported; future.version = 2
            var refused = false
            do { try store.restoreBackup(future) } catch { refused = true }
            let afterRejected = try Data(contentsOf: storage.stateURL)
            check("unsupported restore leaves state untouched", refused && afterRejected == before && store.appearance == "Light",
                  "Newer schema rejection occurs before any live or persisted state changes")

            let blockedPath = directory.appendingPathComponent("not-a-directory")
            try Data("keep this file".utf8).write(to: blockedPath)
            let blocked = MusicStore(storage: .init(directory: blockedPath), resources: directory, http: http, systemIntegration: false)
            let blockedBefore = try encoded(blocked.snapshot), appearanceBefore = blocked.appearance
            var writeFailed = false
            do { try blocked.restoreBackup(imported) } catch { writeFailed = true }
            let blockedAfter = try encoded(blocked.snapshot), blockedFile = try String(contentsOf: blockedPath)
            check("failed backup commit preserves live state", writeFailed && blocked.appearance == appearanceBefore && blockedAfter == blockedBefore && blockedFile == "keep this file",
                  "A filesystem write failure cannot leave partially restored live preferences")

            let invalidFiles = [
                Data("{}".utf8), Data("[]".utf8), Data("{broken".utf8),
                Data(#"{"app":"another-app","version":1}"#.utf8),
                Data(#"{"app":"bitchord","version":2}"#.utf8),
                Data(#"{"app":"bitchord","version":1,"listening":[{"month":"2026-99"}]}"#.utf8),
                Data(#"{"app":"bitchord","version":1,"listening":[{"month":"2026-10","tracks":[{"id":"x","ms":"bad"}]}]}"#.utf8),
                Data(#"{"app":"bitchord","version":1,"listening":[{"month":"2026-10"},{"month":"2026-10"}]}"#.utf8)
            ]
            let rejected = invalidFiles.filter { (try? BitChordBackup.decode($0)) == nil }.count
            check("backup validation rejects malformed documents", rejected == invalidFiles.count,
                  "Foreign apps, newer schemas, malformed JSON, invalid Replay counters/months and duplicate buckets are refused whole")
            let source = directory.appendingPathComponent("backup.json")
            try android.write(to: source)
            check("backup file decoder validates contents", try BitChordBackup.readContents(from: source).listening == imported.listening,
                  "The bounded file reader used inside document coordination returns the same validated Android backup")
            let oversized = directory.appendingPathComponent("oversized.json")
            try Data(count: BitChordBackup.maximumBytes + 1).write(to: oversized)
            var sizeRefused = false
            do { _ = try BitChordBackup.readContents(from: oversized) } catch BackupError.tooLarge { sizeRefused = true } catch { }
            check("backup input has a bounded read", sizeRefused,
                  "Oversized selected documents stop at the configured limit before JSON decoding")
        } catch { check("backup checks", false, error.localizedDescription) }
        return results
    }
}
