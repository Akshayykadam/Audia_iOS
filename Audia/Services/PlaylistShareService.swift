//
//  PlaylistShareService.swift
//  Audia
//

import Foundation
import GRDB

/// Portable playlist document saved as `.audia-playlist.json`.
/// Zero-backend format compatible across Audia iOS, Mac, and Android.
struct ShareablePlaylist: Codable, Sendable {
    var version: Int = 1
    var type: String = "audia-playlist"
    var title: String
    var exportedAt: Date = Date()
    var songs: [SongItem]

    enum CodingKeys: String, CodingKey {
        case version, type, title, exportedAt, songs
    }

    init(
        version: Int = 1,
        type: String = "audia-playlist",
        title: String,
        exportedAt: Date = Date(),
        songs: [SongItem]
    ) {
        self.version = version
        self.type = type
        self.title = title
        self.exportedAt = exportedAt
        self.songs = songs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.type = try container.decodeIfPresent(String.self, forKey: .type) ?? "audia-playlist"
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Shared Playlist"
        self.exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        self.songs = try container.decode([SongItem].self, forKey: .songs)
    }
}

enum PlaylistShareError: LocalizedError {
    case emptyPlaylist
    case noShareableTracks
    case invalidFile

    var errorDescription: String? {
        switch self {
        case .emptyPlaylist:
            return "This playlist has no songs to share or import."
        case .noShareableTracks:
            return "This playlist only contains local files. Export it as a playlist file instead."
        case .invalidFile:
            return "This file isn't a valid Audia playlist file."
        }
    }
}

enum PlaylistShareService {
    /// YouTube's anonymous `watch_videos` endpoint accepts up to ~50 video IDs.
    static let maxWatchVideosCount = 50
    static let fileExtensionSuffix = ".audia-playlist.json"

    // MARK: - Classification

    static func isRemoteYouTubePlaylist(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UUID(uuidString: trimmed) == nil else { return false }
        let prefixes = ["PL", "OLAK", "RD", "UU", "LL", "FL", "VL"]
        return trimmed.count >= 10 && prefixes.contains { trimmed.hasPrefix($0) }
    }

