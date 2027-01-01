//
//  ListeningRecapService.swift
//  Audia
//

import Foundation
import GRDB

enum RecapPeriod: String, CaseIterable, Identifiable, Sendable {
    case week = "7 Days"
    case month = "30 Days"
    case allTime = "All Time"

    var id: String { rawValue }

    var startDate: Date? {
        switch self {
        case .week:
            return Calendar.current.date(byAdding: .day, value: -7, to: Date())
        case .month:
            return Calendar.current.date(byAdding: .day, value: -30, to: Date())
        case .allTime:
            return nil
        }
    }
}

struct RecapTopSong: Identifiable, Sendable {
    let id: String
    let song: SongEntity
    let playCount: Int
    let minutes: Int
    let totalMs: Int64
}

struct RecapTopArtist: Identifiable, Sendable {
    let id: String
    let name: String
    let playCount: Int
    let minutes: Int
    let totalMs: Int64
}

struct ListeningRecapStats: Sendable {
    let period: RecapPeriod
    let totalMinutes: Int
    let totalPlays: Int
    let uniqueSongs: Int
    let topSongs: [RecapTopSong]
    let topArtists: [RecapTopArtist]
}

enum ListeningRecapService {
    /// Older builds logged each `event` once at the 30s history threshold without updating
    /// `play_time` as the song continued, while accurately banking elapsed ms into
    /// `song.total_play_time`. Recover that banked time for legacy snapshot rows so stats
    /// reflect real listening minutes.
    private static let legacySnapshotRange: ClosedRange<Int64> = 29_000...37_000

    static func compute(period: RecapPeriod) async -> ListeningRecapStats {
        let start = period.startDate

        return (try? await DatabaseService.shared.read { db -> ListeningRecapStats in
            let episodeIds = Set(try String.fetchAll(db, sql: """
                SELECT id FROM episode
                UNION SELECT episode_id FROM podcast_episode_map
                UNION SELECT id FROM song WHERE is_episode = 1
                """))

            let allEvents = try Event.fetchAll(db).filter { !episodeIds.contains($0.songId) }
            let periodEvents: [Event]
            if let start {
                periodEvents = allEvents.filter { $0.timestamp >= start }
            } else {
                periodEvents = allEvents
            }

            let songIds = Array(Set(periodEvents.map(\.songId)))
            let songMap = try DatabaseService.fetchSongMapByIds(songIds, db: db)

            // Compute all-time event sums & legacy snapshot counts per song for backfill.
            var allTimeEventMsBySong: [String: Int64] = [:]
            var legacyCountBySong: [String: Int] = [:]
            for ev in allEvents {
                let ms = max(0, ev.playTime)
                allTimeEventMsBySong[ev.songId, default: 0] += ms
                if legacySnapshotRange.contains(ms) {
                    legacyCountBySong[ev.songId, default: 0] += 1
                }
            }

            func effectiveEventMs(_ ev: Event) -> Int64 {
                let raw = max(0, ev.playTime)
                guard legacySnapshotRange.contains(raw),
                      let song = songMap[ev.songId] else {
                    return raw
                }
                let recordedSum = allTimeEventMsBySong[ev.songId] ?? 0
                let extraMs = max(0, song.totalPlayTime - recordedSum)
                guard extraMs > 0 else { return raw }
                let legacyCount = legacyCountBySong[ev.songId] ?? 0
                guard legacyCount > 0 else { return raw }
                let bonus = extraMs / Int64(legacyCount)
                let capMs = song.duration > 0 ? Int64(song.duration) * 1_000 : Int64.max
                return min(capMs, raw + bonus)
            }

            var songCounts: [String: (count: Int, ms: Int64)] = [:]
            var artistCounts: [String: (display: String, count: Int, ms: Int64)] = [:]

            for ev in periodEvents {
                let ms = effectiveEventMs(ev)
                var sEntry = songCounts[ev.songId] ?? (0, 0)
                sEntry.count += 1
                sEntry.ms += ms
                songCounts[ev.songId] = sEntry

                let rawArtist = songMap[ev.songId]?.artistName ?? ""
                let primaryArtist = rawArtist
                    .components(separatedBy: CharacterSet(charactersIn: ",&"))
                    .first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !primaryArtist.isEmpty {
                    let key = primaryArtist.lowercased()
                    var aEntry = artistCounts[key] ?? (primaryArtist, 0, 0)
                    aEntry.count += 1
                    aEntry.ms += ms
                    artistCounts[key] = aEntry
                }
            }

            // For All Time, ensure total_play_time (which includes plays under 30s) is never undercounted.
            var totalMs: Int64 = 0
            if period == .allTime {
                let allMusicSongs = try SongEntity.fetchAll(db).filter { !episodeIds.contains($0.id) }
                var allTimeTotalMs: Int64 = 0
                for song in allMusicSongs {
                    let eventMs = songCounts[song.id]?.ms ?? 0
                    let bestMs = max(eventMs, max(0, song.totalPlayTime))
                    allTimeTotalMs += bestMs
                    if var existing = songCounts[song.id], bestMs > existing.ms {
                        let diff = bestMs - existing.ms
                        existing.ms = bestMs
                        songCounts[song.id] = existing

                        let primaryArtist = (song.artistName ?? "")
                            .components(separatedBy: CharacterSet(charactersIn: ",&"))
                            .first?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !primaryArtist.isEmpty {
                            let key = primaryArtist.lowercased()
                            if var aEntry = artistCounts[key] {
                                aEntry.ms += diff
                                artistCounts[key] = aEntry
                            }
                        }
                    }
                }
                totalMs = allTimeTotalMs
            } else {
                totalMs = songCounts.values.reduce(Int64(0)) { $0 + $1.ms }
            }

            let rawSongs: [RecapTopSong] = songCounts.compactMap { id, val in
                guard let song = songMap[id] else { return nil }
                return RecapTopSong(
                    id: id,
                    song: song,
                    playCount: val.count,
                    minutes: Int(round(Double(val.ms) / 60_000.0)),
                    totalMs: val.ms
                )
            }
            let sortedSongs = rawSongs.sorted { lhs, rhs in
                if lhs.totalMs != rhs.totalMs { return lhs.totalMs > rhs.totalMs }
                return lhs.playCount > rhs.playCount
            }
            let topSongs = Array(sortedSongs.prefix(5))

            let rawArtists: [RecapTopArtist] = artistCounts.map { key, val in
                RecapTopArtist(
                    id: key,
                    name: val.display,
                    playCount: val.count,
                    minutes: Int(round(Double(val.ms) / 60_000.0)),
                    totalMs: val.ms
                )
            }
            let sortedArtists = rawArtists.sorted { lhs, rhs in
                if lhs.totalMs != rhs.totalMs { return lhs.totalMs > rhs.totalMs }
                return lhs.playCount > rhs.playCount
            }
            let topArtists = Array(sortedArtists.prefix(3))

            let roundedMinutes = totalMs > 0 ? max(1, Int(round(Double(totalMs) / 60_000.0))) : 0

            return ListeningRecapStats(
                period: period,
                totalMinutes: roundedMinutes,
                totalPlays: periodEvents.count,
                uniqueSongs: songCounts.count,
                topSongs: topSongs,
                topArtists: topArtists
            )
        }) ?? ListeningRecapStats(
            period: period,
            totalMinutes: 0,
            totalPlays: 0,
            uniqueSongs: 0,
            topSongs: [],
            topArtists: []
        )
    }
}
