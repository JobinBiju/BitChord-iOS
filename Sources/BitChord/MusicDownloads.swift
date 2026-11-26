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

extension MusicStore {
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
        var seen = Set(pending.map(\.id) + (snapshot.downloads ?? []).map(\.id) + Array(downloadTasks.keys))
        for track in tracks where track.isYouTube && seen.insert(track.id).inserted {
            pending.append(track); remember(track)
            snapshot.downloadErrors?[track.id] = nil
        }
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
        let track = snapshot.pendingDownloads?.first { $0.id == id } ?? tracks.first { $0.id == id }
        snapshot.pendingDownloads?.removeAll { $0.id == id }
        snapshot.downloadErrors?[id] = nil
        if let task = downloadTasks[id] {
            task.cancel()
        } else if let videoID = track?.videoID {
            try? AudioDownloadPartial(directory: storage.directory, videoID: videoID).discard()
        }
        persist()
    }
    func removeDownload(_ track: Track) {
        guard let downloaded = snapshot.downloads?.first(where: { $0.id == track.id }), let file = downloaded.file, file.hasPrefix("downloads/"), let url = storage.localURL(file) else { return }
        do {
            try FileManager.default.removeItem(at: url)
            snapshot.downloads?.removeAll { $0.id == track.id }; persist(); toast("Download removed")
        } catch { message = error.localizedDescription }
    }
}

struct DownloadJobsView: View {
    @EnvironmentObject private var store: MusicStore
    var body: some View {
        if !(store.snapshot.pendingDownloads ?? []).isEmpty || !(store.snapshot.downloadErrors ?? [:]).isEmpty {
            VStack(alignment: .leading, spacing: 13) {
                Text("Downloads").font(.headline)
                ForEach(store.snapshot.pendingDownloads ?? []) { track in
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(track.title).font(.subheadline)
                            if !store.downloadNetworkAllowed { Text("Waiting for Wi-Fi").font(.caption).foregroundStyle(.secondary) }
                            else if let progress = store.downloading[track.id] { ProgressView(value: progress) }
                            else { Text("Queued").font(.caption).foregroundStyle(.secondary) }
                        }
                        Button { store.cancelDownload(track.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).accessibilityLabel("Cancel download")
                    }
                }
                ForEach((store.snapshot.downloadErrors ?? [:]).keys.sorted(), id: \.self) { id in
                    if let track = store.tracks.first(where: { $0.id == id }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title).font(.subheadline)
                                Text(store.snapshot.downloadErrors?[id] ?? "Download failed").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Retry") { store.download(track) }
                            Button { store.cancelDownload(id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).accessibilityLabel("Dismiss download error")
                        }
                    }
                }
            }.padding(16).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
