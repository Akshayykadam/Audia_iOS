//
//  TrackMatchingService.swift
//  Audia
//

import Foundation
import GRDB

actor TrackMatchingService {
    static let shared = TrackMatchingService()

    /// YouTube Music InnerTube search params filtering strictly to Songs (official ATV studio tracks).
    static let ytmSongsParams = "EgWKAQIIAWoMEAMQBBAJEAoQBRAV"

    private init() {}

    /// Matches a Spotify track to a playable YouTube Music studio audio SongItem.
    func matchTrack(_ track: SpotifyTrackItem) async -> SongItem? {
        // 1. Check local SQLite database for already cached/known matching audio track (skip videos).
        if let local = await checkLocalDatabase(for: track) {
            return local
        }

        // 2. Try ISRC matching if available (exact match, Songs-only first).
        if let isrc = track.isrc, !isrc.isEmpty {
            if let matched = await searchByQuery(isrc, targetTrack: track, songsOnly: true) {
                return matched
            }
            if let matched = await searchByQuery(isrc, targetTrack: track, songsOnly: false) {
                return matched
            }
        }

        // 3. Title + primary artist search on YouTube Music (Songs-only first to prefer ATV audio).
        let cleanTitle = Self.sanitizeTitle(track.title)
        let primaryArtist = Self.extractPrimaryArtist(from: track.artist)
        let query = [cleanTitle, primaryArtist].filter { !$0.isEmpty }.joined(separator: " ")

        if !query.isEmpty {
            if let matched = await searchByQuery(query, targetTrack: track, songsOnly: true) {
                return matched
            }
            if let matched = await searchByQuery(query, targetTrack: track, songsOnly: false) {
                return matched
            }
        }

        // 4. Last attempt: search with title only (Songs-only first, then unfiltered).
        if !cleanTitle.isEmpty {
            if let matched = await searchByQuery(cleanTitle, targetTrack: track, songsOnly: true) {
                return matched
            }
            if let matched = await searchByQuery(cleanTitle, targetTrack: track, songsOnly: false) {
                return matched
            }
        }

        return nil
    }

    // MARK: - Local Database Lookup

    private func checkLocalDatabase(for track: SpotifyTrackItem) async -> SongItem? {
        let pattern = "%\(track.title)%"
        let targetDuration = track.duration

        let matchingEntities: [SongEntity]? = try? await DatabaseService.shared.read { db in
            try SongEntity
                .filter(Column("title").like(pattern))
                .filter(Column("is_video") == false)
                .filter(Column("is_episode") == false)
                .fetchAll(db)
        }

        guard let entities = matchingEntities, !entities.isEmpty else { return nil }

        // Find best local audio match by duration and artist
        for entity in entities {
            let durationMatch = targetDuration <= 0 || abs(entity.duration - targetDuration) <= 6
            let entityArtist = entity.artistName?.lowercased() ?? ""
            let targetArtist = track.artist.lowercased()
            let artistMatch = !entityArtist.isEmpty &&
                (entityArtist.contains(targetArtist) || targetArtist.contains(entityArtist))

            if durationMatch && artistMatch {
                return SongItem(
                    videoId: entity.id,
                    title: entity.title,
                    artists: [YTArtist(name: entity.artistName ?? track.artist, id: nil)],
                    album: entity.albumName,
                    albumId: nil,
                    duration: entity.duration,
                    thumbnailUrl: entity.thumbnailUrl,
                    isExplicit: false,
                    playlistId: nil,
                    isVideo: nil,
                    musicVideoType: nil
                )
            }
        }

        return nil
    }

    // MARK: - InnerTube Search & Scoring

    /// Calls `InnerTubeClient.audiaShared.search` directly instead of `SearchService.shared`,
    /// which cancels concurrent calls and the user's active Search tab query.
    private func searchByQuery(_ query: String, targetTrack: SpotifyTrackItem, songsOnly: Bool) async -> SongItem? {
        do {
            let rawResult = try await InnerTubeClient.audiaShared.search(
                query: query,
                params: songsOnly ? Self.ytmSongsParams : nil,
                client: .webRemix
            )
            let candidateSongs = Self.extractSongCandidates(from: rawResult, songsOnly: songsOnly)
            guard !candidateSongs.isEmpty else { return nil }

            return Self.findBestCandidate(
                among: candidateSongs,
                targetTitle: targetTrack.title,
                targetArtist: targetTrack.artist,
                targetDuration: targetTrack.duration,
                strictAudioOnly: songsOnly
            )
        } catch {
            Log.search.error("Search query failed for matching '\(query)' (songsOnly=\(songsOnly)): \(error.localizedDescription)")
            return nil
        }
    }

    static func extractSongCandidates(from rawResult: [String: Any], songsOnly: Bool) -> [SongItem] {
        let sections = SearchParser.parseSearchResults(from: rawResult)
        var candidates: [SongItem] = []

        for section in sections {
            let sectionTitle = section.title.lowercased()
            if sectionTitle == "videos" || sectionTitle == "podcasts" || sectionTitle == "episodes" {
                continue
            }
            if !songsOnly && sectionTitle != "top result" && sectionTitle != "songs" {
                continue
            }
            for item in section.items {
                if case .song(let song) = item, !song.isPodcastEpisode {
                    candidates.append(song)
                }
            }
        }
        return candidates
    }

    /// Scores candidates strongly preferring official `MUSIC_VIDEO_TYPE_ATV` studio audio tracks
    /// over music videos (`OMV`/`UGC`), covers, karaoke, and mismatched durations.
    static func findBestCandidate(
        among candidates: [SongItem],
        targetTitle: String,
        targetArtist: String,
        targetDuration: Int,
        strictAudioOnly: Bool,
        excludeVideoId: String? = nil,
        minimumScore: Int = 60,
        allowLowConfidenceFallback: Bool = false
    ) -> SongItem? {
        let cleanTargetTitle = sanitizeTitle(targetTitle).lowercased()
        let normalizedTargetTitle = normalizeForComparison(cleanTargetTitle)
        let targetArtistTokens = artistTokens(from: targetArtist)

        guard !normalizedTargetTitle.isEmpty else { return nil }

        let pool: [SongItem]
        if let excludeVideoId {
            pool = candidates.filter { $0.videoId != excludeVideoId && !$0.isPodcastEpisode }
        } else {
            pool = candidates.filter { !$0.isPodcastEpisode }
        }
        guard !pool.isEmpty else { return nil }

        var bestCandidate: SongItem?
        var highestScore = Int.min

        for candidate in pool {
            let isCandidateVideo = SongCounterparts.isVideo(candidate)
            if strictAudioOnly && isCandidateVideo {
                continue
            }

            var score = 100
            let rawCandidateTitle = candidate.title.lowercased()
            let cleanCandidateTitle = sanitizeTitle(candidate.title).lowercased()
            let normalizedCandidateTitle = normalizeForComparison(cleanCandidateTitle)
            let candidateArtistText = candidate.artists.map(\.name).joined(separator: ", ")
            let candidateArtistTokens = artistTokens(from: candidateArtistText)

            // 1. Track type scoring (strongly prefer official studio audio ATV tracks)
            if candidate.musicVideoType == "MUSIC_VIDEO_TYPE_ATV" {
                score += 100
            } else if !isCandidateVideo {
                score += 30
            } else {
                score -= 120
            }

            // 2. Duration scoring
            if targetDuration > 0 && candidate.duration > 0 {
                let delta = abs(candidate.duration - targetDuration)
                if delta <= 4 {
                    score += 45
                } else if delta <= 8 {
                    score += 25
                } else if delta <= 15 {
                    score -= 10
                } else if delta <= 30 {
                    score -= 40
                } else {
                    score -= (delta * 3)
                }
            }

            // 3. Title matching
            if normalizedCandidateTitle == normalizedTargetTitle {
                score += 60
            } else if normalizedCandidateTitle.contains(normalizedTargetTitle) ||
                      normalizedTargetTitle.contains(normalizedCandidateTitle) {
                score += 25
            } else {
                score -= 60
            }

            // 4. Artist matching (token overlap handles multi-artist strings reliably)
            if !targetArtistTokens.isEmpty && !candidateArtistTokens.isEmpty {
                let overlap = targetArtistTokens.intersection(candidateArtistTokens)
                if !overlap.isEmpty {
                    let ratio = Double(overlap.count) / Double(min(targetArtistTokens.count, candidateArtistTokens.count))
                    score += Int(35.0 * ratio)
                } else if candidateArtistText.lowercased().contains(targetArtist.lowercased()) ||
                          targetArtist.lowercased().contains(candidateArtistText.lowercased()) {
                    score += 25
                } else {
                    score -= 50
                }
            }

            // 5. Penalties for covers, karaoke, instrumental, slowed/sped up unless requested
            let penalizedTerms = [
                "karaoke", "cover", "tribute", "instrumental",
                "slowed", "sped up", "nightcore", "8d audio", "remix", "live"
            ]
            for term in penalizedTerms {
                if rawCandidateTitle.contains(term) && !targetTitle.lowercased().contains(term) {
                    score -= (term == "karaoke" || term == "cover" || term == "tribute" || term == "instrumental") ? 150 : 80
                }
            }

            // Extra penalty for videos with mismatched runtime (intros/outros/skits)
            if isCandidateVideo && targetDuration > 0 && candidate.duration > 0 && abs(candidate.duration - targetDuration) > 8 {
                score -= 40
            }

            if score > highestScore {
                highestScore = score
                bestCandidate = candidate
            }
        }

        if highestScore >= minimumScore {
            return bestCandidate
        }

        if allowLowConfidenceFallback && !strictAudioOnly {
            return pool.first { !SongCounterparts.isVideo($0) } ?? pool.first
        }

        return nil
    }

    // MARK: - String Sanitization

    static func sanitizeTitle(_ title: String) -> String {
        var clean = title

        // Strip parenthetical/bracketed extras like (feat. ...), [Official Video], etc.
        let patterns = [
            #"\((feat\.|ft\.|with).*?\)"#,
            #"\[(feat\.|ft\.|with).*?\]"#,
            #"\((official|audio|lyric|lyrics|video|music video|hd|4k|hq|mv|visualizer|full song).*?\)"#,
            #"\[(official|audio|lyric|lyrics|video|music video|hd|4k|hq|mv|visualizer|full song).*?\]"#,
            #"\((from|soundtrack|ost).*?\)"#,
            #"\[(from|soundtrack|ost).*?\]"#,
            #"\((remastered|bonus track).*?\)"#,
            #"\[(remastered|bonus track).*?\]"#,
            #"- .*?remaster.*?"#
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
                clean = regex.stringByReplacingMatches(in: clean, options: [], range: range, withTemplate: "")
            }
        }

        return clean
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractPrimaryArtist(from artistText: String) -> String {
        let separators = [",", "&", "feat.", "ft.", " x ", "/"]
        var primary = artistText
        for sep in separators {
            if let idx = primary.range(of: sep, options: .caseInsensitive)?.lowerBound {
                primary = String(primary[..<idx])
            }
        }
        return primary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeForComparison(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func artistTokens(from artistText: String) -> Set<String> {
        let cleaned = artistText
            .replacingOccurrences(of: " - Topic", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "VEVO", with: "", options: .caseInsensitive)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let separators = CharacterSet(charactersIn: ",&/").union(.whitespacesAndNewlines)
        let stopWords: Set<String> = ["feat", "featuring", "ft", "and", "the", "x", "with"]
        return Set(
            cleaned.components(separatedBy: separators)
                .map { $0.components(separatedBy: CharacterSet.alphanumerics.inverted).joined() }
                .filter { $0.count >= 2 && !stopWords.contains($0) }
        )
    }
}
