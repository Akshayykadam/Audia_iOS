//
// DatabaseService.swift
// Audia
//

import Combine
import Foundation
import GRDB

actor DatabaseService {
    nonisolated static let shared = DatabaseService()

    let dbPool: DatabasePool

    init() {
        var pool: DatabasePool?
        do {
            #if targetEnvironment(macCatalyst)
            let url = AudiaStorage.dataDirectory.appendingPathComponent("audia.sqlite")
            #else
            let url = try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("audia.sqlite")
            #endif
            let diskPool = try DatabasePool(path: url.path)
            var migrator = DatabaseMigrator()
            Self.registerMigrations(&migrator)
            try migrator.migrate(diskPool)
            pool = diskPool
        } catch {
            Log.db.error("Database setup failed: \(error). Falling back to a temporary database.")
        }

        if let pool {
            dbPool = pool
        } else {
            dbPool = Self.makeFallbackPool()
        }
    }

    /// Creates a temporary database so the app keeps running when the on-disk
    /// database is corrupt or unavailable. Data will not persist across launches.
    private static func makeFallbackPool() -> DatabasePool {
        let fallbackURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audia-fallback.sqlite")
        try? FileManager.default.removeItem(at: fallbackURL)
        if let tempPool = try? DatabasePool(path: fallbackURL.path) {
            var migrator = DatabaseMigrator()
            registerMigrations(&migrator)
            try? migrator.migrate(tempPool)
            return tempPool
        }
        var migrator = DatabaseMigrator()
        registerMigrations(&migrator)
        guard let memoryPool = try? DatabasePool(path: ":memory:") else {
            Log.db.error("Unable to create any database pool - attempting Configuration fallback")
            var config = Configuration()
            config.readonly = false
            if let fallback = try? DatabasePool(path: ":memory:", configuration: config) {
                try? migrator.migrate(fallback)
                return fallback
            }
            Log.db.error("All in-memory fallbacks failed")
            fatalError("Unable to create any database pool")
        }
        try? migrator.migrate(memoryPool)
        return memoryPool
    }

    private static func registerMigrations(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1", migrate: DatabaseMigrations.v1)
        migrator.registerMigration("v2", migrate: DatabaseMigrations.v2)
        migrator.registerMigration("v3", migrate: DatabaseMigrations.v3)
        migrator.registerMigration("v4", migrate: DatabaseMigrations.v4)
        migrator.registerMigration("v5", migrate: DatabaseMigrations.v5)
        migrator.registerMigration("v6", migrate: DatabaseMigrations.v6)
        migrator.registerMigration("v7", migrate: DatabaseMigrations.v7)
        migrator.registerMigration("v8", migrate: DatabaseMigrations.v8)
    }
}

// MARK: Generic CRUD

extension DatabaseService {
    @discardableResult
    func insert<T: MutablePersistableRecord & Sendable>(_ record: T) async throws -> T {
        try await dbPool.write { db -> T in
            var mutable = record
            try mutable.insert(db)
            return mutable
        }
    }

    @discardableResult
    func insert<T: MutablePersistableRecord & Sendable>(_ record: T, onConflict: Database.ConflictResolution) async throws -> T {
        try await dbPool.write { db -> T in
            var mutable = record
            try mutable.insert(db, onConflict: onConflict)
            return mutable
        }
    }

    func update<T: MutablePersistableRecord & Sendable>(_ record: T) async throws {
        try await dbPool.write { db in
            let mutable = record
            _ = try mutable.update(db)
        }
    }

    func save<T: MutablePersistableRecord & Sendable>(_ record: T) async throws {
        try await dbPool.write { db in
            var mutable = record
            _ = try mutable.save(db)
        }
    }

    @discardableResult
    func insertOrReplace<T: MutablePersistableRecord & Sendable>(_ record: T) async throws -> T {
        try await dbPool.write { db -> T in
            var mutable = record
            try mutable.insert(db, onConflict: .replace)
            return mutable
        }
    }

    @discardableResult
    func delete<T: MutablePersistableRecord & Sendable>(_ record: T) async throws -> Bool {
        try await dbPool.write { db -> Bool in
            let mutable = record
            return try mutable.delete(db)
        }
    }

    func fetchOne<T: FetchableRecord & TableRecord & Sendable>(_ type: T.Type, key: some DatabaseValueConvertible & Sendable) async throws -> T? {
        try await dbPool.read { db -> T? in
            try type.fetchOne(db, key: key)
        }
    }

