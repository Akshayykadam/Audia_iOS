//
//  PlayerController.swift
//  Audia
//

import Foundation
import Libmpv
import MediaPlayer
import Combine
import AVFoundation
import UIKit
import Metal

// MARK: - DetectedCrop (parsed from mpv log)

struct DetectedCrop {
    let width: Int
    let height: Int
    let x: Int
    let y: Int
}

// MARK: - PlayerController

@MainActor
final class PlayerController {
    static let shared = PlayerController()

    nonisolated(unsafe) private var _mpv: OpaquePointer?
    /// Serial queue for all mpv property read/write calls
    let mpvAccessQueue = DispatchQueue(label: "com.akshayysk.PlayerController.mpvAccess")

    nonisolated(unsafe) private var eventLoopThread: Thread?

    nonisolated(unsafe) var isRunning = false
    nonisolated(unsafe) var currentVideoId: String?
    nonisolated(unsafe) var pendingVideoId: String?
    private var lastDetectedCrop: String?
    private var detectedCropRepeatCount = 0
    var currentLoudnessDb: Double?
    var pendingURL: String?
    nonisolated(unsafe) var desiredPlaying = false
    private var wasPlayingBeforeInterruption = false

    /// Video-mode state. Reads happen on the event loop thread from event handlers;
    /// writes happen on the main actor from `setVideoMode` / `loadFileReplacing`.
    /// Cross-thread access is serialized by the event loop reading these values
    /// synchronously before dispatching work to the main actor.
    nonisolated(unsafe) var videoModeSwitchInFlight = false
    nonisolated(unsafe) var loadedMuxedURL: String?
    nonisolated(unsafe) var loadedVideoOnlyURL: String?
    nonisolated(unsafe) var voWarmedVideoId: String?
    nonisolated(unsafe) var muxedActive = false
    nonisolated(unsafe) var muxedVideoId: String?
    nonisolated(unsafe) var hasPresentedVideo = false
    nonisolated(unsafe) var voInitDrawableSize: CGSize = .zero
    private var lastGeometryRefreshAt = Date.distantPast
    nonisolated(unsafe) var videoFlipAwaitingRestart = false
    private var videoAttachTask: Task<Bool, Never>?
    private var videoAttachTaskId: String?
    private let audioEngine = NativeAudioEngine()
    private var gaplessPreparation: Task<Void, Never>?
    private var gaplessNextID: String?
    private var gaplessResult: PlaybackResult?
    private var gaplessLoudnessDb: Double?
    nonisolated(unsafe) private var useNativeAudio = true
    private var mpvStartRequested = false
    private var idleAudioDeactivationTask: Task<Void, Never>?

    var videoLayer: CAMetalLayer = {
        let layer = CAMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.contentsScale = 1
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = UIColor.clear.cgColor
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
        layer.frame = bounds
        layer.drawableSize = CGSize(
            width: bounds.width * layer.contentsScale,
            height: bounds.height * layer.contentsScale
        )
        return layer
    }()

    let playState = CurrentValueSubject<State, Never>(.stopped)
    var pendingResumeAt: TimeInterval = 0
    var nowPlayingInfo = [String: Any]()
    private var pendingSeek: (target: TimeInterval, deadline: Date)?
    private var remoteCommandTargets: [Any] = []
    private var isRemoteCommandsConfigured = false

    var currentTime: TimeInterval {
        if useNativeAudio {
            return audioEngine.currentTime
        }
        return withMpv { mpv in
            var val = Double(0)
            mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &val)
            return val
        } ?? 0
    }

    var duration: TimeInterval {
        if useNativeAudio {
            return audioEngine.duration
        }
        return withMpv { mpv in
            var val = Double(0)
            mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &val)
            return val
        } ?? 0
    }

    private(set) var currentSpeed: Double = 1.0

    var isBufferingOrSeeking: Bool {
        if pendingVideoId != nil || pendingSeek != nil { return true }
        if useNativeAudio {
            return audioEngine.isBufferingOrSeeking
        }
        return withMpv { mpv in
            var cachePause: Int32 = 0
            mpv_get_property(mpv, "paused-for-cache", MPV_FORMAT_FLAG, &cachePause)
            if cachePause != 0 { return true }
            var seeking: Int32 = 0
            mpv_get_property(mpv, "seeking", MPV_FORMAT_FLAG, &seeking)
            return seeking != 0
        } ?? false
    }

    func setSpeed(_ speed: Double) {
        currentSpeed = speed
        audioEngine.setSpeed(speed)
        withMpv { mpv in
            var val = speed
            mpv_set_property(mpv, "speed", MPV_FORMAT_DOUBLE, &val)
        }
    }

    enum State: Equatable { case stopped, playing, paused }

    private init() {
        setupRemoteCommands()
        observeInterruptions()
        observeAudioSessionReset()
        observeAppLifecycle()
        configureNativeAudioCallbacks()
    }

    private func configureNativeAudioCallbacks() {
        audioEngine.onDurationUpdated = { [weak self] newDur in
            guard let self, self.useNativeAudio, newDur > 0 else { return }
            NowPlaying.shared.duration = newDur
            self.setNowPlayingMetadata()
        }
        audioEngine.onLoaded = { [weak self] dur in
            guard let self, self.useNativeAudio else { return }
            let loadedId = self.pendingVideoId
            Log.player.debug("TRANSITION NATIVE_LOADED videoId=\(loadedId ?? "nil") playing=\(self.desiredPlaying) dur=\(dur)")
            self.playState.send(self.desiredPlaying ? .playing : .paused)
            NowPlaying.shared.isPlaying = self.desiredPlaying
            if !self.desiredPlaying {
                self.audioEngine.setPaused(true)
            }
            self.currentVideoId = loadedId
            self.pendingVideoId = nil
            self.assertAudioSession()
            if dur > 0 { NowPlaying.shared.duration = dur }
            self.setNowPlayingMetadata()
            self.applyPendingResumeIfNeeded()
            self.refreshGaplessNext()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard self.currentVideoId == loadedId else { return }
                self.updateNowPlayingArtwork()
                self.updateNowPlayingProgress()
            }
        }
        audioEngine.onEndOfFile = { [weak self] isError in
            guard let self, self.useNativeAudio else { return }
            self.clearGaplessNext()
            let stoppedVideoId = self.pendingVideoId ?? self.currentVideoId
            self.pendingVideoId = nil
            Log.player.debug("TRANSITION NATIVE_END isError=\(isError) stoppedVideoId=\(stoppedVideoId ?? "nil")")
            if isError {
                if stoppedVideoId != nil {
                    Task { await PlaybackStateService.shared.stopTracking() }
                }
                self.desiredPlaying = false
                self.currentVideoId = nil
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(
                    videoId: stoppedVideoId,
                    isEof: false,
                    failedURL: self.audioEngine.currentURL
                )
            } else {
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(videoId: stoppedVideoId, isEof: true)
            }
        }
        audioEngine.onGaplessTransition = { [weak self] nextID, duration in
            guard let self, self.useNativeAudio, let previousID = self.currentVideoId else { return }
            let result = self.gaplessResult
            let loudnessDb = self.gaplessLoudnessDb
            self.clearGaplessNext()
            guard SettingsStore.shared.gaplessPlayback, SyncPlayManager.shared.session == nil,
                  NowPlaying.shared.advanceGaplessly(from: previousID, to: nextID, isPlaying: self.desiredPlaying) else {
                self.audioEngine.stop()
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(videoId: previousID)
                return
            }
            self.currentVideoId = nextID
            Log.player.debug("TRANSITION NATIVE_GAPLESS from=\(previousID) to=\(nextID)")
            self.currentLoudnessDb = loudnessDb
            NowPlaying.shared.currentTime = self.audioEngine.currentTime
            if duration > 0 { NowPlaying.shared.duration = duration }
            self.applyPlaybackSettings()
            self.setNowPlayingMetadata()
            self.refreshGaplessNext()
            let rowType = NowPlaying.shared.queueSongs.first { $0.videoId == nextID }?.musicVideoType
            Task {
                await PlaybackStateService.shared.stopTracking()
                guard self.currentVideoId == nextID else { return }
                await PlaybackStateService.shared.startTracking(videoId: nextID)
                if let result {
                    await PlaybackManager.shared.publishVideoAvailability(
                        result: result, videoId: nextID, rowType: rowType
                    )
                }
            }
        }
    }

    private func clearGaplessNext() {
        gaplessPreparation?.cancel()
        gaplessPreparation = nil
        gaplessNextID = nil
        gaplessResult = nil
        gaplessLoudnessDb = nil
        audioEngine.discardPreparedTrack()
    }

    func refreshGaplessNext() {
        let playing = NowPlaying.shared
        guard SettingsStore.shared.gaplessPlayback, SyncPlayManager.shared.session == nil,
              useNativeAudio, !playing.isVideoMode, let currentVideoId, currentVideoId == playing.videoId,
              playing.queueSongs.indices.contains(playing.queueIndex),
              playing.queueSongs[playing.queueIndex].videoId == currentVideoId,
              let next = playing.gaplessNextSong, next.videoId != currentVideoId, !next.isPodcastEpisode else {
            clearGaplessNext()
            return
        }
        guard gaplessNextID != next.videoId else { return }
        clearGaplessNext()
        gaplessNextID = next.videoId
        gaplessPreparation = Task {
            do {
                let local = await DownloadManager.shared.localURL(for: next.videoId)
                let result: PlaybackResult? = if local == nil {
                    try await PlaybackManager.shared.resolve(videoId: next.videoId)
                } else {
                    nil
                }
                let loudnessDb: Double?
                if let resolvedLoudness = result?.loudnessDb {
                    loudnessDb = resolvedLoudness
                } else {
                    loudnessDb = (try? await DatabaseService.shared.fetchOne(FormatEntity.self, key: next.videoId))?.loudnessDb
                }
                guard !Task.isCancelled, self.useNativeAudio,
                      self.currentVideoId == currentVideoId, NowPlaying.shared.videoId == currentVideoId,
                      let url = local?.absoluteString ?? result?.streamUrl else { return }
                self.gaplessResult = result
                self.gaplessLoudnessDb = loudnessDb
                self.audioEngine.prepareNext(id: next.videoId, url: url)
            } catch {
                if !Task.isCancelled {
                    Log.player.debug("Gapless preparation failed for \(next.videoId): \(error.localizedDescription)")
                }
            }
        }
    }

    deinit {
        isRunning = false
        if let mpv = _mpv { mpv_wakeup(mpv) }
    }

    nonisolated func withMpv<T: Sendable>(_ body: @escaping @Sendable (OpaquePointer) -> T) -> T? {
        var result: T?
        mpvAccessQueue.sync {
            guard let handle = _mpv else { return }
            result = body(handle)
        }
        return result
    }

    // MARK: - Layer helper

    func clearVideoLayer() {
        guard let device = videoLayer.device,
              let queue = device.makeCommandQueue(),
              let commandBuffer = queue.makeCommandBuffer(),
              let drawable = videoLayer.nextDrawable() else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
            encoder.endEncoding()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    @MainActor
    func applyPendingResumeIfNeeded() {
        guard pendingResumeAt > 0 else { return }
        let target = pendingResumeAt
        pendingResumeAt = 0
        seek(to: target)
    }
}