    static func isPlaylistFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(fileExtensionSuffix) || url.pathExtension.lowercased() == "json"
    }

    // MARK: - Link Generation

    static func shareableVideoIds(from songs: [SongItem]) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for song in songs {
            let vid = song.videoId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !vid.isEmpty, !vid.hasPrefix("local_"), seen.insert(vid).inserted else { continue }
            ids.append(vid)
        }
        return ids
    }

    /// Builds a universal share URL:
    /// - Remote YouTube playlists keep their canonical playlist link.
    /// - Local/auto playlists become `https://www.youtube.com/watch_videos?video_ids=...&title=...`
    ///   (playable immediately on YouTube / YouTube Music with no login, up to 50 tracks).
    @MainActor
    static func shareURL(playlistId: String, title: String, songs: [SongItem]) -> URL? {
        if isRemoteYouTubePlaylist(playlistId),
           let remote = URL.playlistShareURL(id: playlistId) {
            return remote
        }

        let ids = Array(shareableVideoIds(from: songs).prefix(maxWatchVideosCount))
        guard !ids.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch_videos"

        var items: [URLQueryItem] = [
            URLQueryItem(name: "video_ids", value: ids.joined(separator: ","))
        ]
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            items.append(URLQueryItem(name: "title", value: cleanTitle))
        }
        components.queryItems = items
        return components.url
    }

    /// Subtitle describing what "Share Link" will generate for a playlist.
    static func shareLinkSubtitle(playlistId: String, songs: [SongItem]) -> String {
        if isRemoteYouTubePlaylist(playlistId) {
            return "YouTube Music & Audia playlist link"
        }
        let shareableCount = shareableVideoIds(from: songs).count
        if shareableCount > maxWatchVideosCount {
            return "Instant link (first \(maxWatchVideosCount) of \(shareableCount) songs)"
        }
        return "Instant link for YouTube Music & Audia"
    }

    // MARK: - File Export

    static func exportPlaylistFile(title: String, songs: [SongItem]) throws -> URL {
        guard !songs.isEmpty else { throw PlaylistShareError.emptyPlaylist }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? "Playlist" : cleanTitle
        let payload = ShareablePlaylist(
            version: 1,
            type: "audia-playlist",
            title: displayTitle,
            exportedAt: Date(),
            songs: songs
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)

        let fileName = "\(sanitizedFileName(displayTitle))\(fileExtensionSuffix)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func sanitizedFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let parts = raw.components(separatedBy: invalid).filter { !$0.isEmpty }
        let joined = parts.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if joined.isEmpty { return "Playlist" }
        return String(joined.prefix(64))
    }

    // MARK: - Share Sheet Helpers

    @MainActor
    static func presentLinkShare(
        playlistId: String,
        title: String,
        songs: [SongItem],
        afterDismiss dismiss: (() -> Void)? = nil
    ) {
        if let url = shareURL(playlistId: playlistId, title: title, songs: songs) {
            presentShareSheet(items: [url], afterDismiss: dismiss)
        } else {
            presentShareSheet(items: [title], afterDismiss: dismiss)
        }
    }

    @MainActor
    static func presentFileShare(
        title: String,
        songs: [SongItem],
        afterDismiss dismiss: (() -> Void)? = nil
    ) {
        do {
            let fileURL = try exportPlaylistFile(title: title, songs: songs)
            presentShareSheet(items: [fileURL], afterDismiss: dismiss)
        } catch {
            Log.libraryView.error("Failed to export playlist file: \(error.localizedDescription)")
        }
    }

    // MARK: - Fetching Local Songs

    static func fetchSongs(forPlaylistId playlistId: String) async -> [SongItem] {
        do {
            let entities = try await DatabaseService.shared.fetchAll(
                SongEntity.self,
                sql: """
                    SELECT s.* FROM song s
                    INNER JOIN playlist_song_map m ON m.song_id = s.id
                    WHERE m.playlist_id = ?
                    ORDER BY m.position, m.id
                    """,
                arguments: [playlistId]
            )
            return entities.toSongItems()
        } catch {
            Log.libraryView.error("Failed to fetch songs for playlist \(playlistId): \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Parsing Incoming Links

    static func parseWatchVideosURL(_ url: URL) -> (title: String, videoIds: [String])? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = components.scheme?.lowercased() ?? ""
        let host = components.host?.lowercased() ?? ""
        let path = components.path.lowercased()

        let isYouTubeWatchVideos = host.contains("youtube.com") && path.contains("watch_videos")
        let isAudiaWatchVideos = scheme == "audia" && (host == "watch_videos" || host == "playlist")
        guard isYouTubeWatchVideos || isAudiaWatchVideos else { return nil }

        guard let rawIds = components.queryItems?.first(where: { $0.name == "video_ids" })?.value else {
            return nil
        }

        var seen = Set<String>()
        let ids = rawIds
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }

        guard !ids.isEmpty else { return nil }

        let rawTitle = components.queryItems?.first(where: { $0.name == "title" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false ? rawTitle : nil) ?? "Shared Playlist"
        return (title: title, videoIds: ids)
    }

    // MARK: - Importing

    static func importPlaylist(title: String, songs: [SongItem]) async throws -> String {
        guard !songs.isEmpty else { throw PlaylistShareError.emptyPlaylist }

        let playlistId = UUID().uuidString
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? "Shared Playlist" : cleanTitle
        let thumbnail = songs.compactMap(\.thumbnailUrl).first(where: { !$0.isEmpty })

        let playlist = PlaylistEntity(
            id: playlistId,
            browseId: nil,
            name: finalTitle,
            thumbnailUrl: thumbnail,
            isEditable: true,
            bookmarkedAt: Date(),
            remoteSongCount: songs.count,
            isAutoSync: false
        )

        try await DatabaseService.shared.write { db in
            try playlist.insert(db)
            for (index, song) in songs.enumerated() {
                let existing = try SongEntity.fetchOne(db, key: song.videoId)
                let merged = SongEntity.merging(
                    existing: existing,
                    id: song.videoId,
                    title: song.title,
                    artistName: song.artists.map(\.name).filter { !$0.isEmpty }.joined(separator: ", "),
                    albumName: song.album,
                    duration: song.duration,
                    thumbnailUrl: song.thumbnailUrl,
                    liked: existing?.liked ?? false
                )
                try merged.save(db)

                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO playlist_song_map (playlist_id, song_id, position, set_video_id)
                        VALUES (?, ?, ?, NULL)
                        """,
                    arguments: [playlistId, song.videoId, index]
                )
            }
        }

        await MainActor.run {
            NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
        }
        return playlistId
    }

    static func importPlaylistFile(from url: URL) async throws -> (playlistId: String, title: String, count: Int) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let decoded = try? decoder.decode(ShareablePlaylist.self, from: data),
              decoded.type == "audia-playlist" || !decoded.songs.isEmpty else {
            throw PlaylistShareError.invalidFile
        }
        guard !decoded.songs.isEmpty else {
            throw PlaylistShareError.emptyPlaylist
        }

        let fallbackTitle = url.lastPathComponent
            .replacingOccurrences(of: fileExtensionSuffix, with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".json", with: "", options: .caseInsensitive)
        let title = decoded.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? fallbackTitle
            : decoded.title

        let playlistId = try await importPlaylist(title: title, songs: decoded.songs)
        return (playlistId: playlistId, title: title, count: decoded.songs.count)
    }

    static func resolveAndImportWatchVideos(
        title: String,
        videoIds: [String],
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> (playlistId: String, title: String, count: Int) {
        guard !videoIds.isEmpty else { throw PlaylistShareError.emptyPlaylist }

        onProgress?(0.1, "Looking up \(videoIds.count) tracks...")

        // Prefer already-known metadata from local SQLite first.
        let knownEntities = (try? await DatabaseService.shared.read { db in
            try DatabaseService.fetchSongMapByIds(videoIds, db: db)
        }) ?? [:]

        var resolvedById: [String: SongItem] = [:]
        var missingIds: [String] = []
        for id in videoIds {
            if let entity = knownEntities[id], !entity.title.isEmpty {
                resolvedById[id] = SongItem(entity: entity)
            } else {
                missingIds.append(id)
            }
        }

        // Resolve remaining track titles/artists concurrently in small batches.
        let total = max(videoIds.count, 1)
        var completed = resolvedById.count
        let batchSize = 6
        for start in stride(from: 0, to: missingIds.count, by: batchSize) {
            let end = min(start + batchSize, missingIds.count)
            let batch = Array(missingIds[start..<end])
            await withTaskGroup(of: (String, SongItem).self) { group in
                for videoId in batch {
                    group.addTask {
                        let item = await resolveSingleSong(videoId: videoId)
                        return (videoId, item)
                    }
                }
                for await (id, item) in group {
                    resolvedById[id] = item
                    completed += 1
                    let progress = min(0.9, Double(completed) / Double(total))
                    onProgress?(progress, "Resolved \(completed)/\(total) tracks...")
                }
            }
        }

        let orderedSongs = videoIds.compactMap { resolvedById[$0] }
        onProgress?(0.95, "Saving playlist...")
        let playlistId = try await importPlaylist(title: title, songs: orderedSongs)
        onProgress?(1.0, "Done!")
        return (playlistId: playlistId, title: title, count: orderedSongs.count)
    }

    private static func resolveSingleSong(videoId: String) async -> SongItem {
        if let json = try? await InnerTubeClient.audiaShared.player(videoId: videoId),
           let details = json["videoDetails"] as? [String: Any] {
            let title = (details["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let author = (details["author"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let duration = (details["lengthSeconds"] as? String).flatMap(Int.init) ?? 0
            var thumbnailUrl: String?
            if let thumbs = details["thumbnail"] as? [String: Any],
               let list = thumbs["thumbnails"] as? [[String: Any]] {
                thumbnailUrl = list.last?["url"] as? String
            }
            if !title.isEmpty {
                return SongItem(
                    videoId: videoId,
                    title: title,
                    artists: author.flatMap { $0.isEmpty ? nil : [YTArtist(name: $0, id: "")] } ?? [],
                    duration: duration,
                    thumbnailUrl: thumbnailUrl ?? ArtworkURLs.fallback(for: videoId),
                    isExplicit: false
                )
            }
        }
        return SongItem(
            videoId: videoId,
            title: videoId,
            artists: [],
            duration: 0,
            thumbnailUrl: ArtworkURLs.fallback(for: videoId),
            isExplicit: false
        )
    }
}