    func fetchAll<T: FetchableRecord & TableRecord & Sendable>(_ type: T.Type) async throws -> [T] {
        try await dbPool.read { db -> [T] in
            try type.fetchAll(db)
        }
    }

    /// Deletes a playlist and its song mappings from the local SQLite database.
    func deletePlaylist(id: String) async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM playlist_song_map WHERE playlist_id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM playlist WHERE id = ?", arguments: [id])
        }
    }

    /// Inserts or merges a song and appends it to a local playlist mapping.
    func addSongToPlaylist(_ song: SongItem, playlistId: String) async throws {
        try await dbPool.write { db in
            let existing = try SongEntity.fetchOne(db, key: song.videoId)
            let entity = SongEntity.merging(
                existing: existing,
                id: song.videoId,
                title: song.title,
                artistName: song.artists.map(\.name).joined(separator: ", "),
                albumName: song.album,
                duration: song.duration,
                thumbnailUrl: song.thumbnailUrl,
                liked: existing?.liked ?? false
            )
            try entity.save(db)

            let maxPos = try Int.fetchOne(
                db,
                sql: "SELECT MAX(position) FROM playlist_song_map WHERE playlist_id = ?",
                arguments: [playlistId]
            ) ?? -1

            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO playlist_song_map (playlist_id, song_id, position, set_video_id)
                    VALUES (?, ?, ?, NULL)
                    """,
                arguments: [playlistId, song.videoId, maxPos + 1]
            )
        }
    }

    func fetchAll<T: FetchableRecord & TableRecord & Sendable>(_ type: T.Type, sql: String, arguments: StatementArguments = []) async throws -> [T] {
        try await dbPool.read { db -> [T] in
            try type.fetchAll(db, sql: sql, arguments: arguments)
        }
    }

    func write(_ block: @escaping @Sendable (Database) throws -> Void) async throws {
        try await dbPool.write { db in
            try block(db)
        }
    }

    func read<T: Sendable>(_ block: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await dbPool.read { db in
            try block(db)
        }
    }

    /// `?` placeholders for `IN (...)` clauses. Callers must guard against
    /// empty input first (`IN ()` is invalid SQL).
    static func placeholders(count: Int) -> String {
        Array(repeating: "?", count: max(count, 0)).joined(separator: ",")
    }

    static func chunked(_ ids: [String], size: Int = 500) -> [[String]] {
        guard !ids.isEmpty else { return [] }
        return stride(from: 0, to: ids.count, by: size).map {
            Array(ids[$0..<min($0 + size, ids.count)])
        }
    }

    /// Songs keyed by id. Empty input → `[:]`.
    static func fetchSongMapByIds(_ ids: [String], db: Database) throws -> [String: SongEntity] {
        guard !ids.isEmpty else { return [:] }
        let fetched = try SongEntity.fetchAll(
            db,
            sql: "SELECT * FROM song WHERE id IN (\(placeholders(count: ids.count)))",
            arguments: StatementArguments(ids)
        )
        return Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
    }
}

// MARK: Playback Transactions

extension DatabaseService {
    func incrementTotalPlayTime(songId: String, playTimeMs: Int64) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "UPDATE song SET total_play_time = total_play_time + ? WHERE id = ?",
                arguments: [playTimeMs, songId])
        }
    }

    func incrementPlayCount(songId: String, year: Int, month: Int) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO play_count (song_id, year, month, count)
                    VALUES (?, ?, ?, 1)
                    ON CONFLICT(song_id, year, month) DO UPDATE SET
                        count = count + 1
                    """,
                arguments: [songId, year, month])
        }
    }
}

enum LibrarySongSort: String, CaseIterable, Sendable, Identifiable {
    case recentlyAdded = "Recently Added"
    case title = "Title"
    case artist = "Artist"
    case mostPlayed = "Most Played"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

// MARK: Personalization Queries

extension DatabaseService {