// MARK: - Playback

extension PlayerController {
    @MainActor
    func play(
        url: String,
        title: String? = nil,
        artist: String? = nil,
        videoId: String? = nil,
        duration: TimeInterval? = nil,
        artists: [YTArtist] = [],
        loudnessDb: Double? = nil,
        thumbnailUrl: String? = nil
    ) async {
        currentLoudnessDb = loudnessDb
        guard let url = URL(string: url) else {
            Log.player.error("Invalid URL: \(url)")
            return
        }

        if let videoId, let title, videoId != NowPlaying.shared.videoId {
            NowPlaying.shared.update(title: title, artist: artist, videoId: videoId, artists: artists, thumbnailUrl: thumbnailUrl)
        }

        guard NowPlaying.shared.videoId == videoId else {
            return
        }
        clearGaplessNext()

        let prevVideoId = currentVideoId
        let isNewSong = prevVideoId != nil && videoId != prevVideoId

        desiredPlaying = true
        PodcastPlayerController.shared.pauseForExternalSession()
        setupRemoteCommands()
        assertAudioSession()
        loadedMuxedURL = nil
        loadedVideoOnlyURL = nil
        voWarmedVideoId = nil
        muxedActive = false
        muxedVideoId = nil
        pendingResumeAt = 0
        pendingSeek = nil
        videoModeSwitchInFlight = false
        videoFlipAwaitingRestart = false
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
        if hasPresentedVideo { clearVideoLayer() }

        // Preserve loudnessDb for offline/direct-local tracks from persisted FormatEntity.
        if loudnessDb == nil, let videoId {
            if let format = try? await DatabaseService.shared.fetchOne(FormatEntity.self, key: videoId),
               let persistedLoudness = format.loudnessDb {
                guard NowPlaying.shared.videoId == videoId else { return }
                currentLoudnessDb = persistedLoudness
            }
        }

        let isEdl = url.absoluteString.hasPrefix("edl://")
        useNativeAudio = !isEdl

        if useNativeAudio {
            // Ensure mpv isn't holding an audio session/unit open in the background.
            _ = withMpv { mpv in
                ["stop"].withUnsafeCArg { mpv_command(mpv, $0) }
            }
            applyPlaybackSettings()
            pendingVideoId = videoId
            Log.player.info(
                "TRANSITION play(native) videoId=\(videoId ?? "nil") isNewSong=\(isNewSong) "
                    + "url=\(url.absoluteString.prefix(80))"
            )
            guard audioEngine.loadAndPlay(url: url.absoluteString) else {
                pendingVideoId = nil
                currentVideoId = nil
                desiredPlaying = false
                playState.send(.stopped)
                NowPlaying.shared.isPlaying = false
                await PlaybackStateService.shared.stopTracking()
                return
            }
            playState.send(.playing)
            NowPlaying.shared.isPlaying = true
            NowPlaying.shared.currentTime = 0
            NowPlaying.shared.duration = max(0, duration ?? 0)
            setNowPlayingMetadata()
            if isNewSong {
                await PlaybackStateService.shared.stopTracking()
            }
            if let videoId, pendingVideoId == videoId || currentVideoId == videoId {
                await PlaybackStateService.shared.startTracking(videoId: videoId)
            }
            return
        }

        audioEngine.stop()
        ensureMpvStarted()
        let isReady = withMpv { _ in true } ?? false
        guard isReady else {
            Log.player.info("mpv not ready yet, parking URL for deferred load")
            pendingURL = url.absoluteString
            pendingVideoId = videoId
            return
        }

        applyPlaybackSettings()
        setVideoCrop(.none)

        pendingVideoId = videoId
        let loadArguments = ["loadfile", url.absoluteString, "replace"]
        Log.player.info(
            "TRANSITION play(mpv) videoId=\(videoId ?? "nil") isNewSong=\(isNewSong) muxedActive=\(muxedActive) "
                + "url=\(url.absoluteString.prefix(80))"
        )
        let cmdResult = withMpv { mpv -> Int32 in
            mpv_set_property_string(mpv, "pause", "no")
            return loadArguments.withUnsafeCArg { mpv_command(mpv, $0) }
        } ?? -1
        if cmdResult != 0 {
            Log.player.error("mpv_command loadfile failed result=\(cmdResult)")
            pendingVideoId = nil
            return
        }
        if isNewSong {
            await PlaybackStateService.shared.stopTracking()
        }
        if let videoId { await PlaybackStateService.shared.startTracking(videoId: videoId) }
        playState.send(.playing)
        NowPlaying.shared.isPlaying = true
        NowPlaying.shared.currentTime = 0
        NowPlaying.shared.duration = max(0, duration ?? 0)
        setNowPlayingMetadata()
    }

