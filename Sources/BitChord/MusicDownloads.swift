import Foundation
import AVFoundation
import SwiftUI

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
        let pending = (snapshot.pendingDownloads ?? []).filter { downloadTasks[$0.id] == nil }
        for track in pending.prefix(max(0, 2 - downloadTasks.count)) { startDownload(track) }
    }
    private func startDownload(_ track: Track) {
        guard let videoID = track.videoID else { return }
        downloading[track.id] = 0
        downloadTasks[track.id] = Task {
            let folder = storage.directory.appendingPathComponent("downloads")
            let filename = UUID().uuidString + ".m4a"
            let partial = folder.appendingPathComponent(filename + ".part")
            let destination = folder.appendingPathComponent(filename)
            defer {
                try? FileManager.default.removeItem(at: partial)
                downloadTasks[track.id] = nil; downloading[track.id] = nil
                snapshot.pendingDownloads?.removeAll { $0.id == track.id }
                persist(); resumeDownloads()
            }
            do {
                await music.api.setSession(musicSession.current)
                var stream = try await streamResolver.resolve(videoID, maxBitrate: audioQuality)
                rememberLoudness(videoID: videoID, decibels: stream.loudnessDB)
                guard !stream.isHLS, stream.length > 0 else { throw YouTubeMusicError.unavailable("This stream cannot be downloaded as an audio file.") }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: partial.path, contents: nil)
                let handle = try FileHandle(forWritingTo: partial)
                defer { try? handle.close() }
                let http = self.http
                var offset: Int64 = 0
                var renewed = false
                while offset < stream.length {
                    try Task.checkCancellation()
                    let data: Data
                    do { data = try await YouTubeResourceLoader.fetch(stream: stream, start: offset, end: min(offset + 512 * 1024, stream.length) - 1, http: http) }
                    catch YouTubeMusicError.service(let code) where [401, 403, 410].contains(code) && !renewed {
                        renewed = true
                        let replacement = try await streamResolver.resolve(videoID, maxBitrate: audioQuality, excluding: [stream.client])
                        guard let identity = stream.contentIdentity, replacement.contentIdentity == identity,
                              replacement.length == stream.length && replacement.mimeType == stream.mimeType else { throw YouTubeMusicError.unavailable("The audio format changed while downloading. Retry the download.") }
                        stream = replacement
                        rememberLoudness(videoID: videoID, decibels: stream.loudnessDB)
                        continue
                    }
                    try handle.write(contentsOf: data)
                    offset += Int64(data.count)
                    downloading[track.id] = Double(offset) / Double(stream.length)
                }
                try handle.synchronize()
                try Task.checkCancellation()
                // Check the finished file before exposing it to the offline library.
                try FileManager.default.moveItem(at: partial, to: destination)
                let asset = AVURLAsset(url: destination)
                do {
                    guard try await asset.load(.isPlayable) else { throw YouTubeMusicError.badResponse }
                    var downloaded = track; downloaded.file = "downloads/\(filename)"
                    if let address = track.artworkURL {
                        for candidate in MusicArtworkSource.candidates(address, pixels: 1200) {
                            guard let url = URL(string: candidate), url.scheme == "https",
                                  let (art, response) = try? await http.send(URLRequest(url: url)), response.statusCode == 200,
                                  let file = try? saveArtwork(art) else { continue }
                            downloaded.artworkFile = file
                            break
                        }
                    }
                    try Task.checkCancellation()
                    let length = try await asset.load(.duration).seconds
                    if length.isFinite && length > 0 { downloaded.duration = length }
                    var values = snapshot.downloads ?? []
                    values.removeAll { $0.id == track.id }; values.append(downloaded); snapshot.downloads = values
                    remember(downloaded); persist(); toast("Downloaded \(track.title)")
                } catch { try? FileManager.default.removeItem(at: destination); throw error }
            } catch is CancellationError { }
            catch {
                var errors = snapshot.downloadErrors ?? [:]; errors[track.id] = error.localizedDescription; snapshot.downloadErrors = errors
            }
        }
    }
    func cancelDownload(_ id: String) {
        snapshot.pendingDownloads?.removeAll { $0.id == id }
        downloadTasks[id]?.cancel(); persist()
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
                            if let progress = store.downloading[track.id] { ProgressView(value: progress) }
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
                            Button { store.snapshot.downloadErrors?[id] = nil; store.persist() } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).accessibilityLabel("Dismiss download error")
                        }
                    }
                }
            }.padding(16).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