    /// Sets `liked` flag on `song`, marking `is_episode = 1` when the ID belongs to a podcast episode.
    func setLiked(videoId: String, liked: Bool, song: SongItem? = nil) async throws {
        try await dbPool.write { db in
            let existing = try SongEntity.fetchOne(db, key: videoId)
            let isKnownEpisode = try (song?.isPodcastEpisode == true)
                || (existing?.isEpisode == true)
                || Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM episode WHERE id = ?) OR EXISTS(SELECT 1 FROM podcast_episode_map WHERE episode_id = ?)",
                    arguments: [videoId, videoId]
                ) ?? false
            let songTitle = (song?.title.isEmpty == false) ? song?.title : nil
            var entity = SongEntity.merging(
                existing: existing,
                id: videoId,
                title: songTitle ?? existing?.title ?? "",
                artistName: song?.artists.map(\.name).joined(separator: ", ") ?? existing?.artistName,
                albumName: song?.album ?? existing?.albumName,
                duration: (song?.duration ?? 0) > 0 ? (song?.duration ?? 0) : (existing?.duration ?? 0),
                thumbnailUrl: song?.thumbnailUrl ?? existing?.thumbnailUrl ?? ArtworkURLs.fallback(for: videoId),
                liked: liked,
                isEpisode: isKnownEpisode
            )
            entity.liked = liked
            entity.isEpisode = isKnownEpisode
            if liked && existing?.liked != true {
                entity.createDate = Date()
            }
            entity.modifyDate = Date()
            try entity.save(db)
        }
    }

    /// SQL predicate excluding podcast episodes from music song queries.
    private static let nonPodcastSongConditionSQL = """
        song.is_episode = 0
        AND song.id NOT IN (SELECT id FROM episode)
        AND song.id NOT IN (SELECT episode_id FROM podcast_episode_map)
        AND NOT (
            COALESCE(song.album_name, '') = ''
            AND (
                LOWER(COALESCE(song.artist_name, '')) IN (SELECT LOWER(name) FROM podcast)
                OR LOWER(COALESCE(song.artist_name, '')) IN (SELECT LOWER(name) FROM artist WHERE is_podcast_channel = 1)
            )
        )
        """

    func fetchPodcastFilterSnapshot() async -> PodcastFilterSnapshot {
        (try? await dbPool.read { db in
            let episodeIds = try String.fetchAll(db, sql: """
                SELECT id FROM episode
                UNION SELECT episode_id FROM podcast_episode_map
                UNION SELECT id FROM song WHERE is_episode = 1
                """)
            let showIds = try String.fetchAll(db, sql: """
                SELECT id FROM podcast
                UNION SELECT id FROM artist WHERE is_podcast_channel = 1
                """)
            let showNames = try String.fetchAll(db, sql: """
                SELECT name FROM podcast
                UNION SELECT name FROM artist WHERE is_podcast_channel = 1
                """)
            return PodcastFilterSnapshot(
                episodeIds: Set(episodeIds),
                showIds: Set(showIds),
                showNamesLowercased: Set(showNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
            )
        }) ?? .empty
    }

    /// Liked songs ordered by play count (for QuickPicks)
    func fetchLikedSongs() async throws -> [SongEntity] {
        try await dbPool.read { db in
            try SongEntity.fetchAll(db, sql: """
                SELECT * FROM song
                WHERE liked = 1 AND \(Self.nonPodcastSongConditionSQL)
                ORDER BY total_play_time DESC
                LIMIT 25
                """)
        }
    }

    /// Recently played songs (for KeepListening)
    func fetchRecentSongs(days: Int = 30, limit: Int = 20) async throws -> [SongEntity] {
        try await dbPool.read { db in
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            let df = ISO8601DateFormatter()
            let cutoffStr = df.string(from: cutoff)
            return try SongEntity.fetchAll(db, sql: """
                SELECT song.* FROM song
                JOIN (
                    SELECT song_id, MAX(timestamp) AS last_ts
                    FROM event
                    WHERE timestamp > ?
                    GROUP BY song_id
                    ORDER BY last_ts DESC
                ) AS recent ON song.id = recent.song_id
                WHERE \(Self.nonPodcastSongConditionSQL)
                ORDER BY recent.last_ts DESC
                LIMIT ?
                """, arguments: [cutoffStr, limit])
        }
    }

    /// Forgotten favorites: liked songs not played in N days
    func fetchForgottenFavorites(days: Int = 60, limit: Int = 15) async throws -> [SongEntity] {
        try await dbPool.read { db in
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            let df = ISO8601DateFormatter()
            let cutoffStr = df.string(from: cutoff)
            return try SongEntity.fetchAll(db, sql: """
                SELECT * FROM song
                WHERE liked = 1
                AND \(Self.nonPodcastSongConditionSQL)
                AND id NOT IN (SELECT DISTINCT song_id FROM event WHERE timestamp > ?)
                ORDER BY total_play_time ASC
                LIMIT ?
                """, arguments: [cutoffStr, limit])
        }
    }

    /// Most played albums (from liked/bookmarked albums)
    func fetchAlbums(limit: Int = 10) async throws -> [AlbumEntity] {
        try await dbPool.read { db in
            try AlbumEntity
                .filter(Column("bookmarked_at") != nil)
                .order(Column("bookmarked_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Most played artists (from subscribed artists, excluding podcast channels)
    func fetchArtists(limit: Int = 10) async throws -> [ArtistEntity] {
        try await dbPool.read { db in
            try ArtistEntity.fetchAll(db, sql: """
                SELECT * FROM artist
                WHERE bookmarked_at IS NOT NULL
                AND is_podcast_channel = 0
                AND id NOT IN (SELECT id FROM podcast)
                ORDER BY name ASC
                LIMIT ?
                """, arguments: [limit])
        }
    }

    /// User's playlists (excluding podcast auto-playlists)
    func fetchPlaylists(limit: Int = 10) async throws -> [PlaylistEntity] {
        try await dbPool.read { db in
            try PlaylistEntity.fetchAll(db, sql: """
                SELECT * FROM playlist
                WHERE bookmarked_at IS NOT NULL
                AND id NOT IN ('SE', 'VLSE')
                AND id NOT LIKE 'MPSP%'
                AND LOWER(name) != 'episodes for later'
                ORDER BY bookmarked_at DESC
                LIMIT ?
                """, arguments: [limit])
        }
    }

    func fetchAllLikedSongs(sort: LibrarySongSort = .recentlyAdded) async throws -> [SongEntity] {
        try await dbPool.read { db in
            let orderClause: String
            switch sort {
            case .title:
                orderClause = "title ASC"
            case .artist:
                orderClause = "artist_name ASC, title ASC"
            case .recentlyAdded:
                orderClause = "modify_date DESC"
            case .mostPlayed:
                orderClause = "total_play_time DESC"
            }
            return try SongEntity.fetchAll(db, sql: """
                SELECT * FROM song
                WHERE liked = 1 AND \(Self.nonPodcastSongConditionSQL)
                ORDER BY \(orderClause)
                """)
        }
    }

    func fetchAllAlbums() async throws -> [AlbumEntity] {
        try await dbPool.read { db in
            try AlbumEntity
                .filter(Column("bookmarked_at") != nil)
                .order(Column("title").asc)
                .fetchAll(db)
        }
    }

    func fetchAllPodcasts() async throws -> [PodcastEntity] {
        try await dbPool.read { db in
            try PodcastEntity
                .filter(Column("subscribed_at") != nil)
                .order(Column("name").asc)
                .fetchAll(db)
        }
    }

    func fetchEpisodes(ids: [String]) async throws -> [EpisodeEntity] {
        guard !ids.isEmpty else { return [] }
        return try await dbPool.read { db in
            try EpisodeEntity
                .filter(ids.contains(Column("id")))
                .fetchAll(db)
        }
    }

    func fetchAllLikedSongCount() async throws -> Int {
        try await dbPool.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM song
                WHERE liked = 1 AND \(Self.nonPodcastSongConditionSQL)
                """) ?? 0
        }
    }

    /// All library songs known locally (liked, imported, downloaded, played), excluding podcasts.
    func fetchLibrarySongs(limit: Int = 100) async throws -> [SongEntity] {
        try await dbPool.read { db in
            try SongEntity.fetchAll(db, sql: """
                SELECT * FROM song
                WHERE \(Self.nonPodcastSongConditionSQL)
                ORDER BY total_play_time DESC, modify_date DESC
                LIMIT ?
                """, arguments: [limit])
        }
    }

    func fetchTopSongs(limit: Int) async throws -> [SongEntity] {
        try await dbPool.read { db in
            try SongEntity.fetchAll(db, sql: """
                SELECT * FROM song
                WHERE total_play_time > 0
                AND \(Self.nonPodcastSongConditionSQL)
                ORDER BY total_play_time DESC
                LIMIT ?
            """, arguments: [limit])
        }
    }

    func fetchTopSongs(limit: Int, from: Date, to: Date) async throws -> [SongEntity] {
        try await dbPool.read { db in
            try SongEntity.fetchAll(db, sql: """
                SELECT song.* FROM song
                JOIN (
                    SELECT song_id FROM event
                    WHERE timestamp > ? AND timestamp <= ?
                    GROUP BY song_id
                    ORDER BY SUM(play_time) DESC
                ) AS top ON song.id = top.song_id
                WHERE \(Self.nonPodcastSongConditionSQL)
                LIMIT ?
            """, arguments: [from, to, limit])
        }
    }

    func orphanSongIds() async throws -> [String] {
        try await dbPool.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT song_id FROM event WHERE song_id NOT IN (SELECT id FROM song)")
        }
    }
}

// MARK: History

extension DatabaseService {
    struct HistoryEntry: Sendable, Hashable {
        var event: Event
        var song: SongEntity?
    }

    func fetchHistory(limit: Int = 50, since: Date? = nil) async throws -> [HistoryEntry] {
        try await dbPool.read { db in
            var request = Event
                .filter(sql: """
                    song_id NOT IN (SELECT id FROM episode)
                    AND song_id NOT IN (SELECT episode_id FROM podcast_episode_map)
                    AND song_id NOT IN (SELECT id FROM song WHERE NOT (\(Self.nonPodcastSongConditionSQL)))
                    """)
                .order(Column("timestamp").desc)
            if let since {
                request = request.filter(Column("timestamp") >= since)
            }
            let events = try request
                .limit(limit)
                .fetchAll(db)

            let songIds = events.map(\.songId)
            guard !songIds.isEmpty else { return [] }

            let songs = try Self.fetchSongMapByIds(songIds, db: db)

            return events.map { HistoryEntry(event: $0, song: songs[$0.songId]) }
        }
    }
}

/// Snapshot of known podcast episode IDs and show names/IDs used to keep podcasts
/// isolated from Music feeds, History, Liked, Downloads, and Top charts.
struct PodcastFilterSnapshot: Sendable {
    let episodeIds: Set<String>
    let showIds: Set<String>
    let showNamesLowercased: Set<String>

    static let empty = PodcastFilterSnapshot(episodeIds: [], showIds: [], showNamesLowercased: [])

    func isPodcastEpisode(
        videoId: String,
        artistNames: [String] = [],
        artistIds: [String?] = [],
        albumName: String? = nil,
        musicVideoType: String? = nil
    ) -> Bool {
        if musicVideoType == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" { return true }
        if episodeIds.contains(videoId) { return true }
        if artistIds.compactMap({ $0 }).contains(where: { showIds.contains($0) || $0.hasPrefix("MPSP") }) {
            return true
        }
        let hasNoAlbum = (albumName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasNoAlbum {
            for name in artistNames {
                let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !key.isEmpty && showNamesLowercased.contains(key) {
                    return true
                }
            }
        }
        return false
    }

    func isPodcastSong(_ song: SongItem) -> Bool {
        isPodcastEpisode(
            videoId: song.videoId,
            artistNames: song.artists.map(\.name),
            artistIds: song.artists.map(\.id),
            albumName: song.album,
            musicVideoType: song.musicVideoType
        )
    }

    func isPodcastYTItem(_ item: YTItem) -> Bool {
        switch item {
        case .podcast, .episode:
            return true
        case .song(let song):
            return isPodcastSong(song)
        case .artist(let artist):
            return artist.browseId.hasPrefix("MPSP")
                || showIds.contains(artist.browseId)
                || showNamesLowercased.contains(artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        case .playlist(let playlist):
            let title = playlist.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return playlist.id == "SE" || playlist.id == "VLSE" || playlist.id.hasPrefix("MPSP") || title == "episodes for later"
        case .album(let album):
            return album.browseId.hasPrefix("MPSP") || showIds.contains(album.browseId)
        }
    }
}

// MARK: Reactive Observation

extension DatabaseService {
    func observeAll<T: FetchableRecord & TableRecord & Sendable>(_ type: T.Type) -> AnyPublisher<[T], Error> {
        ValueObservation
            .tracking { db in try type.fetchAll(db) }
            .publisher(in: dbPool, scheduling: .async(onQueue: .main))
            .eraseToAnyPublisher()
    }

    func observeAll<T: FetchableRecord & TableRecord & Sendable>(
        _ type: T.Type,
        sql: String,
        arguments: StatementArguments = [])
        -> AnyPublisher<[T], Error>
    {
        ValueObservation
            .tracking { db in try type.fetchAll(db, sql: sql, arguments: arguments) }
            .publisher(in: dbPool, scheduling: .async(onQueue: .main))
            .eraseToAnyPublisher()
    }
}

// MARK: - Speed Dial (homepage pinning)

extension DatabaseService {
    func fetchSpeedDial(limit: Int = 20) async throws -> [SpeedDialEntry] {
        try await dbPool.read { db in
            try SpeedDialEntry
                .order(Column("pinned_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func isPinnedToSpeedDial(videoId: String) async throws -> Bool {
        try await fetchOne(SpeedDialEntry.self, key: videoId) != nil
    }

    func pinToSpeedDial(song: SongItem) async throws {
        try await insertOrReplace(SpeedDialEntry(song: song))
    }

    func removeFromSpeedDial(videoId: String) async throws {
        try await write { db in
            _ = try SpeedDialEntry.deleteOne(db, key: videoId)
        }
    }
}
