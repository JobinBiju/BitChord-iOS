import Foundation

struct Track: Identifiable, Codable, Hashable, Sendable {
    static let stopped = Track(id: "not-playing", title: "Not Playing", artist: "Choose a song", album: "", duration: 0, artwork: 0)
    let id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var artwork: Int
    var file: String?
    var videoID: String?
    var artworkURL: String?
    var artworkFile: String?
    var artistID: String?
    var albumID: String?
    var playlistEntryID: String?
    var explicit: Bool?

    var isYouTube: Bool { videoID != nil }
    var timeLabel: String { Self.time(duration) }
    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = max(0, Int(seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

enum RepeatMode: String, Codable, CaseIterable {
    case off, all, one
    var symbol: String { self == .one ? "repeat.1" : "repeat" }
    var next: Self { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
}

enum QueueTier: String, Codable {
    case manual, context, recommendation
}

struct QueueEntry: Identifiable, Equatable {
    let id = UUID()
    var track: Track
    var tier: QueueTier = .context
    var contextOrder: Int?
}

struct PlaybackQueue: Equatable {
    private(set) var entries: [QueueEntry] = []
    private(set) var index = 0
    var repeatMode: RepeatMode = .off
    var current: Track? { entries.indices.contains(index) ? entries[index].track : nil }
    var history: ArraySlice<QueueEntry> { entries.prefix(index) }
    var upcoming: [QueueEntry] { Array(entries.dropFirst(index + 1)) }

    mutating func start(_ tracks: [Track], at selected: Int = 0, tiers: [QueueTier]? = nil,
                        contextOrder: [Int?]? = nil, shuffled: Bool = false) {
        let restoredTiers = tiers?.count == tracks.count ? tiers : nil
        let restoredOrder = contextOrder?.count == tracks.count ? contextOrder : nil
        entries = tracks.enumerated().map { index, track in
            let tier = restoredTiers?[index] ?? .context
            let order = restoredOrder == nil ? index : restoredOrder?[index]
            return QueueEntry(track: track, tier: tier, contextOrder: tier == .context ? order.flatMap { $0 >= 0 ? $0 : nil } : nil)
        }
        index = entries.isEmpty ? 0 : min(max(0, selected), entries.count - 1)
        if shuffled && !entries.isEmpty {
            let first = entries.remove(at: index)
            entries.insert(first, at: 0)
            index = 0
            shuffleUpcoming()
        }
    }
    mutating func append(_ track: Track, next: Bool = false) {
        let entry = QueueEntry(track: track, tier: .manual)
        guard !entries.isEmpty else { entries.append(entry); return }
        entries.insert(entry, at: manualInsertionIndex(next: next))
    }
    private func manualInsertionIndex(next: Bool) -> Int {
        let first = index + 1
        if next { return first }
        return entries.indices.dropFirst(first).first { entries[$0].tier != .manual } ?? entries.endIndex
    }
    mutating func moveToPlayNext(_ id: UUID) {
        guard let source = entries.firstIndex(where: { $0.id == id }), source > index else { return }
        var entry = entries.remove(at: source)
        entry.tier = .manual
        entry.contextOrder = nil
        entries.insert(entry, at: manualInsertionIndex(next: true))
    }
    mutating func appendRecommendations(_ tracks: [Track]) {
        entries += tracks.map { QueueEntry(track: $0, tier: .recommendation) }
    }
    mutating func advance(automatically: Bool = false) -> Bool {
        guard current != nil else { return false }
        if automatically && repeatMode == .one { return true }
        if index + 1 < entries.count { index += 1; return true }
        if repeatMode == .all { index = 0; return true }
        return false
    }
    mutating func previous() { index = max(0, index - 1) }
    mutating func select(_ id: UUID) -> Bool {
        guard let targetIndex = entries.firstIndex(where: { $0.id == id }) else { return false }
        if targetIndex <= index {
            index = targetIndex
            return true
        }

        let beforeTarget = entries[(index + 1)..<targetIndex]
        let afterTarget = entries.dropFirst(targetIndex + 1)
        var target = entries[targetIndex]
        switch target.tier {
        case .context:
            guard beforeTarget.contains(where: { $0.tier == .manual }) else {
                index = targetIndex
                return true
            }
            let skippedContext = beforeTarget.filter { $0.tier == .context }
            let queued = beforeTarget.filter { $0.tier == .manual } + afterTarget.filter { $0.tier == .manual }
            entries = Array(entries.prefix(index + 1)) + skippedContext + [target] + queued
                + afterTarget.filter { $0.tier == .context } + afterTarget.filter { $0.tier == .recommendation }
            index += skippedContext.count + 1
        case .manual:
            let remainingManual = afterTarget.filter { $0.tier == .manual }
            let context = upcoming.filter { $0.tier == .context }
            let recommendations = upcoming.filter { $0.tier == .recommendation }
            entries = Array(entries.prefix(index + 1)) + [target] + remainingManual + context + recommendations
            index += 1
        case .recommendation:
            target.tier = .context
            target.contextOrder = 0
            let queued = upcoming.filter { $0.tier == .manual }
            let oldContext = entries.prefix(index + 1).map { entry in
                var entry = entry
                entry.contextOrder = nil
                return entry
            }
            entries = oldContext + [target] + queued
                + afterTarget.filter { $0.tier == .recommendation }
            index += 1
        }
        return true
    }
    mutating func replayHistory(_ id: UUID) -> Bool {
        guard let source = history.firstIndex(where: { $0.id == id }) else { return false }
        let entry = entries.remove(at: source)
        // Replay becomes current after the old current song, without rewinding the future.
        entries.insert(entry, at: index)
        return true
    }
    mutating func remove(_ id: UUID) {
        guard let found = entries.firstIndex(where: { $0.id == id }), found != index else { return }
        entries.remove(at: found)
        if found < index { index -= 1 }
    }
    mutating func remove(_ ids: Set<UUID>) {
        guard entries.indices.contains(index), !ids.isEmpty else { return }
        let playing = entries[index].id
        let removedFromHistory = history.filter { ids.contains($0.id) }.count
        entries.removeAll { $0.id != playing && ids.contains($0.id) }
        index -= removedFromHistory
    }
    mutating func moveUp(_ id: UUID) {
        guard let found = entries.firstIndex(where: { $0.id == id }) else { return }
        _ = moveUpcoming(from: found, to: found - 1)
    }
    mutating func moveUpcoming(from source: Int, to destination: Int) -> Bool {
        guard entries.indices.contains(source), entries.indices.contains(destination),
              source > index, destination > index, source != destination else { return false }
        let interval = min(source, destination)...max(source, destination)
        guard entries[interval].allSatisfy({ $0.tier == entries[source].tier }) else { return false }
        move(from: source, to: destination)
        return true
    }
    mutating func shuffleUpcoming(keepingNext: Bool = false) {
        let first = index + (keepingNext ? 2 : 1)
        guard first < entries.count else { return }
        let tail = entries[first...]
        let context = tail.filter { $0.tier == .context }
        var shuffled = context.shuffled()
        if shuffled.count > 1 && shuffled == context {
            let first = shuffled.removeFirst()
            shuffled.append(first)
        }
        entries.replaceSubrange(first..., with: tail.filter { $0.tier == .manual } + shuffled
            + tail.filter { $0.tier == .recommendation })
    }
    mutating func restoreContextOrder(keepingNext: Bool = false) {
        guard entries.indices.contains(index), !upcoming.isEmpty else { return }
        let playing = entries[index]
        let anchor = playing.contextOrder ?? history.reversed().compactMap(\.contextOrder).first
            ?? upcoming.compactMap(\.contextOrder).first.map { $0 - 1 }
        guard let anchor else { return }

        let pinned = keepingNext ? upcoming.first : nil
        let remaining = entries.filter { $0.id != playing.id && $0.id != pinned?.id }
        let ordered = remaining.compactMap { entry in entry.contextOrder.map { (order: $0, entry: entry) } }
            .sorted { $0.order < $1.order }
        let before = history.filter { $0.tier == .manual || ($0.tier == .context && $0.contextOrder == nil) }
            + ordered.filter { $0.order <= anchor }.map(\.entry)
        let after = upcoming.filter { $0.tier == .manual && $0.id != pinned?.id }
            + ordered.filter { $0.order > anchor }.map(\.entry)
            + upcoming.filter { $0.id != pinned?.id && ($0.tier == .recommendation || ($0.tier == .context && $0.contextOrder == nil)) }
        entries = before + [playing] + (pinned.map { [$0] } ?? []) + after
        index = before.count
    }
    mutating func clearUpcoming() { entries = Array(entries.prefix(index + 1)) }
    mutating func move(from source: Int, to destination: Int) {
        guard entries.indices.contains(source), entries.indices.contains(destination), source != destination else { return }
        let playing = entries.indices.contains(index) ? entries[index].id : nil
        entries.insert(entries.remove(at: source), at: destination)
        if let playing, let found = entries.firstIndex(where: { $0.id == playing }) { index = found }
    }
}

struct SavedPlaylist: Identifiable, Codable {
    var id = UUID()
    var name: String
    var trackIDs: [String]
}

enum StreamingQuality: String, Codable {
    case low = "LOW", normal = "MEDIUM", high = "HIGH", losslessSource = "LOSSLESS"

    var bitrate: Int {
        switch self {
        case .low: 64_000
        case .normal: 128_000
        case .high, .losslessSource: 320_000
        }
    }

    init(bitrate: Int) {
        self = bitrate <= 64_000 ? .low : bitrate <= 128_000 ? .normal : .high
    }
}

struct StreamingQualityPreferences: Equatable {
    var wifi: StreamingQuality
    var cellular: StreamingQuality

    func bitrate(metered: Bool) -> Int {
        (metered ? cellular : wifi).bitrate
    }
}

enum DownloadQuality: String, Codable {
    case standard = "STANDARD", high = "HIGH", losslessSource = "LOSSLESS"

    var bitrate: Int { self == .standard ? 128_000 : 320_000 }
}

struct LibrarySnapshot: Codable {
    var favorites: Set<String> = []
    var imported: [Track] = []
    var playlists: [SavedPlaylist] = []
    var recentIDs: [String] = []
    var volume: Double = 0.7
    var savedTracks: [Track]?
    var queueTracks: [Track]?
    var queueTiers: [QueueTier]?
    var queueContextOrder: [Int?]?
    var queueIndex: Int?
    var queuePosition: Double?
    var queueDuration: Double?
    var queueRepeat: RepeatMode?
    var queueShuffle: Bool?
    var showQueueHistory: Bool?
    var downloads: [Track]?
    var playbackRate: Float?
    var autoplayEnabled: Bool?
    var appearance: String?
    var audioQuality: Int?
    var streamingQualityWiFi: StreamingQuality?
    var streamingQualityCellular: StreamingQuality?
    var downloadQuality: DownloadQuality?
    var wifiOnlyDownloads: Bool?
    var effectiveDownloadQuality: DownloadQuality {
        downloadQuality ?? (streamingPreferences.wifi.bitrate <= 128_000 ? .standard : .high)
    }
    var streamingPreferences: StreamingQualityPreferences {
        let legacy = StreamingQuality(bitrate: audioQuality ?? 320_000)
        return .init(wifi: streamingQualityWiFi ?? legacy, cellular: streamingQualityCellular ?? legacy)
    }
    var searchHistory: [String]?
    var crossfadeSeconds: Double?
    var sleepTimerFadeOut: Bool?
    var lyricsOffsetMs: Int?
    var pendingDownloads: [Track]?
    var downloadErrors: [String: String]?
    var downloadActivityOrder: [String]?
    var equalizer: EqualizerSettings?
    var loudness: LoudnessSettings?
    var loudnessByVideoID: [String: Double]?
    var backupArchive: BitChordBackup?
}

struct LibraryStorage {
    /// New libraries use BitChord. Existing installations keep their directory
    /// so the rename cannot strand audio files or legacy OAuth credentials.
    static func defaultDirectory(in supportDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> URL {
        let current = supportDirectory.appendingPathComponent("BitChord", isDirectory: true)
        let legacy = supportDirectory.appendingPathComponent("Cadence", isDirectory: true)
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return legacy
        }
        return current
    }

    let directory: URL
    var stateURL: URL { directory.appendingPathComponent("library.json") }
    func localURL(_ relative: String) -> URL? {
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        return candidate.path.hasPrefix(root.path + "/") ? candidate : nil
    }
    func load() throws -> LibrarySnapshot {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return LibrarySnapshot() }
        return try JSONDecoder().decode(LibrarySnapshot.self, from: Data(contentsOf: stateURL))
    }
    func save(_ state: LibrarySnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }
}

enum DemoCatalog {
    static let tracks: [Track] = [
        Track(id: "first-light", title: "First Light", artist: "BitChord Sessions", album: "A softer start", duration: 36, artwork: 0, file: "first-light.wav"),
        Track(id: "weightless", title: "Weightless", artist: "BitChord Sessions", album: "Room to breathe", duration: 36, artwork: 1, file: "weightless.wav"),
        Track(id: "after-hours", title: "After Hours", artist: "BitChord Sessions", album: "Midnight colors", duration: 36, artwork: 2, file: "after-hours.wav"),
        Track(id: "slow-motion", title: "Slow Motion", artist: "BitChord Sessions", album: "Room to breathe", duration: 36, artwork: 3, file: "slow-motion.wav"),
        Track(id: "bloom", title: "Bloom", artist: "BitChord Sessions", album: "A softer start", duration: 36, artwork: 4, file: "bloom.wav"),
        Track(id: "night-drive", title: "Night Drive", artist: "BitChord Sessions", album: "Midnight colors", duration: 36, artwork: 5, file: "night-drive.wav"),
        Track(id: "daybreak", title: "Daybreak", artist: "BitChord Sessions", album: "A softer start", duration: 36, artwork: 6, file: "daybreak.wav"),
        Track(id: "blue-hour", title: "Blue Hour", artist: "BitChord Sessions", album: "Midnight colors", duration: 36, artwork: 7, file: "blue-hour.wav")
    ]
    static func search(_ query: String, in tracks: [Track]) -> [Track] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return tracks }
        return tracks.filter { "\($0.title) \($0.artist) \($0.album)".localizedStandardContains(needle) }
    }
}

struct MusicCollection: Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String
    var artwork: Int
    var trackIDs: [String]
    static let curated: [MusicCollection] = [
        .init(id: "soft-start", title: "A softer start", subtitle: "A little light for your day.", artwork: 0, trackIDs: ["first-light", "bloom", "daybreak"]),
        .init(id: "room", title: "Room to breathe", subtitle: "Less noise. More space.", artwork: 1, trackIDs: ["weightless", "slow-motion", "blue-hour"]),
        .init(id: "midnight", title: "Midnight colors", subtitle: "For the hours that are yours.", artwork: 2, trackIDs: ["after-hours", "night-drive", "blue-hour"])
    ]
}