    func seek(to time: TimeInterval) {
        if !SyncPlayManager.shared.isApplyingRemoteCommand,
           SyncPlayManager.shared.handleUserSeek(to: time) {
            return
        }
        pendingSeek = (time, Date().addingTimeInterval(1.5))
        NowPlaying.shared.currentTime = time
        if useNativeAudio {
            audioEngine.seek(to: time)
        } else {
            withMpv { mpv in
                var val = time
                let result = mpv_set_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &val)
                if result < 0 { Log.player.error("seek failed: mpv error \(result)") }
            }
        }
        WidgetBridge.shared.syncPlayback(from: NowPlaying.shared)
    }

    func setPaused(_ paused: Bool) {
        desiredPlaying = !paused
        if !paused {
            PodcastPlayerController.shared.pauseForExternalSession()
            setupRemoteCommands()
            assertAudioSession()
        }
        let currentlyPaused = playState.value != .playing
        guard currentlyPaused != paused else {
            updateNowPlayingProgress()
            return
        }
        if useNativeAudio {
            guard audioEngine.setPaused(paused) else {
                desiredPlaying = false
                return
            }
        } else {
            withMpv { mpv in
                var flag: Int32 = paused ? 1 : 0
                mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
            }
        }
        playState.send(paused ? .paused : .playing)
        NowPlaying.shared.isPlaying = !paused
        if paused {
            NowPlaying.shared.persistCurrentPosition()
            if UIApplication.shared.applicationState != .active {
                scheduleIdleAudioDeactivation()
            }
        }
        Task { await PlaybackStateService.shared.setPaused(paused) }
        updateNowPlayingProgress()
        WidgetBridge.shared.syncPlayback(from: NowPlaying.shared)
    }

    func pauseForExternalSession() {
        wasPlayingBeforeInterruption = false
        guard playState.value == .playing || desiredPlaying else { return }
        desiredPlaying = false
        if useNativeAudio {
            audioEngine.setPaused(true)
        } else {
            withMpv { mpv in
                var flag: Int32 = 1
                mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
            }
        }
        playState.send(.paused)
        NowPlaying.shared.isPlaying = false
        Task { await PlaybackStateService.shared.setPaused(true) }
        updateNowPlayingProgress()
        WidgetBridge.shared.syncPlayback(from: NowPlaying.shared)
    }

    func togglePlayPause() {
        if !SyncPlayManager.shared.isApplyingRemoteCommand,
           SyncPlayManager.shared.handleUserPlayPauseToggle() {
            return
        }
        if currentVideoId == nil, let vid = NowPlaying.shared.videoId, !vid.isEmpty {
            let resumeTarget = pendingResumeAt > 0 ? pendingResumeAt : NowPlaying.shared.currentTime
            NowPlaying.shared.isPlaying = true
            Task {
                do {
                    try await PlaybackManager.shared.resolveAndPlay(videoId: vid)
                    if resumeTarget > 1 {
                        self.seek(to: resumeTarget)
                    }
                } catch {
                    Log.player.error("Failed to resume restored track \(vid): \(error)")
                    NowPlaying.shared.isPlaying = false
                }
            }
            return
        }
        setPaused(playState.value == .playing)
    }

    func applyPlayerVolume() {
        let vol = SettingsStore.shared.playerVolume
        audioEngine.setVolume(vol)
        withMpv { mpv in
            var val = Double(vol * 100)
            mpv_set_property(mpv, "volume", MPV_FORMAT_DOUBLE, &val)
        }
    }

    func applyPlaybackSettings() {
        let settings = SettingsStore.shared
        let loudness = currentLoudnessDb
        let eqEnabled = settings.equalizerEnabled
        let eqGains = settings.equalizerGains
        let gapless = settings.gaplessPlayback
        let norm = settings.audioNormalization

        audioEngine.applyDSPSettings(
            eqEnabled: eqEnabled,
            gains: eqGains,
            preampDb: settings.equalizerPreampDb,
            normalizationDb: norm ? loudness : nil,
            spatialMode: settings.spatialAudioMode
        )

        let chain: String = {
            var filters: [String] = []

            // 1. Preamp, loudness normalization & automatic anti-clipping headroom before EQ
            var totalGainDb = 0.0
            if norm, let loudness, loudness.isFinite {
                // YouTube reports loudnessDb relative to its -14 LUFS target (e.g. +4 dB means
                // 4 dB louder than target); if an absolute LUFS value (<= -12) is ever passed,
                // convert relative to -14 LUFS. Cap positive makeup to +4 dB to protect peaks.
                let normGain = loudness <= -12.0 ? (-14.0 - loudness) : -loudness
                totalGainDb += max(-12.0, min(4.0, normGain))
            }
            if eqEnabled {
                let sampleRate = Double(Self.preferredOutputSampleRate())
                let peakHeadroomDb = EqualizerDSP.recommendedHeadroomDb(gains: eqGains, sampleRate: sampleRate)
                totalGainDb -= peakHeadroomDb
                totalGainDb += settings.equalizerPreampDb
            }
            totalGainDb += settings.spatialAudioMode.headroomDb
            if abs(totalGainDb) > 0.05 {
                let clamped = max(-24.0, min(12.0, totalGainDb))
                filters.append("volume=\(Self.fmt(clamped))dB")
            }

            // 2. Minimum-phase 10-band IIR peaking biquad equalizer (zero pre-ringing)
            if eqEnabled {
                for index in equalizerFrequencies.indices {
                    guard eqGains.indices.contains(index),
                          equalizerQFactors.indices.contains(index) else { continue }
                    let gain = eqGains[index]
                    guard abs(gain) >= 0.05 else { continue }
                    let freq = equalizerFrequencies[index]
                    let q = equalizerQFactors[index]
                    filters.append(
                        "equalizer=f=\(Self.fmt(freq)):t=q:w=\(Self.fmt(q)):g=\(Self.fmt(gain)):transform=tdii"
                    )
                }
            }

            // 3. Spatial sound (normalized M/S crossfeed/width via pan, zero clipping)
            let spatialFilters = settings.spatialAudioMode.mpvFilters
            if !spatialFilters.isEmpty {
                filters.append(contentsOf: spatialFilters)
            }

            let graph = filters.joined(separator: ",")
            return graph.isEmpty ? "" : "lavfi=[\(graph)]"
        }()

        withMpv { mpv in
            mpv_set_property_string(mpv, "gapless-audio", gapless ? "yes" : "no")
            let result = mpv_set_property_string(mpv, "af", chain.isEmpty ? "" : chain)
            if result < 0 {
                Log.player.error("Failed to set af chain '\(chain)': mpv error \(result); clearing af")
                mpv_set_property_string(mpv, "af", "")
            } else {
                Log.player.debug("Audio filter chain applied: \(chain.isEmpty ? "bypass" : chain)")
            }
        }
        applyPlayerVolume()
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.4f", value)
    }
}

