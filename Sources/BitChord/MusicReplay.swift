// Adapted from BitChord ListeningRecorder.kt and ListeningStats.kt. GPL-3.0.
import Foundation

struct ListeningSample: Equatable, Sendable {
    var milliseconds: Int64
    var countsAsPlay: Bool
}

/// Only feed this while the active player is producing audio. Position is
/// deliberately absent: a seek is not listening, and speed is not wall time.
struct ListeningRecorder {
    private var id: String?
    private var lastUptime: TimeInterval = 0
    private var played: Int64 = 0
    private var counted = false

    mutating func sample(id: String, duration: TimeInterval, uptime: TimeInterval) -> ListeningSample? {
        guard uptime.isFinite else { return nil }
        guard self.id == id else {
            self.id = id; lastUptime = uptime; played = 0; counted = false
            return nil
        }
        if uptime < lastUptime { lastUptime = uptime; return nil }
        // The original progress sampler runs roughly every five seconds.
        guard uptime - lastUptime >= 5 else { return nil }
        let step = Int64(min(8, uptime - lastUptime) * 1_000)
        lastUptime = uptime
        played = replaySum(played, step)
        let threshold = duration.isFinite && duration > 0 ? max(30, min(duration / 2, 240)) : 30
        let counts = !counted && Double(played) >= threshold * 1_000
        if counts { counted = true }
        return ListeningSample(milliseconds: step, countsAsPlay: counts)
    }

    mutating func stopped() { self = Self() }
}

enum ReplayPeriod: String, CaseIterable, Identifiable, Sendable {
    case week = "This week", month = "This month", year = "This year", all = "All time"
    var id: String { rawValue }
}

enum ReplayChart: String, CaseIterable, Identifiable, Sendable {
    case songs = "Top songs", artists = "Top artists", albums = "Top albums"
    var id: String { rawValue }
}

struct ReplayEntry: Identifiable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var artworkURL: String?
    var browseID: String?
    var milliseconds: Int64
    var plays: Int64
    var track: Track?
}

