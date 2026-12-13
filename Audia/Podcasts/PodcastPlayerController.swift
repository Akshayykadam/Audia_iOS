//
//  PodcastPlayerController.swift
//  Audia
//

import AVFoundation
import Combine
import Foundation
import MediaPlayer
import Nuke
import UIKit

/// Dedicated episode item played exclusively by `PodcastPlayerController`.
struct PodcastPlaybackEpisode: Identifiable, Hashable {
    var id: String { videoId }
    let videoId: String
    let title: String
    let showTitle: String
    let showBrowseId: String?
    var channelThumbnailUrl: String?
    let duration: TimeInterval
    let publishDate: String?
    let descriptionText: String?

    init(
        videoId: String,
        title: String,
        showTitle: String,
        showBrowseId: String? = nil,
        channelThumbnailUrl: String? = nil,
        duration: TimeInterval = 0,
        publishDate: String? = nil,
        descriptionText: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.showTitle = showTitle
        self.showBrowseId = showBrowseId
        self.channelThumbnailUrl = channelThumbnailUrl
        self.duration = duration
        self.publishDate = publishDate
        self.descriptionText = descriptionText
    }

    init(episode: EpisodeItem, showTitle: String, showBrowseId: String?, channelThumbnailUrl: String?) {
        self.videoId = episode.videoId
        self.title = episode.title
        self.showTitle = showTitle
        self.showBrowseId = showBrowseId
        self.channelThumbnailUrl = channelThumbnailUrl
        self.duration = TimeInterval(episode.duration)
        self.publishDate = episode.publishDate
        self.descriptionText = episode.descriptionText
    }

    init(feedEpisode: PodcastFeedEpisode, channelThumbnailUrl: String?) {
        self.videoId = feedEpisode.episode.videoId
        self.title = feedEpisode.episode.title
        self.showTitle = feedEpisode.showTitle ?? feedEpisode.episode.artists.first?.name ?? "Podcast"
        self.showBrowseId = feedEpisode.showBrowseId
        self.channelThumbnailUrl = channelThumbnailUrl
        self.duration = TimeInterval(feedEpisode.episode.duration)
        self.publishDate = feedEpisode.episode.publishDate
        self.descriptionText = feedEpisode.episode.descriptionText
    }
}

/// Completely standalone podcast audio player (separate mpv instance, queue, speed, skip ±15s/30s,
/// sleep timer, and Now Playing routing) that never mutates the Music `PlayerController` or `NowPlaying`.
@MainActor
final class PodcastPlayerController: ObservableObject {
    static let shared = PodcastPlayerController()

    static let availableSpeeds: [Double] = [0.8, 1.0, 1.2, 1.5, 1.75, 2.0]

    enum SleepTimerOption: Hashable, Identifiable {
        case off
        case minutes(Int)
        case endOfEpisode

        var id: String {
            switch self {
            case .off: return "off"
            case .minutes(let m): return "m_\(m)"
            case .endOfEpisode: return "eoe"
            }
        }

        var label: String {
            switch self {
            case .off: return "Off"
            case .minutes(let m): return "\(m) min"
            case .endOfEpisode: return "End of Episode"
            }
        }
    }

    // MARK: - Observable Playback State

    @Published var currentEpisode: PodcastPlaybackEpisode?
    @Published var queue: [PodcastPlaybackEpisode] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying: Bool = false
    @Published var isLoading: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var playbackSpeed: Double = 1.0
    @Published var sleepTimerOption: SleepTimerOption = .off
    @Published var sleepTimerRemaining: TimeInterval? = nil
    @Published var errorMessage: String? = nil

    /// True when Podcast playback owns audio output / Lock Screen Now Playing.
    @Published var isActiveAudioSession: Bool = false
    @Published var isFullPlayerPresented: Bool = false

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    var hasNext: Bool {
        currentIndex + 1 < queue.count
    }

    var hasPrevious: Bool {
        currentIndex > 0
    }

    var resolvedChannelThumbnailUrl: String? {
        guard let ep = currentEpisode else { return nil }
        if let explicit = ep.channelThumbnailUrl, !explicit.isEmpty {
            return explicit
        }
        return PodcastChannelArtworkStore.shared.thumbnailURL(
            forBrowseId: ep.showBrowseId,
            showTitle: ep.showTitle
        )
    }

    // MARK: - Private Audio Engine & Timers