// MARK: - mpv lifecycle & event loop

extension PlayerController {
    fileprivate func ensureMpvStarted() {
        guard !mpvStartRequested else { return }
        mpvStartRequested = true
        startMpv()
    }

    fileprivate func ensureMpvReady() async -> Bool {
        ensureMpvStarted()
        for _ in 0..<60 {
            if (withMpv { _ in true } ?? false) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return withMpv { _ in true } ?? false
    }

    fileprivate func startMpv() {
        mpvAccessQueue.async { [weak self] in
            guard let self else { return }
            guard let mpv = mpv_create() else {
                Log.player.error("mpv_create failed")
                return
            }

            _ = setenv("MVK_CONFIG_LOG_LEVEL", "1", 1)

            mpv_request_log_messages(mpv, "warn")
            Self.applyMpvStartupOptions(mpv)

            Log.player.info("mpv initializing...")
            let initResult = mpv_initialize(mpv)
            guard initResult >= 0 else {
                let errStr = String(cString: mpv_error_string(initResult))
                Log.player.error("mpv_initialize failed: \(initResult) (\(errStr))")
                mpv_destroy(mpv)
                return
            }
            Log.player.info("mpv initialized successfully")

            Self.applyPostInitProperties(mpv)
            Self.applyObservedProperties(mpv)

            self._mpv = mpv
            Log.player.info("mpv handle published — event loop starting")

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyPlaybackSettings()
                if let url = self.pendingURL {
                    self.pendingURL = nil
                    Log.player.info("mpv ready: loading deferred URL \(url.prefix(80))")
                    _ = self.withMpv { mpv in
                        mpv_set_property_string(mpv, "pause", "no")
                        return ["loadfile", url, "replace"].withUnsafeCArg { mpv_command(mpv, $0) }
                    }
                }
            }

            let thread = Thread { [weak self] in
                guard let self else { return }
                self.isRunning = true
                self.eventLoop(mpv)
            }
            self.eventLoopThread = thread
            thread.name = "com.akshayysk.PlayerController.eventLoop"
            thread.start()
        }
    }

    nonisolated private static func applyMpvStartupOptions(_ mpv: OpaquePointer) {
        mpv_set_option_string(mpv, "vo", "null")
        mpv_set_option_string(mpv, "vid", "no")
        mpv_set_option_string(mpv, "force-window", "no")
        mpv_set_option_string(mpv, "msg-level", "all=error")

        #if targetEnvironment(simulator)
        mpv_set_option_string(mpv, "hwdec", "no")
        mpv_set_option_string(mpv, "audio-exclusive", "no")
        #elseif targetEnvironment(macCatalyst)
        mpv_set_option_string(mpv, "hwdec", "videotoolbox")
        mpv_set_option_string(mpv, "audio-exclusive", "no")
        #else
        mpv_set_option_string(mpv, "hwdec", "videotoolbox")
        mpv_set_option_string(mpv, "audio-exclusive", "yes")
        #endif

        mpv_set_option_string(mpv, "keep-open", "no")
        mpv_set_option_string(mpv, "cache", "yes")
        mpv_set_option_string(mpv, "cache-secs", "60")
        mpv_set_option_string(mpv, "demuxer-max-bytes", "32M")
        mpv_set_option_string(mpv, "demuxer-max-back-bytes", "16M")
        mpv_set_option_string(mpv, "gapless-audio", "yes")
        mpv_set_option_string(mpv, "audio-channels", "stereo")
        mpv_set_option_string(mpv, "audio-format", "float")
        mpv_set_option_string(mpv, "audio-samplerate", "\(preferredOutputSampleRate())")
        mpv_set_option_string(mpv, "audio-swresample-o", "filter_size=32,phase_shift=10,cutoff=0.98")
        mpv_set_option_string(mpv, "replaygain", "no")
        mpv_set_option_string(mpv, "volume-max", "100")
    }

    nonisolated private static func preferredOutputSampleRate() -> Int {
        let hwRate = Int(AVAudioSession.sharedInstance().sampleRate.rounded())
        return (44_100...192_000).contains(hwRate) ? hwRate : 48_000
    }

