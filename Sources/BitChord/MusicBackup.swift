// Portable JSON format adapted from BitChord data/stats/Backup.kt. GPL-3.0.
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Retains Android preferences and Replay data that do not yet have an Apple UI.
/// Int64 is kept separately so millisecond counters never round through Double.
indirect enum BackupValue: Codable, Equatable, Sendable {
    case object([String: BackupValue]), array([BackupValue]), string(String)
    case integer(Int64), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        guard decoder.codingPath.count < 64 else { throw BackupError.invalid }
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Int64.self) { self = .integer(v) }
        else if let v = try? value.decode(Double.self), v.isFinite { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([BackupValue].self) { self = .array(v) }
        else { self = .object(try value.decode([String: BackupValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .object(let v): try value.encode(v)
        case .array(let v): try value.encode(v)
        case .string(let v): try value.encode(v)
        case .integer(let v): try value.encode(v)
        case .number(let v): try value.encode(v)
        case .bool(let v): try value.encode(v)
        case .null: try value.encodeNil()
        }
    }

    var object: [String: Self]? { if case .object(let value) = self { return value }; return nil }
    var string: String? { if case .string(let value) = self { return value }; return nil }
    var array: [Self]? { if case .array(let value) = self { return value }; return nil }
    var integer: Int64? { if case .integer(let value) = self { return value }; return nil }
}

struct BackupPreference: Codable, Equatable, Sendable {
    var type: String
    var value: String?
    var values: [String] = []
    init(type: String, value: String? = nil, values: [String] = []) {
        self.type = type; self.value = value; self.values = values
    }
    private enum CodingKeys: String, CodingKey { case type, value, values }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        value = try c.decodeIfPresent(String.self, forKey: .value)
        values = try c.decodeIfPresent([String].self, forKey: .values) ?? []
    }
    var boolean: Bool? { type == "bool" ? value.flatMap { $0 == "true" ? true : $0 == "false" ? false : nil } : nil }
    var integer: Int? { type == "int" ? value.flatMap(Int32.init).map(Int.init) : nil }
    var decimal: Double? {
        guard type == "float", let number = value.flatMap(Float.init), number.isFinite else { return nil }
        return Double(number)
    }
    var text: String? { type == "string" ? value : nil }
    static func bool(_ value: Bool) -> Self { .init(type: "bool", value: String(value)) }
    static func int(_ value: Int) -> Self { .init(type: "int", value: String(value)) }
    static func float(_ value: Double) -> Self { .init(type: "float", value: String(Float(value))) }
    static func string(_ value: String) -> Self { .init(type: "string", value: value) }
}

enum BackupError: LocalizedError {
    case invalid, differentApp, newerVersion, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalid: return "This file is not a valid BitChord backup. Nothing has been changed."
        case .differentApp: return "This backup belongs to another app. Nothing has been changed."
        case .newerVersion: return "This backup needs a newer version of BitChord. Nothing has been changed."
        case .tooLarge: return "This backup exceeds the 32 MB limit. Nothing has been changed."
        }
    }
}

struct BitChordBackup: Codable, Sendable {
    static let maximumBytes = 32 * 1024 * 1024
    var app = "bitchord"
    var version = 1
    var versionName = ""
    var exportedAt = ""
    var settings: [String: BackupPreference] = [:]
    var listening: [BackupValue] = []
    var apple: ApplePreferences?

