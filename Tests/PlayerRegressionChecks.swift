import Foundation
import AppKit
import MediaPlayer

@MainActor enum PlayerRegressionChecks {
    private final class Vault: MusicSessionVault {
        var values: [String: Data] = [:]
        var legacy: [(key: String, data: Data, modified: Date)] = []
        var enumerations = 0
        var writes = 0
        var failRead = false
        func read(key: String) throws -> Data? {
            if failRead { throw URLError(.cannotOpenFile) }
            return values[key]
        }
        func write(_ data: Data, key: String) throws { values[key] = data; writes += 1 }
        func legacyEntries() throws -> [(key: String, data: Data, modified: Date)] { enumerations += 1; return legacy }
    }

    static func run() async -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) { results.append(.init(step: name, passed: passed, detail: detail)) }
        let restoredLevels = [0.0, 0.2, 0.7, 1.0]
        check("system volume has no hidden attenuation", restoredLevels.allSatisfy {
            PlaybackVolume.decks(volume: $0, systemControlled: true, progress: 1).incoming == 1
        }, "Previously saved app levels, including mute and the old 70% default, cannot reduce normal iOS output")
        check("desktop volume and mute remain adjustable", restoredLevels.allSatisfy {
            PlaybackVolume.decks(volume: $0, systemControlled: false, progress: 1).incoming == Float($0)
        }, "Mac and isolated checks still honor their independent app volume")
        let midpoint = PlaybackVolume.decks(volume: 0.2, systemControlled: true, progress: 0.5)
        check("system volume crossfade preserves equal power", abs(midpoint.incoming - sqrt(0.5)) < 0.000001 && midpoint.incoming == midpoint.outgoing,
              "Both decks retain their equal-power fade envelope without multiplying the saved app volume")
        check("finished crossfade restores full output", PlaybackVolume.decks(volume: 0.7, systemControlled: true, progress: 1).outgoing == 0,
              "The outgoing deck is silent at the end of a crossfade")
        do {
            let support = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord-rename-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: support) }
            let undoStorage = LibraryStorage(directory: support.appendingPathComponent("QueueUndo"))
            let undoStore = MusicStore(storage: undoStorage, resources: support, systemIntegration: false)
            let tracks = DemoCatalog.tracks
            undoStore.queue.start([tracks[0], tracks[1], tracks[0], tracks[3], tracks[0]], at: 2)
            let originalQueue = undoStore.queue
            let deck = undoStore.player
            undoStore.position = 12
            undoStore.removeQueueEntries([originalQueue.entries[0].id, originalQueue.entries[3].id])
            let showedUndo = undoStore.undoableQueueRemovalCount == 2
            undoStore.undoQueueRemoval()
            let savedQueue = try undoStorage.load()
            check("undo restores exact queue occurrences without restarting the player",
                  showedUndo && undoStore.queue == originalQueue && undoStore.position == 12 &&
                  undoStore.player === deck && undoStore.undoableQueueRemovalCount == nil &&
                  savedQueue.queueIndex == 2 && savedQueue.queueTracks == originalQueue.entries.map(\.track),
                  "Undo restores one history row and one upcoming row, preserving duplicate identity and saving the result")
            undoStore.removeQueueEntries([originalQueue.entries[0].id])
            undoStore.removeQueueEntries([originalQueue.entries[3].id])
            undoStore.undoQueueRemoval()
            check("queue undo restores only the most recent removal",
                  undoStore.queue.entries.map(\.id) == originalQueue.entries.dropFirst().map(\.id),
                  "An earlier committed removal remains in effect")
            undoStore.removeQueueEntries([originalQueue.entries[3].id])
            _ = undoStore.queue.advance()
            let advancedQueue = undoStore.queue
            undoStore.undoQueueRemoval()
            check("advancing playback invalidates the pending queue undo",
                  undoStore.undoableQueueRemovalCount == nil && undoStore.queue == advancedQueue,
                  "A late undo cannot rewind playback or overwrite the live queue")
            undoStore.removeQueueEntries([originalQueue.entries[1].id])
            let expiredQueue = undoStore.queue
            try await Task.sleep(for: .milliseconds(4_650))
            undoStore.undoQueueRemoval()
            check("queue undo expires",
                  undoStore.undoableQueueRemovalCount == nil && undoStore.queue == expiredQueue,
                  "Removed rows stay removed after the 4.5-second undo window")

            let timerStorage = LibraryStorage(directory: support.appendingPathComponent("Timer"))
            let timerStore = MusicStore(storage: timerStorage, resources: support, systemIntegration: false)
            timerStore.queue.start(Array(DemoCatalog.tracks.prefix(2)))
            let originalEntry = timerStore.queue.current?.id
            timerStore.setSleepTimer(minutes: 0)
            timerStore.next(automatically: true)
            check("sleep at song end keeps the next song silent",
                  originalEntry != nil && timerStore.queue.current?.id == originalEntry && !timerStore.sleepAfterTrack && !timerStore.isPlaying,
                  "The natural completion consumes the timer before advancing the queue")

            timerStore.volume = 1
            timerStore.startSleepTimer(for: .seconds(4))
            try await Task.sleep(for: .milliseconds(250))
            let fading = timerStore.player.volume < 0.99 && timerStore.player.volume > 0
            timerStore.setSleepTimer(minutes: 15)
            let replacement = timerStore.sleepDeadline
            check("resetting a fading timer restores playback gain",
                  fading && timerStore.player.volume == 1 && replacement != nil,
                  "A long replacement timer immediately cancels the old fade")
            timerStore.sleepTimerFadeOut = false
            timerStore.startSleepTimer(for: .milliseconds(300))
            try await Task.sleep(for: .milliseconds(100))
            let staysFull = timerStore.player.volume == 1
            try await Task.sleep(for: .milliseconds(300))
            check("sleep timer expiry clears the deadline with fade disabled",
                  staysFull && timerStore.sleepDeadline == nil && timerStore.player.volume == 1 && !timerStore.isPlaying,
                  "The timer expires at its deadline and leaves normal gain ready for resume")
            let timerSnapshot = try timerStorage.load()
            let timerBackup = timerStore.makeBackup()
            check("sleep timer preference round trips",
                  timerSnapshot.sleepTimerFadeOut == false && timerBackup.restoring(into: LibrarySnapshot()).sleepTimerFadeOut == false,
                  "The fade preference survives native storage and the Kotlin backup key")

            check("lyric offset moves the clock and seek in opposite directions",
                  LyricsOffset.lyricTime(at: 10, offsetMs: 1_500) == 8.5 &&
                  LyricsOffset.lyricTime(at: 10, offsetMs: -1_500) == 11.5 &&
                  LyricsOffset.seekTime(for: 10, offsetMs: 1_500) == 11.5 &&
                  LyricsOffset.seekTime(for: 10, offsetMs: -1_500) == 8.5 &&
                  LyricsOffset.lyricTime(at: 0.5, offsetMs: 1_500) == 0 &&
                  LyricsOffset.seekTime(for: 0.5, offsetMs: -1_500) == 0,
                  "A positive offset delays lyrics and moves the playback target later")
            let lyricsStorage = LibraryStorage(directory: support.appendingPathComponent("Lyrics"))
            let lyricsStore = MusicStore(storage: lyricsStorage, resources: support, systemIntegration: false)
            lyricsStore.setLyricsOffset(-1_700)
            let reloadedLyrics = MusicStore(storage: lyricsStorage, resources: support, systemIntegration: false)
            let lyricsBackup = reloadedLyrics.makeBackup()
            lyricsStore.setLyricsOffset(9_000)
            check("lyrics timing persists and uses the Kotlin settings key",
                  reloadedLyrics.lyricsOffsetMs == -1_700 && lyricsStore.lyricsOffsetMs == 5_000 &&
                  lyricsBackup.settings["lyrics_offset_ms"]?.integer == -1_700 &&
                  lyricsBackup.restoring(into: LibrarySnapshot()).lyricsOffsetMs == -1_700,
                  "The offset is clamped during adjustment and retained across relaunch and backup restore")

            let renamed = support.appendingPathComponent("BitChord", isDirectory: true)
            let legacy = support.appendingPathComponent("Cadence", isDirectory: true)
            check("new installation uses BitChord storage", LibraryStorage.defaultDirectory(in: support) == renamed,
                  "A fresh installation uses the renamed Application Support directory")
            let savedLibrary = LibrarySnapshot(favorites: ["preserved-song"], imported: DemoCatalog.tracks)
            try LibraryStorage(directory: legacy).save(savedLibrary)
            let preservedLocation = LibraryStorage.defaultDirectory(in: support)
            let preservedLibrary = try LibraryStorage(directory: preservedLocation).load()
            check("app rename preserves installed library", preservedLocation == legacy && preservedLibrary.favorites == savedLibrary.favorites && preservedLibrary.imported == savedLibrary.imported,
                  "Existing library files and paths remain authoritative instead of opening an empty renamed library")
            try FileManager.default.createDirectory(at: renamed, withIntermediateDirectories: true)
            check("existing BitChord storage wins", LibraryStorage.defaultDirectory(in: support) == renamed && FileManager.default.fileExists(atPath: legacy.appendingPathComponent("library.json").path),
                  "An existing BitChord directory is selected without overwriting or deleting the legacy library")
            let primary = YouTubeSessionStore.primaryDirectory
            let old = URL(fileURLWithPath: "/old-container/Library/Application Support/BitChord")
            let new = URL(fileURLWithPath: "/new-container/Library/Application Support/BitChord")
            check("session identity survives container move", YouTubeSessionStore.key(for: old, primary: old) == YouTubeSessionStore.key(for: new, primary: new), "Normal-library key is independent of iOS's installation UUID")
            let session = YouTubeMusicSession(id: "synthetic-account", name: "Synthetic account", cookies: [], authUser: "0")
            let data = try JSONEncoder().encode(YouTubeSessionStore.Saved(sessions: [session], selectedID: session.id))
            let empty = try JSONEncoder().encode(YouTubeSessionStore.Saved(sessions: [], selectedID: nil))
            let vault = Vault()
            vault.legacy = [(YouTubeSessionStore.legacyKey(for: old), data, Date())]
            let migrated = YouTubeSessionStore(directory: primary, vault: vault)
            check("saved account recovery", migrated.current?.id == session.id && vault.values["default-library.v1"] == data && vault.legacy.count == 1, "Copies legacy sessions to the stable key without deleting the original")
            let stableEmpty = Vault(); stableEmpty.values["default-library.v1"] = empty; stableEmpty.legacy = vault.legacy
            check("explicit sign-out stays signed out", !YouTubeSessionStore(directory: primary, vault: stableEmpty).connected && stableEmpty.enumerations == 0, "An existing empty normal-library record is authoritative")
            let signedOut = Vault(); signedOut.legacy = vault.legacy + [(String(repeating: "a", count: 64), empty, Date().addingTimeInterval(10))]
            check("latest legacy session is authoritative", !YouTubeSessionStore(directory: primary, vault: signedOut).connected, "An older account is not resurrected after a newer sign-out")
            let isolated = Vault(); isolated.legacy = vault.legacy
            let isolatedStore = YouTubeSessionStore(directory: new, vault: isolated)
            try isolatedStore.add(session)
            check("test account storage stays isolated", isolated.enumerations == 0 && isolated.values["default-library.v1"] == nil && isolated.values.keys.allSatisfy { $0.hasPrefix("isolated.") }, "UI-test libraries cannot read or overwrite the normal account")
            let failed = Vault(); failed.failRead = true
            let failedStore = YouTubeSessionStore(directory: primary, vault: failed)
            check("session read failure preserves storage", failedStore.error != nil && failed.writes == 0, "A Keychain read error never overwrites saved credentials")
            let exact = Vault(); exact.values[YouTubeSessionStore.legacyKey(for: new)] = data
            check("same-directory session migration", YouTubeSessionStore(directory: new, vault: exact).connected && exact.enumerations == 0, "A custom library migrates only its own old key")

            let xml = "<tt><body><div><p begin=\"1s\" end=\"6s\"><span begin=\"1s\" end=\"3s\">Flow</span> <span begin=\"3s\" end=\"6s\">softly</span></p></div></body></tt>"
            let lines = LyricsParser.provider(["data": ["result": ["ttmlContent": xml]]])
            check("wrapped word-timed lyrics", lines.count == 1 && lines[0].words.count == 2 && lines[0].words.last?.end == 6, "Nested provider envelopes retain original TTML word intervals")
            check("continuous lyric progress", LyricSweep.fraction(at: 2, start: 1, end: 3) == 0.5 && LyricSweep.fraction(at: 0, start: 1, end: 3) == 0 && LyricSweep.fraction(at: 4, start: 1, end: 3) == 1, "Highlight is halfway through a held word at its midpoint and clamps before/after")
            check("lyric seek and invalid interval", LyricSweep.fraction(at: 1.5, start: 1, end: 3) == 0.25 && LyricSweep.fraction(at: .nan, start: 1, end: 3) == 0 && LyricSweep.fraction(at: 3, start: 3, end: 3) == 1, "Backward seeks and zero-duration markers do not leave stale or invalid progress")
            let repeated = MusicLyricLine(id: 0, start: 0, end: 4, text: "हुआ, हुआ!", words: [.init(start: 0, end: 2, text: "हुआ"), .init(start: 2, end: 4, text: "हुआ")])
            let segments = LyricSweep.segments(repeated)
            check("lyric script and punctuation preserved", segments.map(\.text).joined() == repeated.text && segments.filter { $0.text == "हुआ" }.map(\.start) == [0, 2], "Repeated Devanagari words keep distinct timings and unchanged graphemes/punctuation")
            let lineOnly = MusicLyrics(provider: "LRCLIB", lines: LyricsParser.lrc("[00:01.00]Flow softly"))
            let wordTimed = MusicLyrics(provider: "TTML", lines: lines)
            check("word timings take priority", LyricsClient.preferred([lineOnly, wordTimed])?.provider == "TTML" && !lineOnly.wordSynchronized && LyricSweep.segments(lineOnly.lines[0]).isEmpty, "Line-only fallback is honest; real word timing wins independent of response speed")
            let rich = LyricsParser.provider("[{\"ts\":1,\"te\":5,\"x\":\"Flow softly\",\"l\":[{\"c\":\"Flow \",\"o\":0},{\"c\":\"softly\",\"o\":2}]}]")
            check("rich-sync timing", rich.first?.words.last?.start == 3 && rich.first?.words.last?.end == 5, "Musixmatch/SimpMusic relative offsets survive JSON rich sync")
            let plus = LyricsParser.provider(["lyrics": [["time": 1000, "duration": 5000, "text": "Flow softly", "syllabus": [["time": 1000, "duration": 2000, "text": "Flow"], ["time": 3000, "duration": 3000, "text": "softly"]]]]])
            check("LyricsPlus milliseconds", plus.first?.words.last?.start == 3 && plus.first?.end == 6, "Syllable durations are converted once from milliseconds")
            let http = YouTubeHTTP { request in
                let body: Data
                if request.url?.host == "lyrics-api.boidu.dev", request.url?.path == "/getLyrics" { body = Data("{\"syncedLyrics\":\"[00:01.00]Flow softly\"}".utf8) }
                else if request.url?.path == "/qq/getLyrics" { body = Data(xml.utf8) }
                else { return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) }
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let client = LyricsClient(http: http)
            let selected = try await client.lyrics(for: DemoCatalog.tracks[0])
            check("automatic provider integration", selected?.provider == "BetterLyrics Portato" && selected?.wordSynchronized == true, "A line response from the first provider cannot preempt raw TTML from the next")
            let bini = LyricsClient(http: YouTubeHTTP { request in
                let body = request.url?.host == "lyrics-api.binimum.org"
                    ? Data("{\"results\":[{\"duration\":36,\"lyricsUrl\":\"https://lrc.red/s/USAAA2600001.ttml\"}]}".utf8) : Data(xml.utf8)
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let identified = try await bini.lyrics(for: DemoCatalog.tracks[0], provider: "BiniLyrics")
            check("recording-specific word timings", identified?.wordSynchronized == true && identified?.lines.first?.words.count == 2, "BiniLyrics resolves a recording to its TTML document without flattening timings")
            check("recording version retained", LyricsClient.searchTitle("Song (Live) (Official Video)") == "Song (Live)" && LyricsClient.searchTitle("Song (feat. Singer)") == "Song", "Search strips packaging and guest credits while retaining a recording's version")

            let cover = "https://lh3.googleusercontent.com/cover=w120-h120-l90-rj"
            check("retina artwork sizing", MusicArtworkSource.sized(cover, pixels: 1200).contains("w1200-h1200") && MusicArtworkSource.sized("https://yt3.ggpht.com/cover=s88-c", pixels: 1024).hasSuffix("=s1024-c"), "Player requests physical-pixel album art instead of enlarging list thumbnails")
            let video = "https://i.ytimg.com/vi/test/hqdefault.jpg?sqp=signature&rs=signature"
            let candidates = MusicArtworkSource.candidates(video, pixels: 1200)
            check("high-resolution video artwork fallback", candidates == ["https://i.ytimg.com/vi/test/maxresdefault.jpg", video], "Upgrade drops rendition-specific signatures and keeps the original as a fallback")
            check("external artwork URLs unchanged", MusicArtworkSource.sized("https://example.test/cover=s88.jpg", pixels: 1200) == "https://example.test/cover=s88.jpg", "Only known image CDNs have their sizing parameters rewritten")

            func coverData(width: Int, height: Int) throws -> Data {
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileReadCorruptFile) }
                context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileReadCorruptFile) }
                return data
            }
            let sharpCover = try coverData(width: 1200, height: 1200)
            let thumbnail = try coverData(width: 120, height: 120)
            let artworkRequests = RequestRecorder()
            let sharp = await NowPlayingArtwork.remoteImage(cover, http: YouTubeHTTP { request in
                await artworkRequests.record(request)
                let data = request.url!.absoluteString.contains("w1536-h1536") ? sharpCover : thumbnail
                return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let recordedArtworkRequests = await artworkRequests.requests
            check("system artwork loads full resolution", sharp?.width == 1200 && recordedArtworkRequests.count == 1,
                  "Now Playing decodes the upgraded cover instead of the 120px catalog thumbnail")
            if let sharp {
                let media = NowPlayingArtwork.mediaItem(sharp)
                let requested = media.image(at: CGSize(width: 600, height: 600))
                check("system artwork advertises full bounds", media.bounds.size == CGSize(width: 1200, height: 1200), "CarPlay can request a large image independent of source DPI")
                check("system artwork honors requested size", requested?.size == CGSize(width: 600, height: 600), "A system display receives its requested rendition from the sharp source")
            }
            let fallbackRequests = RequestRecorder()
            let original = await NowPlayingArtwork.remoteImage(cover, http: YouTubeHTTP { request in
                await fallbackRequests.record(request)
                let upgraded = request.url!.absoluteString.contains("w1536-h1536")
                return (upgraded ? Data() : thumbnail, HTTPURLResponse(url: request.url!, statusCode: upgraded ? 404 : 200, httpVersion: nil, headerFields: nil)!)
            })
            let recordedFallbackRequests = await fallbackRequests.requests
            check("system artwork original fallback", original?.width == 120 && recordedFallbackRequests.map { $0.url!.absoluteString }.last == cover && recordedFallbackRequests.count == 2,
                  "Missing high-resolution rendition falls back to the original URL")
            let bounded = NowPlayingArtwork.decode(try coverData(width: 2048, height: 1024))
            check("system artwork bounds decoded memory", bounded?.width == 1536 && bounded?.height == 768,
                  "Large embedded covers preserve aspect ratio while staying within the 1536px decoding limit")
            let cancelledRequests = RequestRecorder()
            let cancelled = await NowPlayingArtwork.remoteImage(cover, http: YouTubeHTTP { request in
                await cancelledRequests.record(request)
                throw CancellationError()
            })
            let recordedCancelledRequests = await cancelledRequests.requests
            check("system artwork cancellation stops fallback", cancelled == nil && recordedCancelledRequests.count == 1,
                  "A cancelled track change does not start another artwork request")
        } catch { check("player regression checks", false, error.localizedDescription) }
        return results
    }
}
