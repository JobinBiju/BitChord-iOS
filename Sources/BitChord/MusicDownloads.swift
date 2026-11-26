import Foundation
import AVFoundation
import CryptoKit
import SwiftUI

struct AudioDownloadPartial {
    private struct Identity: Codable, Equatable {
        let rendition: String
        let length: Int64
        let mimeType: String
    }

    let audioURL: URL
    private let identityURL: URL

    init(directory: URL, videoID: String) {
        let key = SHA256.hash(data: Data(videoID.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = directory.appendingPathComponent("download-parts", isDirectory: true)
        audioURL = folder.appendingPathComponent(key + ".m4a")
        identityURL = folder.appendingPathComponent(key + ".json")
    }

    func open(for stream: ResolvedAudio) throws -> (handle: FileHandle, offset: Int64) {
        let files = FileManager.default
        let identity = stream.contentIdentity.map {
            Identity(rendition: $0, length: stream.length, mimeType: stream.mimeType)
        }
        let saved = (try? Data(contentsOf: identityURL)).flatMap { try? JSONDecoder().decode(Identity.self, from: $0) }
        let size = (try? files.attributesOfItem(atPath: audioURL.path)[.size] as? NSNumber)?.int64Value
        if let identity, saved == identity, let size, (0...stream.length).contains(size) {
            let handle = try FileHandle(forWritingTo: audioURL)
            do {
                return (handle, Int64(try handle.seekToEnd()))
            } catch {
                try? handle.close()
                throw error
            }
        }

        try discard()
        try files.createDirectory(at: audioURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: audioURL, options: .atomic)
        if let identity {
            try JSONEncoder().encode(identity).write(to: identityURL, options: .atomic)
        }
        return (try FileHandle(forWritingTo: audioURL), 0)
    }

    func discard() throws {
        let files = FileManager.default
        for url in [identityURL, audioURL] {
            do { try files.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
        }
    }
}

struct DownloadActivity {
    struct Row: Identifiable {
        enum State {
            case waitingForWiFi, queued, running(Double), failed(String), finished
        }
        let track: Track
        let state: State
        var id: String { track.id }
    }

    let rows: [Row]
    let pending: Int
    let finished: Int
    let failed: Int
    let progress: Double

    init(snapshot: LibrarySnapshot, running: [String: Double], networkAllowed: Bool) {
        let pending = (snapshot.pendingDownloads ?? []).indexedByID
        let completed = (snapshot.downloads ?? []).indexedByID
        let errors = snapshot.downloadErrors ?? [:]
        let saved = errors.isEmpty ? [:] : (snapshot.savedTracks ?? []).filter { errors[$0.id] != nil }.indexedByID
        let order = (snapshot.downloadActivityOrder ?? []) + (snapshot.pendingDownloads ?? []).map(\.id) + errors.keys.sorted()
        var seen = Set<String>()
        var activeCount = 0
        var finishedCount = 0
        var failedCount = 0
        var progressSum = 0.0
        rows = order.compactMap { id -> Row? in
            guard seen.insert(id).inserted else { return nil }
            if let track = pending[id] {
                activeCount += 1
                if !networkAllowed { return Row(track: track, state: .waitingForWiFi) }
                if let progress = running[id] {
                    progressSum += progress
                    return Row(track: track, state: .running(progress))
                }
                return Row(track: track, state: .queued)
            }
            if let error = errors[id], let track = saved[id] {
                failedCount += 1
                progressSum += 1
                return Row(track: track, state: .failed(error))
            }
            if let track = completed[id] {
                finishedCount += 1
                progressSum += 1
                return Row(track: track, state: .finished)
            }
            return nil
        }
        self.pending = activeCount
        self.finished = finishedCount
        self.failed = failedCount
        progress = rows.isEmpty ? 0 : progressSum / Double(rows.count)
    }
}

private extension Array where Element == Track {
    var indexedByID: [String: Track] {
        Dictionary(map { ($0.id, $0) }, uniquingKeysWith: { previous, _ in previous })
    }
}

extension MusicStore {
    var hasDownloadActivity: Bool {
        snapshot.downloadActivityOrder?.isEmpty == false ||
        snapshot.pendingDownloads?.isEmpty == false ||
        snapshot.downloadErrors?.isEmpty == false
    }
    var downloadActivity: DownloadActivity {
        DownloadActivity(snapshot: snapshot, running: downloading, networkAllowed: downloadNetworkAllowed)
    }
    func normalizeDownloadedAudio(_ track: Track, at url: URL) {
        // Migrate only files this app downloaded, never user-imported audio.
        guard track.isYouTube,
              let file = snapshot.downloads?.first(where: { $0.id == track.id })?.file,
              file.hasPrefix("downloads/"), storage.localURL(file) == url else { return }
        try? FragmentedAudioInitialization.normalizeDownloadedFile(at: url)
    }
    func download(_ track: Track) {
        download([track])
    }
    func download(_ tracks: [Track]) {
        var pending = snapshot.pendingDownloads ?? []
        var activity = downloadActivity.rows.map(\.id)
        var recorded = Set(activity)
        var seen = Set(pending.map(\.id) + (snapshot.downloads ?? []).map(\.id) + Array(downloadTasks.keys))
        for track in tracks where track.isYouTube && seen.insert(track.id).inserted {
            pending.append(track); remember(track)
            if recorded.insert(track.id).inserted { activity.append(track.id) }
            snapshot.downloadErrors?[track.id] = nil
        }
        snapshot.downloadActivityOrder = activity
        snapshot.pendingDownloads = pending
        persist(); resumeDownloads()
    }
    func resumeDownloads() {
        guard downloadNetworkAllowed else { return }
        let pending = (snapshot.pendingDownloads ?? []).filter { downloadTasks[$0.id] == nil }
        for track in pending.prefix(max(0, 2 - downloadTasks.count)) { startDownload(track) }
    }
    func reconcileDownloadNetwork(restartActive: Bool = false) {
        if restartActive || !downloadNetworkAllowed {
            for (id, task) in downloadTasks where snapshot.pendingDownloads?.contains(where: { $0.id == id }) == true {
                downloadsPausedForNetwork.insert(id)
                task.cancel()
            }
        }
        resumeDownloads()
    }
    private func startDownload(_ track: Track) {
        guard let videoID = track.videoID else { return }
        downloading[track.id] = 0
        downloadTasks[track.id] = Task {
            let folder = storage.directory.appendingPathComponent("downloads")
            let filename = UUID().uuidString + ".m4a"
            let partial = AudioDownloadPartial(directory: storage.directory, videoID: videoID)
            let destination = folder.appendingPathComponent(filename)
            let bitrate = downloadQuality.bitrate
            let http = wifiOnlyDownloads ? unmeteredDownloadHTTP : self.http
            let api = wifiOnlyDownloads ? unmeteredDownloadAPI : music.api
            let resolver = wifiOnlyDownloads ? unmeteredDownloadResolver : streamResolver
            defer {
                let reschedule = downloadsPausedForNetwork.remove(track.id) != nil &&
                    snapshot.pendingDownloads?.contains(where: { $0.id == track.id }) == true
                if Task.isCancelled && !reschedule { try? partial.discard() }
                downloadTasks[track.id] = nil; downloading[track.id] = nil
                if !reschedule { snapshot.pendingDownloads?.removeAll { $0.id == track.id } }
                persist(); resumeDownloads()
            }
            do {
                await api.setSession(musicSession.current)
                try Task.checkCancellation()
                var stream = try await resolver.resolve(videoID, maxBitrate: bitrate)
                try Task.checkCancellation()
                rememberLoudness(videoID: videoID, decibels: stream.loudnessDB)
                guard !stream.isHLS, stream.length > 0 else { throw YouTubeMusicError.unavailable("This stream cannot be downloaded as an audio file.") }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let (handle, start) = try partial.open(for: stream)
                defer { try? handle.close() }
                var offset = start
                downloading[track.id] = Double(offset) / Double(stream.length)
                var renewed = false
                while offset < stream.length {
                    try Task.checkCancellation()
                    let data: Data
                    do { data = try await YouTubeResourceLoader.fetch(stream: stream, start: offset, end: min(offset + 512 * 1024, stream.length) - 1, http: http) }
                    catch YouTubeMusicError.service(let code) where [401, 403, 410].contains(code) && !renewed {
                        renewed = true
                        let replacement = try await resolver.resolve(videoID, maxBitrate: bitrate, excluding: [stream.client])
                        guard let identity = stream.contentIdentity, replacement.contentIdentity == identity,
                              replacement.length == stream.length && replacement.mimeType == stream.mimeType else { throw YouTubeMusicError.unavailable("The audio format changed while downloading. Retry the download.") }
                        stream = replacement
                        rememberLoudness(videoID: videoID, decibels: stream.loudnessDB)
                        continue
                    }
                    try Task.checkCancellation()
                    try handle.write(contentsOf: data)
                    offset += Int64(data.count)
                    downloading[track.id] = Double(offset) / Double(stream.length)
                }
                try handle.synchronize()
                try Task.checkCancellation()
                // Validate the checkpoint before moving it into the offline library.
                let asset = AVURLAsset(url: partial.audioURL)
                let length: Double
                do {
                    guard try await asset.load(.isPlayable) else { throw YouTubeMusicError.badResponse }
                    length = try await asset.load(.duration).seconds
                } catch {
                    if !Task.isCancelled { try? partial.discard() }
                    throw error
                }
                var downloaded = track
                downloaded.file = "downloads/\(filename)"
                if length.isFinite && length > 0 { downloaded.duration = length }
                if let address = track.artworkURL {
                    for candidate in MusicArtworkSource.candidates(address, pixels: 1200) {
                        try Task.checkCancellation()
                        guard let url = URL(string: candidate), url.scheme == "https",
                              let (art, response) = try? await http.send(URLRequest(url: url)), response.statusCode == 200 else { continue }
                        try Task.checkCancellation()
                        guard let file = try? saveArtwork(art) else { continue }
                        downloaded.artworkFile = file
                        break
                    }
                }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: partial.audioURL, to: destination)
                var values = snapshot.downloads ?? []
                values.removeAll { $0.id == track.id }
                values.append(downloaded)
                snapshot.downloads = values
                remember(downloaded)
                try? partial.discard()
                toast("Downloaded \(track.title)")
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled else { return }
                var errors = snapshot.downloadErrors ?? [:]; errors[track.id] = error.localizedDescription; snapshot.downloadErrors = errors
            }
        }
    }
    func cancelDownload(_ id: String) {
        cancelDownloads([id])
    }
    func cancelPendingDownloads() {
        cancelDownloads(Set((snapshot.pendingDownloads ?? []).map(\.id)))
    }
    func clearDownloadActivity() {
        guard snapshot.pendingDownloads?.isEmpty != false else { return }
        snapshot.downloadActivityOrder = []
        cancelDownloads(Set((snapshot.downloadErrors ?? [:]).keys))
    }
    private func cancelDownloads(_ ids: Set<String>) {
        let candidates = ((snapshot.pendingDownloads ?? []) + (snapshot.savedTracks ?? [])).indexedByID
        snapshot.pendingDownloads?.removeAll { ids.contains($0.id) }
        snapshot.downloadActivityOrder?.removeAll { ids.contains($0) }
        for id in ids {
            snapshot.downloadErrors?[id] = nil
            if let task = downloadTasks[id] {
                task.cancel()
            } else if let videoID = candidates[id]?.videoID {
                try? AudioDownloadPartial(directory: storage.directory, videoID: videoID).discard()
            }
        }
        persist()
    }
    func removeDownload(_ track: Track) {
        guard let downloaded = snapshot.downloads?.first(where: { $0.id == track.id }), let file = downloaded.file, file.hasPrefix("downloads/"), let url = storage.localURL(file) else { return }
        do {
            try FileManager.default.removeItem(at: url)
            snapshot.downloads?.removeAll { $0.id == track.id }
            snapshot.downloadActivityOrder?.removeAll { $0 == track.id }
            persist(); toast("Download removed")
        } catch { message = error.localizedDescription }
    }
}

struct DownloadManagerButton: View {
    @EnvironmentObject private var store: MusicStore

    var body: some View {
        let activity = store.downloadActivity
        Button { store.showsDownloads = true } label: {
            ZStack {
                if activity.pending > 0 {
                    Circle().strokeBorder(.secondary.opacity(0.25), lineWidth: 2)
                    Circle().trim(from: 0, to: activity.progress)
                        .stroke(Color.bitChord, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: activity.failed > 0 && activity.pending == 0 ? "exclamationmark.arrow.circlepath" : "arrow.down")
                    .font(.system(size: 15, weight: .semibold))
            }
            .frame(width: 28, height: 28)
            .frame(width: 40, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Download activity")
        .accessibilityValue(activity.pending > 0 ? activity.progress.formatted(.percent.precision(.fractionLength(0))) : "")
    }
}

struct DownloadManagerView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let activity = store.downloadActivity
        NavigationStack {
            Group {
                if activity.rows.isEmpty {
                    ContentUnavailableView("No Recent Downloads", systemImage: "arrow.down.circle")
                } else {
                    List {
                        Section {
                            if activity.pending > 0 { ProgressView(value: activity.progress) }
                            if activity.pending > 0 { LabeledContent("Pending", value: "\(activity.pending)") }
                            if activity.finished > 0 { LabeledContent("Completed", value: "\(activity.finished)") }
                            if activity.failed > 0 { LabeledContent("Failed", value: "\(activity.failed)") }
                        }
                        Section {
                            ForEach(activity.rows) { row in activityRow(row) }
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if activity.pending > 0 {
                        Button("Cancel All", role: .destructive) { store.cancelPendingDownloads() }
                    } else if !activity.rows.isEmpty {
                        Button("Clear Activity") { store.clearDownloadActivity() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 530)
        #endif
    }

    private func activityRow(_ row: DownloadActivity.Row) -> some View {
        HStack(spacing: 12) {
            TrackArtwork(track: row.track).frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                Text(row.track.title).lineLimit(2)
                if !row.track.artist.isEmpty { Text(row.track.artist).font(.caption).foregroundStyle(.secondary) }
                switch row.state {
                case .waitingForWiFi: status("Waiting for Wi-Fi")
                case .queued: status("Queued")
                case .running(let progress):
                    ProgressView(value: progress)
                    status(progress.formatted(.percent.precision(.fractionLength(0))))
                case .failed(let error): status(error)
                case .finished: status("Downloaded")
                }
            }
            Spacer(minLength: 6)
            switch row.state {
            case .failed:
                Button("Retry") { store.download(row.track) }.buttonStyle(.bordered)
                Button("Dismiss download error", systemImage: "xmark") { store.cancelDownload(row.id) }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
            case .finished:
                Image(systemName: "checkmark.circle").foregroundStyle(Color.bitChord).accessibilityHidden(true)
            default:
                Button("Cancel download", systemImage: "xmark.circle") { store.cancelDownload(row.id) }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
            }
        }
        .padding(.vertical, 4)
    }

    private func status(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}
