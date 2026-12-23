//
//  SongCounterparts.swift
//  Audia
//
//  Resolves official studio audio (`MUSIC_VIDEO_TYPE_ATV`) counterparts for
//  music videos (`OMV`/`UGC`/`isVideo == true`) shown in playlists, caching
//  mappings on disk so playlists open converted on subsequent visits and
//  playback transparently streams the studio audio track instead of a video.
//

import Foundation

actor SongCounterparts {
    static let shared = SongCounterparts()

    private static let cacheFileName = "song_counterparts.json"
    private static let maxConcurrentLookups = 3
    private static let playbackLookupTimeoutNs: UInt64 = 2_500_000_000
    /// Minimum match score required to swap a video to an audio counterpart.
    /// Higher threshold avoids ever replacing a song with the wrong recording.
    private static let minimumMatchScore = 180

    /// Persisted mapping: videoId -> official ATV studio SongItem.
    private var cache: [String: SongItem] = [:]
    /// Session-only negative cache: videoIds checked with no audio counterpart found.
    private var missedVideoIds: Set<String> = []
    /// Videos explicitly shown in playlists (playback only swaps videos remembered here).
    private var shownVideos: [String: SongItem] = [:]
    /// Coalesces simultaneous list + playback lookups for the same videoId.
    private var inflight: [String: Task<SongItem?, Never>] = [:]
    /// Concurrency limiter for InnerTube counterpart searches.
    private var activeLookups = 0
    private var lookupWaiters: [CheckedContinuation<Void, Never>] = []
    private var didLoadCache = false

    private let cacheURL: URL?

    private init() {
        let fm = FileManager.default
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = appSupport.appendingPathComponent("Audia", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            self.cacheURL = dir.appendingPathComponent(Self.cacheFileName)
        } else {
            self.cacheURL = nil
        }
    }

    // MARK: - Classification

    /// True when `song` represents a music video (OMV/UGC/Video row) rather than studio audio (ATV) or a podcast.
    nonisolated static func isVideo(_ song: SongItem) -> Bool {
        if song.isPodcastEpisode { return false }
        if song.musicVideoType == "MUSIC_VIDEO_TYPE_ATV" { return false }
        if song.musicVideoType == "MUSIC_VIDEO_TYPE_OMV" || song.musicVideoType == "MUSIC_VIDEO_TYPE_UGC" {
            return true
        }
        return song.isMusicVideo
    }

    // MARK: - Playlist Registration & Cache Access

    private func loadCacheIfNeeded() {
        guard !didLoadCache else { return }
        didLoadCache = true
        guard let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: SongItem].self, from: data) else {
            return
        }
        cache = decoded
    }

    private func persistCache() {
        guard let cacheURL else { return }
        let snapshot = cache
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: cacheURL, options: [.atomic])
        }
    }

    /// Records video items shown in a playlist so playback can swap them to studio audio if tapped.
    func remember(_ songs: [SongItem]) {
        loadCacheIfNeeded()
        for song in songs where Self.isVideo(song) {
            shownVideos[song.videoId] = song
        }
    }

    /// Synchronously returns a cached counterpart map for the given video IDs.
    func cachedMap(for songs: [SongItem]) -> [String: SongItem] {
        loadCacheIfNeeded()
        var result: [String: SongItem] = [:]
        for song in songs where Self.isVideo(song) {
            if let hit = cache[song.videoId] {
                result[song.videoId] = hit
            }
        }
        return result
    }

    /// Returns the studio audio counterpart if `videoId` came from a playlist and Audio Only Mode is active.
    /// Waits at most `playbackLookupTimeoutNs` so slow networks never stall playback.
    func resolveIfWanted(videoId: String) async -> SongItem? {
        guard SettingsStore.shared.audioOnlyMode else { return nil }
        loadCacheIfNeeded()
        guard let video = shownVideos[videoId] else { return nil }
        if let cached = cache[videoId] {
            return cached
        }
        if missedVideoIds.contains(videoId) {
            return nil
        }

        return await withTaskGroup(of: SongItem?.self) { group in
            group.addTask { [self] in
                await self.resolveCounterpart(for: video)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: Self.playbackLookupTimeoutNs)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: - Playlist Batch Resolution

    /// Resolves audio counterparts for all video items in `songs`, invoking `onUpdate` as each finishes.
    func resolvePlaylist(
        _ songs: [SongItem],
        onUpdate: @escaping @MainActor (String, SongItem) -> Void
    ) async {
        loadCacheIfNeeded()
        let videos = songs.filter(Self.isVideo)
        guard !videos.isEmpty else { return }

        remember(videos)

        var toFetch: [SongItem] = []
        for video in videos {
            if let cached = cache[video.videoId] {
                await onUpdate(video.videoId, cached)
            } else if !missedVideoIds.contains(video.videoId) {
                toFetch.append(video)
            }
        }

        guard !toFetch.isEmpty else { return }

        // Deduplicate video IDs within the playlist to avoid redundant requests.
        var seen = Set<String>()
        let uniqueVideos = toFetch.filter { seen.insert($0.videoId).inserted }

        await withTaskGroup(of: (String, SongItem?).self) { group in
            for video in uniqueVideos {
                if Task.isCancelled { break }
                group.addTask { [self] in
                    let match = await self.resolveCounterpart(for: video)
                    return (video.videoId, match)
                }
            }

            for await (videoId, match) in group {
                if Task.isCancelled { break }
                if let match {
                    await onUpdate(videoId, match)
                }
            }
        }
    }

    // MARK: - Single Lookup

    func resolveCounterpart(for video: SongItem) async -> SongItem? {
        loadCacheIfNeeded()
        guard Self.isVideo(video) else { return nil }
        if let hit = cache[video.videoId] {
            return hit
        }
        if missedVideoIds.contains(video.videoId) {
            return nil
        }
        if let existing = inflight[video.videoId] {
            return await existing.value
        }

        let task = Task<SongItem?, Never> { [self] in
            await acquireLookupSlot()
            defer { self.releaseLookupSlot() }
            return await performLookup(for: video)
        }
        inflight[video.videoId] = task
        let result = await task.value
        inflight.removeValue(forKey: video.videoId)

        if let result {
            cache[video.videoId] = result
            persistCache()
            Log.player.debug("Swapped video \(video.videoId) ('\(video.title)') -> audio \(result.videoId) ('\(result.title)')")
        } else {
            missedVideoIds.insert(video.videoId)
        }
        return result
    }

    private func performLookup(for video: SongItem) async -> SongItem? {
        let cleanTitle = TrackMatchingService.sanitizeTitle(video.title)
        let rawArtist = video.artists.map(\.name).joined(separator: ", ")
        let primaryArtist = TrackMatchingService.extractPrimaryArtist(from: rawArtist)
        guard !cleanTitle.isEmpty else { return nil }

        let query = [cleanTitle, primaryArtist].filter { !$0.isEmpty }.joined(separator: " ")
        do {
            let json = try await InnerTubeClient.audiaShared.search(
                query: query,
                params: TrackMatchingService.ytmSongsParams,
                client: .webRemix
            )
            let candidates = TrackMatchingService.extractSongCandidates(from: json, songsOnly: true)
            guard !candidates.isEmpty else { return nil }

            guard var match = TrackMatchingService.findBestCandidate(
                among: candidates,
                targetTitle: video.title,
                targetArtist: rawArtist,
                targetDuration: video.duration,
                strictAudioOnly: true,
                excludeVideoId: video.videoId,
                minimumScore: Self.minimumMatchScore,
                allowLowConfidenceFallback: false
            ) else {
                return nil
            }

            // Require duration closeness when both runtimes are known so intros/remixes don't falsely swap.
            if video.duration > 0 && match.duration > 0 && abs(match.duration - video.duration) > 35 {
                return nil
            }

            match.isVideo = false
            if match.musicVideoType == nil {
                match.musicVideoType = "MUSIC_VIDEO_TYPE_ATV"
            }
            return match
        } catch {
            Log.player.debug("SongCounterparts lookup failed for \(video.videoId): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Concurrency Limiter

    private func acquireLookupSlot() async {
        if activeLookups < Self.maxConcurrentLookups {
            activeLookups += 1
            return
        }
        await withCheckedContinuation { continuation in
            lookupWaiters.append(continuation)
        }
    }

    private func releaseLookupSlot() {
        if !lookupWaiters.isEmpty {
            let next = lookupWaiters.removeFirst()
            next.resume()
        } else {
            activeLookups = max(0, activeLookups - 1)
        }
    }
}