struct ReplaySummary: Sendable {
    var period: ReplayPeriod
    var label: String
    var songs: [ReplayEntry] = []
    var artists: [ReplayEntry] = []
    var albums: [ReplayEntry] = []
    var hours = Array(repeating: Int64(0), count: 24)
    var days: [String: Int64] = [:]
    var since: String?
    var usesLegacyWeeklyTotals = false
    var totalMilliseconds: Int64 { songs.reduce(0) { replaySum($0, $1.milliseconds) } }
    var plays: Int64 { songs.reduce(0) { replaySum($0, $1.plays) } }
    var minutes: Int64 { totalMilliseconds / 60_000 }
    var isEmpty: Bool { songs.isEmpty }
    var peakHour: Int? { hours.indices.filter { hours[$0] > 0 }.max { hours[$0] < hours[$1] } }
    var busiestDay: (date: String, milliseconds: Int64)? {
        days.sorted { $0.key < $1.key }.max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }
    func entries(_ chart: ReplayChart) -> [ReplayEntry] {
        switch chart { case .songs: songs; case .artists: artists; case .albums: albums }
    }
    var shareText: String {
        var lines = ["My BitChord Replay · \(label)", "\(minutes.formatted()) minutes · \(plays.formatted()) plays"]
        for chart in ReplayChart.allCases where !entries(chart).isEmpty {
            lines += ["", chart.rawValue]
            lines += entries(chart).prefix(5).enumerated().map { index, row in
                "\(index + 1). \(row.title)\(row.subtitle.isEmpty ? "" : " — \(row.subtitle)") · \(Self.time(row.milliseconds))"
            }
        }
        return lines.joined(separator: "\n")
    }
    static func time(_ ms: Int64) -> String {
        let minutes = max(0, ms) / 60_000
        if minutes == 0 { return "\(max(0, ms) / 1_000)s" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

/// Uses the portable bucket objects as the source of truth, preserving fields
/// from newer Android builds when a month receives additional Apple listening.
struct ReplayHistory: Sendable {
    private var months: [String: [String: BackupValue]] = [:]
    init(buckets: [BackupValue] = []) {
        for bucket in buckets {
            if let object = bucket.object, let month = object["month"]?.string { months[month] = object }
        }
    }
    var buckets: [BackupValue] { months.keys.sorted().compactMap { months[$0].map(BackupValue.object) } }
    var isEmpty: Bool { months.isEmpty }

    static func calendar(timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone; calendar.firstWeekday = 2
        return calendar
    }
    static func dateKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func primaryArtist(_ credit: String) -> String? {
        let separator = #"\s*,\s*|\s+&\s+|\s+x\s+|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+"#
        let parts = credit.replacingOccurrences(of: separator, with: "\u{1f}", options: [.regularExpression, .caseInsensitive]).components(separatedBy: "\u{1f}")
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
    private static func nameKey(_ name: String, _ artist: String = "") -> String { name.lowercased() + "\u{1f}" + artist.lowercased() }
    private static func albumKey(_ entry: [String: BackupValue]) -> String {
        entry["id"]?.string ?? nameKey(entry["name"]?.string ?? "", entry["sub"]?.string ?? "")
    }
    private static func trackKey(_ entry: [String: BackupValue]) -> String {
        let id = entry["id"]?.string ?? ""
        return id.hasPrefix("file://") || id.hasPrefix("content://")
            ? "local\u{1f}" + nameKey(entry["title"]?.string ?? "", entry["artist"]?.string ?? "") : id
    }

    mutating func record(_ track: Track, sample: ListeningSample, at date: Date, calendar: Calendar = Self.calendar()) {
        guard track.id != Track.stopped.id, sample.milliseconds > 0 || sample.countsAsPlay else { return }
        let dateKey = Self.dateKey(date, calendar: calendar), month = String(dateKey.prefix(7))
        let ms = max(0, sample.milliseconds), plays: Int64 = sample.countsAsPlay ? 1 : 0
        var bucket = months[month] ?? ["month": .string(month), "version": .integer(1)]
        var song: [String: BackupValue] = ["id": .string(track.videoID ?? "file://bitchord/\(track.id)"),
            "title": .string(track.title), "artist": .string(track.artist), "appleTrackID": .string(track.id)]
        for (key, value) in [("album", track.album.isEmpty ? nil : track.album), ("albumId", track.albumID), ("artistId", track.artistID), ("art", track.artworkURL)] {
            if let value { song[key] = .string(value) }
        }
        let timestamp = date.timeIntervalSince1970 * 1_000
        if timestamp.isFinite { song["last"] = .integer(Int64(max(0, min(Double(Int64.max - 1024), timestamp)))) }
        Self.recordEntity(&bucket, key: "tracks", entry: song, match: { $0["id"]?.string ?? "" }, day: dateKey, ms: ms, plays: plays, limit: 600)
        Self.incrementDay(&bucket, key: "trackDays", day: dateKey, ms: ms, plays: plays)
        if let artist = Self.primaryArtist(track.artist) {
            var entry: [String: BackupValue] = ["name": .string(artist), "key": .string(artist.lowercased())]
            if let value = track.artworkURL { entry["art"] = .string(value) }
            if let value = track.artistID { entry["id"] = .string(value) }
            Self.recordEntity(&bucket, key: "artists", entry: entry, match: { (Self.primaryArtist($0["name"]?.string ?? "") ?? "").lowercased() }, day: dateKey, ms: ms, plays: plays, limit: 400)
            Self.incrementDay(&bucket, key: "artistDays", day: dateKey, ms: ms, plays: plays)
        }
        if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var entry: [String: BackupValue] = ["name": .string(track.album), "sub": .string(track.artist)]
            if let value = track.artworkURL { entry["art"] = .string(value) }
            if let value = track.albumID { entry["id"] = .string(value) }
            entry["key"] = .string(Self.albumKey(entry))
            Self.recordEntity(&bucket, key: "albums", entry: entry, match: Self.albumKey, day: dateKey, ms: ms, plays: plays, limit: 400)
            Self.incrementDay(&bucket, key: "albumDays", day: dateKey, ms: ms, plays: plays)
        }
        var hours = bucket["hours"]?.array ?? []
        if hours.count < 24 { hours += Array(repeating: .integer(0), count: 24 - hours.count) }
        let hour = calendar.component(.hour, from: date)
        hours[hour] = .integer(replaySum(hours[hour].integer ?? 0, ms)); bucket["hours"] = .array(hours)
        var days = bucket["days"]?.object ?? [:]
        let day = String(calendar.component(.day, from: date))
        days[day] = .integer(replaySum(days[day]?.integer ?? 0, ms)); bucket["days"] = .object(days)
        months[month] = bucket
        // Same three-year retention as the source. Playback, not import, prunes.
        for key in months.keys.sorted().prefix(max(0, months.count - 36)) { months.removeValue(forKey: key) }
    }

    private static func recordEntity(_ bucket: inout [String: BackupValue], key: String, entry: [String: BackupValue], match: ([String: BackupValue]) -> String, day: String, ms: Int64, plays: Int64, limit: Int) {
        var entries = bucket[key]?.array ?? []
        let index = entries.firstIndex { $0.object.map(match) == match(entry) }
        var value = index.flatMap { entries[$0].object } ?? entry
        for (key, field) in entry where value[key] == nil || value[key] == .null || value[key]?.string == "" || key == "last" { value[key] = field }
        value["ms"] = .integer(replaySum(value["ms"]?.integer ?? 0, ms))
        value["plays"] = .integer(replaySum(value["plays"]?.integer ?? 0, plays))
        incrementDay(&value, key: "days", day: day, ms: ms, plays: plays)
        if let index { entries[index] = .object(value) } else { entries.append(.object(value)) }
        // Evict only when opening a new slot; retain the song currently being
        // sampled so a new song can accumulate beyond its first five seconds.
        if entries.count > limit {
            entries = entries.sorted { a, b in
                let aCurrent = a.object.map(match) == match(entry), bCurrent = b.object.map(match) == match(entry)
                if aCurrent != bCurrent { return aCurrent }
                return (a.object?["ms"]?.integer ?? 0) > (b.object?["ms"]?.integer ?? 0)
            }.prefix(limit).map { $0 }
        }
        bucket[key] = .array(entries)
    }

    private static func incrementDay(_ object: inout [String: BackupValue], key: String, day: String, ms: Int64, plays: Int64) {
        var days = object[key]?.object ?? [:], stats = object[key]?.object?[day]?.object ?? [:]
        stats["ms"] = .integer(replaySum(stats["ms"]?.integer ?? 0, ms))
        stats["plays"] = .integer(replaySum(stats["plays"]?.integer ?? 0, plays))
        days[day] = .object(stats); object[key] = .object(days)
    }

    private static func merge(_ first: inout [String: BackupValue], _ other: [String: BackupValue]) {
        for (key, value) in other where !["ms", "plays", "last", "days"].contains(key) && (first[key] == nil || first[key] == .null || first[key]?.string == "") { first[key] = value }
        for key in ["ms", "plays"] { first[key] = .integer(replaySum(first[key]?.integer ?? 0, other[key]?.integer ?? 0)) }
        first["last"] = .integer(max(first["last"]?.integer ?? 0, other["last"]?.integer ?? 0))
        for (day, stats) in other["days"]?.object ?? [:] {
            incrementDay(&first, key: "days", day: day, ms: stats.object?["ms"]?.integer ?? 0, plays: stats.object?["plays"]?.integer ?? 0)
        }
    }

    func summary(_ period: ReplayPeriod, now: Date = Date(), calendar: Calendar = Self.calendar()) -> ReplaySummary {
        let today = Self.dateKey(now, calendar: calendar), month = String(today.prefix(7)), year = String(today.prefix(4))
        let weekday = calendar.component(.weekday, from: now)
        let start = calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: calendar.startOfDay(for: now)) ?? now
        let weekStart = Self.dateKey(start, calendar: calendar)
        let label: String
        if period == .month {
            let formatter = DateFormatter(); formatter.calendar = calendar; formatter.timeZone = calendar.timeZone; formatter.dateFormat = "LLLL yyyy"
            label = formatter.string(from: now)
        } else { label = period == .year ? year : period.rawValue }
        var result = ReplaySummary(period: period, label: label, since: months.keys.sorted().first)
        var songs: [String: [String: BackupValue]] = [:], artists = songs, albums = songs
        func insert(_ entry: [String: BackupValue], key: String, into map: inout [String: [String: BackupValue]]) {
            if var existing = map[key] { Self.merge(&existing, entry); map[key] = existing } else { map[key] = entry }
        }
        for key in months.keys.sorted() {
            guard period == .all || (period == .month && key == month) || (period == .year && key.hasPrefix(year + "-")) || (period == .week && key >= String(weekStart.prefix(7)) && key <= month), let bucket = months[key] else { continue }
            for entry in (bucket["tracks"]?.array ?? []).compactMap(\.object) { insert(entry, key: Self.trackKey(entry), into: &songs) }
            for var entry in (bucket["artists"]?.array ?? []).compactMap(\.object) {
                let name = Self.primaryArtist(entry["name"]?.string ?? "") ?? ""
                entry["name"] = .string(name); insert(entry, key: name.lowercased(), into: &artists)
            }
            for entry in (bucket["albums"]?.array ?? []).compactMap(\.object) { insert(entry, key: Self.albumKey(entry), into: &albums) }
            if period != .week {
                for (hour, value) in (bucket["hours"]?.array ?? []).prefix(24).enumerated() { result.hours[hour] = replaySum(result.hours[hour], value.integer ?? 0) }
            }
            for (day, value) in bucket["days"]?.object ?? [:] {
                guard let day = Int(day), (1...31).contains(day) else { continue }
                let date = key + String(format: "-%02d", day)
                if period != .week || (date >= weekStart && date <= today) { result.days[date] = replaySum(result.days[date] ?? 0, value.integer ?? 0) }
            }
        }
        // Resolve album-by-name vs album-by-ID and alternate YouTube releases
        // into one visible row. The most-listened entry with an ID wins.
        var releases: [String: [String: BackupValue]] = [:]
        let ordered = albums.values.sorted {
            let a = $0["id"]?.string != nil, b = $1["id"]?.string != nil
            return a != b ? a : ($0["ms"]?.integer ?? 0) > ($1["ms"]?.integer ?? 0)
        }
        for entry in ordered { insert(entry, key: Self.nameKey(entry["name"]?.string ?? "", entry["sub"]?.string ?? ""), into: &releases) }

        func rows(_ map: [String: [String: BackupValue]], songs: Bool) -> [ReplayEntry] {
            map.compactMap { key, value -> ReplayEntry? in
                var ms = max(0, value["ms"]?.integer ?? 0), plays = max(0, value["plays"]?.integer ?? 0)
                if period == .week {
                    let days = value["days"]?.object ?? [:]
                    if days.isEmpty { result.usesLegacyWeeklyTotals = true }
                    else {
                        ms = 0; plays = 0
                        for (day, stats) in days where day >= weekStart && day <= today {
                            ms = replaySum(ms, stats.object?["ms"]?.integer ?? 0)
                            plays = replaySum(plays, stats.object?["plays"]?.integer ?? 0)
                        }
                    }
                }
                guard ms > 0 || plays > 0 else { return nil }
                let title = value[songs ? "title" : "name"]?.string ?? ""
                let subtitle = value[songs ? "artist" : "sub"]?.string ?? ""
                let art = value["art"]?.string, sourceID = value["id"]?.string ?? ""
                let video = sourceID.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil ? sourceID : nil
                let track = songs ? Track(id: value["appleTrackID"]?.string ?? video.map { "yt:\($0)" } ?? sourceID,
                    title: title, artist: subtitle, album: value["album"]?.string ?? "", duration: 0, artwork: 0,
                    videoID: video, artworkURL: art, artistID: value["artistId"]?.string, albumID: value["albumId"]?.string) : nil
                return ReplayEntry(id: key, title: title, subtitle: subtitle, artworkURL: art, browseID: songs ? nil : value["id"]?.string, milliseconds: ms, plays: plays, track: track)
            }.sorted {
                if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
                if $0.plays != $1.plays { return $0.plays > $1.plays }
                return $0.id < $1.id
            }
        }
        result.songs = rows(songs, songs: true)
        result.artists = rows(artists, songs: false)
        result.albums = rows(releases, songs: false)
        return result
    }
}

private func replaySum(_ a: Int64, _ b: Int64) -> Int64 {
    let (value, overflow) = max(0, a).addingReportingOverflow(max(0, b))
    return overflow ? Int64.max : value
}