    nonisolated private static func applyPostInitProperties(_ mpv: OpaquePointer) {
        if let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem") {
            mpv_set_property_string(mpv, "tls-ca-file", caPath)
            Log.player.info("mpv tls-ca-file set: \(caPath)")
        } else {
            Log.player.warning("mpv cacert.pem not found in main bundle")
        }
        let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15" +
            " (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        mpv_set_property_string(mpv, "user-agent", userAgent)
        mpv_set_property_string(mpv, "video-unscaled", "no")
        mpv_set_property_string(mpv, "keepaspect", "no")
    }

    nonisolated private static func applyObservedProperties(_ mpv: OpaquePointer) {
        mpv_observe_property(mpv, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 1, "video-params/w", MPV_FORMAT_INT64)
        mpv_observe_property(mpv, 2, "video-out-params", MPV_FORMAT_NODE)
    }

    nonisolated fileprivate func eventLoop(_ mpv: OpaquePointer) {
        while isRunning {
            guard let event = mpv_wait_event(mpv, -1) else { continue }
            switch event.pointee.event_id {
            case MPV_EVENT_NONE:
                break
            case MPV_EVENT_LOG_MESSAGE:
                handleLogMessage(event)
            case MPV_EVENT_FILE_LOADED:
                handleFileLoaded(mpv)
            case MPV_EVENT_PROPERTY_CHANGE:
                handlePropertyChange(event)
            case MPV_EVENT_START_FILE:
                Log.player.debug("TRANSITION START_FILE")
            case MPV_EVENT_END_FILE:
                handleEndFile(event)
            case MPV_EVENT_VIDEO_RECONFIG:
                handleVideoReconfig()
            case MPV_EVENT_AUDIO_RECONFIG:
                handleAudioReconfig()
            case MPV_EVENT_PLAYBACK_RESTART:
                handlePlaybackRestart()
            default:
                break
            }
        }
        mpvAccessQueue.sync { self._mpv = nil }
        mpv_destroy(mpv)
    }

    nonisolated private func handleLogMessage(_ event: UnsafeMutablePointer<mpv_event>) {
        if let prop = event.pointee.data?.load(as: mpv_event_log_message.self),
           let textPtr = prop.text {
            let text = String(cString: textPtr)
            let prefix = prop.prefix.map { String(cString: $0) } ?? ""
            let level = prop.level.map { String(cString: $0) } ?? ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed.range(of: "primitive restart", options: .caseInsensitive) != nil { return }
                Log.mpv.debug("[\(prefix)] [\(level)] \(trimmed)")
                if let crop = detectedCrop(from: trimmed) {
                    Task { @MainActor in self.applyDetectedCrop(crop) }
                }
            }
        }
    }

    nonisolated private func handleFileLoaded(_ mpv: OpaquePointer) {
        guard !useNativeAudio else { return }
        var pauseFlag = Int32(1)
        mpv_get_property(mpv, "pause", MPV_FORMAT_FLAG, &pauseFlag)
        if pauseFlag != 0, desiredPlaying {
            var unpause = Int32(0)
            mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &unpause)
            mpv_get_property(mpv, "pause", MPV_FORMAT_FLAG, &pauseFlag)
        }
        let actuallyPlaying = pauseFlag == 0
        let pendingVideoId = self.pendingVideoId
        Task { @MainActor [weak self] in
            guard let self else { return }
            Log.player.debug("TRANSITION FILE_LOADED videoId=\(pendingVideoId ?? "nil") playing=\(actuallyPlaying)")
            self.playState.send(actuallyPlaying ? .playing : .paused)
            NowPlaying.shared.isPlaying = actuallyPlaying
            self.currentVideoId = pendingVideoId
            self.pendingVideoId = nil
            self.assertAudioSession()
            self.setNowPlayingMetadata()
            self.applyPendingResumeIfNeeded()
            let checkId = pendingVideoId
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard self.currentVideoId == checkId else { return }
                self.updateNowPlayingArtwork()
                self.updateNowPlayingProgress()
            }
        }
    }

    nonisolated private func handlePropertyChange(_ event: UnsafeMutablePointer<mpv_event>) {
        guard !useNativeAudio else { return }
        guard let prop = event.pointee.data?.load(as: mpv_event_property.self),
              let namePtr = prop.name else { return }
        let name = String(cString: namePtr)

        if name == "duration", prop.format == MPV_FORMAT_DOUBLE {
            let newDur: Double = prop.data?.load(as: Double.self) ?? 0
            if newDur > 0 {
                Task { @MainActor in
                    NowPlaying.shared.duration = newDur
                    self.setNowPlayingMetadata()
                }
            }
        } else if name == "video-params/w", prop.format == MPV_FORMAT_INT64 {
            let width: Int64 = prop.data?.load(as: Int64.self) ?? 0
            if width > 0 {
                Task { @MainActor in
                    let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
                    guard ok else { return }
                    if self.hasPresentedVideo { self.clearVideoLayer() }
                    // Only the flip owns the mount; background prerender must
                    // never pop the UI (ready is still recorded below).
                    if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
                    self.hasPresentedVideo = true
                }
            }
        } else if name == "video-out-params", prop.format == MPV_FORMAT_NODE {
            Task { @MainActor in
                let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
                guard ok else { return }
                if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
                NowPlaying.shared.isVideoReady = true
                self.hasPresentedVideo = true
            }
        }
    }

    nonisolated private func handleVideoReconfig() {
        Task { @MainActor in
            let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
            guard ok else { return }
            if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
            NowPlaying.shared.isVideoReady = true
            self.hasPresentedVideo = true
        }
    }

    nonisolated private func handleAudioReconfig() {
        guard !useNativeAudio else { return }
        // libmpv's ao_audiounit resets AVAudioSession mode to .moviePlayback and strips
        // .longFormAudio on output init; restore music playback (.default) immediately.
        Task { @MainActor in
            self.assertAudioSession()
        }
    }

    nonisolated private func handlePlaybackRestart() {
        guard !useNativeAudio else { return }
        let flipPending = self.videoFlipAwaitingRestart
        Task { @MainActor in
            self.assertAudioSession()
            guard flipPending else { return }
            let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
            self.videoFlipAwaitingRestart = false
            guard ok else { return }
            if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
            NowPlaying.shared.isVideoReady = true
            self.hasPresentedVideo = true
        }
    }

    nonisolated private func handleEndFile(_ event: UnsafeMutablePointer<mpv_event>) {
        guard !useNativeAudio else { return }
        guard let data = event.pointee.data else { return }
        let endFile = data.load(as: mpv_event_end_file.self)
        let reason = endFile.reason
        let isEof = reason == MPV_END_FILE_REASON_EOF
        let isError = reason == MPV_END_FILE_REASON_ERROR
        let stoppedVideoId = self.currentVideoId
        Task { @MainActor [weak self] in
            guard let self else { return }
            let videoId = stoppedVideoId
            Log.player.debug(
                "TRANSITION END_FILE reason=\(reason.rawValue) isEof=\(isEof) isError=\(isError) stoppedVideoId=\(videoId ?? "nil")"
            )
            if isError, videoId != nil {
                Task { await PlaybackStateService.shared.stopTracking() }
            }
            if isEof {
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(videoId: videoId, isEof: true)
            } else if isError {
                self.currentVideoId = nil
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(videoId: videoId, isEof: false)
            } else {
                Log.player.debug("END_FILE non-EOF ignored for auto-advance")
            }
        }
    }
}

// MARK: - Video mode

