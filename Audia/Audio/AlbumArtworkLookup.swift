//
//  AlbumArtworkLookup.swift
//  Audia
//
//  Resolves official square music album artwork for playing tracks that only
//  have 16:9 YouTube video thumbnails (e.g. OMV/UGC music videos or ytimg URLs).
//

import Combine
import Foundation
import SwiftyTube
import UIKit

@MainActor
final class AlbumArtworkStore: ObservableObject {
    static let shared = AlbumArtworkStore()

    @Published private(set) var urlsByVideoId: [String: String]
    private var metadataByVideoId: [String: (title: String, artist: String)] = [:]
    private var skippedVideoIds: Set<String> = []
    private var inFlightVideoIds: Set<String> = []

    private init() {
        urlsByVideoId = UserDefaults.standard.dictionary(forKey: AlbumArtworkLookup.cacheKey) as? [String: String] ?? [:]
    }

    static func extractYouTubeVideoId(from urlString: String?) -> String? {
        guard let urlString, !urlString.isEmpty else { return nil }
        let lower = urlString.lowercased()
        guard lower.contains("ytimg.com") || lower.contains("img.youtube.com"),
              let components = URLComponents(string: urlString) else {
            return nil
        }
        let segments = components.path.split(separator: "/").map(String.init)
        for marker in ["vi", "vi_webp"] {
            if let idx = segments.firstIndex(of: marker), segments.indices.contains(idx + 1) {
                let id = segments[idx + 1]
                if !id.isEmpty {
                    return id
                }
            }
        }
        return nil
    }

    func resolvedURL(for rawURL: String?) -> String? {
        guard let videoId = Self.extractYouTubeVideoId(from: rawURL) else { return nil }
        return urlsByVideoId[videoId]
    }

    func resolvedURL(for song: SongItem) -> String? {
        if let hit = urlsByVideoId[song.videoId] {
            return hit
        }
        return resolvedURL(for: song.thumbnailUrl) ?? song.thumbnailUrl
    }

    func record(urlString: String, for videoId: String) {
        if urlsByVideoId[videoId] != urlString {
            urlsByVideoId[videoId] = urlString
        }
        skippedVideoIds.remove(videoId)
    }

    func registerSongMetadata(_ song: SongItem) {
        if song.isPodcastEpisode {
            skippedVideoIds.insert(song.videoId)
            return
        }
        let trimmedTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, trimmedTitle.lowercased() != "loading..." else { return }
        let artist = song.artists.map(\.name).joined(separator: ", ")
        if metadataByVideoId.count > 1000 {
            metadataByVideoId.removeAll(keepingCapacity: true)
        }
        metadataByVideoId[song.videoId] = (trimmedTitle, artist)
    }

    func resolveIfNeeded(for rawURL: String?, song: SongItem? = nil) {
        if let song {
            registerSongMetadata(song)
            guard !song.isPodcastEpisode else { return }
            let effectiveThumb = rawURL ?? song.thumbnailUrl
            let shouldLookup = AlbumArtworkLookup.isLikelyVideoThumbnail(effectiveThumb)
                || song.isMusicVideo
                || (song.musicVideoType != nil && song.musicVideoType != "MUSIC_VIDEO_TYPE_ATV")
            guard shouldLookup else { return }
            triggerLookup(videoId: song.videoId)
            return
        }

        guard AlbumArtworkLookup.isLikelyVideoThumbnail(rawURL),
              let videoId = Self.extractYouTubeVideoId(from: rawURL) else {
            return
        }
        triggerLookup(videoId: videoId)
    }

    private func triggerLookup(videoId: String) {
        guard urlsByVideoId[videoId] == nil,
              !skippedVideoIds.contains(videoId),
              !inFlightVideoIds.contains(videoId) else {
            return
        }
        inFlightVideoIds.insert(videoId)

        let knownMetadata = metadataByVideoId[videoId]
            ?? NowPlaying.shared.queueSongs.first(where: { $0.videoId == videoId }).flatMap { song -> (String, String)? in
                guard !song.isPodcastEpisode else { return nil }
                let trimmed = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.lowercased() != "loading..." else { return nil }
                return (trimmed, song.artists.map(\.name).joined(separator: ", "))
            }

        Task {
            let resolved: String?
            if let knownMetadata {
                resolved = await AlbumArtworkLookup.shared.resolveAlbumArtURL(
                    videoId: videoId,
                    title: knownMetadata.0,
                    artist: knownMetadata.1
                )
            } else {
                resolved = await AlbumArtworkLookup.shared.resolveAlbumArtURL(videoId: videoId)
            }
            inFlightVideoIds.remove(videoId)
            if let resolved {
                record(urlString: resolved, for: videoId)
            } else {
                skippedVideoIds.insert(videoId)
            }
        }
    }
}