    private var _audioEngine: NativeAudioEngine?
    private var audioEngine: NativeAudioEngine {
        if let _audioEngine { return _audioEngine }
        let engine = makeAudioEngine()
        _audioEngine = engine
        return engine
    }
    private var desiredPlaying = false
    private var currentVideoId: String?
    private var pendingVideoId: String?

    private var resolveTask: Task<Void, Never>?
    private var progressTimer: Timer?
    private var sleepTimerTask: Task<Void, Never>?
    private var idleAudioDeactivationTask: Task<Void, Never>?
    private var sleepTimerBackgroundStartedAt: Date?
    private var isAppBackgrounded = false
    private var lastEpisodeSaveAt: Date = .distantPast
    private var pendingSeek: (target: TimeInterval, deadline: Date)?
    private var nowPlayingInfo: [String: Any] = [:]
    private var cachedArtworkImage: UIImage?
    private var cachedArtworkUrl: String?
    private var remoteCommandTargets: [Any] = []
    private var ownsRemoteCommands = false
    private var wasPlayingBeforeInterruption = false

    private init() {
        playbackSpeed = UserDefaults.standard.double(forKey: "podcasts.playbackSpeed")
        if playbackSpeed <= 0 { playbackSpeed = 1.0 }
        observeAudioNotifications()
    }

    private func makeAudioEngine() -> NativeAudioEngine {
        let engine = NativeAudioEngine()
        engine.onDurationUpdated = { [weak self] newDur in
            guard let self, newDur > 0 else { return }
            self.duration = newDur
            self.updateNowPlayingMetadata()
        }
        engine.onLoaded = { [weak self] dur in
            guard let self else { return }
            self.currentVideoId = self.pendingVideoId
            self.pendingVideoId = nil
            self.isLoading = false
            self.isPlaying = self.desiredPlaying
            if !self.desiredPlaying {
                engine.setPaused(true)
            }
            if dur > 0 { self.duration = dur }
            if self.isActiveAudioSession {
                self.assertAudioSession()
            }
            self.updateNowPlayingMetadata()
            self.saveInitialPositionIfNeeded()
            Task { @MainActor in
                await self.refreshArtworkIfNeeded()
            }
        }
        engine.onEndOfFile = { [weak self] isError in
            guard let self else { return }
            let finishedId = self.pendingVideoId ?? self.currentVideoId
            self.pendingVideoId = nil
            self.isLoading = false
            if isError {
                self.currentVideoId = nil
                self.isPlaying = false
                self.desiredPlaying = false
                self.stopProgressTimer()
                self.cancelSleepTimerTask()
                self.errorMessage = "Playback failed for this episode."
                self.deactivateAudioSessionIfIdle()
                return
            }
            self.isPlaying = false
            self.desiredPlaying = false
            self.stopProgressTimer()
            self.cancelSleepTimerTask()
            if let finishedId {
                Task { @MainActor in
                    await EpisodePlaybackStore.shared.markPlayed(videoId: finishedId, isPodcastEpisode: true)
                    NotificationCenter.default.post(name: .podcastPlaybackUpdated, object: nil)
                }
            }
            if case .endOfEpisode = self.sleepTimerOption {
                self.sleepTimerOption = .off
                self.sleepTimerRemaining = nil
                self.deactivateAudioSessionIfIdle()
                return
            }
            if self.hasNext {
                self.playNext()
            } else {
                self.updateNowPlayingProgress()
                self.deactivateAudioSessionIfIdle()
            }
        }
        return engine
    }

    // MARK: - Public Controls

    func play(
        _ episode: PodcastPlaybackEpisode,
        in episodes: [PodcastPlaybackEpisode]? = nil,
        resumeOverride: TimeInterval? = nil
    ) {
        if let episodes, !episodes.isEmpty {
            queue = episodes
            currentIndex = episodes.firstIndex(where: { $0.videoId == episode.videoId }) ?? 0
        } else {
            queue = [episode]
            currentIndex = 0
        }
        startEpisode(episode, resumeOverride: resumeOverride)
    }

    func applyPlayerVolume() {
        _audioEngine?.setVolume(SettingsStore.shared.playerVolume)
    }

    func togglePlayPause() {
        if currentEpisode == nil { return }
        if currentVideoId == nil, let ep = currentEpisode {
            startEpisode(ep, resumeOverride: currentTime > 10 ? currentTime : nil)
            return
        }
        setPaused(isPlaying)
    }