extension PlayerController {
    func setVideoMode() {
        // No real video (e.g. art-track): stay in the big player, do nothing.
        guard NowPlaying.shared.hasVideo else { return }
        guard let videoId = NowPlaying.shared.videoId else { return }
        clearGaplessNext()
        if muxedActive {
            NowPlaying.shared.isVideoMode = true
            NowPlaying.shared.isVideoReady = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard NowPlaying.shared.videoId == videoId,
                      NowPlaying.shared.isVideoMode else { return }
                guard self.videoLayerDrifted() else { return }
                NowPlaying.shared.isVideoReady = false
                self.setVideoTrack()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard NowPlaying.shared.videoId == videoId,
                      NowPlaying.shared.isVideoMode,
                      !NowPlaying.shared.isVideoReady else { return }
                NowPlaying.shared.isVideoReady = true
            }
            return
        }
        guard !videoModeSwitchInFlight else { return }
        videoModeSwitchInFlight = true
        NowPlaying.shared.isVideoMode = true
        NowPlaying.shared.isVideoReady = false
        Task {
            defer { videoModeSwitchInFlight = false }
            if loadedVideoOnlyURL != nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard NowPlaying.shared.videoId == videoId else { return }
            }
            do {
                guard await ensureVideoAttached(videoId: videoId) else {
                    throw StreamError.noSuitableFormat
                }
                guard NowPlaying.shared.videoId == videoId, NowPlaying.shared.isVideoMode else { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard NowPlaying.shared.videoId == videoId, NowPlaying.shared.isVideoMode else { return }
                Log.player.debug("TRANSITION video flipped videoId=\(videoId)")
                NowPlaying.shared.isVideoReady = true
                return
            } catch {
                Log.player.debug("video attach failed, falling back to EDL replace: \(error)")
            }
            do {
                videoFlipAwaitingRestart = false
                let resumeAt = currentTime
                let url: String
                if let loaded = loadedMuxedURL {
                    url = loaded
                } else {
                    url = try await PlaybackManager.shared.resolveMuxedURL(videoId: videoId)
                    guard NowPlaying.shared.videoId == videoId else { return }
                    loadedMuxedURL = url
                }
                guard NowPlaying.shared.videoId == videoId else { return }
                audioEngine.stop()
                useNativeAudio = false
                guard await ensureMpvReady() else {
                    throw StreamError.noSuitableFormat
                }
                setVideoTrack()
                Log.player.debug("TRANSITION entering video mode videoId=\(videoId) url=\(url.prefix(80))")
                muxedVideoId = videoId
                pendingVideoId = videoId
                loadFileReplacing(url, startAt: resumeAt)
                muxedActive = true
            } catch {
                Log.player.error("setVideoMode failed: \(error)")
                NowPlaying.shared.isVideoMode = false
                NowPlaying.shared.isVideoReady = false
            }
        }
    }

    func ensureVideoAttached(videoId: String) async -> Bool {
        if useNativeAudio { return false }
        if muxedActive, muxedVideoId == videoId { return true }
        if let task = videoAttachTask, videoAttachTaskId == videoId {
            return await task.value
        }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await self.attachVideoTrack(videoId: videoId)
        }
        videoAttachTask = task
        videoAttachTaskId = videoId
        let result = await task.value
        if videoAttachTaskId == videoId {
            videoAttachTask = nil
            videoAttachTaskId = nil
        }
        return result
    }

    private func attachVideoTrack(videoId: String) async -> Bool {
        do {
            // Already initialized at the right size by preload? Don't churn.
            if voWarmedVideoId != videoId || videoLayerDrifted() {
                setVideoTrack()
            }
            let videoURL: String
            if let preloaded = loadedVideoOnlyURL {
                videoURL = preloaded
            } else {
                videoURL = try await PlaybackManager.shared.resolveVideoOnlyURL(videoId: videoId)
                guard NowPlaying.shared.videoId == videoId else { return false }
                loadedVideoOnlyURL = videoURL
            }
            guard NowPlaying.shared.videoId == videoId else { return false }
            let addResult = withMpv { mpv in
                ["video-add", videoURL, "select"].withUnsafeCArg { mpv_command(mpv, $0) }
            } ?? -1
            guard addResult == 0 else { throw StreamError.noSuitableFormat }
            guard await waitForVideoTrack(videoId: videoId) else { throw StreamError.noSuitableFormat }
            guard NowPlaying.shared.videoId == videoId else { return false }
            muxedVideoId = videoId
            muxedActive = true
            voInitDrawableSize = videoLayer.drawableSize
            // video-add starts at 0 while audio is live — seek both to now.
            let syncAt = currentTime
            videoFlipAwaitingRestart = true
            let seekResult = withMpv { mpv in
                ["seek", String(syncAt), "absolute"].withUnsafeCArg { mpv_command(mpv, $0) }
            } ?? -1
            guard seekResult == 0 else {
                videoFlipAwaitingRestart = false
                throw StreamError.noSuitableFormat
            }
            _ = await waitForFlipRestart(videoId: videoId)
            guard NowPlaying.shared.videoId == videoId else { return false }
            videoFlipAwaitingRestart = false
            return true
        } catch {
            videoFlipAwaitingRestart = false
            Log.player.debug("video attach failed videoId=\(videoId): \(error)")
            return false
        }
    }

    private func waitForVideoTrack(videoId: String) async -> Bool {
        for _ in 0..<60 {
            guard NowPlaying.shared.videoId == videoId else { return false }
            let width: Int64 = withMpv { mpv in
                var w = Int64(0)
                mpv_get_property(mpv, "video-params/w", MPV_FORMAT_INT64, &w)
                return w
            } ?? 0
            if width > 0 { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    private func waitForFlipRestart(videoId: String) async -> Bool {
        for _ in 0..<50 {
            guard NowPlaying.shared.videoId == videoId else { return false }
            if !videoFlipAwaitingRestart { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func preloadVideoURL() {
        guard let videoId = NowPlaying.shared.videoId else { return }
        guard !isVideoPrerendered(videoId: videoId) else { return }
        Task {
            if loadedVideoOnlyURL == nil {
                do {
                    let url = try await PlaybackManager.shared.resolveVideoOnlyURL(videoId: videoId)
                    guard NowPlaying.shared.videoId == videoId, loadedVideoOnlyURL == nil else { return }
                    loadedVideoOnlyURL = url
                } catch {
                    Log.player.error("Video preload failed: \(error)")
                    return
                }
            }
        }
    }

    private func isVideoPrerendered(videoId: String) -> Bool {
        loadedVideoOnlyURL != nil && voWarmedVideoId == videoId
            && muxedActive && muxedVideoId == videoId
    }

    func handleVideoStreamFailure() {
        guard muxedActive || videoModeSwitchInFlight else { return }
        loadedMuxedURL = nil
        loadedVideoOnlyURL = nil
        voWarmedVideoId = nil
        muxedActive = false
        muxedVideoId = nil
        videoModeSwitchInFlight = false
        videoFlipAwaitingRestart = false
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
    }

    private func setVideoTrack() {
        lastDetectedCrop = nil
        detectedCropRepeatCount = 0
        if videoLayer.superlayer == nil {
            presizeVideoLayerForExpectedFrame()
        }
        voInitDrawableSize = videoLayer.drawableSize
        let wid: Int64 = unsafeBitCast(videoLayer, to: Int64.self)
        withMpv { mpv in
            mpv_set_property_string(mpv, "vo", "null")
            mpv_set_property_string(mpv, "vo", "gpu-next")
            mpv_set_property_string(mpv, "gpu-api", "vulkan")
            mpv_set_property_string(mpv, "gpu-context", "moltenvk")
            var widCopy = wid
            mpv_set_property(mpv, "wid", MPV_FORMAT_INT64, &widCopy)
            mpv_set_property_string(mpv, "vid", "auto")
        }
        setVideoCrop(.none)
    }

    private func presizeVideoLayerForExpectedFrame() {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return }
        let width = window.bounds.width - 64
        guard width > 0 else { return }
        let height = width * 9 / 16
        let scale = window.screen.nativeScale > 0 ? window.screen.nativeScale : 3
        videoLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        videoLayer.contentsScale = scale
        videoLayer.drawableSize = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }

    func videoLayerDrifted() -> Bool {
        let baseline = voInitDrawableSize
        guard baseline.width > 0, baseline.height > 0 else { return false }
        let current = videoLayer.drawableSize
        return abs(current.width - baseline.width) > 2 || abs(current.height - baseline.height) > 2
    }

    func refreshVideoGeometryIfNeeded() {
        guard muxedActive || hasPresentedVideo else { return }
        guard videoLayerDrifted() else { return }
        guard Date().timeIntervalSince(lastGeometryRefreshAt) > 0.5 else { return }
        lastGeometryRefreshAt = Date()
        Log.player.debug("TRANSITION video VO restart for geometry")
        setVideoTrack()
    }

    nonisolated private func detectedCrop(from log: String) -> DetectedCrop? {
        guard let marker = log.range(of: "crop=") else { return nil }
        let values = log[marker.upperBound...]
            .split(whereSeparator: { $0 == Character(":") || $0 == Character(" ") || $0 == Character("\n") })
            .prefix(4)
            .compactMap { Int($0) }
        guard values.count == 4 else { return nil }
        return DetectedCrop(width: values[0], height: values[1], x: values[2], y: values[3])
    }

    private func applyDetectedCrop(_ crop: DetectedCrop) {
        guard crop.width > 0, crop.height > 0 else { return }
        let signature = "\(crop.width)x\(crop.height)+\(crop.x)+\(crop.y)"
        if lastDetectedCrop == signature {
            detectedCropRepeatCount += 1
        } else {
            lastDetectedCrop = signature
            detectedCropRepeatCount = 1
        }
        guard detectedCropRepeatCount >= 2 else { return }
        _ = withMpv { mpv in
            mpv_set_property_string(mpv, "video-crop", signature)
        }
    }

    enum VideoCropMode { case none, square }

    private struct VideoDims: Sendable {
        var width: Int64
        var height: Int64
        var hasVid: Bool
    }

    private func setVideoCrop(_ mode: VideoCropMode) {
        switch mode {
        case .none:
            _ = withMpv { mpv in
                mpv_set_property_string(mpv, "video-crop", "")
            }
        case .square:
            let dims: VideoDims = withMpv { mpv in
                var w = Int64(0), h = Int64(0)
                mpv_get_property(mpv, "video-params/w", MPV_FORMAT_INT64, &w)
                mpv_get_property(mpv, "video-params/h", MPV_FORMAT_INT64, &h)
                var vid: UnsafeMutablePointer<CChar>?
                defer { if let vid { mpv_free(vid) } }
                let hasVid = mpv_get_property(mpv, "vid", MPV_FORMAT_STRING, &vid) == 0
                    && vid.map { String(cString: $0) != "no" } ?? false
                return VideoDims(width: w, height: h, hasVid: hasVid)
            } ?? VideoDims(width: 0, height: 0, hasVid: false)
            if dims.width > 0, dims.height > 0 {
                let side = min(dims.width, dims.height)
                _ = withMpv { mpv in
                    mpv_set_property_string(mpv, "video-crop", "\(side)x\(side)")
                }
            } else if dims.hasVid {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    self.setVideoCrop(.square)
                }
            }
        }
    }

    private func loadFileReplacing(_ url: String, startAt: TimeInterval = 0) {
        pendingResumeAt = startAt
        Log.player.debug("TRANSITION loadFileReplacing startAt=\(startAt) url=\(url.prefix(80))")
        withMpv { mpv in
            let args = ["loadfile", url, "replace"]
            _ = args.withUnsafeCArg { mpv_command(mpv, $0) }
        }
    }
}

// MARK: - Audio session / interruption handling

extension PlayerController {
    func assertAudioSession() {
        idleAudioDeactivationTask?.cancel()
        idleAudioDeactivationTask = nil
        let session = AVAudioSession.sharedInstance()
        do {
            if session.preferredSampleRate != 48_000 {
                try? session.setPreferredSampleRate(48_000)
            }
            #if os(iOS) && !targetEnvironment(macCatalyst)
            if session.maximumOutputNumberOfChannels >= 2 && session.preferredOutputNumberOfChannels != 2 {
                try? session.setPreferredOutputNumberOfChannels(2)
            }
            #endif
            if session.category != .playback
                || session.mode != .default
                || session.routeSharingPolicy != .longFormAudio {
                let prevMode = session.mode.rawValue
                do {
                    try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                    let port = session.currentRoute.outputs.first?.portType.rawValue ?? "none"
                    Log.player.debug(
                        "AudioSession asserted: category=.playback mode=.default policy=.longFormAudio " +
                        "(was mode=\(prevMode)) port=\(port) ch=\(session.outputNumberOfChannels)/\(session.maximumOutputNumberOfChannels) sr=\(Int(session.sampleRate))"
                    )
                } catch {
                    // Route-sharing policy changes can fail while RemoteIO is actively running;
                    // still force mode=.default so iOS does not stay in moviePlayback tuning.
                    if session.category != .playback {
                        try session.setCategory(.playback, mode: .default)
                    } else if session.mode != .default {
                        try session.setMode(.default)
                        Log.player.debug("AudioSession fallback mode=.default asserted (was mode=\(prevMode))")
                    } else {
                        Log.player.debug("AudioSession policy update skipped while active: \(error.localizedDescription)")
                    }
                }
            }
            try session.setActive(true)
        } catch {
            Log.player.error("Failed to assert audio session: \(error)")
        }
    }

    func deactivateAudioSessionIfIdle() {
        guard !desiredPlaying,
              playState.value != .playing,
              !PodcastPlayerController.shared.isPlaying else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func scheduleIdleAudioDeactivation(delaySeconds: Double = 30) {
        idleAudioDeactivationTask?.cancel()
        guard !desiredPlaying,
              playState.value != .playing,
              !PodcastPlayerController.shared.isPlaying else { return }
        idleAudioDeactivationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self, !Task.isCancelled else { return }
            self.deactivateAudioSessionIfIdle()
        }
    }

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        switch type {
        case .began:
            Log.player.info("AUDIO_INTERRUPTION began")
            let wasPlaying = playState.value == .playing
            wasPlayingBeforeInterruption = wasPlaying
            if wasPlaying {
                Task { @MainActor in
                    self.setPaused(true)
                }
            }
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            Log.player.info("AUDIO_INTERRUPTION ended (shouldResume=\(shouldResume))")
            Task { @MainActor in
                guard shouldResume, !PodcastPlayerController.shared.isActiveAudioSession else { return }
                self.assertAudioSession()
                if self.playState.value != .playing {
                    self.setPaused(false)
                }
            }
        @unknown default:
            break
        }
    }

    private func observeAudioSessionReset() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }

    @objc private func handleAudioSessionReset() {
        Log.player.notice("AUDIO_SESSION reset")
        Task { @MainActor in
            self.assertAudioSession()
            self.setNowPlayingMetadata()
            if self.desiredPlaying, self.playState.value != .playing {
                self.setPaused(false)
            }
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }

        Log.player.info("ROUTE_CHANGE reason=\(reason.rawValue)")
        if reason == .oldDeviceUnavailable, playState.value == .playing {
            Task { @MainActor in togglePlayPause() }
        }
        if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable || reason == .override {
            Task { @MainActor in
                let session = AVAudioSession.sharedInstance()
                let port = session.currentRoute.outputs.first?.portType.rawValue ?? "none"
                Log.player.info(
                    "ROUTE_CHANGE_DETAIL reason=\(reason.rawValue) port=\(port) " +
                    "ch=\(session.outputNumberOfChannels)/\(session.maximumOutputNumberOfChannels) " +
                    "sr=\(Int(session.sampleRate)) mode=\(session.mode.rawValue)"
                )
                if self.desiredPlaying || self.playState.value == .playing {
                    self.assertAudioSession()
                }
                if self.useNativeAudio {
                    self.audioEngine.logRouteDiagnostics(context: "routeChange")
                }
                let targetRate = Self.preferredOutputSampleRate()
                self.withMpv { mpv in
                    mpv_set_property_string(mpv, "audio-samplerate", "\(targetRate)")
                }
                let settings = SettingsStore.shared
                if settings.equalizerPerOutputEnabled {
                    settings.applyEqualizerProfileIfNeeded(for: AudioOutputRoute.current())
                    self.applyPlaybackSettings()
                }
            }
        }
    }
}

// MARK: - Now Playing info / lock-screen

extension PlayerController {
    func setNowPlayingMetadata() {
        if desiredPlaying || playState.value == .playing || NowPlaying.shared.isPlaying {
            assertAudioSession()
        }
        let np = NowPlaying.shared
        nowPlayingInfo.removeAll()

        let liveDur: Double
        if useNativeAudio {
            liveDur = audioEngine.duration
        } else {
            liveDur = withMpv { mpv in
                var val = Double(0)
                mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &val)
                return val
            } ?? 0
        }
        let duration = liveDur > 0 ? liveDur : np.duration
        if duration > 0 { np.duration = duration }

        let livePos: Double
        if useNativeAudio {
            livePos = audioEngine.currentTime
        } else {
            livePos = withMpv { mpv in
                var val = Double(0)
                mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &val)
                return val
            } ?? 0
        }
        let elapsed = livePos > 0 ? livePos : np.currentTime

        nowPlayingInfo[MPMediaItemPropertyTitle] = np.title
        nowPlayingInfo[MPMediaItemPropertyArtist] = np.artist
        nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = np.albumTitle
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = Double(np.isPlaying ? 1.0 : 0.0)
        nowPlayingInfo[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        nowPlayingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        if duration > 0 { nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration }
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        if np.queueSongs.count > 1 {
            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
        } else {
            nowPlayingInfo.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackQueueIndex)
            nowPlayingInfo.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackQueueCount)
        }
        if let image = np.thumbnailUIImage {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            let squareImage = LockScreenAnimatedArtwork.squareArtwork(
                from: image,
                trackID: np.videoId,
                thumbnailVersion: np.thumbnailVersion
            )
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: squareImage.size) { _ in squareImage }
            if let vid = np.videoId, !vid.isEmpty {
                LockScreenAnimatedArtwork.apply(
                    to: &nowPlayingInfo,
                    trackID: vid,
                    thumbnailVersion: np.thumbnailVersion,
                    image: image
                )
            }
            #else
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            #endif
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
        WidgetBridge.shared.syncPlayback(from: np)
        Log.player.info(
            "NOW_PLAYING_PUBLISH title='\(np.title)' artist='\(np.artist)' " +
            "duration=\(duration) rate=\(nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] ?? 0) " +
            "artwork=\(np.thumbnailUIImage != nil) keys=\(nowPlayingInfo.keys.count)"
        )
    }

    func updateNowPlayingArtwork() {
        let np = NowPlaying.shared
        if let image = np.thumbnailUIImage {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            let squareImage = LockScreenAnimatedArtwork.squareArtwork(
                from: image,
                trackID: np.videoId,
                thumbnailVersion: np.thumbnailVersion
            )
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: squareImage.size) { _ in squareImage }
            if let vid = np.videoId, !vid.isEmpty {
                LockScreenAnimatedArtwork.apply(
                    to: &nowPlayingInfo,
                    trackID: vid,
                    thumbnailVersion: np.thumbnailVersion,
                    image: image
                )
            }
            #else
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            #endif
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
        WidgetBridge.shared.syncPlayback(from: np)
    }

    func updateNowPlayingProgress() {
        let np = NowPlaying.shared
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused

        let rawProps: (dur: Double, pos: Double)?
        if useNativeAudio {
            rawProps = (audioEngine.duration > 0 ? audioEngine.duration : np.duration, audioEngine.currentTime)
        } else {
            rawProps = withMpv { mpv in
                var dur = Double(0)
                mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &dur)
                var pos = Double(0)
                mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &pos)
                return (dur, pos)
            }
        }
        guard var props = rawProps, props.dur > 0 else { return }

        if let seek = pendingSeek {
            if abs(props.pos - seek.target) > 1, Date() < seek.deadline {
                props.pos = seek.target
            } else {
                pendingSeek = nil
            }
        }

        var info = nowPlayingInfo
        info[MPMediaItemPropertyPlaybackDuration] = props.dur
        np.duration = props.dur
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = props.pos
        np.currentTime = props.pos
        info[MPNowPlayingInfoPropertyPlaybackRate] = Double(np.isPlaying ? 1.0 : 0.0)
        if np.queueSongs.count > 1 {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
        } else {
            info.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackQueueIndex)
            info.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackQueueCount)
        }
        nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
    }
}

