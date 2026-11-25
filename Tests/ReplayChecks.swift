import Foundation

enum ReplayChecks {
    static func run(root: URL) -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) { results.append(.init(step: name, passed: passed, detail: detail)) }
        let calendar = ReplayHistory.calendar(timeZone: TimeZone(secondsFromGMT: 19_800)!)
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 22) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        func song(_ id: String, album: String = "Album", albumID: String? = "MPRE-one") -> Track {
            Track(id: "yt:\(id)", title: "Song", artist: "Singer, Guest", album: album, duration: 120, artwork: 0,
                  videoID: id, artworkURL: "https://example.invalid/cover.jpg", artistID: "UC-singer", albumID: albumID)
        }

        var recorder = ListeningRecorder()
        let first = recorder.sample(id: "a", duration: 60, uptime: 10)
        let early = recorder.sample(id: "a", duration: 60, uptime: 14.9)
        let step = recorder.sample(id: "a", duration: 60, uptime: 15)
        let delayed = recorder.sample(id: "a", duration: 60, uptime: 115)
        check("Replay samples elapsed listening", first == nil && early == nil && step == .init(milliseconds: 5_000, countsAsPlay: false) && delayed == .init(milliseconds: 8_000, countsAsPlay: false),
              "The first tick anchors wall time; short ticks wait and delayed callbacks contribute at most eight seconds")
        var plays = 0
        for time in stride(from: 120.0, through: 160.0, by: 5) { if recorder.sample(id: "a", duration: 60, uptime: time)?.countsAsPlay == true { plays += 1 } }
        recorder.stopped()
        let resumed = recorder.sample(id: "a", duration: 60, uptime: 900)
        let changed = recorder.sample(id: "b", duration: 60, uptime: 905)
        check("Replay counts once per listening session", plays == 1 && resumed == nil && changed == nil,
              "A qualifying track counts once; pauses and track changes reset the anchor instead of counting idle time")
        var long = ListeningRecorder(), short = ListeningRecorder()
        _ = long.sample(id: "long", duration: 3_600, uptime: 0)
        _ = short.sample(id: "short", duration: 10, uptime: 0)
        var longAt: Int?, shortAt: Int?
        for time in stride(from: 5, through: 250, by: 5) {
            if long.sample(id: "long", duration: 3_600, uptime: Double(time))?.countsAsPlay == true { longAt = time }
            if short.sample(id: "short", duration: 10, uptime: Double(time))?.countsAsPlay == true { shortAt = time }
        }
        check("Replay play thresholds", longAt == 240 && shortAt == 30, "Long songs qualify at four minutes; very short songs keep the source's thirty-second floor")

        var history = ReplayHistory()
        let track = song("abcdefghijk")
        for (when, ms) in [(date(2025,12,31), Int64(10_000)), (date(2026,2,22), 20_000), (date(2026,2,28), 30_000), (date(2026,3,1), 40_000)] {
            history.record(track, sample: .init(milliseconds: ms, countsAsPlay: true), at: when, calendar: calendar)
        }
        let now = date(2026,3,1), week = history.summary(.week, now: now, calendar: calendar)
        let month = history.summary(.month, now: now, calendar: calendar), year = history.summary(.year, now: now, calendar: calendar), all = history.summary(.all, now: now, calendar: calendar)
        check("Replay periods span local calendar boundaries", week.totalMilliseconds == 70_000 && month.totalMilliseconds == 40_000 && year.totalMilliseconds == 90_000 && all.totalMilliseconds == 100_000 && week.plays == 2,
              "Monday-based weeks include the previous month while month, year and lifetime totals retain their own boundaries")
        check("Replay listening habits", week.peakHour == nil && all.peakHour == 22 && week.busiestDay?.date == "2026-03-01" && all.since == "2025-12",
              "Daily totals cross months correctly; weekly views do not invent hourly data unavailable in the backup schema")

        var releases = ReplayHistory()
        releases.record(song("aaaaaaaaaaa", albumID: nil), sample: .init(milliseconds: 10_000, countsAsPlay: false), at: now, calendar: calendar)
        releases.record(song("bbbbbbbbbbb", albumID: "MPRE-less"), sample: .init(milliseconds: 20_000, countsAsPlay: true), at: now, calendar: calendar)
        releases.record(song("ccccccccccc", album: "ALBUM", albumID: "MPRE-most"), sample: .init(milliseconds: 30_000, countsAsPlay: true), at: now, calendar: calendar)
        let folded = releases.summary(.all, now: now, calendar: calendar)
        check("Replay folds alternate album releases", folded.albums.count == 1 && folded.albums.first?.milliseconds == 60_000 && folded.albums.first?.plays == 2 && folded.albums.first?.browseID == "MPRE-most",
              "Name-only and alternate release IDs merge without doubling counters; the most-listened linked release supplies navigation")
        check("Replay lead artist credits", folded.artists.count == 1 && folded.artists.first?.title == "Singer" && folded.artists.first?.milliseconds == 60_000 && ReplayHistory.primaryArtist("Simon and Garfunkel") == "Simon and Garfunkel" && ReplayHistory.primaryArtist("Artist feat. Guest") == "Artist",
              "Featured credits fold to the lead artist while names containing 'and' stay intact")

        do {
            let data = Data(#"{"app":"bitchord","version":1,"listening":[{"month":"2026-03","future":42,"tracks":[{"id":"abcdefghijk","title":"Song","artist":"Singer","ms":9007199254740993,"plays":1,"futureTag":"keep"}],"artists":[],"albums":[]}] }"#.utf8)
            let backup = try BitChordBackup.decode(data)
            var retained = ReplayHistory(buckets: backup.listening)
            check("Replay explains legacy weekly totals", retained.summary(.week, now: now, calendar: calendar).usesLegacyWeeklyTotals,
                  "Imported history without per-day counters explicitly marks the source-compatible whole-month fallback")
            retained.record(track, sample: .init(milliseconds: 5_000, countsAsPlay: false), at: now, calendar: calendar)
            var exported = BitChordBackup(); exported.listening = retained.buckets
            let decoded = try BitChordBackup.decode(exported.encoded())
            let bucket = decoded.listening.first?.object, savedTrack = bucket?["tracks"]?.array?.first?.object
            check("Replay preserves portable history precision", savedTrack?["ms"]?.integer == 9_007_199_254_745_993 && savedTrack?["futureTag"]?.string == "keep" && bucket?["future"]?.integer == 42,
                  "New samples retain unknown fields and exact 64-bit counters through backup export and reimport")
            let localData = Data(#"{"app":"bitchord","version":1,"listening":[{"month":"2026-03","tracks":[{"id":"content://android/one","title":"Local","artist":"Artist","ms":10000,"plays":1},{"id":"file://apple/two","title":"LOCAL","artist":"ARTIST","ms":20000,"plays":2}]}]}"#.utf8)
            let local = ReplayHistory(buckets: try BitChordBackup.decode(localData).listening).summary(.all)
            check("Replay folds device-local copies", local.songs.count == 1 && local.totalMilliseconds == 30_000 && local.plays == 3 && local.songs.first?.track?.isYouTube == false,
                  "Different local file identifiers merge by title and artist without becoming remote playback IDs")
            let next = try YouTubeMusicParser.decode(Data(contentsOf: root.appendingPathComponent("innertube/next-radio.json")))
            let enriched = YouTubeMusicParser.page(next).tracks.first
            check("Replay queue metadata links", enriched?.album == "Amnesiac" && enriched?.albumID == "MPREb_DyYPOfs7HPD" && enriched?.artistID == "UCr_iyUANcn9OX_yy9piYoLw",
                  "The captured watch queue preserves the album and artist links used to enrich listening history")
        } catch { check("Replay portable fixtures", false, error.localizedDescription) }

        var capped = ReplayHistory()
        for index in 0...600 {
            capped.record(song(String(format: "%011d", index)), sample: .init(milliseconds: index == 600 ? 5_000 : 10_000, countsAsPlay: false), at: now, calendar: calendar)
        }
        let current = song("00000000600")
        capped.record(current, sample: .init(milliseconds: 5_000, countsAsPlay: false), at: now, calendar: calendar)
        let cappedRows = capped.summary(.all).songs
        check("Replay bounds history without dropping new songs", cappedRows.count == 600 && cappedRows.first(where: { $0.track?.videoID == current.videoID })?.milliseconds == 10_000,
              "A new low-count song keeps accumulating even when the monthly top-song limit is full")
        for offset in 0..<38 {
            capped.record(track, sample: .init(milliseconds: 5_000, countsAsPlay: false), at: calendar.date(byAdding: .month, value: offset, to: now)!, calendar: calendar)
        }
        check("Replay retains three years of months", capped.buckets.count == 36 && capped.buckets.first?.object?["month"]?.string == "2026-05",
              "Recording prunes the oldest buckets after thirty-six months")
        return results
    }
}