    func setPaused(_ paused: Bool) {
        desiredPlaying = !paused
        if !paused {
            PlayerController.shared.pauseForExternalSession()
            isActiveAudioSession = true
            claimRemoteCommands()
            assertAudioSession()
        }
        guard audioEngine.setPaused(paused) else {
            desiredPlaying = false
            errorMessage = "Audio playback could not start."
            deactivateAudioSessionIfIdle()
            return
        }
        isPlaying = !paused
        if paused {
            stopProgressTimer()
            cancelSleepTimerTask()
            saveCurrentPositionNow()
            if isAppBackgrounded {
                scheduleIdleAudioDeactivation()
            }
        } else {
            idleAudioDeactivationTask?.cancel()
            idleAudioDeactivationTask = nil
            syncProgressTimerState()
            if isAppBackgrounded {
                scheduleBackgroundSleepTimerIfNeeded()
            }
        }
        updateNowPlayingMetadata()
    }

    func pauseForExternalSession() {
        wasPlayingBeforeInterruption = false
        guard isPlaying || isActiveAudioSession else { return }
        isActiveAudioSession = false
        ownsRemoteCommands = false
        clearRemoteCommands()
        stopProgressTimer()
        cancelSleepTimerTask()
        if isPlaying {
            desiredPlaying = false
            audioEngine.setPaused(true)
            isPlaying = false
            saveCurrentPositionNow()
        }
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, duration > 0 ? min(duration, time) : time)
        pendingSeek = (clamped, Date().addingTimeInterval(1.5))
        currentTime = clamped
        audioEngine.seek(to: clamped)
        saveCurrentPositionNow()
        updateNowPlayingProgress()
    }

    func skipBackward(_ seconds: TimeInterval = 15) {
        seek(to: max(0, currentTime - seconds))
    }

    func skipForward(_ seconds: TimeInterval = 30) {
        let target = duration > 0 ? min(duration, currentTime + seconds) : currentTime + seconds
        seek(to: target)
    }

    func setSpeed(_ speed: Double) {
        let clamped = min(2.5, max(0.5, speed))
        playbackSpeed = clamped
        UserDefaults.standard.set(clamped, forKey: "podcasts.playbackSpeed")
        audioEngine.setSpeed(clamped)
        updateNowPlayingProgress()
    }

    func cycleSpeed() {
        if let idx = Self.availableSpeeds.firstIndex(where: { abs($0 - playbackSpeed) < 0.05 }) {
            let next = Self.availableSpeeds[(idx + 1) % Self.availableSpeeds.count]
            setSpeed(next)
        } else {
            setSpeed(1.0)
        }
    }

    func playNext() {
        guard hasNext else { return }
        currentIndex += 1
        startEpisode(queue[currentIndex])
    }

    func playPrevious() {
        if currentTime > 5 {
            seek(to: 0)
            return
        }
        guard hasPrevious else {
            seek(to: 0)
            return
        }
        currentIndex -= 1
        startEpisode(queue[currentIndex])
    }

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerOption = option
        cancelSleepTimerTask()
        switch option {
        case .off:
            sleepTimerRemaining = nil
        case .minutes(let mins):
            sleepTimerRemaining = TimeInterval(mins * 60)
            if isAppBackgrounded && isPlaying {
                scheduleBackgroundSleepTimerIfNeeded()
            }
        case .endOfEpisode:
            sleepTimerRemaining = nil
        }
    }

    // MARK: - Loading & Resolving

    private func startEpisode(_ episode: PodcastPlaybackEpisode, resumeOverride: TimeInterval? = nil) {
        resolveTask?.cancel()
        errorMessage = nil
        isLoading = true

        // Pause Music cleanly without modifying NowPlaying.shared
        PlayerController.shared.pauseForExternalSession()
        isActiveAudioSession = true
        claimRemoteCommands()
        assertAudioSession()

        // Ensure channel artwork is resolved (never use 16:9 episode thumbnail)
        if let chUrl = episode.channelThumbnailUrl, !chUrl.isEmpty {
            PodcastChannelArtworkStore.shared.register(
                browseId: episode.showBrowseId,
                title: episode.showTitle,
                thumbnailUrl: chUrl
            )
        } else if let showId = episode.showBrowseId {
            Task {
                await PodcastChannelArtworkStore.shared.resolveIfNeeded(
                    browseId: showId,
                    showTitle: episode.showTitle
                )
                await self.refreshArtworkIfNeeded()
            }
        }

        var updated = episode
        if updated.channelThumbnailUrl == nil {
            updated.channelThumbnailUrl = PodcastChannelArtworkStore.shared.thumbnailURL(
                forBrowseId: episode.showBrowseId,
                showTitle: episode.showTitle
            )
        }

        currentEpisode = updated
        currentTime = 0
        duration = max(0, episode.duration)
        desiredPlaying = true
        isPlaying = true
        cachedArtworkImage = nil
        cachedArtworkUrl = nil
        syncProgressTimerState()
        updateNowPlayingMetadata()

        resolveTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Persist known episode metadata with channel artwork only
                let channelUrl = self.resolvedChannelThumbnailUrl
                let episodeModel = EpisodeItem(
                    videoId: episode.videoId,
                    title: episode.title,
                    artists: [YTArtist(name: episode.showTitle, id: episode.showBrowseId)],
                    duration: Int(episode.duration),
                    thumbnailUrl: channelUrl,
                    publishDate: episode.publishDate,
                    descriptionText: episode.descriptionText,
                    viewsText: nil
                )
                _ = await EpisodePlaybackStore.shared.syncKnownEpisodes(
                    [episodeModel],
                    podcastId: episode.showBrowseId,
                    podcastName: episode.showTitle
                )

                let targetResume: TimeInterval
                if let resumeOverride, resumeOverride > 10 {
                    targetResume = resumeOverride
                } else if let saved = await EpisodePlaybackStore.shared.position(for: episode.videoId),
                          saved.position > 10, !saved.isFinished {
                    targetResume = saved.position
                } else {
                    targetResume = 0
                }

                let streamURL: String
                if let localURL = await DownloadManager.shared.localURL(for: episode.videoId) {
                    streamURL = localURL.absoluteString
                } else {
                    let result = try await PlaybackManager.shared.resolve(videoId: episode.videoId)
                    guard !Task.isCancelled, self.currentEpisode?.videoId == episode.videoId else { return }
                    streamURL = result.streamUrl
                    if let d = result.duration, d > 0, self.duration <= 0 {
                        self.duration = TimeInterval(d)
                    }
                }

                guard !Task.isCancelled, self.currentEpisode?.videoId == episode.videoId else { return }
                self.pendingVideoId = episode.videoId
                self.audioEngine.setSpeed(self.playbackSpeed)
                self.audioEngine.setVolume(SettingsStore.shared.playerVolume)
                self.audioEngine.applyDSPSettings(
                    eqEnabled: false,
                    gains: [],
                    preampDb: 0,
                    normalizationDb: nil,
                    spatialMode: .off
                )
                guard self.audioEngine.loadAndPlay(url: streamURL, startAt: targetResume) else {
                    self.pendingVideoId = nil
                    self.isLoading = false
                    self.isPlaying = false
                    self.desiredPlaying = false
                    self.errorMessage = "Audio playback could not start."
                    self.deactivateAudioSessionIfIdle()
                    return
                }
            } catch {
                guard !Task.isCancelled, self.currentEpisode?.videoId == episode.videoId else { return }
                self.isLoading = false
                self.isPlaying = false
                self.desiredPlaying = false
                self.stopProgressTimer()
                self.cancelSleepTimerTask()
                self.errorMessage = error.localizedDescription
                Log.podcasts.error("Podcast stream resolve failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Progress & Sleep Timer

    private func syncProgressTimerState() {
        if isPlaying && !isAppBackgrounded && currentEpisode != nil {
            startProgressTimer()
        } else {
            stopProgressTimer()
        }
    }

    private func startProgressTimer() {
        guard progressTimer == nil else { return }
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickProgress()
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func scheduleBackgroundSleepTimerIfNeeded() {
        cancelSleepTimerTask()
        guard isPlaying,
              case .minutes = sleepTimerOption,
              let remaining = sleepTimerRemaining,
              remaining > 0 else { return }
        sleepTimerBackgroundStartedAt = Date()
        sleepTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard let self, !Task.isCancelled, self.isPlaying else { return }
            self.sleepTimerOption = .off
            self.sleepTimerRemaining = nil
            self.sleepTimerBackgroundStartedAt = nil
            self.setPaused(true)
        }
    }

    private func cancelSleepTimerTask() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        if let startedAt = sleepTimerBackgroundStartedAt,
           case .minutes = sleepTimerOption,
           let remaining = sleepTimerRemaining {
            let elapsed = Date().timeIntervalSince(startedAt)
            sleepTimerRemaining = max(0, remaining - elapsed)
        }
        sleepTimerBackgroundStartedAt = nil
    }

    private func tickProgress() {
        guard currentEpisode != nil, isPlaying, !isAppBackgrounded else {
            stopProgressTimer()
            return
        }

        let pos = audioEngine.currentTime
        let dur = audioEngine.duration
        if dur > 0, abs(duration - dur) > 0.05 { duration = dur }
        if let seek = pendingSeek {
            if abs(pos - seek.target) > 1.5, Date() < seek.deadline {
                if abs(currentTime - seek.target) > 0.05 {
                    currentTime = seek.target
                }
            } else {
                pendingSeek = nil
                let nextPos = max(0, pos)
                if abs(currentTime - nextPos) > 0.05 {
                    currentTime = nextPos
                }
            }
        } else if pos >= 0, abs(currentTime - pos) > 0.05 {
            currentTime = pos
        }

        if let ep = currentEpisode, duration > 0, currentTime > 0 {
            let now = Date()
            if now.timeIntervalSince(lastEpisodeSaveAt) >= 5.0 {
                lastEpisodeSaveAt = now
                let vid = ep.videoId
                let pos = currentTime
                let dur = duration
                Task {
                    await EpisodePlaybackStore.shared.savePosition(videoId: vid, position: pos, duration: dur)
                }
            }
        }

        if case .minutes = sleepTimerOption, let remaining = sleepTimerRemaining {
            let next = remaining - 0.5
            if next <= 0 {
                sleepTimerOption = .off
                sleepTimerRemaining = nil
                setPaused(true)
            } else {
                sleepTimerRemaining = next
            }
        }
    }

    private func saveInitialPositionIfNeeded() {
        guard let ep = currentEpisode else { return }
        let dur = duration > 0 ? duration : ep.duration
        guard dur > 0 else { return }
        let pos = max(currentTime, 1)
        let vid = ep.videoId
        Task {
            await EpisodePlaybackStore.shared.savePosition(videoId: vid, position: pos, duration: dur)
            await MainActor.run {
                NotificationCenter.default.post(name: .podcastPlaybackUpdated, object: nil)
            }
        }
    }

    private func saveCurrentPositionNow() {
        guard let ep = currentEpisode, duration > 0, currentTime > 0 else { return }
        let vid = ep.videoId
        let pos = currentTime
        let dur = duration
        Task {
            await EpisodePlaybackStore.shared.savePosition(videoId: vid, position: pos, duration: dur)
            await MainActor.run {
                NotificationCenter.default.post(name: .podcastPlaybackUpdated, object: nil)
            }
        }
    }

    // MARK: - Audio Session & Lock Screen

    nonisolated private static func preferredOutputSampleRate() -> Int {
        let hwRate = Int(AVAudioSession.sharedInstance().sampleRate.rounded())
        return (44_100...192_000).contains(hwRate) ? hwRate : 48_000
    }

    private func assertAudioSession() {
        idleAudioDeactivationTask?.cancel()
        idleAudioDeactivationTask = nil
        let session = AVAudioSession.sharedInstance()
        do {
            if session.preferredSampleRate != 48_000 {
                try? session.setPreferredSampleRate(48_000)
            }
            if session.category != .playback
                || session.mode != .default
                || session.routeSharingPolicy != .longFormAudio {
                do {
                    try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                } catch {
                    if session.mode != .default {
                        try session.setMode(.default)
                    }
                }
            }
            try session.setActive(true)
        } catch {
            Log.podcasts.error("Podcast AudioSession error: \(error.localizedDescription)")
        }
    }

    private func deactivateAudioSessionIfIdle() {
        guard !isPlaying,
              !desiredPlaying,
              !PlayerController.shared.desiredPlaying,
              PlayerController.shared.playState.value != .playing else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func scheduleIdleAudioDeactivation(delaySeconds: Double = 30) {
        idleAudioDeactivationTask?.cancel()
        guard !isPlaying, !desiredPlaying else { return }
        idleAudioDeactivationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self, !Task.isCancelled else { return }
            self.deactivateAudioSessionIfIdle()
        }
    }

    private func observeAudioNotifications() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let info = notification.userInfo,
                  let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
            if type == .began {
                let wasPlaying = self.isActiveAudioSession && self.isPlaying
                self.wasPlayingBeforeInterruption = wasPlaying
                if wasPlaying {
                    self.setPaused(true)
                }
            } else if type == .ended {
                let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let shouldResume = self.wasPlayingBeforeInterruption
                    && AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume)
                self.wasPlayingBeforeInterruption = false
                if shouldResume, self.isActiveAudioSession {
                    self.setPaused(false)
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppBackgrounded = true
                self.stopProgressTimer()
                if self.isPlaying {
                    self.currentTime = self.audioEngine.currentTime
                    self.saveCurrentPositionNow()
                    if self.isActiveAudioSession {
                        self.updateNowPlayingProgress()
                    }
                    self.scheduleBackgroundSleepTimerIfNeeded()
                } else if self.isActiveAudioSession {
                    self.scheduleIdleAudioDeactivation()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppBackgrounded = false
                self.idleAudioDeactivationTask?.cancel()
                self.idleAudioDeactivationTask = nil
                self.cancelSleepTimerTask()
                if self.isPlaying {
                    self.currentTime = self.audioEngine.currentTime
                    let dur = self.audioEngine.duration
                    if dur > 0 { self.duration = dur }
                    if self.isActiveAudioSession {
                        self.updateNowPlayingProgress()
                    }
                }
                self.syncProgressTimerState()
            }
        }
    }

    private func claimRemoteCommands() {
        PlayerController.shared.releaseRemoteCommands()
        guard !ownsRemoteCommands else { return }
        ownsRemoteCommands = true

        let center = MPRemoteCommandCenter.shared()
        center.stopCommand.isEnabled = false
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false

        center.playCommand.isEnabled = true
        remoteCommandTargets.append(center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPaused(false) }
            return .success
        })

        center.pauseCommand.isEnabled = true
        remoteCommandTargets.append(center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPaused(true) }
            return .success
        })

        center.togglePlayPauseCommand.isEnabled = true
        remoteCommandTargets.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        })

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        remoteCommandTargets.append(center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in self?.skipBackward(interval) }
            return .success
        })

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [30]
        remoteCommandTargets.append(center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 30
            Task { @MainActor in self?.skipForward(interval) }
            return .success
        })

        center.changePlaybackPositionCommand.isEnabled = true
        remoteCommandTargets.append(center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let ev = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: ev.positionTime) }
            return .success
        })
    }

    private func clearRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        for token in remoteCommandTargets {
            center.playCommand.removeTarget(token)
            center.pauseCommand.removeTarget(token)
            center.togglePlayPauseCommand.removeTarget(token)
            center.skipBackwardCommand.removeTarget(token)
            center.skipForwardCommand.removeTarget(token)
            center.changePlaybackPositionCommand.removeTarget(token)
        }
        remoteCommandTargets.removeAll()
        center.skipBackwardCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
    }

    private func updateNowPlayingMetadata() {
        guard isActiveAudioSession, let ep = currentEpisode else { return }
        nowPlayingInfo.removeAll()
        nowPlayingInfo[MPMediaItemPropertyTitle] = ep.title
        nowPlayingInfo[MPMediaItemPropertyArtist] = ep.showTitle
        nowPlayingInfo[MPMediaItemPropertyMediaType] = MPMediaType.podcast.rawValue
        nowPlayingInfo[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackSpeed : 0.0
        nowPlayingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] = playbackSpeed
        if duration > 0 {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        }
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        if let image = cachedArtworkImage {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func updateNowPlayingProgress() {
        guard isActiveAudioSession else { return }
        var info = nowPlayingInfo
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackSpeed : 0.0
        nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func refreshArtworkIfNeeded() async {
        guard let urlStr = resolvedChannelThumbnailUrl,
              urlStr != cachedArtworkUrl,
              let url = URL(string: urlStr) else { return }
        if let image = try? await ImagePipeline.shared.image(for: url) {
            guard resolvedChannelThumbnailUrl == urlStr else { return }
            cachedArtworkUrl = urlStr
            cachedArtworkImage = image
            updateNowPlayingMetadata()
        }
    }
}