// MARK: - Remote commands

extension PlayerController {
    nonisolated static func registerRemoteControlSupport() {
        MainActor.assumeIsolated {
            UIApplication.shared.beginReceivingRemoteControlEvents()
            #if canImport(UIKit)
            UIWindow.appearance().tintColor = .label
            UIView.appearance().tintColor = .label
            #endif
            _ = PlayerController.shared
            PlayerController.shared.setupRemoteCommands()
            Log.player.info("REMOTE_COMMANDS registerRemoteControlSupport completed")
        }
    }

    func releaseRemoteCommands() {
        guard isRemoteCommandsConfigured else { return }
        isRemoteCommandsConfigured = false
        let center = MPRemoteCommandCenter.shared()
        for target in remoteCommandTargets {
            center.playCommand.removeTarget(target)
            center.pauseCommand.removeTarget(target)
            center.togglePlayPauseCommand.removeTarget(target)
            center.nextTrackCommand.removeTarget(target)
            center.previousTrackCommand.removeTarget(target)
            center.changePlaybackPositionCommand.removeTarget(target)
        }
        remoteCommandTargets.removeAll()
    }

    fileprivate func setupRemoteCommands() {
        guard !isRemoteCommandsConfigured else { return }
        isRemoteCommandsConfigured = true

        let center = MPRemoteCommandCenter.shared()

        // Explicitly disable stopCommand so iOS never substitutes stop for pause
        center.stopCommand.isEnabled = false

        // Clean up previous tokens safely without blanket removeTarget(nil),
        // which corrupts MediaPlayer internal target tracking.
        for target in remoteCommandTargets {
            center.playCommand.removeTarget(target)
            center.pauseCommand.removeTarget(target)
            center.togglePlayPauseCommand.removeTarget(target)
            center.nextTrackCommand.removeTarget(target)
            center.previousTrackCommand.removeTarget(target)
            center.changePlaybackPositionCommand.removeTarget(target)
        }
        remoteCommandTargets.removeAll()

        // Play, Pause & Toggle: all explicit commands enabled for full system compatibility
        // (Dynamic Island unified button, Lock Screen, AirPods, and CarPlay).
        center.playCommand.isEnabled = true
        let playToken = center.playCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND play fired")
            Task { @MainActor [weak self] in
                if SyncPlayManager.shared.handleUserSetPaused(false) { return }
                self?.setPaused(false)
            }
            return .success
        }
        remoteCommandTargets.append(playToken)

