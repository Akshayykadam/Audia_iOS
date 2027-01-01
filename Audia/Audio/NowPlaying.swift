//
//  NowPlaying.swift
//  Audia
//

import Combine
import Foundation
import MediaPlayer
import Nuke
import SwiftUI

enum PlaybackMode: String, Codable, CaseIterable {
    case off
    case shuffle
    case repeatAll
    case repeatOne

    var iconName: String {
        switch self {
        case .off, .shuffle: return "shuffle"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        }
    }

    var isActive: Bool {
        self != .off
    }

    var accessibilityLabel: String {
        switch self {
        case .off: return "Shuffle off"
        case .shuffle: return "Shuffle on"
        case .repeatAll: return "Repeat all"
        case .repeatOne: return "Repeat one song"
        }
    }
}

@MainActor
final class NowPlaying: ObservableObject {
    static let shared = NowPlaying()

    @Published var title = ""
    @Published var artist = ""
    @Published var albumTitle = ""
    @Published var videoId: String?
    @Published var artists: [YTArtist] = []
    @Published var isPlaying = false {
        didSet {
            if isPlaying != oldValue {
                MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
                WidgetBridge.shared.syncPlayback(from: self)
                syncTimerState()
            }
        }
    }
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    var progress: Float {
        duration > 0 ? Float(currentTime / duration) : 0
    }
    @Published var thumbnailImage: Image?
    @Published var thumbnailUIImage: UIImage?
    @Published var thumbnailVersion = 0
    @Published var dominantColors: [Color] = [Color.black, Color.black]

    var accentColor: Color? {
        guard videoId != nil, let primary = dominantColors.first else { return nil }
        return primary
    }

    @Published var queueSongs: [SongItem] = []
    @Published var queueIndex = 0

    @Published var playbackMode: PlaybackMode = .off

    var isShuffleOn: Bool {
        get { playbackMode == .shuffle }
        set {
            if newValue {
                if playbackMode != .shuffle {
                    shuffleQueue()
                }
            } else if playbackMode == .shuffle {
                disableShuffle()
            }
        }
    }

    var isRepeatOn: Bool {
        get { playbackMode == .repeatOne }
        set {
            if newValue {
                if playbackMode == .shuffle { disableShuffle() }
                playbackMode = .repeatOne
            } else if playbackMode == .repeatOne {
                playbackMode = .off
            }
            persistQueueState()
        }
    }

    @Published var hasVideo: Bool = false
    @Published var isVideoMode: Bool = false
    @Published var isVideoReady: Bool = false
    @Published var musicVideoType: String?

    private var originalQueue: [SongItem]?

    var hasNext: Bool {
        queueIndex + 1 < queueSongs.count || (playbackMode == .repeatAll && !queueSongs.isEmpty)
    }

    var hasPrevious: Bool {
        queueIndex > 0
    }

    var isBarPresented: Bool {
        videoId != nil
    }

    private var timer: Timer?
    private var isAppBackgrounded = false
    private var lastEpisodeSaveAt: Date = .distantPast
    var lastManualSkipTime: Date?
    private var isResolvingNext = false
    /// Timestamps of the last mid-play failure per videoId, to bound retries.
    private var lastFailureAt: [String: Date] = [:]

    private static let queueKey = "nowPlaying.queue"
    private static let queueIndexKey = "nowPlaying.queueIndex"
    private static let shuffleKey = "nowPlaying.shuffle"
    private static let repeatKey = "nowPlaying.repeat"
    private static let playbackModeKey = "nowPlaying.playbackMode"
    private static let currentTimeKey = "nowPlaying.currentTime"
    private static let currentTimeVideoIdKey = "nowPlaying.currentTimeVideoId"
    private var lastPositionSaveAt: Date = .distantPast

