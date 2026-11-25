import Foundation
import AVFoundation

@MainActor enum CoreChecks {
    struct Step: Codable { let step: String; let passed: Bool; let detail: String }
    struct Report: Encodable { let version = 1; let steps: [Step] }

    static func checkLiveCatalog(output: URL) async {
        var result: [String: Any] = ["query": "piano", "service": "YouTube Music guest search", "checkedAt": ISO8601DateFormatter().string(from: Date())]
        do {
            let tracks = try await YouTubeCatalog().search("piano")
            result["status"] = tracks.isEmpty ? "empty" : "passed"
            result["resultCount"] = tracks.count
            result["detail"] = tracks.isEmpty ? "The service returned no parsed tracks; live search is not verified." : "The app's catalog client fetched and parsed live track metadata. Playback is an external link."
        } catch {
            result["status"] = "unavailable"
            result["detail"] = error.localizedDescription
        }
        do {
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
        } catch { fputs("Could not write catalog check: \(error)\n", stderr) }
    }

    static func run(output: URL, resources: URL) async -> Bool {
        var steps: [Step] = []
        func record(_ name: String, _ passed: Bool, _ detail: String) {
            steps.append(Step(step: name, passed: passed, detail: detail))
            print("\(passed ? "PASS" : "FAIL") core: \(name)")
        }
        let samples = DemoCatalog.tracks
        var queue = PlaybackQueue()
        queue.start(samples, at: 2)
        queue.append(samples[2], next: true)
        let firstID = queue.entries[2].id
        let duplicateID = queue.entries[3].id
        queue.remove(duplicateID)
        record("duplicate queue identities", firstID != duplicateID && queue.current == samples[2] && queue.entries.count == 8, "Removing a repeated track removes its queue occurrence, preserving the playing one.")
        queue.append(samples[7], next: true)
        _ = queue.advance()
        record("play next", queue.current == samples[7], "An explicitly queued song is selected before the rest of the collection.")
        queue.start([samples[0]])
        let stops = !queue.advance()
        queue.repeatMode = .all
        let wraps = queue.advance() && queue.current == samples[0]
        queue.start(samples)
        queue.repeatMode = .one
        let repeats = queue.advance(automatically: true) && queue.current == samples[0]
        let skips = queue.advance() && queue.current == samples[1]
        record("repeat and end of queue", stops && wraps && repeats && skips, "Off stops; All wraps; One repeats only on completion and still permits manual skips.")
        let before = queue.current
        queue.shuffleUpcoming()
        record("shuffle preserves current", before == queue.current && Set(queue.entries.map(\.track.id)) == Set(samples.map(\.id)), "Shuffling keeps the current song and every queue entry.")
        queue.clearUpcoming()
        record("clear upcoming", queue.current == before && queue.upcoming.isEmpty, "Clearing the future leaves the current track intact.")
        record("library search", DemoCatalog.search("  FIRST liGHT ", in: samples).map(\.id) == ["first-light"] && DemoCatalog.search("no such song", in: samples).isEmpty, "Whitespace and case are handled; no-match search returns an empty result.")

        let directory = output.deletingLastPathComponent().appendingPathComponent("test-state-\(UUID().uuidString)")
        for check in await YouTubeAccountChecks.run(directory: directory) { record(check.step, check.passed, check.detail) }
        let storage = LibraryStorage(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let restoreStorage = LibraryStorage(directory: directory.appendingPathComponent("restore"))
            var saved = LibrarySnapshot()
            saved.queueTracks = [samples[0], samples[1], samples[0]]
            saved.queueIndex = 2; saved.queuePosition = 11.5; saved.queueDuration = 197; saved.queueRepeat = .all; saved.queueShuffle = true
            saved.playbackRate = 1.25; saved.autoplayEnabled = false; saved.appearance = "Dark"; saved.crossfadeSeconds = 4
            var equalizer = EqualizerSettings(); equalizer.enabled = true; equalizer.mode = .manual; equalizer.bands = EqualizerPreset.all[10].bands; equalizer.balance = -0.2
            saved.equalizer = equalizer
            var loudness = LoudnessSettings(); loudness.enabled = false; loudness.skipDeviceSpeaker = false
            saved.loudness = loudness; saved.loudnessByVideoID = ["cached-test": 6.25]
            try restoreStorage.save(saved)
            let restored = MusicStore(storage: restoreStorage, resources: resources, systemIntegration: false)
            try? await Task.sleep(for: .milliseconds(300))
            record("queue and settings restoration", restored.queue.index == 2 && restored.queue.entries.count == 3 && restored.position == 11.5 && restored.duration == 197 && restored.queue.repeatMode == .all && restored.shuffleEnabled && restored.playbackRate == 1.25 && !restored.autoplayEnabled && restored.appearance == "Dark" && restored.crossfadeSeconds == 4 && restored.equalizer == equalizer,
                   "Duplicate queue order, elapsed time, repeat, shuffle, speed, autoplay, theme, crossfade and complete equalizer tuning survive startup.")
            record("normalization settings and offline metadata", restored.loudness == loudness && restored.snapshot.loudnessByVideoID?["cached-test"] == 6.25,
                   "Normalization preference, device-speaker exception and per-song metadata survive startup.")
            restored.rememberLoudness(videoID: "cached-test", decibels: nil)
            restored.rememberLoudness(videoID: "invalid-test", decibels: .nan)
            restored.rememberLoudness(videoID: "new-test", decibels: -2.5)
            let cached = try restoreStorage.load().loudnessByVideoID
            record("normalization cache validation", cached?["cached-test"] == 6.25 && cached?["invalid-test"] == nil && cached?["new-test"] == -2.5,
                   "Unknown or invalid figures cannot overwrite a known level; new values are saved for offline use.")
        } catch { record("queue and settings restoration", false, error.localizedDescription) }
        do {
            var snapshot = LibrarySnapshot()
            snapshot.favorites = [samples[0].id]
            snapshot.playlists = [.init(name: "Test session", trackIDs: [samples[0].id, samples[0].id, samples[1].id])]
            try storage.save(snapshot)
            let loaded = try storage.load()
            record("saved library", loaded.favorites == snapshot.favorites && loaded.playlists.first?.trackIDs == snapshot.playlists.first?.trackIDs, "Favorites and ordered playlists, including duplicate songs, survive a save/load round trip.")
        } catch { record("saved library", false, error.localizedDescription) }

        let fixture = #"{"contents":{"items":[{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"test-video"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Example Song"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Example Artist"}]}}}]}},{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"test-video"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Duplicate"}]}}}]}}]}}"#
        do {
            let parsed = try YouTubeCatalog.parse(Data(fixture.utf8))
            record("YouTube catalog parsing", parsed.count == 1 && parsed.first?.title == "Example Song" && parsed.first?.artist == "Example Artist" && parsed.first?.videoID == "test-video" && parsed.first?.file == nil, "Catalog rows are deduplicated; a YouTube video ID is not treated as a native audio file.")
        } catch { record("YouTube catalog parsing", false, error.localizedDescription) }
        do { _ = try YouTubeCatalog.parse(Data("{\"error\":{}}".utf8)); record("catalog errors", false, "An invalid response was accepted.") }
        catch { record("catalog errors", true, "Invalid catalog envelopes fail explicitly.") }

        var audioValid = true
        for track in samples {
            let url = resources.appendingPathComponent("Audio").appendingPathComponent(track.file!)
            do {
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                let playable = try await asset.load(.isPlayable)
                audioValid = audioValid && playable && abs(duration - track.duration) < 0.1
            } catch { audioValid = false }
        }
        record("bundled audio", audioValid, "All eight bundled audio files decode and match their 36-second catalog durations.")

        let store = MusicStore(storage: storage, resources: resources, systemIntegration: false)
        store.volume = 0
        store.equalizer.enabled = true; store.equalizer.mode = .manual; store.equalizer.bands[3] = 6
        store.play(samples[0], among: samples)
        // A cold media service may take longer than two seconds to start. Require
        // actual clock progress, with a bounded deadline, rather than a fixed sleep.
        let playbackDeadline = Date().addingTimeInterval(8)
        while !(store.player.currentTime().seconds.isFinite && store.player.currentTime().seconds > 0.1) && store.player.currentItem?.status != .failed && Date() < playbackDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let playbackTime = store.player.currentTime().seconds
        let ready = store.player.currentItem?.status == .readyToPlay
        record("native playback", ready && playbackTime > 0.1, "AVPlayer clock: \(String(format: "%.2f", playbackTime)) seconds; ready: \(ready); output muted; startup deadline: 8 seconds.")
        if CommandLine.arguments.contains("--audio-tap") {
            record("player equalizer integration", store.equalizerFramesProcessed > 0 && store.equalizerWarning == nil,
                   "The app's playback path processed \(store.equalizerFramesProcessed) decoded frames through the equalizer.")
        }
        let listeningDeadline = Date().addingTimeInterval(9)
        while store.replayHistory.summary(.all).totalMilliseconds == 0 && store.player.currentItem?.status != .failed && Date() < listeningDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let listened = store.replayHistory.summary(.all).totalMilliseconds
        record("Replay native playback sampling", listened >= 5_000 && listened <= 8_000,
               "Actual muted AVPlayer playback contributed \(listened) milliseconds of wall time to listening history.")
        store.pause()
        let pausedAt = store.player.currentTime().seconds
        try? await Task.sleep(for: .milliseconds(300))
        record("pause", store.player.rate == 0 && abs(store.player.currentTime().seconds - pausedAt) < 0.15, "Pausing stops the media clock.")
        store.seek(12)
        try? await Task.sleep(for: .milliseconds(400))
        record("seek", abs(store.player.currentTime().seconds - 12) < 0.25, "Seeking moves the AVPlayer clock to the requested point.")
        let savedListening = (try? storage.load().backupArchive?.listening) ?? []
        record("Replay pause seek and persistence", store.replayHistory.summary(.all).totalMilliseconds == listened && ReplayHistory(buckets: savedListening).summary(.all).totalMilliseconds == listened,
               "Pausing and seeking add no listening; the saved snapshot retains the measured playback history.")
        store.next()
        record("skip", store.current.id == samples[1].id, "Next selects the next actual queued track.")
        store.pause()

        // The APK's configured boundary is inclusive: 10s skips, >10s restarts.
        var previousBoundaryPassed = true
        for elapsed in [9.0, 10.0, 10.01] {
            store.play(samples, at: 1)
            store.pause()
            store.position = elapsed
            store.previous()
            previousBoundaryPassed = previousBoundaryPassed && store.queue.index == (elapsed <= 10 ? 0 : 1) && store.position == 0
            store.pause()
        }
        record("previous restart boundary", previousBoundaryPassed,
               "Previous skips at 9s and exactly 10s; past 10s it restarts the current song, matching the APK's configured boundary.")
        let sampleURL = resources.appendingPathComponent("Audio").appendingPathComponent(samples[0].file!)
        await store.importAudio([sampleURL])
        let imported = store.snapshot.imported.last
        let importedExists = imported.flatMap { store.mediaURL(for: $0) }.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        record("audio import", importedExists && abs((imported?.duration ?? 0) - 36) < 0.1, "An imported audio file is copied into the library and its duration is read from the media.")

        // CarPlay rows must select the tapped playlist occurrence, including duplicates.
        let remote = Track(id: "youtube-only", title: "Remote", artist: "Catalog", album: "", duration: 0, artwork: 0, videoID: "remote")
        store.play([samples[0], remote, samples[1], samples[0]], at: 3)
        store.pause()
        record("CarPlay playlist occurrence", store.queue.index == 3 && store.queue.current?.id == samples[0].id && store.queue.entries.count == 4,
               "Selecting the second occurrence preserves its index, including YouTube songs in the queue.")
        store.play(samples, at: 0)
        store.pause()
        store.setShuffle(true)
        let shuffledIDs = store.queue.entries.map(\.id)
        store.setShuffle(true)
        record("remote shuffle is idempotent", store.shuffleEnabled && shuffledIDs == store.queue.entries.map(\.id),
               "Repeating a system shuffle command preserves the enabled state and queue order.")
        store.resume()
        store.resume()
        try? await Task.sleep(for: .milliseconds(400))
        record("remote play is idempotent", store.player.rate > 0,
               "Repeated play commands resume playback without toggling it back to pause.")
        store.pause()

        store.setShuffle(false); store.queue.repeatMode = .off; store.crossfadeSeconds = 2
        store.play([samples[0], samples[1]], at: 0)
        try? await Task.sleep(for: .seconds(2))
        store.seek(34.3)
        let crossfadeDeadline = Date().addingTimeInterval(6)
        while store.current.id == samples[0].id && Date() < crossfadeDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let transitioned = store.current.id == samples[1].id
        store.pause()
        try? await Task.sleep(for: .milliseconds(150))
        record("crossfade handoff and pause", transitioned && store.player.rate == 0,
               "The prepared next song takes over; pausing stops the active deck and cancels the outgoing fade.")
        if CommandLine.arguments.contains("--audio-tap") { record("crossfade equalizer integration", transitioned && store.equalizerFramesProcessed > 0, "The promoted deck processed decoded audio through its equalizer.") }

        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Report(steps: steps)).write(to: output, options: .atomic)
        } catch { fputs("Could not write test report: \(error)\n", stderr); return false }
        let passed = steps.filter(\.passed).count
        print("Core checks: \(passed)/\(steps.count) passed. Report: \(output.path)")
        return passed == steps.count
    }
}