        center.pauseCommand.isEnabled = true
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND pause fired")
            Task { @MainActor [weak self] in
                if SyncPlayManager.shared.handleUserSetPaused(true) { return }
                self?.setPaused(true)
            }
            return .success
        }
        remoteCommandTargets.append(pauseToken)

        center.togglePlayPauseCommand.isEnabled = true
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND togglePlayPause fired")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.togglePlayPause()
            }
            return .success
        }
        remoteCommandTargets.append(toggleToken)

        center.nextTrackCommand.isEnabled = true
        let nextToken = center.nextTrackCommand.addTarget { _ in
            Log.player.info("REMOTE_COMMAND next fired")
            Task { @MainActor in NowPlaying.shared.playNext() }
            return .success
        }
        remoteCommandTargets.append(nextToken)

        center.previousTrackCommand.isEnabled = true
        let prevToken = center.previousTrackCommand.addTarget { _ in
            Log.player.info("REMOTE_COMMAND previous fired")
            Task { @MainActor in NowPlaying.shared.playPrevious() }
            return .success
        }
        remoteCommandTargets.append(prevToken)

        center.changePlaybackPositionCommand.isEnabled = true
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Log.player.info("REMOTE_COMMAND seek fired to=\(position)")
            Task { @MainActor [weak self] in
                self?.seek(to: position)
                self?.updateNowPlayingProgress()
            }
            return .success
        }
        remoteCommandTargets.append(seekToken)
    }

    private func observeAppLifecycle() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                NowPlaying.shared.setAppBackgrounded(true)
                guard self.desiredPlaying || self.playState.value == .playing else {
                    self.scheduleIdleAudioDeactivation()
                    return
                }
                // Keep the audio session alive while the screen is locked so
                // auto-advance can keep playing without user interaction.
                self.assertAudioSession()
                self.setNowPlayingMetadata()
                self.updateNowPlayingProgress()
                for delaySeconds in [0.6, 3] as [Double] {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                        guard let self,
                              UIApplication.shared.applicationState != .active,
                              self.desiredPlaying || self.playState.value == .playing else { return }
                        self.setNowPlayingMetadata()
                        self.updateNowPlayingProgress()
                    }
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
                NowPlaying.shared.setAppBackgrounded(false)
                self.idleAudioDeactivationTask?.cancel()
                self.idleAudioDeactivationTask = nil
                if self.desiredPlaying || self.playState.value == .playing {
                    self.assertAudioSession()
                    self.updateNowPlayingProgress()
                }
            }
        }
    }
}

extension Array where Element == String {
    func withUnsafeCArg<T>(_ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> T) -> T {
        let cstrings = map { strdup($0) }
        defer { cstrings.forEach { free($0) } }
        var ptrs = cstrings.map { UnsafePointer($0) } + [nil]
        return ptrs.withUnsafeMutableBufferPointer { buf in
            body(buf.baseAddress)
        }
    }
}