    private init() {
        Task { @MainActor in
            self.restoreQueueIfNeeded()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.persistCurrentPosition() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.persistCurrentPosition() }
        }
    }

    deinit {
        Task { @MainActor [weak self] in self?.stopTimer() }
    }

    // MARK: - Persistent queue

    private func restoreQueueIfNeeded() {
        guard SettingsStore.shared.persistQueue,
              let data = UserDefaults.standard.data(forKey: Self.queueKey),
              let songs = try? JSONDecoder().decode([SongItem].self, from: data),
              !songs.isEmpty else { return }
        queueSongs = songs
        // integer(forKey:) returns 0 even when key missing – distinguish via object(forKey:)
        let storedIndex: Int
        if UserDefaults.standard.object(forKey: Self.queueIndexKey) != nil {
            storedIndex = UserDefaults.standard.integer(forKey: Self.queueIndexKey)
        } else {
            storedIndex = 0
        }
        queueIndex = min(max(storedIndex, 0), songs.count - 1)
        if let rawMode = UserDefaults.standard.string(forKey: Self.playbackModeKey),
           let mode = PlaybackMode(rawValue: rawMode) {
            playbackMode = mode
        } else if UserDefaults.standard.bool(forKey: Self.repeatKey) {
            playbackMode = .repeatOne
        } else if UserDefaults.standard.bool(forKey: Self.shuffleKey) {
            playbackMode = .shuffle
        } else {
            playbackMode = .off
        }
        queueIndex = max(0, queueIndex)
        if songs.indices.contains(queueIndex) {
            let song = songs[queueIndex]
            update(with: song, preloadNext: false, isPlaying: false)
            stopTimer()
            if UserDefaults.standard.string(forKey: Self.currentTimeVideoIdKey) == song.videoId {
                let savedTime = UserDefaults.standard.double(forKey: Self.currentTimeKey)
                if savedTime > 0 && (duration <= 0 || savedTime < duration) {
                    currentTime = savedTime
                    PlayerController.shared.pendingResumeAt = savedTime
                }
            }
        }
    }

    func persistCurrentPosition() {
        guard SettingsStore.shared.persistQueue, let vid = videoId, !vid.isEmpty else { return }
        UserDefaults.standard.set(vid, forKey: Self.currentTimeVideoIdKey)
        UserDefaults.standard.set(currentTime, forKey: Self.currentTimeKey)
    }

    func persistQueueState() {
        PlayerController.shared.refreshGaplessNext()
        if !queueSongs.isEmpty {
            WidgetBridge.shared.syncRecentSongs(queueSongs)
        }
        if SyncPlayManager.shared.session != nil,
           SyncPlayManager.shared.isHost,
           !SyncPlayManager.shared.isApplyingRemoteCommand {
            SyncPlayManager.shared.onHostQueueChanged()
        }
        guard SettingsStore.shared.persistQueue else { return }
        if queueSongs.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.queueKey)
            UserDefaults.standard.removeObject(forKey: Self.queueIndexKey)
            UserDefaults.standard.removeObject(forKey: Self.shuffleKey)
            UserDefaults.standard.removeObject(forKey: Self.repeatKey)
            UserDefaults.standard.removeObject(forKey: Self.playbackModeKey)
            return
        }
        if let data = try? JSONEncoder().encode(queueSongs) {
            UserDefaults.standard.set(data, forKey: Self.queueKey)
        }
        UserDefaults.standard.set(queueIndex, forKey: Self.queueIndexKey)
        UserDefaults.standard.set(isShuffleOn, forKey: Self.shuffleKey)
        UserDefaults.standard.set(isRepeatOn, forKey: Self.repeatKey)
        UserDefaults.standard.set(playbackMode.rawValue, forKey: Self.playbackModeKey)
    }

    func setQueue(_ songs: [SongItem], startIndex: Int) {
        isResolvingNext = false
        queueSongs = songs
        queueIndex = min(max(startIndex, 0), max(songs.count - 1, 0))
        originalQueue = nil
        if playbackMode == .shuffle {
            playbackMode = .off
        }
        persistQueueState()
    }

    /// Ensures `queueIndex` points at a valid entry
    func repairQueueIndex() {
        if queueSongs.isEmpty {
            queueIndex = 0
            return
        }
        if let videoId, let idx = queueSongs.firstIndex(where: { $0.videoId == videoId }) {
            queueIndex = idx
        } else {
            queueIndex = min(max(queueIndex, 0), queueSongs.count - 1)
        }
    }

    func upcomingSongs(prefixLimit: Int? = nil) -> [SongItem] {
        let next = queueIndex + 1
        guard queueSongs.indices.contains(next) else { return [] }
        let rest = Array(queueSongs[next...])
        guard let prefixLimit else { return rest }
        return Array(rest.prefix(prefixLimit))
    }

    var gaplessNextSong: SongItem? {
        guard playbackMode != .repeatOne else { return nil }
        let nextIndex = queueIndex + 1
        if queueSongs.indices.contains(nextIndex) {
            return queueSongs[nextIndex]
        }
        return playbackMode == .repeatAll ? queueSongs.first : nil
    }

    func advanceGaplessly(from previousId: String, to nextId: String, isPlaying: Bool) -> Bool {
        if MusicSleepTimer.shared.consumeEndOfSongIfNeeded() {
            return true
        }
        guard videoId == previousId, let song = gaplessNextSong, song.videoId == nextId else { return false }
        markFinishedTrack(previousId)
        isResolvingNext = false
        queueIndex = queueSongs.indices.contains(queueIndex + 1) ? queueIndex + 1 : 0
        update(with: song, isPlaying: isPlaying)
        persistQueueState()
        return true
    }

    /// Cycles the mode button: Off -> Shuffle -> Repeat All -> Repeat One -> Off.
    func cyclePlaybackMode() {
        switch playbackMode {
        case .off:
            shuffleQueue()
        case .shuffle:
            disableShuffle()
            playbackMode = .repeatAll
            persistQueueState()
        case .repeatAll:
            playbackMode = .repeatOne
            persistQueueState()
        case .repeatOne:
            playbackMode = .off
            persistQueueState()
        }
    }

    /// Shuffles upcoming songs, keeping the current one; tapping again re-shuffles.
    func shuffleQueue() {
        guard queueSongs.count > 1 else {
            playbackMode = .shuffle
            persistQueueState()
            return
        }
        if originalQueue == nil {
            originalQueue = queueSongs
        }
        let prefix = queueIndex > 0 ? Array(queueSongs[0..<queueIndex]) : []
        let current = queueSongs[queueIndex]
        var rest = queueIndex + 1 < queueSongs.count ? Array(queueSongs[(queueIndex + 1)...]) : []
        rest.shuffle()
        queueSongs = prefix + [current] + rest
        queueIndex = prefix.count
        playbackMode = .shuffle
        persistQueueState()
    }

    /// Restore the original (unshuffled) queue order.
    func disableShuffle() {
        guard queueSongs.indices.contains(queueIndex) else {
            playbackMode = .off
            return
        }
        if let orig = originalQueue {
            let currentVideoId = queueSongs[queueIndex].videoId
            queueSongs = orig
            // The shuffled index is meaningless against the original array
            // (radio appends, deletes and reorders change lengths).
            let restored = orig.firstIndex(where: { $0.videoId == currentVideoId }) ?? queueIndex
            queueIndex = min(restored, max(orig.count - 1, 0))
        }
        originalQueue = nil
        if playbackMode == .shuffle {
            playbackMode = .off
        }
        persistQueueState()
    }

    func moveQueueSongs(from source: IndexSet, to destination: Int) {
        guard !source.isEmpty, queueSongs.indices.contains(source.first ?? -1) else { return }
        queueSongs.move(fromOffsets: source, toOffset: destination)
        repairQueueIndex()
        persistQueueState()
    }

    func repeatCurrent() {
        guard queueSongs.indices.contains(queueIndex) else { return }
        playCurrentSong(logContext: "repeatCurrent")
    }

    func playNext(automatic: Bool = false) {
        if automatic && MusicSleepTimer.shared.consumeEndOfSongIfNeeded() {
            return
        }
        if !automatic && !SyncPlayManager.shared.isApplyingRemoteCommand,
           SyncPlayManager.shared.handleUserSkipNext() {
            return
        }
        guard hasNext else { return }
        guard !isResolvingNext else { return }
        if !automatic { lastManualSkipTime = Date() }
        if queueIndex + 1 < queueSongs.count {
            queueIndex += 1
            playCurrentSong(logContext: "playNext")
        } else if playbackMode == .repeatAll, !queueSongs.isEmpty {
            queueIndex = 0
            playCurrentSong(logContext: "repeatAll")
        }
    }

    func playPrevious() {
        if !SyncPlayManager.shared.isApplyingRemoteCommand,
           SyncPlayManager.shared.handleUserSkipPrevious() {
            return
        }
        if currentTime > 3.0 {
            PlayerController.shared.seek(to: 0)
            return
        }
        guard hasPrevious else {
            PlayerController.shared.seek(to: 0)
            return
        }
        guard !isResolvingNext else { return }
        lastManualSkipTime = Date()
        queueIndex -= 1
        playCurrentSong(logContext: "playPrevious")
    }

    /// Starts the song at `queueIndex`: pushes metadata, persists the queue,
    /// and resolves the stream, clearing `isResolvingNext` afterwards.
    /// Shared by repeatCurrent/playNext/playPrevious and QueueView playback.
    func playCurrentSong(
        logContext: String,
        manageResolvingFlag: Bool = true,
        afterResolve: (() -> Void)? = nil
    ) {
        guard queueSongs.indices.contains(queueIndex) else { return }
        if manageResolvingFlag {
            isResolvingNext = true
        }
        let song = queueSongs[queueIndex]
        update(with: song)
        persistQueueState()
        Task {
            do {
                try await PlaybackManager.shared.resolveAndPlay(videoId: song.videoId)
            } catch {
                Log.nowPlaying.error("\(logContext) failed: \(error)")
                if self.videoId == song.videoId {
                    isPlaying = false
                }
            }
            if self.videoId == song.videoId {
                if manageResolvingFlag {
                    isResolvingNext = false
                }
                afterResolve?()
            }
        }
    }

    func update(title: String, artist: String?, videoId: String, album: String? = nil, artists: [YTArtist] = [], thumbnailUrl: String? = nil, duration: TimeInterval? = nil, preloadNext: Bool = true, isPlaying: Bool = true) {
        var cleanedArtist = cleanArtistDisplay(artist ?? "")
        let (cleanedTitle, extractedArtist) = cleanTitleAndExtractArtist(title, fallbackArtist: cleanedArtist)
        if cleanedArtist.isEmpty, let extractedArtist, !extractedArtist.isEmpty {
            cleanedArtist = cleanArtistDisplay(extractedArtist)
        }
        self.isPlaying = isPlaying
        self.title = cleanedTitle
        self.artists = artists
        self.artist = cleanedArtist
        self.albumTitle = album ?? ""
        self.currentTime = 0
        self.duration = duration ?? 0
        if self.videoId != videoId {
            self.thumbnailUIImage = nil
            self.thumbnailImage = nil
        }
        self.videoId = videoId
        self.hasVideo = false
        self.isVideoMode = false
        self.isVideoReady = false
        syncTimerState()
        loadThumbnail(videoId: videoId, thumbnailUrl: thumbnailUrl)
        if resolvedSquareAlbumArtVideoId != videoId,
           let thumb = thumbnailUrl ?? queueSongs.first(where: { $0.videoId == videoId })?.thumbnailUrl,
           AlbumArtworkLookup.isLikelyVideoThumbnail(thumb) {
            upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumb)
        } else if resolvedSquareAlbumArtVideoId != videoId,
                  let currentImage = thumbnailUIImage,
                  !AlbumArtworkLookup.isSquareImage(currentImage) {
            upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumbnailUrl)
        }
        if preloadNext {
            preloadNextTrack()
        }
        WidgetBridge.shared.syncPlayback(from: self)
        PlayerController.shared.setNowPlayingMetadata()
        SyncPlayManager.shared.onHostTrackChanged()
    }

    /// Convenience pushing a `SongItem`'s metadata into the player state.
    func update(with song: SongItem, preloadNext: Bool = true, isPlaying: Bool = true) {
        update(
            title: song.title,
            artist: song.artists.map(\.name).joined(separator: ", "),
            videoId: song.videoId,
            album: song.album,
            artists: song.artists,
            thumbnailUrl: song.thumbnailUrl,
            duration: Double(song.duration),
            preloadNext: preloadNext,
            isPlaying: isPlaying
        )
    }

    /// Records video availability: the watchable-video verdict comes from
    /// the shared availability check (row type preferred, authoritative
    /// lookup as fallback); this only stores it alongside the type and
    /// pre-warms when there is one to show.
    func updateVideoAvailability(musicVideoType: String? = nil, hasVideo: Bool = false) {
        if let musicVideoType {
            self.musicVideoType = musicVideoType
        }
        self.hasVideo = hasVideo
        if let videoId,
           resolvedSquareAlbumArtVideoId != videoId,
           hasVideo,
           musicVideoType != "MUSIC_VIDEO_TYPE_ATV" {
            upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: nil)
        }
        if hasVideo {
            PlayerController.shared.preloadVideoURL()
        }
    }

    /// Pre-warms artwork for the previous and upcoming songs so swiping the
    /// mini player bar shows their art instantly.
    func preloadNeighborArtwork() {
        var urls = upcomingSongs(prefixLimit: 3)
            .compactMap(\.thumbnailUrl)
            .compactMap { URL(string: ArtworkURLs.highRes($0) ?? $0) }
        let neighborIds = queueSongs.indices.compactMap { index -> String? in
            guard index == queueIndex - 1 || (index > queueIndex && index <= queueIndex + 3) else { return nil }
            return queueSongs[index].videoId
        }
        urls.append(contentsOf: neighborIds.compactMap { URL(string: Self.artworkURL(for: $0)) })
        guard !urls.isEmpty else { return }
        Task { await ImagePreloader.shared.append(urls) }
    }

    /// Artist string from `artists`, falling back to `artist`.
    var displayArtist: String {
        let fromArray = artistDisplayString(from: artists)
        if !fromArray.isEmpty { return fromArray }
        return artist
    }

    func stopped(videoId: String?, isEof: Bool = true, failedURL: String? = nil) {
        guard self.videoId == videoId else { return }
        guard isEof else {
            recoverFromPlaybackFailure(videoId: videoId, failedURL: failedURL)
            return
        }
        if let skipTime = lastManualSkipTime, Date().timeIntervalSince(skipTime) < 2, isResolvingNext {
            return
        }
        currentTime = duration
        markFinishedTrack(videoId)
        if SyncPlayManager.shared.session != nil && !SyncPlayManager.shared.isHost {
            // Guest waits for host's next track instead of advancing/autoplaying locally.
            isPlaying = false
            stopTimer()
            PlayerController.shared.updateNowPlayingProgress()
            return
        }
        if playbackMode == .repeatOne {
            repeatCurrent()
            return
        }
        if hasNext {
            isResolvingNext = false
            playNext(automatic: true)
        } else if SettingsStore.shared.autoplaySimilar, let endedVideoId = videoId {
            autoplaySimilar(from: endedVideoId)
        } else {
            // End of queue, pause but keep the last song shown in the player.
            isPlaying = false
            stopTimer()
            PlayerController.shared.desiredPlaying = false
            PlayerController.shared.updateNowPlayingProgress()
            PlayerController.shared.deactivateAudioSessionIfIdle()
            Task { await PlaybackStateService.shared.stopTracking() }
        }
    }

    private func markFinishedTrack(_ videoId: String?) {
        guard let videoId else { return }
        let isPodcastEpisode = queueSongs.first { $0.videoId == videoId }?.isPodcastEpisode == true
        guard duration >= 600 || isPodcastEpisode || musicVideoType == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" else { return }
        Task { await EpisodePlaybackStore.shared.markPlayed(videoId: videoId, isPodcastEpisode: isPodcastEpisode) }
    }

    /// Continues playback with a radio queue built from the last song when the
    /// queue runs out and "Autoplay Similar" is enabled.
    private func autoplaySimilar(from videoId: String) {
        Task {
            do {
                let radio = try await PersonalizationService.shared.fetchRadio(videoId: videoId)
                let songs = radio.songs
                // Radio mixes include the seed song at `currentIndex` (usually 0).
                // Advance to the next suggested track so we don't replay the song that just ended.
                let nextIndex: Int
                if radio.currentIndex + 1 < songs.count {
                    nextIndex = radio.currentIndex + 1
                } else if let firstOther = songs.firstIndex(where: { $0.videoId != videoId }) {
                    nextIndex = firstOther
                } else {
                    isPlaying = false
                    return
                }
                self.queueSongs = songs
                self.queueIndex = nextIndex
                if self.playbackMode == .shuffle {
                    self.playbackMode = .off
                }
                let first = songs[nextIndex]
                update(with: first)
                try await PlaybackManager.shared.resolveAndPlay(videoId: first.videoId)
                self.persistQueueState()
            } catch {
                Log.nowPlaying.error("Autoplay similar failed: \(error)")
                isPlaying = false
            }
        }
    }

    /// Retry a failed stream once, including failures before playback starts.
    /// Bound retries per video to avoid looping on an unusable stream.
    private func recoverFromPlaybackFailure(videoId: String?, failedURL: String?) {
        guard let videoId else {
            isPlaying = false
            return
        }
        PlayerController.shared.handleVideoStreamFailure()
        if let last = lastFailureAt[videoId], Date().timeIntervalSince(last) < 30 {
            isPlaying = false
            if let failedURL {
                Task {
                    if await StreamCache.shared.get(videoId: videoId)?.streamUrl == failedURL {
                        await StreamCache.shared.remove(videoId: videoId)
                    }
                }
            }
            return
        }
        lastFailureAt[videoId] = Date()
        isPlaying = false
        Log.nowPlaying.notice("Playback stream failed, re-resolving \(videoId)")
        Task {
            guard self.videoId == videoId else { return }
            do {
                if let failedURL {
                    try await PlaybackManager.shared.retryPlayback(videoId: videoId, failedURL: failedURL)
                } else {
                    await StreamCache.shared.remove(videoId: videoId)
                    guard self.videoId == videoId else { return }
                    try await PlaybackManager.shared.resolveAndPlay(videoId: videoId)
                }
            } catch {
                Log.nowPlaying.error("Playback recovery failed: \(error)")
                if self.videoId == videoId {
                    isPlaying = false
                }
            }
        }
    }

    static func artworkURL(for videoId: String) -> String {
        ArtworkURLs.fallback(for: videoId)
    }

    private var lastLoadedVideoId: String?
    private var resolvedSquareAlbumArtVideoId: String?
    private var albumArtLookupKey: String?

    private func loadThumbnail(videoId: String, thumbnailUrl: String? = nil) {
        guard videoId != lastLoadedVideoId else { return }
        lastLoadedVideoId = videoId
        resolvedSquareAlbumArtVideoId = nil
        albumArtLookupKey = nil
        // Safety net: callers that resolve without song metadata pass nil.
        // The queue usually still knows this track's artwork — use it rather
        // than falling back to the low-res ytimg default.
        var thumb = thumbnailUrl
        if thumb == nil {
            thumb = queueSongs.first { $0.videoId == videoId }?.thumbnailUrl
        }

        Task {
            if let cachedSquareURL = await AlbumArtworkLookup.shared.cachedURL(for: videoId) {
                await MainActor.run {
                    guard self.lastLoadedVideoId == videoId else { return }
                    self.resolvedSquareAlbumArtVideoId = videoId
                    self.loadThumbnailFromCDN(
                        videoId: videoId,
                        thumbnailUrl: cachedSquareURL,
                        keepExistingOnMiss: false,
                        isResolvedSquareAlbumArt: true
                    )
                }
                return
            }

            // For downloaded songs, try to extract embedded artwork from the local file first.
            if let localURL = await DownloadManager.shared.localURL(for: videoId) {
                loadArtworkFromLocalFile(localURL, videoId: videoId, thumbnailUrl: thumb)
                return
            }
            await MainActor.run {
                guard self.lastLoadedVideoId == videoId else { return }
                self.loadThumbnailFromCDN(videoId: videoId, thumbnailUrl: thumb)
                if AlbumArtworkLookup.isLikelyVideoThumbnail(thumb) {
                    self.upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumb)
                }
            }
        }
    }

    private func loadArtworkFromLocalFile(_ fileURL: URL, videoId: String, thumbnailUrl: String?) {
        Task {
            let asset = AVURLAsset(url: fileURL)
            let metadata = try? await asset.load(.metadata)
            var artworkImage: UIImage?
            if let metadata {
                for item in metadata {
                    if let data = try? await item.load(.dataValue),
                       let image = UIImage(data: data) {
                        artworkImage = image
                        break
                    }
                }
            }

            await MainActor.run {
                guard lastLoadedVideoId == videoId else { return }
                if let artworkImage {
                    publishArtwork(artworkImage)
                    let pxWidth = artworkImage.size.width * artworkImage.scale
                    let pxHeight = artworkImage.size.height * artworkImage.scale
                    if !AlbumArtworkLookup.isSquareImage(artworkImage) {
                        upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumbnailUrl)
                    } else if min(pxWidth, pxHeight) < 900 {
                        // Older downloads embedded low-res thumbnails; upgrade to 1200px from CDN if online.
                        loadThumbnailFromCDN(videoId: videoId, thumbnailUrl: thumbnailUrl, keepExistingOnMiss: true)
                    }
                } else {
                    loadThumbnailFromCDN(videoId: videoId, thumbnailUrl: thumbnailUrl)
                    if AlbumArtworkLookup.isLikelyVideoThumbnail(thumbnailUrl) {
                        upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumbnailUrl)
                    }
                }
            }
        }
    }

    /// Publishes a loaded image as the current artwork (cropped square).
    private func publishArtwork(_ image: UIImage) {
        let cropped = image.centerCroppedSquare()
        thumbnailUIImage = cropped
        thumbnailImage = Image(uiImage: cropped)
        thumbnailVersion &+= 1
        updateDominantColors(from: cropped)
        PlayerController.shared.updateNowPlayingArtwork()
        if let videoId {
            WidgetBridge.shared.syncArtwork(cropped, for: videoId)
        }
    }

    private func loadThumbnailFromCDN(
        videoId: String,
        thumbnailUrl: String? = nil,
        keepExistingOnMiss: Bool = false,
        isResolvedSquareAlbumArt: Bool = false
    ) {
        // Best source first: the track's own artwork upgraded to full
        // resolution, then ytimg step-downs, then the guaranteed hqdefault.
        var candidates: [String] = []
        if let upgraded = ArtworkURLs.highRes(thumbnailUrl) {
            if let maxRes = ArtworkURLs.maxResVariant(upgraded) {
                candidates.append(maxRes)
            }
            if let standard = ArtworkURLs.sdVariant(upgraded) {
                candidates.append(standard)
            }
            candidates.append(upgraded)
        }
        let fallback = Self.artworkURL(for: videoId)
        if !isResolvedSquareAlbumArt, !candidates.contains(fallback) {
            candidates.append(fallback)
        }
        let urls = candidates.compactMap(URL.init(string:))
        guard !urls.isEmpty else {
            thumbnailUIImage = nil
            thumbnailImage = Image(systemName: "music.note")
            thumbnailVersion &+= 1
            updateDominantColors(from: nil)
            return
        }

        // Phase 1: instant paint from the best cached candidate. A lesser
        // cached variant must not shadow a better one — Phase 2 upgrades.
        var paintedIndex: Int?
        for (index, url) in urls.enumerated() {
            if let cached = ArtworkLoader.cachedImage(for: url) {
                if isResolvedSquareAlbumArt || resolvedSquareAlbumArtVideoId != videoId {
                    publishArtwork(cached)
                    if !isResolvedSquareAlbumArt, !AlbumArtworkLookup.isSquareImage(cached) {
                        upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumbnailUrl)
                    }
                }
                paintedIndex = index
                break
            }
        }

        // Phase 2: fetch candidates better than the painted one (or all of
        // them when nothing was painted). First success wins and swaps in.
        let fetchCount = paintedIndex ?? urls.count
        if fetchCount == 0 {
            return
        }
        if paintedIndex == nil && !keepExistingOnMiss && resolvedSquareAlbumArtVideoId != videoId {
            thumbnailImage = nil
        }
        Task {
            for url in urls.prefix(fetchCount) {
                guard lastLoadedVideoId == videoId else { return }
                if !isResolvedSquareAlbumArt, resolvedSquareAlbumArtVideoId == videoId {
                    return
                }
                do {
                    let platformImage = try await ArtworkLoader.image(for: url)
                    await MainActor.run {
                        guard self.lastLoadedVideoId == videoId else { return }
                        guard isResolvedSquareAlbumArt || self.resolvedSquareAlbumArtVideoId != videoId else { return }
                        self.publishArtwork(platformImage)
                        if !isResolvedSquareAlbumArt, !AlbumArtworkLookup.isSquareImage(platformImage) {
                            self.upgradeVideoArtworkIfNeeded(videoId: videoId, thumbnailUrl: thumbnailUrl)
                        }
                    }
                    return
                } catch {
                    continue
                }
            }
            if paintedIndex == nil {
                await MainActor.run {
                    guard self.lastLoadedVideoId == videoId else { return }
                    guard isResolvedSquareAlbumArt || self.resolvedSquareAlbumArtVideoId != videoId else { return }
                    thumbnailImage = Image(systemName: "music.note")
                    thumbnailVersion &+= 1
                    updateDominantColors(from: nil)
                }
            }
        }
    }

    private func upgradeVideoArtworkIfNeeded(videoId: String, thumbnailUrl: String?) {
        guard resolvedSquareAlbumArtVideoId != videoId else { return }
        guard musicVideoType != "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, trimmedTitle.lowercased() != "loading..." else { return }
        let isVideoContext = AlbumArtworkLookup.isLikelyVideoThumbnail(thumbnailUrl)
            || (hasVideo && musicVideoType != "MUSIC_VIDEO_TYPE_ATV")
            || (thumbnailUIImage.map { !AlbumArtworkLookup.isSquareImage($0) } ?? false)
        guard isVideoContext else { return }

        let lookupKey = "\(videoId)|\(trimmedTitle)|\(artist)"
        guard albumArtLookupKey != lookupKey else { return }
        albumArtLookupKey = lookupKey
        let currentArtist = artist

        Task {
            guard let resolvedURLString = await AlbumArtworkLookup.shared.resolveAlbumArtURL(
                videoId: videoId,
                title: trimmedTitle,
                artist: currentArtist
            ),
                  let resolvedURL = URL(string: resolvedURLString) else {
                return
            }
            do {
                let image = try await ArtworkLoader.image(for: resolvedURL)
                guard AlbumArtworkLookup.isSquareImage(image) else { return }
                await MainActor.run {
                    guard self.lastLoadedVideoId == videoId else { return }
                    self.resolvedSquareAlbumArtVideoId = videoId
                    self.publishArtwork(image)
                }
            } catch {
                return
            }
        }
    }

    private func preloadNextTrack() {
        guard hasNext else { return }
        let nextIndex = queueIndex + 1 < queueSongs.count ? queueIndex + 1 : 0
        guard queueSongs.indices.contains(nextIndex) else { return }
        let nextId = queueSongs[nextIndex].videoId
        loggedTask(Log.nowPlaying, "Pre-resolve failed") {
            _ = try await PlaybackManager.shared.resolve(videoId: nextId)
            Log.nowPlaying.debug("Pre-resolved next track: \(nextId)")
        }
    }

    func setAppBackgrounded(_ backgrounded: Bool) {
        isAppBackgrounded = backgrounded
        if backgrounded {
            saveEpisodePositionIfNeeded(force: true)
        } else if isPlaying {
            currentTime = PlayerController.shared.currentTime
            duration = PlayerController.shared.duration
        }
        syncTimerState()
    }

    private func syncTimerState() {
        if isPlaying && !isAppBackgrounded {
            if timer == nil {
                startTimer()
            }
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        stopTimer()
        // Add to `.common` so progress keeps updating while the user scrolls
        // or drags the slider (the default mode pauses the timer).
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.timerTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @MainActor
    private func timerTick() {
        guard isPlaying && !isAppBackgrounded else {
            stopTimer()
            return
        }
        let nextTime = PlayerController.shared.currentTime
        if abs(currentTime - nextTime) > 0.05 {
            currentTime = nextTime
        }
        let nextDur = PlayerController.shared.duration
        if abs(duration - nextDur) > 0.05 {
            duration = nextDur
        }
        saveEpisodePositionIfNeeded(force: false)
        let now = Date()
        if now.timeIntervalSince(lastPositionSaveAt) >= 2.0 {
            lastPositionSaveAt = now
            persistCurrentPosition()
        }
    }

    private func saveEpisodePositionIfNeeded(force: Bool) {
        guard let videoId, duration >= 600 || musicVideoType == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastEpisodeSaveAt) >= 5.0 else { return }
        lastEpisodeSaveAt = now
        let vid = videoId
        let pos = currentTime
        let dur = duration
        Task {
            await EpisodePlaybackStore.shared.savePosition(videoId: vid, position: pos, duration: dur)
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @MainActor
    private func updateDominantColors(from uiImage: UIImage?) {
        guard let uiImage = uiImage else {
            self.dominantColors = [Color.black, Color.black]
            return
        }
        Task.detached(priority: .userInitiated) {
            let colors = uiImage.extractDominantColors()
            await MainActor.run { [weak self] in
                self?.dominantColors = colors
            }
        }
    }
}

// MARK: - Module-level artist name cleaner

/// Builds a clean, comma-separated artist string from an artist array, dropping
/// names that clean down to empty (junk/blank entries) so no dangling separator
/// is left behind.
func artistDisplayString(from artists: [YTArtist]) -> String {
    artists
        .map { cleanArtistDisplay($0.name) }
        .filter { !$0.isEmpty }
        .joined(separator: ", ")
}

func cleanArtistDisplay(_ name: String) -> String {
    var tempName = name

    // Strip " - Topic"
    for suffix in [" - Topic", " - topic", " - TOPIC"] where tempName.lowercased().hasSuffix(suffix.lowercased()) {
        tempName = String(tempName.dropLast(suffix.count))
    }

    // Strip trailing year "(2025)" / "[2025]"
    if let r = try? NSRegularExpression(pattern: "\\s*[\\(\\[]\\d{4}[\\)\\]]\\s*$") {
        tempName = r.stringByReplacingMatches(
            in: tempName,
            range: NSRange(tempName.startIndex..., in: tempName),
            withTemplate: ""
        )
    }

    // Split on commas, ampersands, and bullet separators (•, ·, |) then drop junk segments
    let separatorSet = CharacterSet(charactersIn: ",&•·|")
    let parts = tempName
        .components(separatedBy: separatorSet)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }

    let cleanParts = parts.filter { !_isJunkArtistSegment($0) }
    if cleanParts.isEmpty {
        return ""
    }
    return cleanParts.joined(separator: ", ")
}

private func _isJunkArtistSegment(_ segment: String) -> Bool {
    let lower = segment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if lower.isEmpty || lower == "•" || lower == "·" { return true }

    let junkLabels: Set<String> = [
        "song", "video", "track", "music", "podcast", "episode",
        "album", "playlist", "released", "year", "plays", "views",
        "downloads", "listeners", "subscribers", "watchers", "likes"
    ]
    if junkLabels.contains(lower) { return true }

    let patterns = [
        // Number optionally followed by K/M/B/T and an optional metric word
        "^[\\d,\\.]+[KMBT]?\\s*(views|downloads|listeners|subscribers|plays|watchers|likes?)?$",
        "^\\d{4}$",              // bare year
        "^[\\d,\\.\\s]+[KMBT]?$" // purely numeric / abbreviated counts
    ]
    for pattern in patterns where lower.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
        return true
    }
    return false
}

