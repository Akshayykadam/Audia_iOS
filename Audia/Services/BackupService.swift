//
//  BackupService.swift
//  Audia
//

import Foundation
import GRDB

struct AudiaBackup: Codable, Sendable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var songs: [SongEntity]
    var playlists: [PlaylistEntity]
    var playlistSongMaps: [PlaylistSongMap]
    var events: [Event]
    var likedVideoIds: [String]
}

struct BackupImportSummary: Sendable {
    let songsImported: Int
    let playlistsImported: Int
    let historyEventsImported: Int
    let likedRestored: Int
}

enum BackupService {
    static func exportBackup() async throws -> URL {
        let backup = try await DatabaseService.shared.read { db -> AudiaBackup in
            let songs = try SongEntity.fetchAll(db)
            let playlists = try PlaylistEntity.fetchAll(db)
            let maps = try PlaylistSongMap.fetchAll(db)
            let events = try Event.fetchAll(db)
            let likedIds = songs.filter(\.liked).map(\.id)
            return AudiaBackup(
                version: 1,
                exportedAt: Date(),
                songs: songs,
                playlists: playlists,
                playlistSongMaps: maps,
                events: events,
                likedVideoIds: likedIds
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let fileName = "Audia-Backup-\(formatter.string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func importBackup(from url: URL) async throws -> BackupImportSummary {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(AudiaBackup.self, from: data)
        let likedSet = Set(backup.likedVideoIds)

        try await DatabaseService.shared.write { db in
            for var song in backup.songs {
                if likedSet.contains(song.id) { song.liked = true }
                try song.insert(db, onConflict: .replace)
            }
            for playlist in backup.playlists {
                try playlist.insert(db, onConflict: .replace)
            }
            for map in backup.playlistSongMaps {
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO playlist_song_map (playlist_id, song_id, position, set_video_id)
                        VALUES (?, ?, ?, ?)
                        """,
                    arguments: [map.playlistId, map.songId, map.position, map.setVideoId]
                )
            }
            for event in backup.events {
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO event (song_id, timestamp, play_time)
                        VALUES (?, ?, ?)
                        """,
                    arguments: [event.songId, event.timestamp, event.playTime]
                )
            }
        }

        await LikeStore.shared.refresh()
        await MainActor.run {
            NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
        }

        return BackupImportSummary(
            songsImported: backup.songs.count,
            playlistsImported: backup.playlists.count,
            historyEventsImported: backup.events.count,
            likedRestored: backup.likedVideoIds.count
        )
    }
}