    // Android ignores this extension. Its search history stores entity IDs;
    // Apple's current search history stores typed queries, so keep them separate.
    struct ApplePreferences: Codable, Sendable {
        var version = 1
        var searchHistory: [String]
        var volume: Double
    }
    init() { }
    private enum CodingKeys: String, CodingKey { case app, version, versionName, exportedAt, settings, listening, apple }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decode(String.self, forKey: .app)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        versionName = try c.decodeIfPresent(String.self, forKey: .versionName) ?? ""
        exportedAt = try c.decodeIfPresent(String.self, forKey: .exportedAt) ?? ""
        settings = try c.decodeIfPresent([String: BackupPreference].self, forKey: .settings) ?? [:]
        listening = try c.decodeIfPresent([BackupValue].self, forKey: .listening) ?? []
        apple = try c.decodeIfPresent(ApplePreferences.self, forKey: .apple)
    }

    // Same exclusions as AppSettings.exportPrefs/importPrefs in the source.
    static let excludedKeys: Set<String> = [
        "lastfm_session_key", "lastfm_api_key", "lastfm_secret", "listenbrainz_token",
        "spotify_spdc_token", "paxsenix_api_key", "downloaded_tracks",
        "downloaded_tracks_metadata", "downloaded_collections", "local_music_folder_uri",
        "last_version_code", "onboarding_complete"
    ]

    func validated() throws -> Self {
        guard app == "bitchord" else { throw BackupError.differentApp }
        guard version <= 1, (apple?.version ?? 1) <= 1 else { throw BackupError.newerVersion }
        guard version == 1, (apple?.version ?? 1) == 1 else { throw BackupError.invalid }
        var months = Set<String>()
        for bucket in listening {
            guard let object = bucket.object, let month = object["month"]?.string,
                  month.range(of: #"^\d{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil,
                  months.insert(month).inserted else { throw BackupError.invalid }
            try Self.validateListening(object)
        }
        if let apple {
            guard apple.volume.isFinite, (0...1).contains(apple.volume) else { throw BackupError.invalid }
        }
        var safe = self
        safe.settings = settings.filter { !Self.excludedKeys.contains($0.key) }
        return safe
    }

    private static func validateListening(_ bucket: [String: BackupValue]) throws {
        func counters(_ object: [String: BackupValue], keys: [String]) throws {
            for key in keys { if let value = object[key], value.integer == nil { throw BackupError.invalid } }
        }
        func dayStats(_ value: BackupValue) throws {
            if value == .null { return }
            guard let days = value.object else { throw BackupError.invalid }
            for day in days.values {
                guard let values = day.object else { throw BackupError.invalid }
                try counters(values, keys: ["ms", "plays"])
            }
        }
        try counters(bucket, keys: ["version"])
        for key in ["tracks", "artists", "albums"] {
            guard let value = bucket[key] else { continue }
            guard let entries = value.array else { throw BackupError.invalid }
            for value in entries {
                guard let entry = value.object, key != "tracks" || entry["id"]?.string != nil else { throw BackupError.invalid }
                try counters(entry, keys: ["ms", "plays", "last"])
                for name in ["id", "title", "artist", "name", "sub", "album", "albumId", "artistId", "art", "key"] {
                    if let value = entry[name], value != .null, value.string == nil { throw BackupError.invalid }
                }
                if let days = entry["days"] { try dayStats(days) }
            }
        }
        if let hours = bucket["hours"] {
            guard let values = hours.array, values.allSatisfy({ $0.integer != nil }) else { throw BackupError.invalid }
        }
        if let days = bucket["days"] {
            guard let values = days.object, values.allSatisfy({ Int($0.key) != nil && $0.value.integer != nil }) else { throw BackupError.invalid }
        }
        for key in ["trackDays", "artistDays", "albumDays"] { if let value = bucket[key] { try dayStats(value) } }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw BackupError.tooLarge }
        let file: Self
        do { file = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw BackupError.invalid }
        return try file.validated()
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(validated())
        guard data.count <= Self.maximumBytes else { throw BackupError.tooLarge }
        return data
    }

    static func read(from url: URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var result: Result<Self, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            result = Result { try readContents(from: readable) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw BackupError.invalid }
        return try result.get()
    }

    static func readContents(from url: URL) throws -> Self {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // Bound reads before allocating for a large file or cloud document.
        let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
        return try decode(data)
    }

    static func export(_ snapshot: LibrarySnapshot, now: Date = Date()) -> Self {
        var result = snapshot.backupArchive ?? Self()
        result.app = "bitchord"; result.version = 1
        result.versionName = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        result.exportedAt = ISO8601DateFormatter().string(from: now)
        result.settings = result.settings.filter { !excludedKeys.contains($0.key) }
        let quality = snapshot.streamingPreferences
        result.settings["audio_quality"] = .string(quality.wifi.rawValue)
        result.settings["audio_quality_wifi"] = .string(quality.wifi.rawValue)
        result.settings["audio_quality_cellular"] = .string(quality.cellular.rawValue)
        result.settings["audio_quality_download"] = .string(snapshot.effectiveDownloadQuality.rawValue)
        result.settings["wifi_only_downloads"] = .bool(snapshot.wifiOnlyDownloads ?? true)
        result.settings["autoplay"] = .bool(snapshot.autoplayEnabled ?? true)
        result.settings["show_queue_history"] = .bool(snapshot.showQueueHistory ?? false)
        result.settings["sleep_timer_fade_out"] = .bool(snapshot.sleepTimerFadeOut ?? true)
        result.settings["lyrics_offset_ms"] = .int(LyricsOffset.clamped(snapshot.lyricsOffsetMs ?? 0))
        result.settings["playback_speed"] = .float(Double(snapshot.playbackRate ?? 1))
        let crossfade = snapshot.crossfadeSeconds ?? 0
        result.settings["crossfade_seconds"] = .int(crossfade.isFinite ? Int(min(12, max(0, crossfade))) : 0)
        result.settings["theme_mode"] = .string((snapshot.appearance ?? "System").uppercased())
        result.settings["shuffle_enabled"] = .bool(snapshot.queueShuffle ?? false)
        result.settings["repeat_mode"] = .int(snapshot.queueRepeat == .one ? 1 : snapshot.queueRepeat == .all ? 2 : 0)
        let eq = (snapshot.equalizer ?? EqualizerSettings()).normalized
        result.settings["equalizer_enabled"] = .bool(eq.enabled)
        result.settings["equalizer_mode"] = .string(eq.mode == .manual ? "MANUAL" : "DYNAMIC")
        result.settings["equalizer_tone_x"] = .int(eq.toneX)
        result.settings["equalizer_tone_y"] = .int(eq.toneY)
        result.settings["equalizer_focused"] = .bool(eq.focused)
        result.settings["equalizer_balance"] = .float(eq.balance)
        result.settings["equalizer_bands"] = .string(eq.bands.map { String(Float($0)) }.joined(separator: ","))
        let loudness = snapshot.loudness ?? LoudnessSettings()
        result.settings["loudness_normalization"] = .bool(loudness.enabled)
        result.settings["loudness_off_on_speaker"] = .bool(loudness.skipDeviceSpeaker)
        result.apple = .init(searchHistory: snapshot.searchHistory ?? [], volume: snapshot.volume)
        return result
    }

    /// Prepare one complete replacement; device files, queues and accounts are
    /// not part of BitChord's backup and must survive a settings restore.
    func restoring(into current: LibrarySnapshot) -> LibrarySnapshot {
        var result = current
        result.playbackRate = Float(min(2, max(0.5, settings["playback_speed"]?.decimal ?? 1)))
        result.crossfadeSeconds = Double(min(12, max(0, settings["crossfade_seconds"]?.integer ?? 0)))
        result.autoplayEnabled = settings["autoplay"]?.boolean ?? true
        result.showQueueHistory = settings["show_queue_history"]?.boolean ?? false
        result.sleepTimerFadeOut = settings["sleep_timer_fade_out"]?.boolean ?? true
        result.lyricsOffsetMs = LyricsOffset.clamped(settings["lyrics_offset_ms"]?.integer ?? 0)
        result.appearance = ["SYSTEM": "System", "LIGHT": "Light", "DARK": "Dark"][settings["theme_mode"]?.text ?? ""] ?? "Dark"
        let legacyQuality = settings["audio_quality"]?.text.flatMap(StreamingQuality.init(rawValue:)) ?? .high
        result.streamingQualityWiFi = settings["audio_quality_wifi"]?.text.flatMap(StreamingQuality.init(rawValue:)) ?? legacyQuality
        result.streamingQualityCellular = settings["audio_quality_cellular"]?.text.flatMap(StreamingQuality.init(rawValue:)) ?? legacyQuality
        result.audioQuality = result.streamingQualityWiFi?.bitrate
        result.downloadQuality = settings["audio_quality_download"]?.text.flatMap(DownloadQuality.init(rawValue:)) ?? .high
        result.wifiOnlyDownloads = settings["wifi_only_downloads"]?.boolean ?? true
        result.queueRepeat = settings["repeat_mode"]?.integer == 1 ? .one : settings["repeat_mode"]?.integer == 2 ? .all : .off
        result.queueShuffle = settings["shuffle_enabled"]?.boolean ?? false
        var eq = EqualizerSettings()
        eq.enabled = settings["equalizer_enabled"]?.boolean ?? false
        eq.mode = settings["equalizer_mode"]?.text == "MANUAL" ? .manual : .tone
        eq.toneX = settings["equalizer_tone_x"]?.integer ?? 0
        eq.toneY = settings["equalizer_tone_y"]?.integer ?? 0
        eq.focused = settings["equalizer_focused"]?.boolean ?? false
        eq.balance = settings["equalizer_balance"]?.decimal ?? 0
        if let bands = settings["equalizer_bands"]?.text { eq.bands = bands.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
        result.equalizer = eq.normalized
        var loudness = LoudnessSettings()
        loudness.enabled = settings["loudness_normalization"]?.boolean ?? true
        loudness.skipDeviceSpeaker = settings["loudness_off_on_speaker"]?.boolean ?? true
        result.loudness = loudness
        result.searchHistory = apple?.searchHistory ?? []
        if let apple { result.volume = apple.volume }
        result.backupArchive = self
        return result
    }

    static var suggestedName: String {
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "bitchord-backup-\(formatter.string(from: Date()))"
    }
}

