import Foundation
import Combine
import AVFoundation
import MediaPlayer
import Network
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum AppTab: String, CaseIterable, Identifiable {
    case home = "Home", explore = "Explore", radio = "Radio", library = "Library", search = "Search"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .explore: return "square.grid.2x2.fill"
        case .radio: return "dot.radiowaves.left.and.right"
        case .library: return "music.note.house.fill"
        case .search: return "magnifyingglass"
        }
    }
}

enum PlayerMode { case artwork, lyrics, queue }

@MainActor
final class MusicStore: ObservableObject {
    // BitChord v1.10 PlaybackService overrides Media3's default to 10 seconds.
    static let previousRestartThreshold: TimeInterval = 10
    @Published var tab: AppTab = .home
    @Published var collection: MusicCollection?
    @Published var showsPlayer = false
    @Published var playerMode: PlayerMode = .artwork
    @Published var showsQueue = false
    @Published var showsSettings = false
    @Published var showsYouTube = false
    @Published var showsImporter = false
    @Published var showsDownloads = false
    @Published var showsSpotifyImport = false
    @Published var showsReplay = false
    @Published var replayLanding: ReplayChart?
    @Published private(set) var replayRevision = 0
    private(set) var replayHistory = ReplayHistory()
    private var listeningRecorder = ListeningRecorder()
    private var replayMetadata: [String: Track] = [:]
    private var replayLookups = Set<String>()
    @Published var showsPlaylistPrompt = false
    @Published var playlistName = ""
    @Published var playlistTrack: Track?
    @Published var downloading: [String: Double] = [:]
    var downloadTasks: [String: Task<Void, Never>] = [:]
    var downloadsPausedForNetwork: Set<String> = []
    @Published var downloadQuality: DownloadQuality = .high { didSet { persist() } }
    @Published var wifiOnlyDownloads = true {
        didSet {
            persist()
            if !restoring && oldValue != wifiOnlyDownloads {
                reconcileDownloadNetwork(restartActive: wifiOnlyDownloads)
            }
        }
    }
    var downloadNetworkAllowed: Bool { !wifiOnlyDownloads || meteredConnection == false }
    lazy var unmeteredDownloadHTTP = http.unmeteredOnly()
    lazy var unmeteredDownloadAPI = YouTubeMusicClient(http: unmeteredDownloadHTTP)
    lazy var unmeteredDownloadResolver = YouTubeStreamResolver(api: unmeteredDownloadAPI, http: unmeteredDownloadHTTP)
    @Published var libraryFilter = "All Songs"
    @Published var query = ""
    @Published var searchYouTube = false
    @Published var remoteTracks: [Track] = []
    @Published var searching = false
    @Published var searchError: String?
    @Published var message: String?
    @Published var notice: String?
    @Published var importing = false
    @Published var snapshot: LibrarySnapshot
    @Published var queue = PlaybackQueue() {
        didSet {
            if queueRemovalUndo != nil && oldValue != queue { clearQueueRemovalUndo() }
            updateNowPlaying()
            persist()
            schedulePrefetch()
        }
    }
    private struct QueueRemovalUndo {
        let queue: PlaybackQueue
        let count: Int
        let deadline: ContinuousClock.Instant
    }
    @Published private var queueRemovalUndo: QueueRemovalUndo?
    private var queueUndoExpiry: Task<Void, Never>?
    var undoableQueueRemovalCount: Int? { queueRemovalUndo?.count }
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var streamDescription = ""
    @Published var playbackRate: Float = 1 { didSet { cancelFade(); if isPlaying { player.rate = playbackRate }; updateNowPlaying(); persist() } }
    @Published var autoplayEnabled = true { didSet { persist() } }
    @Published var showQueueHistory = false { didSet { persist() } }
    @Published var streamingQuality = StreamingQualityPreferences(wifi: .high, cellular: .high) {
        didSet {
            if oldValue.bitrate(metered: meteredConnection == true) != streamingBitrate { refreshStreamPrefetch() }
            persist()
        }
    }
    private let networkMonitor = NWPathMonitor()
    @Published private var meteredConnection: Bool?
    var streamingBitrate: Int { streamingQuality.bitrate(metered: meteredConnection == true) }
    @Published var crossfadeSeconds: Double = 0 { didSet { persist() } }
    @Published var equalizer = EqualizerSettings() { didSet { updateEqualizer(); persist() } }
    @Published var loudness = LoudnessSettings() { didSet { updateLoudness(); persist() } }
    @Published private(set) var loudnessStatus = "Play a song to check its level"
    private var onDeviceSpeaker = false
    @Published private(set) var equalizerWarning: String?
    @Published private(set) var equalizerActive = false
    @Published var shuffleEnabled = false {
        didSet {
            if oldValue != shuffleEnabled { clearQueueRemovalUndo() }
            updateNowPlaying()
            persist()
        }
    }
    @Published var volume: Double = 0.7 {
        didSet { updateVolumes(); snapshot.volume = volume; persist() }
    }

    let storage: LibraryStorage
    let musicSession: YouTubeSessionStore
    let music: YouTubeMusicStore
    let streamResolver: YouTubeStreamResolver
    let lyricsClient: LyricsClient
    let http: YouTubeHTTP
    @Published var appearance = "System" { didSet { persist() } }
    @Published private(set) var sleepDeadline: ContinuousClock.Instant?
    @Published private(set) var sleepAfterTrack = false
    @Published var sleepTimerFadeOut = true { didSet { persist() } }
    @Published private(set) var lyricsOffsetMs = 0
    private var sleepTask: Task<Void, Never>?
    private var sleepGain: Float = 1
    lazy var youtubeAccount = YouTubeAccount(directory: storage.directory)
    let resources: URL
    private let systemIntegration: Bool
    let usesSystemVolume: Bool
    private(set) var player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var controlObserver: NSKeyValueObservation?
    private var loadedID: String?
    private let catalog: any MusicCatalog
    private var noticeTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var resourceLoader: YouTubeResourceLoader?
    private var playbackGeneration = UUID()
    private var wantsPlayback = false
    private var currentStream: ResolvedAudio?
    private var refusedClients = Set<String>()
    private var autoplayTask: Task<Void, Never>?
    private var autoplayRequest = UUID()
    private var autoplayAdvanceWhenReady = false
    private var persistenceTicks = 0
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var artworkID: String?
    private var artworkTask: Task<Void, Never>?
    private var restoring = true
    private var prefetchTask: Task<Void, Never>?
    private var prefetched: PreparedPlayback?
    private var fadeTask: Task<Void, Never>?
    private var outgoingPlayer: AVPlayer?
    private var outgoingLoader: YouTubeResourceLoader?
    private var audioProcessing: MusicAudioProcessing?
    private var outgoingAudioProcessing: MusicAudioProcessing?
    var equalizerFramesProcessed: UInt64 { audioProcessing?.framesProcessed ?? 0 }
    private var fadeProgress: Double = 1
    private struct PreparedPlayback {
        let entryID: UUID
        let player: AVPlayer
        let loader: YouTubeResourceLoader?
        let stream: ResolvedAudio?
        let audioProcessing: MusicAudioProcessing
    }