func cleanTitleDisplay(_ title: String, artist: String? = nil) -> String {
    cleanTitleAndExtractArtist(title, fallbackArtist: artist).title
}

func cleanTitleAndExtractArtist(_ title: String, fallbackArtist: String? = nil) -> (title: String, artist: String?) {
    var clean = title

    // Strip video / audio / lyric tags in brackets or parentheses
    let junkPatterns = [
        #"[\(\[]\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics?|visualizer|official|audio|video|hd|4k)\s*[\)\]]"#,
        #"\|\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyrics?|visualizer).*$"#,
        #"-\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video).*$"#
    ]
    for pattern in junkPatterns {
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
            clean = regex.stringByReplacingMatches(in: clean, options: [], range: range, withTemplate: "")
        }
    }

    var extractedArtist: String?
    let dashSeparators = [" - ", " – ", " — "]
    for sep in dashSeparators {
        let parts = clean.components(separatedBy: sep)
        if parts.count == 2 {
            let left = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if let fallback = fallbackArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
                let lowerFallback = fallback.lowercased()
                if right.lowercased() == lowerFallback || right.lowercased().contains(lowerFallback) {
                    clean = left
                    extractedArtist = right
                    break
                }
                if left.lowercased() == lowerFallback || left.lowercased().contains(lowerFallback) {
                    clean = right
                    extractedArtist = left
                    break
                }
            } else {
                clean = left
                extractedArtist = right
                break
            }
        }
    }

    if let fallback = fallbackArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
        let escaped = NSRegularExpression.escapedPattern(for: fallback)
        if let regex = try? NSRegularExpression(pattern: #"\s*[-–—|]\s*"# + escaped + #"\s*$"#, options: [.caseInsensitive]) {
            let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
            clean = regex.stringByReplacingMatches(in: clean, options: [], range: range, withTemplate: "")
        }
        if let regex = try? NSRegularExpression(pattern: #"^"# + escaped + #"\s*[-–—|]\s*"#, options: [.caseInsensitive]) {
            let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
            clean = regex.stringByReplacingMatches(in: clean, options: [], range: range, withTemplate: "")
        }
    }

    let trimmed = clean.trimmingCharacters(in: .whitespacesAndNewlines)
    return (trimmed.isEmpty ? title : trimmed, extractedArtist)
}