struct MusicBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BackupError.invalid }
        _ = try BitChordBackup.decode(data); self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct MusicBackupView: View {
    @EnvironmentObject private var store: MusicStore
    @ViewState private var exporting = false
    @ViewState private var importing = false
    @ViewState private var busy = false
    @ViewState private var confirmsRestore = false
    @ViewState private var document: MusicBackupDocument?
    @ViewState private var pending: BitChordBackup?
    @ViewState private var pendingName = ""
    @ViewState private var exportStatus: String?
    @ViewState private var importStatus: String?

    var body: some View {
        Form {
            Section {
                Button { export() } label: { Label("Export backup", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("backup-export")
                if let exportStatus { Text(exportStatus).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("backup-export-status") }
            } footer: { Text("Save your settings and listening history to a JSON file in Files or a folder you choose. Accounts and audio files are not included.") }
            Section {
                Button { importing = true } label: { Label("Restore backup", systemImage: "square.and.arrow.down") }
                    .accessibilityIdentifier("backup-import")
                if let importStatus { Text(importStatus).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("backup-import-status") }
            } footer: { Text("Choose a BitChord backup from Apple or Android. You can review it before replacing settings. Your accounts, playlists, queue, imported audio and downloads stay on this device.") }
            if !(store.snapshot.backupArchive?.listening.isEmpty ?? true) {
                Section("Listening history") {
                    LabeledContent("Months preserved", value: "\(store.snapshot.backupArchive?.listening.count ?? 0)")
                    Text("Your listening history appears in Replay in the Library and is included in future backups.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if busy { ProgressView("Preparing backup…") }
        }
        .formStyle(.grouped).navigationTitle("Backup and Restore")
        .disabled(busy)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: BitChordBackup.suggestedName) { result in
            switch result {
            case .success: exportStatus = "Backup saved."
            case .failure(let error): if !cancelled(error) { exportStatus = "Export failed: \(error.localizedDescription)" }
            }
            document = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error): if !cancelled(error) { importStatus = "Restore failed: \(error.localizedDescription)" }
            }
        }
        .alert("Restore this backup?", isPresented: $confirmsRestore) {
            Button("Restore", role: .destructive) { restore() }.accessibilityIdentifier("backup-confirm-restore")
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("\(pendingName)\n\(pending?.settings.count ?? 0) preferences and \(pending?.listening.count ?? 0) months of listening.\n\nThis replaces your settings and saved listening history. Accounts and audio files stay unchanged.")
        }
    }

    private func export() {
        busy = true
        let backup = store.makeBackup()
        Task {
            defer { busy = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try backup.encoded() }.value
                document = MusicBackupDocument(data: data); exporting = true
            } catch { exportStatus = "Export failed: \(error.localizedDescription)" }
        }
    }
    private func read(_ url: URL) {
        busy = true
        Task {
            defer { busy = false }
            do {
                pending = try await Task.detached(priority: .userInitiated) { try BitChordBackup.read(from: url) }.value
                pendingName = url.lastPathComponent; confirmsRestore = true
            } catch { pending = nil; importStatus = "Restore failed: \(error.localizedDescription)" }
        }
    }
    private func restore() {
        guard let pending else { return }
        do {
            try store.restoreBackup(pending)
            importStatus = "Restored settings and \(pending.listening.count) months of listening."
        } catch { importStatus = "Restore failed: \(error.localizedDescription)" }
        self.pending = nil
    }
    private func cancelled(_ error: Error) -> Bool { (error as NSError).code == NSUserCancelledError }
}