actor AlbumArtworkLookup {
    static let shared = AlbumArtworkLookup()

    static let cacheKey = "audio.albumArtworkByVideoId.v1"
    private static let ytmSongsParams = "EgWKAQIIAWoMEAMQBBAJEAoQBRAV"
    private static let maxConcurrentLookups = 3

    private var cache: [String: String]
    private var inflight: [String: Task<String?, Never>] = [:]
    private var failedVideoIds: Set<String> = []
    private var activeLookups = 0
    private var lookupWaiters: [CheckedContinuation<Void, Never>] = []

    private init() {
        cache = UserDefaults.standard.dictionary(forKey: Self.cacheKey) as? [String: String] ?? [:]
    }

    func cachedURL(for videoId: String) -> String? {
        cache[videoId]
    }

    nonisolated static func isLikelyVideoThumbnail(_ urlString: String?) -> Bool {
        guard let lower = urlString?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty else {
            return true
        }
        return lower.contains("ytimg.com") || lower.contains("img.youtube.com")
    }

    nonisolated static func isSquareImage(_ image: UIImage) -> Bool {
        let w = image.size.width
        let h = image.size.height
        guard w > 0, h > 0 else { return false }
        let ratio = max(w / h, h / w)
        return ratio <= 1.15
    }

    /// Resolves using YouTube oEmbed metadata when caller only has a `videoId` or `ytimg` URL.
    func resolveAlbumArtURL(videoId: String) async -> String? {
        if let hit = cache[videoId] {
            return hit
        }
        if failedVideoIds.contains(videoId) {
            return nil
        }
        if let existing = inflight[videoId] {
            return await existing.value
        }
        guard let meta = await fetchOEmbedMetadata(videoId: videoId) else {
            failedVideoIds.insert(videoId)
            return nil
        }
        return await resolveAlbumArtURL(videoId: videoId, title: meta.title, artist: meta.author)
    }

    /// Resolves and caches a high-resolution square album art URL for `videoId`.
    func resolveAlbumArtURL(videoId: String, title: String, artist: String) async -> String? {
        if let hit = cache[videoId] {
            return hit
        }
        if failedVideoIds.contains(videoId) {
            return nil
        }
        if let existing = inflight[videoId] {
            return await existing.value
        }

        let task = Task<String?, Never> { [self] in
            await acquireLookupSlot()
            defer { Task { await self.releaseLookupSlot() } }
            return await performLookup(videoId: videoId, title: title, artist: artist)
        }
        inflight[videoId] = task
        let result = await task.value
        inflight.removeValue(forKey: videoId)

        if let result {
            cache[videoId] = result
            persistCache()
            await AlbumArtworkStore.shared.record(urlString: result, for: videoId)
        } else {
            failedVideoIds.insert(videoId)
        }
        return result
    }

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

    private struct OEmbedResponse: Decodable {
        let title: String?
        let author_name: String?
    }

    private func fetchOEmbedMetadata(videoId: String) async -> (title: String, author: String)? {
        guard var components = URLComponents(string: "https://www.youtube.com/oembed") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoId)"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(OEmbedResponse.self, from: data)
            let title = (decoded.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let author = (decoded.author_name ?? "")
                .replacingOccurrences(of: " - Topic", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (title, author)
        } catch {
            return nil
        }
    }

    private func performLookup(videoId: String, title: String, artist: String) async -> String? {
        let queries = Self.buildSearchQueries(title: title, artist: artist)
        let targetTitle = Self.sanitizeTrackTitle(title)
        guard !queries.isEmpty, !targetTitle.isEmpty else { return nil }

        // 1. Try YouTube Music Songs search (returns official ATV square googleusercontent covers).
        for query in queries {
            if let ytmCover = await searchYTMSongs(query: query, targetTitle: targetTitle) {
                return ytmCover
            }
        }

        // 2. Fallback to iTunes Search API for official 1000x1000 album covers.
        for query in queries {
            if let itunesCover = await searchITunes(query: query, targetTitle: targetTitle) {
                return itunesCover
            }
        }

        return nil
    }

    // MARK: - YouTube Music Songs Lookup

    private func searchYTMSongs(query: String, targetTitle: String) async -> String? {
        do {
            let json = try await InnerTubeClient.audiaShared.search(
                query: query,
                params: Self.ytmSongsParams,
                client: .webRemix
            )
            let sections = SearchParser.parseSearchResults(from: json)
            let songs = sections.flatMap(\.items).compactMap { item -> SongItem? in
                if case .song(let song) = item { return song }
                return nil
            }
            for song in songs where song.isVideo != true {
                guard let rawThumb = song.thumbnailUrl,
                      rawThumb.contains("googleusercontent.com") || rawThumb.contains("ggpht.com"),
                      Self.titlesCompatible(candidate: song.title, target: targetTitle) else {
                    continue
                }
                return ArtworkURLs.sized(rawThumb, width: 1200, height: 1200)
                    ?? ArtworkURLs.highRes(rawThumb)
                    ?? rawThumb
            }
        } catch {
            Log.nowPlaying.debug("YTM album art lookup failed: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - iTunes Search API Fallback

    private struct ITunesSearchResponse: Decodable {
        let results: [ITunesTrack]
    }

    private struct ITunesTrack: Decodable {
        let trackName: String?
        let artistName: String?
        let artworkUrl100: String?
    }

    private func searchITunes(query: String, targetTitle: String) async -> String? {
        guard var components = URLComponents(string: "https://itunes.apple.com/search") else {
            return nil
        }
        let country = SettingsStore.shared.contentCountry
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "6"),
            URLQueryItem(name: "country", value: country.isEmpty ? "US" : country)
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            for track in decoded.results {
                guard let trackName = track.trackName,
                      let art100 = track.artworkUrl100,
                      Self.titlesCompatible(candidate: trackName, target: targetTitle) else {
                    continue
                }
                return art100.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")
            }
        } catch {
            Log.nowPlaying.debug("iTunes album art lookup failed: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Query & Title Matching Helpers

    private static func buildSearchQueries(title: String, artist: String) -> [String] {
        let cleanedTitle = sanitizeTrackTitle(title)
        guard !cleanedTitle.isEmpty, cleanedTitle.lowercased() != "loading..." else { return [] }

        let cleanedArtist = sanitizeArtistForQuery(artist)
        var queries: [String] = []
        if !cleanedArtist.isEmpty && !cleanedTitle.lowercased().contains(cleanedArtist.lowercased()) {
            queries.append("\(cleanedTitle) \(cleanedArtist)")
        }
        queries.append(cleanedTitle)

        // If title contains pipe-separated segments (e.g. "Song | Actor | Singer | Movie"),
        // also try the leading song segment + singer if present.
        if title.contains("|") {
            let parts = title
                .components(separatedBy: "|")
                .map { sanitizeTrackTitle($0) }
                .filter { !$0.isEmpty }
            if let head = parts.first, head != cleanedTitle {
                if !cleanedArtist.isEmpty {
                    queries.append("\(head) \(cleanedArtist)")
                }
                queries.append(head)
            }
        }

        var seen: Set<String> = []
        return queries.filter { seen.insert($0.lowercased()).inserted }
    }

    private static func sanitizeTrackTitle(_ raw: String) -> String {
        var text = raw
        if let pipeIdx = text.firstIndex(of: "|") {
            text = String(text[..<pipeIdx])
        }
        let patterns = [
            #"\s*[\(\[]\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics?|visualizer|full\s*(?:video\s*)?song|video\s*song|hd|4k|8k|remastered(?:\s*\d{4})?|explicit|clean|with\s*lyrics)\s*[\)\]]"#,
            #"\s*-\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|video\s*song).*$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeArtistForQuery(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let genericChannels = [
            "sony music", "t-series", "zee music", "tips official", "yrf",
            "saregama", "speed records", "vevo", "worldstarhiphop", "trap nation",
            "colors", "ultra bollywood", "shemaroo", "eros now"
        ]
        let lower = trimmed.lowercased()
        if genericChannels.contains(where: { lower.contains($0) }) {
            return ""
        }
        return trimmed
    }

    private static func titlesCompatible(candidate: String, target: String) -> Bool {
        let candidateTokens = normalizedTokens(sanitizeTrackTitle(candidate))
        let targetTokens = normalizedTokens(sanitizeTrackTitle(target))
        guard !candidateTokens.isEmpty, !targetTokens.isEmpty else { return false }

        let targetSet = Set(targetTokens)
        let candidateSet = Set(candidateTokens)
        let overlap = targetSet.intersection(candidateSet).count
        let needed = min(targetSet.count, max(1, (targetSet.count + 1) / 2))
        return overlap >= needed
    }

    private static func normalizedTokens(_ text: String) -> [String] {
        let stopWords: Set<String> = ["feat", "ft", "featuring", "from", "the", "a", "an", "and", "with", "ver", "version"]
        return text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
    }

    private func persistCache() {
        if cache.count > 500 {
            cache = Dictionary(uniqueKeysWithValues: cache.prefix(350).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(cache, forKey: Self.cacheKey)
    }
}
