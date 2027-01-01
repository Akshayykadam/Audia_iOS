//
//  PlaybackManager.swift
//  Audia
//

import Foundation

/// Resolves streams and hands off to PlayerController, trying the client fallback chain.
actor PlaybackManager {
    static let shared = PlaybackManager()

    private var inflightResolutions: [String: Task<PlaybackResult, Error>] = [:]

    private init() {}

    /// Resolve a video and start playback. Returns the result used, or throws.
    @discardableResult
    func resolveAndPlay(videoId: String) async throws -> PlaybackResult {
        do {
            return try await startPlayback(videoId: videoId)
        } catch {
            await MainActor.run {
                guard NowPlaying.shared.videoId == videoId else { return }
                NowPlaying.shared.isPlaying = false
            }
            throw error
        }
    }

    private func startPlayback(videoId: String) async throws -> PlaybackResult {
        if let localPath = await DownloadManager.shared.localURL(for: videoId) {
            let song = await MainActor.run { NowPlaying.shared.queueSongs.first { $0.videoId == videoId } }
            let artists = song?.artists ?? []
            let format = try? await DatabaseService.shared.fetchOne(FormatEntity.self, key: videoId)
            let loudnessDb = format?.loudnessDb
            await PlayerController.shared.play(
                url: localPath.absoluteString,
                title: song?.title,
                artist: song?.artists.map(\.name).joined(separator: ", "),
                videoId: videoId,
                duration: song.map { TimeInterval($0.duration) },
                artists: artists,
                loudnessDb: loudnessDb,
                thumbnailUrl: song?.thumbnailUrl
            )
            await MainActor.run {
                NowPlaying.shared.updateVideoAvailability()
            }
            return PlaybackResult(
                streamUrl: localPath.absoluteString,
                itag: format?.itag ?? 0,
                mimeType: format?.mimeType ?? (localPath.pathExtension.lowercased() == "m4a" ? "audio/mp4" : "audio/webm"),
                bitrate: format?.bitrate ?? 0,
                audioQuality: "local",
                videoId: videoId,
                title: song?.title,
                author: song?.artists.map(\.name).joined(separator: ", "),
                duration: song?.duration,
                expiresInSeconds: Int.max,
                clientName: "local",
                musicVideoType: nil,
                hasVideoContent: false,
                muxedStreamUrl: nil,
                loudnessDb: loudnessDb
            )
        }

        let (streamVideoId, counterpart) = await effectiveAudioTarget(for: videoId)

        if let cached = await StreamCache.shared.get(videoId: streamVideoId) {
            await playNetworkResult(cached, queueVideoId: videoId, counterpart: counterpart)
            return cached
        }

        if let existing = inflightResolutions[streamVideoId] {
            let result = try await existing.value
            await playNetworkResult(result, queueVideoId: videoId, counterpart: counterpart)
            return result
        }

        let task = Task { [self] in
            try await resolveAndPlayFromNetwork(
                streamVideoId: streamVideoId,
                queueVideoId: videoId,
                counterpart: counterpart
            )
        }
        inflightResolutions[streamVideoId] = task
        defer { clearInflight(key: streamVideoId) }
        return try await task.value
    }

    func retryPlayback(videoId: String, failedURL: String) async throws {
        let (streamVideoId, counterpart) = await effectiveAudioTarget(for: videoId)
        _ = try await resolveAndPlayFromNetwork(
            streamVideoId: streamVideoId,
            queueVideoId: videoId,
            counterpart: counterpart,
            rejectedURL: failedURL
        )
    }

    private func resolveAndPlayFromNetwork(
        streamVideoId: String,
        queueVideoId: String,
        counterpart: SongItem?,
        rejectedURL: String? = nil
    ) async throws -> PlaybackResult {
        var chain = await preferredChain(forDownload: false)
        if let rejectedURL, let cached = await StreamCache.shared.get(videoId: streamVideoId),
           cached.streamUrl == rejectedURL {
            await StreamCache.shared.remove(videoId: streamVideoId)
            let failedClients = chain.filter { $0.client.clientName == cached.clientName }
            chain.removeAll { $0.client.clientName == cached.clientName }
            chain.append(contentsOf: failedClients)
        }
        let result = try await AudiaStreamResolver.resolveFirstValid(
            videoId: streamVideoId,
            chain: chain,
            audioQuality: SettingsStore.shared.audioQuality,
            downloadQuality: SettingsStore.shared.downloadQuality,
            forDownload: false,
            useCache: rejectedURL == nil,
            rejectedURL: rejectedURL,
            using: InnerTubeClient.audiaShared,
            providers: .audiaLive
        )
        await playNetworkResult(result, queueVideoId: queueVideoId, counterpart: counterpart)
        return result
    }

    @MainActor
    private func playNetworkResult(_ result: PlaybackResult, queueVideoId: String, counterpart: SongItem? = nil) async {
        guard NowPlaying.shared.videoId == queueVideoId else { return }
        let queueSong = NowPlaying.shared.queueSongs.first { $0.videoId == queueVideoId }
        let effectiveTitle = counterpart?.title ?? result.title
        let effectiveArtist = counterpart.map { $0.artists.map(\.name).joined(separator: ", ") } ?? result.author
        let effectiveArtists = counterpart?.artists ?? queueSong?.artists ?? []
        let effectiveDuration: TimeInterval? = {
            if let d = counterpart?.duration, d > 0 { return TimeInterval(d) }
            return result.duration.flatMap { $0 > 0 ? TimeInterval($0) : nil }
        }()
        let effectiveThumbnail = counterpart?.thumbnailUrl ?? queueSong?.thumbnailUrl

        if let queueSong, !queueVideoId.hasPrefix("local_") {
            Task.detached(priority: .utility) {
                await DownloadManager.shared.autoCacheIfNeeded(song: queueSong, streamUrl: result.streamUrl, mimeType: result.mimeType)
            }
        }

        await PlayerController.shared.play(
            url: result.streamUrl,
            title: effectiveTitle,
            artist: effectiveArtist,
            videoId: queueVideoId,
            duration: effectiveDuration,
            artists: effectiveArtists,
            loudnessDb: result.loudnessDb,
            thumbnailUrl: effectiveThumbnail
        )
        if let counterpart {
            NowPlaying.shared.updateVideoAvailability(
                musicVideoType: counterpart.musicVideoType ?? "MUSIC_VIDEO_TYPE_ATV",
                hasVideo: false
            )
        } else {
            await publishVideoAvailability(result: result, videoId: queueVideoId, rowType: queueSong?.musicVideoType)
        }
    }

    private func effectiveAudioTarget(for videoId: String) async -> (streamVideoId: String, counterpart: SongItem?) {
        guard let counterpart = await SongCounterparts.shared.resolveIfWanted(videoId: videoId) else {
            return (videoId, nil)
        }
        return (counterpart.videoId, counterpart)
    }

    private func clearInflight(key: String) {
        inflightResolutions.removeValue(forKey: key)
    }

    /// Queue song for resolve-time metadata (artists, artwork, video type).
    /// One MainActor hop instead of one per field, so the snapshot is
    /// consistent even if the queue changes mid-resolve.
    private func queueSong(for videoId: String) async -> SongItem? {
        await MainActor.run {
            NowPlaying.shared.queueSongs.first { $0.videoId == videoId }
        }
    }

    /// Publishes video availability for a resolve result. The row type wins
    /// (resolve responses often omit it); unknown rows fall back to an
    /// authoritative lookup inside the shared availability check.
    func publishVideoAvailability(result: PlaybackResult, videoId: String, rowType: String?) async {
        let type = result.musicVideoType ?? rowType
        let hasVideo = await VideoAvailability.shared.hasVideo(
            videoId: videoId, rowType: rowType, result: result, using: InnerTubeClient.audiaShared
        )
        await MainActor.run {
            guard NowPlaying.shared.videoId == videoId else { return }
            NowPlaying.shared.updateVideoAvailability(musicVideoType: type, hasVideo: hasVideo)
        }
    }

    /// Resolves a playable video stream URL for video mode. Prefers a muxed
    /// (audio+video) stream; when the video offers none, falls back to an EDL
    /// that combines a DASH video-only stream with a separate audio stream.
    func resolveVideoStream(videoId: String) async throws -> String {
        let chain = await preferredChain(forDownload: false)
        switch try await AudiaStreamResolver.resolveVideo(
            videoId: videoId,
            chain: chain,
            audioQuality: SettingsStore.shared.audioQuality,
            using: InnerTubeClient.audiaShared,
            providers: .audiaLive
        ) {
        case .muxed(let url):
            return url
        case .split(let videoURL, let audioURL, let duration):
            return StreamFallback.combineVideoAndAudio(
                videoURL: videoURL,
                audioURL: audioURL,
                duration: duration
            )
        case .hls(let url):
            return url
        }
    }

    /// Returns the muxed/video stream URL for video mode, preferring the cached one.
    func resolveMuxedURL(videoId: String) async throws -> String {
        if let cached = await StreamCache.shared.get(videoId: videoId),
           let muxed = cached.muxedStreamUrl {
            return muxed
        }
        return try await resolveVideoStream(videoId: videoId)
    }

    func resolveVideoOnlyURL(videoId: String) async throws -> String {
        let chain = await preferredChain(forDownload: false)
        switch try await AudiaStreamResolver.resolveVideo(
            videoId: videoId,
            chain: chain,
            audioQuality: SettingsStore.shared.audioQuality,
            using: InnerTubeClient.audiaShared,
            providers: .audiaLive
        ) {
        case .muxed(let url):
            return url
        case .split(let videoURL, _, _):
            return videoURL
        case .hls(let url):
            return url
        }
    }

    /// Stable per-launch session id for PoToken minting.
    static let sessionId: String = UUID().uuidString
    /// Resolve a video without playing. Useful for previews / testing.
    func resolve(videoId: String, preferredFormat: Format? = nil, forDownload: Bool = false) async throws -> PlaybackResult {
        if forDownload {
            // Each download has one owner so its resolver can inherit cancellation.
            return try await resolveFromNetwork(videoId: videoId, preferredFormat: preferredFormat, forDownload: true)
        }

        let streamVideoId = await effectiveAudioTarget(for: videoId).streamVideoId

        if let cached = await StreamCache.shared.get(videoId: streamVideoId) {
            return cached
        }

        if let existing = inflightResolutions[streamVideoId] {
            return try await existing.value
        }

        let task = Task { [self] in
            try await resolveFromNetwork(videoId: streamVideoId, preferredFormat: preferredFormat, forDownload: false)
        }
        inflightResolutions[streamVideoId] = task
        defer { clearInflight(key: streamVideoId) }
        return try await task.value
    }

    private func resolveFromNetwork(videoId: String, preferredFormat: Format?, forDownload: Bool) async throws -> PlaybackResult {
        let chain = await preferredChain(forDownload: forDownload)
        return try await AudiaStreamResolver.resolveFirstValid(
            videoId: videoId,
            chain: chain,
            audioQuality: SettingsStore.shared.audioQuality,
            downloadQuality: SettingsStore.shared.downloadQuality,
            preferredFormat: preferredFormat,
            forDownload: forDownload,
            useCache: !forDownload,
            using: InnerTubeClient.audiaShared,
            providers: .audiaLive
        )
    }

    /// Prioritizes authenticated clients when signed in so YouTube Music Premium
    /// accounts receive 256 kbps `AUDIO_QUALITY_HIGH` streams before guest fallbacks.
    /// Also demotes `ANDROID_VR 1.65.10` behind `1.61.48`/`1.43.32` because YouTube
    /// rejects mid-stream and open-ended reads from `1.65.10` with HTTP 403.
    private func preferredChain(forDownload: Bool) async -> [FallbackClient] {
        var base = forDownload ? ClientFallbackChain.forDownload : ClientFallbackChain.preferred
        if let vr165Index = base.firstIndex(where: { $0.client == .androidVr1_65_10 }) {
            let vr165 = base.remove(at: vr165Index)
            let insertAt = base.firstIndex(where: { $0.client == .mobile }) ?? base.endIndex
            base.insert(vr165, at: insertAt)
        }
        let auth = await InnerTubeClient.audiaShared.currentAuth()
        guard auth.sapisid != nil, !auth.cookies.isEmpty else {
            return base
        }
        let authedFirst: [FallbackClient] = [
            FallbackClient(client: .webRemix, skipValidation: true),
            FallbackClient(client: .tvHtml5, skipValidation: false)
        ]
        let authedClients = Set(authedFirst.map(\.client))
        return authedFirst + base.filter { !authedClients.contains($0.client) }
    }
}