    var tracks: [Track] {
        var seen = Set<String>()
        return (snapshot.imported + (snapshot.downloads ?? []) + (snapshot.savedTracks ?? [])).filter { seen.insert($0.id).inserted }
    }
    var current: Track { queue.current ?? .stopped }
    var favorites: [Track] { tracks.filter { snapshot.favorites.contains($0.id) } }
    var recent: [Track] { snapshot.recentIDs.compactMap { id in tracks.first { $0.id == id } } }
    var visibleLibrary: [Track] {
        switch libraryFilter {
        case "Favorites": return favorites
        case "Imported": return snapshot.imported
        case "Downloads": return snapshot.downloads ?? []
        default: return tracks
        }
    }
    var searchResults: [Track] { searchYouTube ? remoteTracks : DemoCatalog.search(query, in: tracks) }

    init(storage: LibraryStorage, resources: URL, catalog: any MusicCatalog = YouTubeCatalog(), http: YouTubeHTTP = .live(), systemIntegration: Bool = true, usesSystemVolume: Bool = true) {
        self.storage = storage
        self.resources = resources
        self.systemIntegration = systemIntegration
        #if os(iOS)
        self.usesSystemVolume = usesSystemVolume && systemIntegration
        #else
        self.usesSystemVolume = false
        #endif
        self.catalog = catalog
        self.http = http
        musicSession = YouTubeSessionStore(directory: storage.directory)
        let api = YouTubeMusicClient(http: http)
        music = YouTubeMusicStore(api: api, sessions: musicSession)
        streamResolver = YouTubeStreamResolver(api: api, http: http)
        lyricsClient = LyricsClient(http: http)
        var loadFailure: String?
        do { snapshot = try storage.load() }
        catch { snapshot = LibrarySnapshot(); loadFailure = "Your saved library could not be read. Its file has been kept. \(error.localizedDescription)" }
        replayHistory = ReplayHistory(buckets: snapshot.backupArchive?.listening ?? [])
        volume = min(1, max(0, snapshot.volume))
        playbackRate = snapshot.playbackRate ?? 1
        autoplayEnabled = snapshot.autoplayEnabled ?? true
        showQueueHistory = snapshot.showQueueHistory ?? false
        appearance = snapshot.appearance ?? "System"
        streamingQuality = snapshot.streamingPreferences
        downloadQuality = snapshot.effectiveDownloadQuality
        wifiOnlyDownloads = snapshot.wifiOnlyDownloads ?? true
        crossfadeSeconds = snapshot.crossfadeSeconds ?? 0
        sleepTimerFadeOut = snapshot.sleepTimerFadeOut ?? true
        lyricsOffsetMs = LyricsOffset.clamped(snapshot.lyricsOffsetMs ?? 0)
        equalizer = snapshot.equalizer?.normalized ?? EqualizerSettings()
        loudness = snapshot.loudness ?? LoudnessSettings()
        #if os(iOS)
        onDeviceSpeaker = AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.builtInSpeaker, .builtInReceiver].contains($0.portType) }
        #endif
        player.volume = PlaybackVolume.decks(volume: volume, systemControlled: self.usesSystemVolume, progress: 1).incoming
        queue.start(snapshot.queueTracks ?? [], at: snapshot.queueIndex ?? 0, tiers: snapshot.queueTiers,
                    contextOrder: snapshot.queueContextOrder)
        queue.repeatMode = snapshot.queueRepeat ?? .off
        shuffleEnabled = snapshot.queueShuffle ?? false
        position = snapshot.queuePosition ?? 0
        duration = snapshot.queueDuration ?? queue.current?.duration ?? 0
        message = loadFailure
        observePlayer()
        if systemIntegration { configureRemoteCommands() }
        if systemIntegration {
            networkMonitor.pathUpdateHandler = { [weak self] path in
                let metered = path.status == .satisfied ? path.isExpensive : nil
                Task { @MainActor in self?.updateStreamingNetwork(metered: metered) }
            }
            networkMonitor.start(queue: DispatchQueue(label: "BitChord.NetworkPath"))
        } else { meteredConnection = false }
        restoring = false
        resumeDownloads()
    }

    deinit { networkMonitor.cancel() }

    func updateStreamingNetwork(metered: Bool?) {
        guard meteredConnection != metered else { return }
        let previous = streamingBitrate
        meteredConnection = metered
        if previous != streamingBitrate { refreshStreamPrefetch() }
        reconcileDownloadNetwork()
    }

    private func refreshStreamPrefetch() {
        guard !restoring else { return }
        cancelPrefetch()
        schedulePrefetch()
    }

    /// The lyric sweep follows the media clock every display frame, not the
    /// quarter-second published clock used for labels and persistence.
    var lyricPlaybackTime: Double {
        guard isPlaying, loadedID == current.id else { return position }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : position
    }

    var playbackDetails: (item: AVPlayerItem, source: String, streamBitrate: Int?, client: String?)? {
        guard loadedID == current.id, let item = player.currentItem, item.status != .failed else { return nil }
        if let stream = currentStream {
            let source = stream.isHLS ? "YouTube Music (HLS)" : "YouTube Music"
            return (item, source, stream.bitrate > 0 ? stream.bitrate : nil, stream.client)
        }
        return (item, current.isYouTube ? "Downloaded audio" : "Local audio", nil, nil)
    }

    func setLyricsOffset(_ milliseconds: Int) {
        let offset = LyricsOffset.clamped(milliseconds)
        guard lyricsOffsetMs != offset else { return }
        lyricsOffsetMs = offset
        persist()
    }

    private func observePlayer() {
        let playerObserved = player
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self, weak playerObserved] time in
            Task { @MainActor in
                guard let self else { return }
                let seconds = time.seconds
                guard self.player === playerObserved, self.loadedID != nil else { return }
                if seconds.isFinite { self.position = max(0, seconds) }
                if let length = self.player.currentItem?.duration.seconds, length.isFinite, length > 0 { self.duration = length }
                self.sampleListening()
                self.checkCrossfade()
                if self.audioProcessing?.formatUnsupported == true { self.equalizerWarning = "Audio processing is unavailable for this track’s format." }
                let processing = (self.audioProcessing?.framesProcessed ?? 0) > 0 && self.audioProcessing?.formatUnsupported != true
                if self.equalizerActive != processing { self.equalizerActive = processing }
                self.updateLoudnessStatus()
                self.persistenceTicks += 1
                if self.persistenceTicks >= 20 { self.persistenceTicks = 0; self.persist() }
            }
        }
        controlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.player === player else { return }
                let status = self.player.timeControlStatus
                self.isPlaying = status == .playing
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate || (self.wantsPlayback && self.playbackTask != nil && self.loadedID == nil)
                if status != .playing { self.listeningRecorder.stopped(); self.persist() }
                self.updateNowPlaying()
            }
        }
    }

    func tracks(in collection: MusicCollection) -> [Track] {
        let ids = snapshot.playlists.first { $0.id.uuidString == collection.id }?.trackIDs ?? collection.trackIDs
        return ids.compactMap { id in tracks.first { $0.id == id } }
    }
    func removeTrack(at index: Int, from collection: MusicCollection) {
        guard let playlistIndex = snapshot.playlists.firstIndex(where: { $0.id.uuidString == collection.id }) else { return }
        // The visible list can omit missing files and contain the same song more
        // than once. Map its row back to one occurrence in the saved playlist.
        let available = Set(tracks.map(\.id))
        let ids = snapshot.playlists[playlistIndex].trackIDs
        let visibleIndices = ids.indices.filter { available.contains(ids[$0]) }
        guard visibleIndices.indices.contains(index) else { return }
        snapshot.playlists[playlistIndex].trackIDs.remove(at: visibleIndices[index])
        if self.collection?.id == collection.id {
            self.collection?.trackIDs = snapshot.playlists[playlistIndex].trackIDs
            self.collection?.subtitle = "Your playlist · \(visibleIndices.count - 1) songs"
        }
        persist()
    }
    func selectTab(_ tab: AppTab) { self.tab = tab; collection = nil; music.closeDetail() }
    func favorite(_ track: Track) -> Bool {
        if let id = track.videoID, musicSession.connected { return music.likedIDs.contains(id) }
        return snapshot.favorites.contains(track.id)
    }
    func toggleFavorite(_ track: Track) {
        if let videoID = track.videoID, musicSession.connected {
            guard !music.pendingLikes.contains(videoID) else { return }
            let liked = !favorite(track)
            Task {
                do {
                    try await music.setLiked(track, liked: liked)
                    if liked { remember(track) }
                    toast(liked ? "Added to Liked Songs" : "Removed from Liked Songs")
                } catch { message = error.localizedDescription }
            }
            return
        }
        if favorite(track) { snapshot.favorites.remove(track.id) }
        else { snapshot.favorites.insert(track.id); remember(track) }
        persist()
    }
    func play(_ track: Track, among context: [Track]? = nil) {
        let list = context ?? (track.isYouTube ? [track] : tracks.filter { !$0.isYouTube })
        let selection = list.firstIndex(where: { $0.id == track.id })
        play(selection == nil ? [track] : list, at: selection ?? 0)
    }
    // Select an occurrence, not just a song ID: playlists may contain duplicates.
    func play(_ songs: [Track], at index: Int, shuffle: Bool? = nil) {
        guard songs.indices.contains(index) else { return }
        if let shuffle { shuffleEnabled = shuffle }
        queue.start(songs, at: index, shuffled: shuffleEnabled)
        prepareCurrent(autoplay: true)
    }
    func playCollection(_ songs: [Track], shuffle: Bool) {
        guard let first = shuffle ? songs.indices.randomElement() : songs.indices.first else { return }
        play(songs, at: first, shuffle: shuffle)
    }
    func playCollection(_ collection: MusicCollection, shuffle: Bool = false) {
        playCollection(tracks(in: collection), shuffle: shuffle)
    }
    func togglePlayback() {
        if isPlaying || isBuffering { pause() }
        else { resume() }
    }
    func resume() {
        guard queue.current != nil else { return }
        clearQueueRemovalUndo()
        wantsPlayback = true
        if isBuffering && playbackTask != nil { return }
        if loadedID == current.id, player.currentItem?.status != .failed {
            #if os(iOS)
            guard activateAudioSession() else { return }
            #endif
            player.playImmediately(atRate: playbackRate)
        }
        else { prepareCurrent(autoplay: true, resumeAt: position) }
    }
    func pause() {
        clearQueueRemovalUndo()
        listeningRecorder.stopped()
        cancelFade()
        wantsPlayback = false
        player.pause()
        isPlaying = false
        isBuffering = false
        updateNowPlaying()
        persist()
    }
    func next(automatically: Bool = false) {
        if automatically && sleepAfterTrack {
            setSleepTimer(minutes: nil)
            seek(0)
            pause()
            return
        }
        if automatically, queue.repeatMode != .one, let prefetched,
           queue.upcoming.first?.id == prefetched.entryID, prefetched.player.currentItem?.status == .readyToPlay {
            promote(prefetched, fade: 0); return
        }
        if queue.advance(automatically: automatically) { prepareCurrent(autoplay: true) }
        else if automatically && autoplayEnabled && current.isYouTube { appendAutoplay(andPlay: true) }
        else { pause(); if automatically { seek(0) } }
    }
    func previous() {
        if position > Self.previousRestartThreshold { seek(0) }
        else { queue.previous(); prepareCurrent(autoplay: true) }
    }
    func selectQueue(_ entry: QueueEntry) {
        guard queue.select(entry.id) else { return }
        prepareCurrent(autoplay: true)
    }
    func replayQueueHistory(_ entry: QueueEntry) {
        guard queue.replayHistory(entry.id) else { return }
        prepareCurrent(autoplay: true)
    }
    func removeQueueEntries(_ ids: Set<UUID>) {
        let before = queue
        var remaining = before
        remaining.remove(ids)
        let count = before.entries.count - remaining.entries.count
        guard count > 0 else { return }
        clearQueueRemovalUndo()
        queue = remaining
        guard outgoingPlayer == nil else { return }
        let deadline = ContinuousClock.now + .milliseconds(4_500)
        queueRemovalUndo = QueueRemovalUndo(queue: before, count: count, deadline: deadline)
        queueUndoExpiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.clearQueueRemovalUndo()
        }
    }
    func undoQueueRemoval() {
        guard let undo = queueRemovalUndo else { return }
        clearQueueRemovalUndo()
        guard ContinuousClock.now < undo.deadline, outgoingPlayer == nil else { return }
        // Queue publication refreshes prefetch and metadata. The playing deck
        // and transport position stay in place because the edit spared its row.
        queue = undo.queue
    }
    private func clearQueueRemovalUndo() {
        guard queueRemovalUndo != nil else { return }
        queueUndoExpiry?.cancel()
        queueUndoExpiry = nil
        queueRemovalUndo = nil
    }
    func enqueue(_ track: Track, next: Bool = false) {
        queue.append(track, next: next)
        remember(track); persist()
        toast(next ? "Playing next: \(track.title)" : "Added to queue: \(track.title)")
    }
    func toggleShuffle() {
        setShuffle(!shuffleEnabled)
        if shuffleEnabled { toast("Upcoming songs shuffled") }
        else { toast("Shuffle off") }
    }
    func setShuffle(_ enabled: Bool) {
        guard shuffleEnabled != enabled else { return }
        let keepingNext = outgoingPlayer != nil || (loadedID == current.id && duration > 1 && duration - position <= 5)
        if enabled { queue.shuffleUpcoming(keepingNext: keepingNext) }
        else { queue.restoreContextOrder(keepingNext: keepingNext) }
        shuffleEnabled = enabled
    }
    func seek(_ seconds: Double) {
        guard seconds.isFinite else { return }
        clearQueueRemovalUndo()
        cancelFade()
        // A stream may not have exposed its duration when a saved seek is
        // restored. Do not clamp that seek to the one-second loading range.
        position = duration > 1 ? min(duration, max(0, seconds)) : max(0, seconds)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying()
    }
    func mediaURL(for track: Track) -> URL? {
        if let downloaded = snapshot.downloads?.first(where: { $0.id == track.id }), let file = downloaded.file {
            if let url = storage.localURL(file), FileManager.default.fileExists(atPath: url.path) { return url }
        }
        guard let file = track.file else { return nil }
        if file.hasPrefix("imports/") || file.hasPrefix("downloads/") { return storage.localURL(file) }
        guard !file.contains("/"), !file.contains("..") else { return nil }
        return resources.appendingPathComponent("Audio").appendingPathComponent(file)
    }
    private func prepareCurrent(autoplay: Bool, resumeAt: Double = 0) {
        clearQueueRemovalUndo()
        autoplayTask?.cancel(); autoplayTask = nil; autoplayRequest = UUID(); autoplayAdvanceWhenReady = false
        listeningRecorder.stopped()
        cancelFade(); cancelPrefetch()
        playbackTask?.cancel(); resourceLoader?.cancel(); resourceLoader = nil; audioProcessing = nil; equalizerWarning = nil; equalizerActive = false
        playbackGeneration = UUID(); let generation = playbackGeneration
        wantsPlayback = autoplay; refusedClients = []; currentStream = nil
        player.pause(); player.replaceCurrentItem(with: nil); loadedID = nil
        position = 0; duration = max(1, current.duration); isPlaying = false; isBuffering = autoplay
        remember(current)
        if let url = mediaURL(for: current), FileManager.default.fileExists(atPath: url.path) {
            streamDescription = current.isYouTube ? "Downloaded · Offline" : "Local audio"
            playbackTask = Task {
                normalizeDownloadedAudio(current, at: url)
                let item = AVPlayerItem(url: url)
                let processing = await MusicAudioProcessing.attach(to: item, settings: equalizer, isHLS: false,
                    videoID: current.videoID, loudnessDB: cachedLoudness(for: current), loudness: loudness, onDeviceSpeaker: onDeviceSpeaker)
                guard !Task.isCancelled, generation == playbackGeneration else { return }
                audioProcessing = processing; updateEqualizer()
                install(item, autoplay: wantsPlayback)
                if resumeAt > 0 { seek(resumeAt) }
                playbackTask = nil
            }
        } else if let videoID = current.videoID {
            resolveCurrent(videoID: videoID, generation: generation, resumeAt: resumeAt)
        } else {
            pause(); message = "This audio file is missing. Import it again from Library."
        }
    }
    private func resolveCurrent(videoID: String, generation: UUID, resumeAt: Double = 0) {
        playbackTask = Task {
            do {
                await music.api.setSession(musicSession.current)
                let stream = try await streamResolver.resolve(videoID, maxBitrate: streamingBitrate, excluding: refusedClients)
                try Task.checkCancellation()
                guard generation == playbackGeneration, current.videoID == videoID else { return }
                currentStream = stream
                rememberLoudness(videoID: videoID, decibels: stream.loudnessDB)
                streamDescription = "YouTube Music · \(stream.isHLS ? "HLS" : "AAC")\(stream.bitrate > 0 ? " · \(stream.bitrate / 1000) kbps" : "")"
                let item: AVPlayerItem
                if stream.isHLS {
                    item = AVPlayerItem(asset: AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]))
                } else {
                    let loader = YouTubeResourceLoader(stream: stream)
                    resourceLoader = loader; item = AVPlayerItem(asset: loader.makeAsset())
                }
                let processing = await MusicAudioProcessing.attach(to: item, settings: equalizer, isHLS: stream.isHLS,
                    videoID: videoID, loudnessDB: stream.loudnessDB ?? cachedLoudness(for: current), loudness: loudness, onDeviceSpeaker: onDeviceSpeaker)
                try Task.checkCancellation()
                guard generation == playbackGeneration else { return }
                audioProcessing = processing; updateEqualizer()
                install(item, autoplay: wantsPlayback)
                if resumeAt > 0 { seek(resumeAt) }
            } catch is CancellationError { }
            catch {
                guard generation == playbackGeneration else { return }
                pause(); message = error.localizedDescription
            }
            if generation == playbackGeneration { playbackTask = nil }
        }
    }
    private func install(_ item: AVPlayerItem, autoplay: Bool) {
        #if os(iOS)
        guard activateAudioSession() else { return }
        #endif
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in guard let self, self.player.currentItem === item else { return }; self.next(automatically: true) }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .failed {
                let detail = item.error?.localizedDescription ?? "The audio format is not supported."
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    self.playbackFailed(detail)
                }
            }
        }
        if player.currentItem !== item { player.replaceCurrentItem(with: item) }
        position = 0; duration = max(1, current.duration); loadedID = current.id
        snapshot.recentIDs.removeAll { $0 == current.id }
        snapshot.recentIDs.insert(current.id, at: 0)
        snapshot.recentIDs = Array(snapshot.recentIDs.prefix(20))
        persist()
        if autoplay { player.playImmediately(atRate: playbackRate) }
        updateNowPlaying()
        schedulePrefetch()
        if current.isYouTube && queue.upcoming.count < 3 && autoplayEnabled { appendAutoplay(andPlay: false) }
    }
    private func playbackFailed(_ detail: String) {
        if let stream = currentStream, let videoID = current.videoID, refusedClients.count < 2 {
            refusedClients.insert(stream.client)
            let elapsed = position
            resourceLoader?.cancel(); resourceLoader = nil; isBuffering = wantsPlayback
            resolveCurrent(videoID: videoID, generation: playbackGeneration, resumeAt: elapsed)
        } else { pause(); message = "Could not play this track. \(detail)" }
    }
    private func schedulePrefetch() {
        guard !restoring, loadedID != nil, let entry = queue.upcoming.first, queue.repeatMode != .one else { cancelPrefetch(); return }
        if prefetched?.entryID == entry.id { return }
        prefetchTask?.cancel()
        let generation = playbackGeneration
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Let the playing song establish its buffer before preparing the next.
                try await Task.sleep(for: .seconds(1))
                let item: AVPlayerItem
                var loader: YouTubeResourceLoader?
                var stream: ResolvedAudio?
                if let local = mediaURL(for: entry.track), FileManager.default.fileExists(atPath: local.path) {
                    normalizeDownloadedAudio(entry.track, at: local)
                    item = AVPlayerItem(url: local)
                }
                else if let videoID = entry.track.videoID {
                    let resolved = try await streamResolver.resolve(videoID, maxBitrate: streamingBitrate)
                    stream = resolved
                    rememberLoudness(videoID: videoID, decibels: resolved.loudnessDB)
                    if resolved.isHLS { item = AVPlayerItem(asset: AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": resolved.headers])) }
                    else { let source = YouTubeResourceLoader(stream: resolved); loader = source; item = AVPlayerItem(asset: source.makeAsset()) }
                } else { return }
                try Task.checkCancellation()
                guard generation == playbackGeneration, queue.upcoming.first?.id == entry.id else { loader?.cancel(); return }
                let processing = await MusicAudioProcessing.attach(to: item, settings: equalizer, isHLS: stream?.isHLS ?? false,
                    videoID: entry.track.videoID, loudnessDB: stream?.loudnessDB ?? cachedLoudness(for: entry.track), loudness: loudness, onDeviceSpeaker: onDeviceSpeaker)
                try Task.checkCancellation()
                guard generation == playbackGeneration, queue.upcoming.first?.id == entry.id else { loader?.cancel(); return }
                processing.update(equalizer)
                processing.updateLoudness(loudness, onDeviceSpeaker: onDeviceSpeaker)
                let preparedPlayer = AVPlayer(playerItem: item)
                preparedPlayer.volume = 0
                preparedPlayer.automaticallyWaitsToMinimizeStalling = true
                prefetched?.loader?.cancel()
                prefetched = PreparedPlayback(entryID: entry.id, player: preparedPlayer, loader: loader, stream: stream, audioProcessing: processing)
                // AVPlayer raises an Objective-C exception if preroll is asked
                // for while its status is still unknown; wait for readiness.
                for _ in 0..<50 where preparedPlayer.status == .unknown {
                    try await Task.sleep(for: .milliseconds(100))
                }
                try Task.checkCancellation()
                if preparedPlayer.status == .readyToPlay, prefetched?.entryID == entry.id {
                    preparedPlayer.preroll(atRate: playbackRate) { _ in }
                }
            } catch { /* Playback resolves again on selection; prefetch must not interrupt the current song. */ }
        }
    }
    private func cancelPrefetch() {
        prefetchTask?.cancel(); prefetchTask = nil
        prefetched?.player.cancelPendingPrerolls(); prefetched?.player.pause(); prefetched?.loader?.cancel(); prefetched = nil
    }
    private func checkCrossfade() {
        guard crossfadeSeconds > 0, wantsPlayback, isPlaying, !sleepAfterTrack, outgoingPlayer == nil,
              queue.repeatMode != .one, duration > crossfadeSeconds * 2,
              let prefetched, prefetched.entryID == queue.upcoming.first?.id,
              prefetched.player.currentItem?.status == .readyToPlay else { return }
        let remaining = duration - position
        if remaining > 0 && remaining <= crossfadeSeconds { promote(prefetched, fade: remaining / Double(playbackRate)) }
    }
    private func promote(_ prepared: PreparedPlayback, fade: Double) {
        guard queue.upcoming.first?.id == prepared.entryID, let item = prepared.player.currentItem else { return }
        listeningRecorder.stopped()
        let previous = player
        let previousLoader = resourceLoader
        let previousProcessing = audioProcessing
        if let timeObserver { previous.removeTimeObserver(timeObserver); self.timeObserver = nil }
        controlObserver = nil; statusObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        prefetchTask?.cancel(); prefetchTask = nil; prefetched = nil
        loadedID = nil
        _ = queue.advance()
        playbackGeneration = UUID()
        player = prepared.player; resourceLoader = prepared.loader; currentStream = prepared.stream
        audioProcessing = prepared.audioProcessing
        refusedClients = []
        observePlayer()
        if fade > 0 { outgoingPlayer = previous; outgoingLoader = previousLoader; outgoingAudioProcessing = previousProcessing; fadeProgress = 0 }
        else { previous.pause(); previousLoader?.cancel(); fadeProgress = 1 }
        streamDescription = prepared.stream.map { "YouTube Music · \($0.isHLS ? "HLS" : "AAC") · \($0.bitrate / 1000) kbps" } ?? (current.isYouTube ? "Downloaded · Offline" : "Local audio")
        remember(current)
        updateVolumes()
        updateEqualizer()
        install(item, autoplay: wantsPlayback)
        if fade > 0 {
            fadeTask = Task { [weak self] in
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    guard let self else { return }
                    let elapsedTime = start.duration(to: .now).components
                    let elapsed = Double(elapsedTime.attoseconds) / 1e18 + Double(elapsedTime.seconds)
                    fadeProgress = min(1, elapsed / fade); updateVolumes()
                    if fadeProgress >= 1 { cancelFade(); return }
                    do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                }
            }
        }
    }
    private func updateVolumes() {
        let gains = PlaybackVolume.decks(volume: volume, systemControlled: usesSystemVolume, progress: fadeProgress)
        player.volume = gains.incoming * sleepGain
        outgoingPlayer?.volume = gains.outgoing * sleepGain
        updateLoudness()
    }
    private func updateEqualizer() {
        audioProcessing?.update(equalizer); prefetched?.audioProcessing.update(equalizer); outgoingAudioProcessing?.update(equalizer)
        equalizerWarning = audioProcessing?.warning
        updateLoudness()
    }
    private func updateLoudness() {
        // Each processor retains its own metadata when the prepared player is
        // promoted. Never normalize the outgoing song using the incoming level.
        let trim = outgoingPlayer == nil ? Float(1) : LoudnessSettings.blendTrim(progress: fadeProgress)
        audioProcessing?.updateLoudness(loudness, onDeviceSpeaker: onDeviceSpeaker, blendTrim: trim)
        outgoingAudioProcessing?.updateLoudness(loudness, onDeviceSpeaker: onDeviceSpeaker, blendTrim: trim)
        prefetched?.audioProcessing.updateLoudness(loudness, onDeviceSpeaker: onDeviceSpeaker)
        updateLoudnessStatus()
    }
    private func updateLoudnessStatus() {
        let status: String
        if !loudness.enabled { status = "Off" }
        else if loudness.skipDeviceSpeaker && onDeviceSpeaker { status = "Skipped on device speaker" }
        else if audioProcessing?.loudnessDB == nil { status = loadedID == nil ? "Play a song to check its level" : "No loudness data for this song" }
        else if let warning = audioProcessing?.warning { status = warning }
        else if audioProcessing?.formatUnsupported == true { status = "Unavailable for this audio format" }
        else if let measured = audioProcessing?.statistics.first(where: { $0.frames > 0 && $0.formatSupported == 1 }) {
            status = String(format: "Applied %+.1f dB", 20 * log10(Double(measured.loudnessGain)))
        } else { status = "Waiting for playback" }
        if loudnessStatus != status { loudnessStatus = status }
    }
    private func cachedLoudness(for track: Track) -> Double? { track.videoID.flatMap { snapshot.loudnessByVideoID?[$0] } }
    func rememberLoudness(videoID: String, decibels: Double?) {
        guard let decibels, decibels.isFinite, snapshot.loudnessByVideoID?[videoID] != decibels else { return }
        var values = snapshot.loudnessByVideoID ?? [:]; values[videoID] = decibels
        snapshot.loudnessByVideoID = values
        for processing in [audioProcessing, outgoingAudioProcessing, prefetched?.audioProcessing] {
            processing?.rememberLoudness(videoID: videoID, decibels: decibels)
        }
        updateLoudness()
        persist()
    }
    private func cancelFade() {
        fadeTask?.cancel(); fadeTask = nil
        outgoingPlayer?.pause(); outgoingPlayer = nil
        outgoingLoader?.cancel(); outgoingLoader = nil
        outgoingAudioProcessing = nil
        fadeProgress = 1; updateVolumes()
    }
    private func loadSystemArtwork() {
        let track = current
        let localArtwork = track.artworkFile ?? snapshot.downloads?.first(where: { $0.id == track.id })?.artworkFile
        let identity = [track.id, track.artworkURL ?? "", localArtwork ?? ""].joined(separator: "\n")
        guard artworkID != identity else { return }
        artworkTask?.cancel(); artworkID = identity; nowPlayingArtwork = nil
        artworkTask = Task {
            @MainActor func publish(_ image: CGImage) {
                guard !Task.isCancelled, artworkID == identity, current.id == track.id else { return }
                nowPlayingArtwork = NowPlayingArtwork.mediaItem(image)
                updateNowPlaying()
            }
            var image: CGImage?
            if let file = localArtwork, let url = storage.localURL(file), let data = try? Data(contentsOf: url) {
                image = NowPlayingArtwork.decode(data)
                if let image { publish(image) }
            }
            if let address = track.artworkURL,
               let remote = await NowPlayingArtwork.remoteImage(address, http: http) {
                // A cached offline thumbnail must not prevent a sharper online cover.
                if remote.width * remote.height > (image.map { $0.width * $0.height } ?? 0) {
                    publish(remote)
                }
            } else if image == nil && !track.isYouTube {
                guard !Task.isCancelled, artworkID == identity else { return }
                let renderer = ImageRenderer(content: Artwork(index: track.artwork).frame(width: 512, height: 512))
                renderer.scale = 3
                if let fallback = renderer.cgImage { publish(fallback) }
            }
        }
    }
    func remember(_ track: Track) {
        guard track.isYouTube else { return }
        var values = snapshot.savedTracks ?? []
        if let index = values.firstIndex(where: { $0.id == track.id }) { values[index] = track } else { values.append(track) }
        snapshot.savedTracks = values
    }
    func startRadio(_ track: Track) {
        playFromSearch(track)
        if track.isYouTube { toast("Playing song radio") }
    }
    func playFromSearch(_ track: Track) {
        // Search hits are independent choices, not a playlist. Start the
        // chosen song immediately while YouTube builds its recommendation mix.
        play([track], at: 0)
        if track.isYouTube { appendAutoplay(andPlay: false, reportFailure: true) }
    }
    private func appendAutoplay(andPlay: Bool, reportFailure: Bool = false) {
        guard let id = current.videoID else { if andPlay { pause() }; return }
        if autoplayTask != nil { autoplayAdvanceWhenReady = autoplayAdvanceWhenReady || andPlay; return }
        autoplayAdvanceWhenReady = andPlay
        let entry = queue.entries.indices.contains(queue.index) ? queue.entries[queue.index].id : nil
        let account = musicSession.selectedID
        let request = UUID(); autoplayRequest = request
        autoplayTask = Task {
            defer { if autoplayRequest == request { autoplayTask = nil; autoplayAdvanceWhenReady = false } }
            do {
                await music.api.setSession(musicSession.current)
                let page = try await music.api.radio(id)
                try Task.checkCancellation()
                guard autoplayRequest == request, musicSession.selectedID == account,
                      current.videoID == id, queue.entries.indices.contains(queue.index), queue.entries[queue.index].id == entry else { return }
                var seen = Set(queue.entries.map(\.track.id))
                let additions = page.tracks.filter { seen.insert($0.id).inserted }
                if !additions.isEmpty {
                    additions.forEach { remember($0) }
                    queue.appendRecommendations(additions)
                }
                if autoplayAdvanceWhenReady { if !queue.upcoming.isEmpty { next() } else { pause() } }
            } catch is CancellationError { }
            catch {
                guard autoplayRequest == request, musicSession.selectedID == account else { return }
                if autoplayAdvanceWhenReady { pause() }
                if autoplayAdvanceWhenReady || reportFailure { message = "Could not load song recommendations. \(error.localizedDescription)" }
            }
        }
    }
    func performSearch() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        remoteTracks = []; searchError = nil
        guard searchYouTube, !term.isEmpty else { searching = false; return }
        searching = true
        do {
            try await Task.sleep(for: .milliseconds(400))
            let result = try await catalog.search(term)
            try Task.checkCancellation()
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == term, searchYouTube else { return }
            remoteTracks = result; searching = false
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled, query.trimmingCharacters(in: .whitespacesAndNewlines) == term, searchYouTube else { return }
            searchError = error.localizedDescription; searching = false
        }
    }
    func importAudio(_ urls: [URL]) async {
        importing = true
        defer { importing = false }
        var added = 0
        var failures: [String] = []
        for url in urls {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            do {
                let asset = AVURLAsset(url: url)
                let playable = try await asset.load(.isPlayable)
                guard playable else { throw CocoaError(.fileReadCorruptFile) }
                let duration = try await asset.load(.duration).seconds
                guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
                let identifier = UUID().uuidString
                let relative = "imports/\(identifier).\(url.pathExtension)"
                let destination = storage.directory.appendingPathComponent(relative)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: destination)
                let metadata = await ImportedAudioMetadata.read(asset)
                let cover = metadata.artwork.flatMap { try? saveArtwork($0) }
                snapshot.imported.append(Track(id: identifier, title: metadata.title ?? url.deletingPathExtension().lastPathComponent,
                                              artist: metadata.artist ?? "Unknown artist", album: metadata.album ?? "", duration: duration,
                                              artwork: snapshot.imported.count % 8, file: relative, artworkFile: cover))
                added += 1
            } catch { failures.append(url.lastPathComponent) }
        }
        persist()
        tab = .library; collection = nil; libraryFilter = "Imported"
        if added > 0 { toast("Imported \(added) \(added == 1 ? "song" : "songs")") }
        if !failures.isEmpty { message = "Could not import \(failures.joined(separator: ", ")). Choose a playable audio file such as MP3, M4A, WAV, or FLAC." }
    }
    func savePlaylist() {
        let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !queue.entries.isEmpty else { return }
        createLocalPlaylist(name, tracks: queue.entries.map(\.track))
        playlistName = ""
    }
    func createLocalPlaylist(_ name: String, tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        snapshot.playlists.append(SavedPlaylist(name: name, trackIDs: tracks.map(\.id)))
        tracks.forEach { remember($0) }
        persist()
        toast("Playlist saved to your library")
    }
    func addToLocalPlaylist(_ id: UUID, tracks: [Track]) -> Bool {
        guard !tracks.isEmpty, let index = snapshot.playlists.firstIndex(where: { $0.id == id }) else { return false }
        snapshot.playlists[index].trackIDs.append(contentsOf: tracks.map(\.id))
        tracks.forEach { remember($0) }
        persist()
        toast("Added to playlist")
        return true
    }
    func saveYouTubePlaylist() {
        let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = queue.entries.compactMap(\.track.videoID)
        guard !name.isEmpty, ids.count == queue.entries.count, !ids.isEmpty else { return }
        Task {
            do {
                await music.api.setSession(musicSession.current)
                _ = try await music.api.createPlaylist(name, videoIDs: ids)
                playlistName = ""; toast("Playlist saved to YouTube Music"); await music.loadLibrary()
            } catch { message = error.localizedDescription }
        }
    }
    private func currentSnapshot() -> LibrarySnapshot {
        var snapshot = snapshot
        if !replayHistory.isEmpty || snapshot.backupArchive != nil {
            var archive = snapshot.backupArchive ?? BitChordBackup()
            archive.listening = replayHistory.buckets
            snapshot.backupArchive = archive
        }
        snapshot.volume = volume
        snapshot.crossfadeSeconds = crossfadeSeconds
        snapshot.sleepTimerFadeOut = sleepTimerFadeOut
        snapshot.lyricsOffsetMs = lyricsOffsetMs
        snapshot.equalizer = equalizer.normalized
        snapshot.loudness = loudness
        snapshot.playbackRate = playbackRate
        snapshot.autoplayEnabled = autoplayEnabled
        snapshot.showQueueHistory = showQueueHistory
        snapshot.appearance = appearance
        snapshot.audioQuality = streamingQuality.wifi.bitrate
        snapshot.streamingQualityWiFi = streamingQuality.wifi
        snapshot.streamingQualityCellular = streamingQuality.cellular
        snapshot.downloadQuality = downloadQuality
        snapshot.wifiOnlyDownloads = wifiOnlyDownloads
        snapshot.queueTracks = queue.entries.map(\.track)
        snapshot.queueTiers = queue.entries.map(\.tier)
        snapshot.queueContextOrder = queue.entries.map(\.contextOrder)
        snapshot.queueIndex = queue.index
        snapshot.queuePosition = position
        snapshot.queueDuration = duration
        snapshot.queueRepeat = queue.repeatMode
        snapshot.queueShuffle = shuffleEnabled
        return snapshot
    }
    func persist() {
        guard !restoring else { return }
        snapshot = currentSnapshot()
        do { try storage.save(snapshot) }
        catch { message = "Your changes could not be saved: \(error.localizedDescription)" }
    }
    func makeBackup() -> BitChordBackup { BitChordBackup.export(currentSnapshot()) }
    func restoreBackup(_ backup: BitChordBackup) throws {
        let valid = try backup.validated()
        let replacement = valid.restoring(into: currentSnapshot())
        // Commit settings and retained Replay data in one atomic write before
        // changing the live player. Failed validation or storage leaves it intact.
        try storage.save(replacement)
        let previousBitrate = streamingBitrate
        let previouslyWiFiOnly = wifiOnlyDownloads
        restoring = true
        defer {
            restoring = false
            if previousBitrate != streamingBitrate { refreshStreamPrefetch() }
            if previouslyWiFiOnly != wifiOnlyDownloads {
                reconcileDownloadNetwork(restartActive: wifiOnlyDownloads)
            }
        }
        snapshot = replacement
        replayHistory = ReplayHistory(buckets: valid.listening)
        listeningRecorder.stopped()
        replayRevision += 1
        volume = replacement.volume
        playbackRate = replacement.playbackRate ?? 1
        autoplayEnabled = replacement.autoplayEnabled ?? true
        showQueueHistory = replacement.showQueueHistory ?? false
        appearance = replacement.appearance ?? "System"
        streamingQuality = replacement.streamingPreferences
        downloadQuality = replacement.effectiveDownloadQuality
        wifiOnlyDownloads = replacement.wifiOnlyDownloads ?? true
        crossfadeSeconds = replacement.crossfadeSeconds ?? 0
        sleepTimerFadeOut = replacement.sleepTimerFadeOut ?? true
        lyricsOffsetMs = LyricsOffset.clamped(replacement.lyricsOffsetMs ?? 0)
        equalizer = replacement.equalizer ?? EqualizerSettings()
        loudness = replacement.loudness ?? LoudnessSettings()
        queue.repeatMode = replacement.queueRepeat ?? .off
        shuffleEnabled = replacement.queueShuffle ?? false
        updateNowPlaying()
    }
    private func sampleListening() {
        guard !restoring, loadedID == current.id, player.timeControlStatus == .playing,
              let sample = listeningRecorder.sample(id: current.id, duration: duration, uptime: ProcessInfo.processInfo.systemUptime) else { return }
        var track = current
        if let extra = replayMetadata[track.id] {
            if track.album.isEmpty { track.album = extra.album }
            if track.albumID == nil { track.albumID = extra.albumID }
            if track.artistID == nil { track.artistID = extra.artistID }
        } else if let video = track.videoID, video.count == 11, mediaURL(for: track) == nil,
                  (track.album.isEmpty || track.artistID == nil), replayLookups.insert(track.id).inserted {
            // Enrich later samples without delaying playback or recording.
            let id = track.id, api = music.api
            Task { [weak self] in
                if let extra = try? await api.radio(video).tracks.first(where: { $0.videoID == video }) {
                    self?.replayMetadata[id] = extra
                }
            }
        }
        replayHistory.record(track, sample: sample, at: Date())
        replayRevision += 1
    }
    func playableReplayTrack(_ entry: ReplayEntry) -> Track? {
        guard let recorded = entry.track else { return nil }
        if let local = tracks.first(where: { $0.id == recorded.id }) { return local }
        if recorded.isYouTube { return recorded }
        return tracks.first { !$0.isYouTube && $0.title.caseInsensitiveCompare(recorded.title) == .orderedSame && $0.artist.caseInsensitiveCompare(recorded.artist) == .orderedSame }
    }
    func toast(_ text: String) {
        noticeTask?.cancel(); notice = text
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
    func rememberSearch(_ term: String) {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        snapshot.searchHistory = [term] + (snapshot.searchHistory ?? []).filter { $0.caseInsensitiveCompare(term) != .orderedSame }.prefix(24)
        persist()
    }
    func setSleepTimer(minutes: Int?) {
        if let minutes, minutes > 0 {
            startSleepTimer(for: .seconds(min(minutes, 720) * 60))
        } else {
            clearSleepTimer()
            sleepAfterTrack = minutes == 0
        }
    }
    func startSleepTimer(for duration: Duration) {
        clearSleepTimer()
        let clock = ContinuousClock()
        let deadline = clock.now + duration
        sleepDeadline = deadline
        let fadeStart = deadline - min(duration, .seconds(30))
        // Wake at the fade window, then use the deadline to avoid drift.
        sleepTask = Task { [weak self] in
            do {
                try await clock.sleep(until: fadeStart)
                while clock.now < deadline {
                    try Task.checkCancellation()
                    guard let self else { return }
                    let remaining = clock.now.duration(to: deadline)
                    let window = fadeStart.duration(to: deadline)
                    let gain = sleepTimerFadeOut ? Float(max(0, remaining / window)) : 1
                    if gain != sleepGain {
                        sleepGain = gain
                        updateVolumes()
                    }
                    try await clock.sleep(until: min(clock.now + .milliseconds(100), deadline))
                }
                try Task.checkCancellation()
                guard let self else { return }
                autoplayAdvanceWhenReady = false
                pause()
                clearSleepTimer()
            } catch is CancellationError {
                // The replacement or cancellation already restored the gain.
            } catch { }
        }
    }
    private func clearSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepAfterTrack = false
        sleepDeadline = nil
        if sleepGain != 1 {
            sleepGain = 1
            updateVolumes()
        }
    }
    private func updateNowPlaying() {
        guard systemIntegration else { return }
        let commands = MPRemoteCommandCenter.shared()
        commands.changeShuffleModeCommand.currentShuffleType = shuffleEnabled ? .items : .off
        switch queue.repeatMode {
        case .off: commands.changeRepeatModeCommand.currentRepeatType = .off
        case .all: commands.changeRepeatModeCommand.currentRepeatType = .all
        case .one: commands.changeRepeatModeCommand.currentRepeatType = .one
        }
        guard let loadedID, loadedID == current.id else { return }
        loadSystemArtwork()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyAlbumTitle: current.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: queue.index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.entries.count
        ]
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
    #if os(iOS)
    private func activateAudioSession() -> Bool {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            updateAudioRoute()
            return true
        } catch {
            pause(); message = "Audio could not start: \(error.localizedDescription)"
            return false
        }
    }

    private func updateAudioRoute() {
        onDeviceSpeaker = AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.builtInSpeaker, .builtInReceiver].contains($0.portType) }
        updateLoudness()
    }

    #endif

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = true
        commands.pauseCommand.isEnabled = true
        commands.togglePlayPauseCommand.isEnabled = true
        commands.nextTrackCommand.isEnabled = true
        commands.previousTrackCommand.isEnabled = true
        commands.changePlaybackPositionCommand.isEnabled = true
        commands.changeShuffleModeCommand.isEnabled = true
        commands.changeRepeatModeCommand.isEnabled = true
        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }; return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }; return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayback() }; return .success
        }
        commands.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let enabled = event.shuffleType != .off
            Task { @MainActor in self?.setShuffle(enabled) }; return .success
        }
        commands.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode = event.repeatType == .one ? .one : event.repeatType == .all ? .all : .off
            Task { @MainActor in self?.queue.repeatMode = mode }; return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }; return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }; return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let value = event.positionTime
            Task { @MainActor in self?.seek(value) }; return .success
        }
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue { Task { @MainActor in self?.pause() } }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                self?.clearQueueRemovalUndo()
                self?.updateAudioRoute()
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
            }
        }
        #endif
    }
}
