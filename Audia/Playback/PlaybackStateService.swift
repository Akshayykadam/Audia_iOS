//
// PlaybackStateService.swift
// Audia
//

import Foundation
import GRDB

actor PlaybackStateService {
    nonisolated static let shared = PlaybackStateService()
    private let db = DatabaseService.shared
    private let innerTube = InnerTubeClient.audiaShared

    private let historyDurationThreshold: TimeInterval = 30
    private var currentVideoId: String?
    private var playbackStartTime: Date?
    private var isTracking = false
    private var hasRecordedPlayback = false
    private var periodicCheckTask: Task<Void, Never>?
    private var bankedPlayTimeMs: Int64 = 0

    private init() {}

    func startTracking(videoId: String) {
        currentVideoId = videoId
        playbackStartTime = Date()
        isTracking = true
        hasRecordedPlayback = false
        bankedPlayTimeMs = 0
        Log.playbackState.debug("Started tracking videoId=\(videoId)")

        periodicCheckTask?.cancel()
        periodicCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, let start = await self.playbackStartTime, await self.isTracking else { return }
                let elapsed = Date().timeIntervalSince(start)
                let current = await self.currentVideoId ?? ""
                // Bank every 5s chunk so skipped tracks still count toward Top 100.
                await self.bankPlayTime(videoId: current, elapsedMs: Int64(elapsed * 1000), minimumMs: 5_000)
                if elapsed >= self.historyDurationThreshold, !(await self.hasRecordedPlayback) {
                    await self.firePlayback(videoId: current, playTimeMs: Int64(elapsed * 1000))
                }
            }
        }
    }

    func stopTracking() async {
        periodicCheckTask?.cancel()
        periodicCheckTask = nil

        guard isTracking, let videoId = currentVideoId, let start = playbackStartTime else {
            Log.playbackState.debug("stopTracking called but no active tracking")
            reset()
            return
        }
        let elapsed = Date().timeIntervalSince(start)
        Log.playbackState.debug("Stopped tracking videoId=\(videoId) totalElapsed=\(String(format: "%.1f", elapsed))s")
        defer { reset() }

        // Bank the remainder first (down to 1s) so short plays count.
        await bankPlayTime(videoId: videoId, elapsedMs: Int64(elapsed * 1000), minimumMs: 1_000)
        if elapsed >= historyDurationThreshold, !hasRecordedPlayback {
            await firePlayback(videoId: videoId, playTimeMs: Int64(elapsed * 1000))
        } else if elapsed < historyDurationThreshold {
            Log.playbackState.debug(
                "Elapsed \(String(format: "%.1f", elapsed))s below threshold \(self.historyDurationThreshold)s — skipping history recording"
            )
        }
    }

    private func firePlayback(videoId: String, playTimeMs: Int64) async {
        hasRecordedPlayback = true
        await recordPlayback(videoId: videoId, playTimeMs: playTimeMs)
    }

    private func isPodcastEpisode(_ videoId: String) async -> Bool {
        let queueSong: SongItem? = await MainActor.run {
            NowPlaying.shared.queueSongs.first(where: { $0.videoId == videoId })
        }
        if queueSong?.isPodcastEpisode == true { return true }
        return (try? await db.read { db in
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM episode WHERE id = ?)
                        OR EXISTS(SELECT 1 FROM podcast_episode_map WHERE episode_id = ?)
                        OR EXISTS(SELECT 1 FROM song WHERE id = ? AND is_episode = 1)
                    """,
                arguments: [videoId, videoId, videoId]
            ) ?? false
        }) ?? false
    }

    @discardableResult
    private func bankPlayTime(videoId: String, elapsedMs: Int64, minimumMs: Int64) async -> Int64 {
        guard SettingsStore.shared.trackPlayHistory else { return 0 }
        let delta = elapsedMs - bankedPlayTimeMs
        guard delta >= minimumMs, delta > 0, !videoId.isEmpty else { return 0 }
        if await isPodcastEpisode(videoId) { return 0 }
        do {
            await ensureSongEntity(videoId: videoId)
            try await db.incrementTotalPlayTime(songId: videoId, playTimeMs: delta)
            bankedPlayTimeMs = elapsedMs
            return delta
        } catch {
            Log.playbackState.error("Failed to bank play time: \(error)")
            return 0
        }
    }

    /// Inserts the song row when missing (title/artwork from the queue),
    /// so banking and history never hit a missing row. No-op when present.
    private func ensureSongEntity(videoId: String) async {
        let queueSong: SongItem? = await MainActor.run {
            NowPlaying.shared.queueSongs.first(where: { $0.videoId == videoId })
        }
        do {
            try await db.write { db in
                guard try SongEntity.fetchOne(db, key: videoId) == nil else { return }
                let dbEpisode = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM episode WHERE id = ?) OR EXISTS(SELECT 1 FROM podcast_episode_map WHERE episode_id = ?)",
                    arguments: [videoId, videoId]
                ) ?? false
                let isKnownEpisode = (queueSong?.isPodcastEpisode == true) || dbEpisode
                let entity = SongEntity(
                    id: videoId,
                    title: queueSong?.title ?? videoId,
                    artistName: queueSong.flatMap { $0.artists.first?.name ?? $0.artistNamesDisplay },
                    albumName: queueSong?.album,
                    duration: queueSong?.duration ?? 0,
                    thumbnailUrl: queueSong?.thumbnailUrl ?? ArtworkURLs.fallback(for: videoId),
                    liked: false,
                    totalPlayTime: 0,
                    inLibrary: nil,
                    libraryAddToken: "",
                    libraryRemoveToken: "",
                    isEpisode: isKnownEpisode,
                    isUploaded: false,
                    isVideo: false,
                    createDate: Date(),
                    modifyDate: Date()
                )
                try entity.insert(db, onConflict: .ignore)
                Log.playbackState.debug("Ensured SongEntity for \(videoId)")
            }
        } catch {
            Log.playbackState.error("Failed to ensure song entity: \(error)")
        }
    }

    private func recordPlayback(videoId: String, playTimeMs: Int64) async {
        guard SettingsStore.shared.trackPlayHistory else {
            Log.playbackState.debug("Play history tracking disabled — skipping recording")
            return
        }
        if await isPodcastEpisode(videoId) {
            Log.playbackState.debug("Skipping music history/play_count for podcast episode \(videoId)")
            return
        }
        Log.playbackState.debug("Recording playback videoId=\(videoId) playTimeMs=\(playTimeMs)")
        await ensureSongEntity(videoId: videoId)
        do {
            try await db.write { db in
                var event = Event(id: nil, songId: videoId, timestamp: Date(), playTime: playTimeMs)
                event = try event.inserted(db, onConflict: .ignore)
                Log.playbackState.debug("Local event recorded id=\(event.id ?? 0)")
            }

            let now = Date()
            let calendar = Calendar.current
            try await db.incrementPlayCount(songId: videoId, year: calendar.component(.year, from: now), month: calendar.component(.month, from: now))
            Log.playbackState.debug("Play count incremented")

            let banked = await bankPlayTime(videoId: videoId, elapsedMs: playTimeMs, minimumMs: 0)
            if banked > 0 {
                Log.playbackState.debug("Total play time incremented (+\(banked)ms)")
            }

            let trackingUrl = await getCachedTrackingUrl(videoId: videoId)
            if let trackingUrl {
                Log.playbackState.debug("Sending playback to YTM for tracking")
                Task {
                    do {
                        try await InnerTubeClient.audiaShared.registerPlayback(trackingUrl: trackingUrl)
                    } catch {
                        Log.playbackState.error("YTM playback registration failed: \(error)")
                    }
                }
            } else {
                Log.playbackState.debug("No cached tracking URL for videoId=\(videoId) — skipping YTM registration")
            }
        } catch {
            Log.playbackState.error("Failed to record playback: \(error)")
        }
    }

    private func getCachedTrackingUrl(videoId: String) async -> String? {
        if let format = try? await db.fetchOne(FormatEntity.self, key: videoId),
           let url = format.playbackUrl {
            return url
        }
        return nil
    }

    private func reset() {
        currentVideoId = nil
        playbackStartTime = nil
        isTracking = false
        bankedPlayTimeMs = 0
    }
}
