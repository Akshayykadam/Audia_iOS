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

        if let cached = await StreamCache.shared.get(videoId: videoId) {
            let queueSong = await queueSong(for: videoId)
            await PlayerController.shared.play(
                url: cached.streamUrl,
                title: cached.title,
                artist: cached.author,
                videoId: videoId,
                duration: cached.duration.flatMap { $0 > 0 ? TimeInterval($0) : nil },
                artists: queueSong?.artists ?? [],
                loudnessDb: cached.loudnessDb,
                thumbnailUrl: queueSong?.thumbnailUrl
            )
            await publishVideoAvailability(result: cached, videoId: videoId, rowType: queueSong?.musicVideoType)
            return cached
        }

        if let existing = inflightResolutions[videoId] {
            let result = try await existing.value
            await playNetworkResult(result, videoId: videoId)
            return result
        }

        let task = Task { [self] in
            try await resolveAndPlayFromNetwork(videoId: videoId)
        }
        inflightResolutions[videoId] = task
        defer { clearInflight(key: videoId) }
        return try await task.value
    }

    func retryPlayback(videoId: String, failedURL: String) async throws {
        _ = try await resolveAndPlayFromNetwork(videoId: videoId, rejectedURL: failedURL)
    }

    private func resolveAndPlayFromNetwork(videoId: String, rejectedURL: String? = nil) async throws -> PlaybackResult {
        var chain = await preferredChain(forDownload: false)
        if let rejectedURL, let cached = await StreamCache.shared.get(videoId: videoId),
           cached.streamUrl == rejectedURL {
            await StreamCache.shared.remove(videoId: videoId)
            let failedClients = chain.filter { $0.client.clientName == cached.clientName }
            chain.removeAll { $0.client.clientName == cached.clientName }
            chain.append(contentsOf: failedClients)
        }
        let result = try await AudiaStreamResolver.resolveFirstValid(
            videoId: videoId,
            chain: chain,
            audioQuality: SettingsStore.shared.audioQuality,
            downloadQuality: SettingsStore.shared.downloadQuality,
            forDownload: false,
            useCache: rejectedURL == nil,
            rejectedURL: rejectedURL,
            using: InnerTubeClient.audiaShared,
            providers: .audiaLive
        )
        await playNetworkResult(result, videoId: videoId)
        return result
    }

    @MainActor
    private func playNetworkResult(_ result: PlaybackResult, videoId: String) async {
        guard NowPlaying.shared.videoId == videoId else { return }
        let queueSong = NowPlaying.shared.queueSongs.first { $0.videoId == videoId }
        await PlayerController.shared.play(
            url: result.streamUrl,
            title: result.title,
            artist: result.author,
            videoId: videoId,
            duration: result.duration.flatMap { $0 > 0 ? TimeInterval($0) : nil },
            artists: queueSong?.artists ?? [],
            loudnessDb: result.loudnessDb,
            thumbnailUrl: queueSong?.thumbnailUrl
        )
        await publishVideoAvailability(result: result, videoId: videoId, rowType: queueSong?.musicVideoType)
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

        if let cached = await StreamCache.shared.get(videoId: videoId) {
            return cached
        }

        if let existing = inflightResolutions[videoId] {
            return try await existing.value
        }

        let task = Task { [self] in
            try await resolveFromNetwork(videoId: videoId, preferredFormat: preferredFormat, forDownload: false)
        }
        inflightResolutions[videoId] = task
        defer { clearInflight(key: videoId) }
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
    private func preferredChain(forDownload: Bool) async -> [FallbackClient] {
        let base = forDownload ? ClientFallbackChain.forDownload : ClientFallbackChain.preferred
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
