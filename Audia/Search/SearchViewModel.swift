//
//  SearchViewModel.swift
//  Audia
//

import Combine
import Foundation
import SwiftUI

/// Result ordering for the search screen.
enum SearchSort: String, CaseIterable {
    case relevant
    case date
    case recent
    case rating

    var title: String {
        switch self {
        case .relevant: return "Most Relevant"
        case .date: return "Date Released"
        case .recent: return "Recently Played"
        case .rating: return "Rating"
        }
    }
}
/// Drives the search screen.
///
/// Results belong to the last *submitted* query and stay visible until a
/// new submission replaces them.
@MainActor
final class SearchViewModel: ObservableObject {

    // MARK: - Phase

    enum Phase {
        /// Nothing submitted yet: recent searches / empty state.
        case idle
        /// User is actively typing: showing live suggestions.
        case suggestions
        /// Fetching results for the submitted query.
        case loading
        /// Showing results for the submitted query.
        case results
        /// Submitted query returned nothing.
        case noResults
        /// Submission failed.
        case failed
    }

    @Published private(set) var phase: Phase = .idle

    // MARK: - Field & results

    /// Live text of the search field.
    @Published var fieldText = "" {
        didSet {
            guard fieldText != oldValue else { return }
            handleFieldTextChange()
        }
    }

    /// Query whose results are currently held (if any).
    @Published private(set) var submittedQuery = ""

    @Published private(set) var results: [SearchSection] = []

    // MARK: - Suggestions

    @Published private(set) var querySuggestions: [String] = []
    @Published private(set) var entitySuggestions: [YTItem] = []
    @Published private(set) var isLoadingSuggestions = false

    private var debounceTask: Task<Void, Never>?
    private var suggestionsTask: Task<Void, Never>?

    /// Search history items that match the current query while typing.
    var matchingHistory: [SearchHistoryEntity] {
        let trimmed = fieldText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return [] }
        return searchHistory.filter { $0.query.lowercased().contains(trimmed) }
    }

    // MARK: - Local matches (populated per submission, for Library filter)

    @Published var localSongs: [SongEntity] = []
    @Published var localArtists: [ArtistEntity] = []
    @Published var localAlbums: [AlbumEntity] = []
    @Published var localPlaylists: [PlaylistEntity] = []

    // MARK: - Filtering & sorting

    @Published var selectedSectionFilter: String?
    @Published var isShowingLibrary = false

    /// Active result ordering (persisted).
    @Published var sort: SearchSort {
        didSet {
            guard sort != oldValue else { return }
            UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey)
            if sort == .recent {
                preloadRecencyMap()
            }
        }
    }

    /// Artist hero for artist queries (top result is an artist).
    @Published private(set) var heroArtist: ArtistItem?
    @Published private(set) var heroSongs: [SongItem] = []

    /// Latest play timestamp per videoId, for Recently Played sorting.
    /// Shared across instances — the search view model is recreated on tab
    /// visits, and without this every visit refetched + relogged.
    private static var sharedRecencyMap: [String: Date]?
    private static var recencyFetchInFlight = false
    private var recencyMap: [String: Date]? {
        get { Self.sharedRecencyMap }
        set { Self.sharedRecencyMap = newValue }
    }

    // MARK: - Idle browse content

    private static let cachedMoodsKey = "search.cachedMoods.v1"
    private static let cachedMoodThumbnailsKey = "search.cachedMoodThumbnails.v1"

    private static var sharedMoods: [MoodItem] = {
        guard let data = UserDefaults.standard.data(forKey: cachedMoodsKey),
              let decoded = try? JSONDecoder().decode([MoodItem].self, from: data) else {
            return []
        }
        return decoded
    }()

    static var sharedMoodThumbnails: [String: String] = {
        UserDefaults.standard.dictionary(forKey: cachedMoodThumbnailsKey) as? [String: String] ?? [:]
    }()

    private static var isPrefetchingIdle = false

    @Published private(set) var moods: [MoodItem] = SearchViewModel.sharedMoods
    @Published private(set) var moodThumbnails: [String: String] = SearchViewModel.sharedMoodThumbnails
    @Published private(set) var isLoadingIdleBrowse = false

    // MARK: - Submission outcome

    @Published var error: Error?

    // MARK: - History

    @Published var searchHistory: [SearchHistoryEntity] = []

    private var fetchTask: Task<Void, Never>?

    private static let historyKey = "Search.history"
    private static let historyNewestFirstKey = "Search.historyNewestFirst"
    private static let sortKey = "Search.sort"
    private static let maxHistoryEntries = 20

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.sortKey)
        sort = SearchSort(rawValue: raw ?? "") ?? .relevant
        loadSearchHistory()
        if sort == .recent {
            preloadRecencyMap()
        }
    }

    // MARK: - Derived content

    /// Canonical display order: top result first, then songs, albums, artists, videos, playlists.
    static let allDisplayOrder = ["Top result", "Songs", "Albums", "Artists", "Videos", "Playlists"]
    static var displayOrder: [String] {
        if SettingsStore.shared.audioOnlyMode {
            return ["Top result", "Songs", "Albums", "Artists", "Playlists"]
        }
        return allDisplayOrder
    }

    var availableFilters: [String] {
        var filters = ["Library"]
        let titles = Set(results.map(\.title))
        filters.append(contentsOf: Self.displayOrder.filter { titles.contains($0) })
        return filters.filter {
            let lower = $0.lowercased()
            return lower != "podcasts" && lower != "episodes"
        }
    }

    /// Results ordered for display, with the active sort applied to
    /// Songs/Videos (and Albums for Date Released).
    var displaySections: [SearchSection] {
        var baseResults = results.filter {
            let lower = $0.title.lowercased()
            return lower != "podcasts" && lower != "episodes"
        }
        if SettingsStore.shared.audioOnlyMode {
            baseResults = baseResults
                .filter { $0.title.lowercased() != "videos" }
                .map { section in
                    SearchSection(title: section.title, items: section.items.filter { !$0.isMusicVideo })
                }
                .filter { !$0.items.isEmpty }
        }
        let order = Self.displayOrder
        let ordered = order.compactMap { title in
            baseResults.first { $0.title == title }
        } + baseResults.filter { !order.contains($0.title) }
        return ordered.map { section in
            SearchSection(title: section.title, items: sortedItems(section))
        }
    }

    var filteredResults: [SearchSection] {
        if isShowingLibrary {
            return librarySections
        }
        guard let filter = selectedSectionFilter else { return displaySections }
        return displaySections.filter { $0.title == filter }
    }

    private var librarySections: [SearchSection] {
        var sections: [SearchSection] = []
        let songs = SettingsStore.shared.audioOnlyMode ? localSongs.filter { !$0.isVideo } : localSongs
        if !songs.isEmpty {
            sections.append(SearchSection(title: "Songs", items: songs.toSongItems().map(YTItem.song)))
        }
        if !localAlbums.isEmpty {
            sections.append(SearchSection(title: "Albums", items: localAlbums.map { YTItem.album(AlbumItem(entity: $0)) }))
        }
        if !localArtists.isEmpty {
            sections.append(SearchSection(title: "Artists", items: localArtists.map { YTItem.artist(ArtistItem(entity: $0)) }))
        }
        if !localPlaylists.isEmpty {
            sections.append(SearchSection(title: "Playlists", items: localPlaylists.map { YTItem.playlist(PlaylistItem(entity: $0)) }))
        }
        return sections
    }

    // MARK: - Sorting

    private func sortedItems(_ section: SearchSection) -> [YTItem] {
        switch section.title {
        case "Songs", "Videos":
            return sortSongs(section.items)
        case "Albums":
            // Only Date Released applies to albums (parsed release year).
            guard sort == .date else { return section.items }
            return stable(section.items) { year(of: $0) > year(of: $1) }
        default:
            return section.items
        }
    }

    private func sortSongs(_ items: [YTItem]) -> [YTItem] {
        switch sort {
        case .relevant:
            return items
        case .rating:
            // Search results expose view counts (not likes) — most-watched first.
            return stable(items) { rating(of: $0) > rating(of: $1) }
        case .date:
            return stable(items) { year(of: $0) > year(of: $1) }
        case .recent:
            return stable(items) { recency(of: $0) > recency(of: $1) }
        }
    }

    /// Stable sort: ties keep their original (relevance) order.
    private func stable(_ items: [YTItem], by areInIncreasingOrder: (YTItem, YTItem) -> Bool) -> [YTItem] {
        items.enumerated()
            .sorted { lhs, rhs in
                if areInIncreasingOrder(lhs.element, rhs.element) { return true }
                if areInIncreasingOrder(rhs.element, lhs.element) { return false }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private func rating(of item: YTItem) -> Int64 {
        switch item {
        case .song(let s): return s.viewCount ?? -1
        default: return -1
        }
    }

    private func year(of item: YTItem) -> Int {
        switch item {
        case .song(let s): return s.year ?? -1
        case .album(let a): return a.year ?? -1
        default: return -1
        }
    }

    private func recency(of item: YTItem) -> Date {
        guard let id = item.videoId, let map = recencyMap else { return .distantPast }
        return map[id] ?? .distantPast
    }

    private func preloadRecencyMap() {
        guard recencyMap == nil, !Self.recencyFetchInFlight else { return }
        Self.recencyFetchInFlight = true
        Task { [weak self] in
            defer { Self.recencyFetchInFlight = false }
            guard let entries = try? await DatabaseService.shared.fetchHistory(limit: 200) else {
                Log.search.error("Recency map failed: history fetch threw")
                return
            }
            var map: [String: Date] = [:]
            for entry in entries {
                let id = entry.event.songId
                let date = entry.event.timestamp
                if let existing = map[id] {
                    map[id] = max(existing, date)
                } else {
                    map[id] = date
                }
            }
            self?.recencyMap = map
        }
    }

    // MARK: - Submission

    /// Submits the given text (or the current field text).
    func submit(_ text: String? = nil) {
        debounceTask?.cancel()
        suggestionsTask?.cancel()

        if let text {
            fieldText = text
        }

        let query = fieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        Log.search.debug("Submit query='\(query)' sort=\(sort.title)")

        // Enter .loading FIRST so clearing the field below is treated as part
        // of the submission rather than as new composition input.
        phase = .loading
        submittedQuery = query
        error = nil
        selectedSectionFilter = nil
        isShowingLibrary = false
        heroArtist = nil
        heroSongs = []
        querySuggestions = []
        entitySuggestions = []

        updateHistory(query: query)
        cancelTasks()

        fetchTask = Task { [weak self] in
            await self?.fetchResults(for: query)
        }
    }

    private func fetchResults(for query: String) async {
        do {
            async let localResults = try? SearchService.shared.localSearch(query: query)
            let searchRaw = try await SearchService.shared.search(query: query)
            guard query == submittedQuery else { return }

            if let local = await localResults {
                localSongs = local.songs
                localArtists = local.artists
                localAlbums = local.albums
                localPlaylists = local.playlists
            }

            results = SearchParser.parseSearchResults(from: searchRaw)
            selectedSectionFilter = nil
            isShowingLibrary = false
            extractHero()
            let summary = results.map { "\($0.title):\($0.items.count)" }.joined(separator: ", ")
            Log.search.debug("Results for '\(query)': [\(summary)] hero=\(heroArtist?.name ?? "none") heroSongs=\(heroSongs.count)")
            phase = results.isEmpty && heroArtist == nil ? .noResults : .results
        } catch {
            guard query == submittedQuery else { return }
            if !Self.isCancellation(error) {
                Log.search.error("Submit failed: \(error)")
                self.error = error
                phase = .failed
            }
        }
    }

    /// Artist-first layout: when the top result is an artist, lift it (plus
    /// its top songs from the same card) into the hero and remove them from
    /// the flat sections so nothing shows twice.
    private func extractHero() {
        heroArtist = nil
        heroSongs = []
        guard let index = results.firstIndex(where: { section in
            if case .artist = section.items.first { return true }
            return false
        }) else { return }
        guard case .artist(let artist) = results[index].items.first else { return }
        heroArtist = artist
        heroSongs = results[index].items.dropFirst().compactMap { item in
            if case .song(let song) = item {
                if SettingsStore.shared.audioOnlyMode && song.isMusicVideo {
                    return nil
                }
                return song
            }
            return nil
        }
        let remaining = results[index].items.filter { item in
            if case .artist = item { return false }
            if case .song(let song) = item { return !heroSongs.contains(where: { $0.videoId == song.videoId }) }
            return true
        }
        if remaining.isEmpty {
            results.remove(at: index)
        } else {
            results[index].items = remaining
        }
    }

    // MARK: - Field changes

    private func handleFieldTextChange() {
        debounceTask?.cancel()
        suggestionsTask?.cancel()

        let trimmed = fieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            resetToIdle()
            return
        }

        if phase != .loading {
            phase = .suggestions
        }

        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000) // 250ms debounce
            guard !Task.isCancelled, let self else { return }
            await self.fetchSuggestions(for: trimmed)
        }
    }

    private func fetchSuggestions(for query: String) async {
        isLoadingSuggestions = true
        defer { isLoadingSuggestions = false }

        do {
            let result = try await SearchService.shared.suggestions(query: query)
            guard !Task.isCancelled, fieldText.trimmingCharacters(in: .whitespacesAndNewlines) == query else {
                return
            }
            querySuggestions = result.queries
            entitySuggestions = SettingsStore.shared.audioOnlyMode
                ? result.entities.filter { !$0.isMusicVideo }
                : result.entities
        } catch {
            guard !Self.isCancellation(error) else { return }
            Log.search.error("Suggestions failed: \(error)")
        }
    }

    /// Clears any shown results and returns to the recent-searches state.
    private func resetToIdle() {
        cancelTasks()
        submittedQuery = ""
        results = []
        localSongs = []
        localArtists = []
        localAlbums = []
        localPlaylists = []
        selectedSectionFilter = nil
        isShowingLibrary = false
        heroArtist = nil
        heroSongs = []
        querySuggestions = []
        entitySuggestions = []
        error = nil
        phase = .idle
    }

    /// Record a query in history (e.g. When tapping an entity suggestion).
    func recordHistory(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateHistory(query: trimmed)
    }

    // MARK: - History

    func loadSearchHistory() {
        var queries = UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []

        if !UserDefaults.standard.bool(forKey: Self.historyNewestFirstKey) {
            queries.reverse()
            UserDefaults.standard.set(queries, forKey: Self.historyKey)
            UserDefaults.standard.set(true, forKey: Self.historyNewestFirstKey)
        }

        searchHistory = queries.map { SearchHistoryEntity(query: $0, timestamp: Date()) }
    }

    func clearSearchHistory() {
        searchHistory = []
        saveHistory()
    }

    func deleteSearchHistoryEntry(_ entry: SearchHistoryEntity) {
        searchHistory.removeAll { $0.query == entry.query }
        saveHistory()
    }

    private func updateHistory(query: String) {
        guard SettingsStore.shared.trackSearchHistory else { return }

        var queries = searchHistory.map(\.query)
        if let index = queries.firstIndex(of: query) {
            queries.remove(at: index)
        }
        queries.insert(query, at: 0)

        if queries.count > Self.maxHistoryEntries {
            queries.removeLast()
        }

        UserDefaults.standard.set(queries, forKey: Self.historyKey)
        UserDefaults.standard.set(true, forKey: Self.historyNewestFirstKey)
        searchHistory = queries.map { SearchHistoryEntity(query: $0, timestamp: Date()) }
    }

    private func saveHistory() {
        UserDefaults.standard.set(searchHistory.map(\.query), forKey: Self.historyKey)
    }

    // MARK: - Idle Discovery

    /// Prefetches moods and thumbnails in the background on app launch so
    /// opening the Search tab is instantaneous.
    static func prefetchIdleContent() {
        guard sharedMoods.isEmpty, !isPrefetchingIdle else {
            if !sharedMoods.isEmpty {
                let urls = sharedMoodThumbnails.values.compactMap(URL.init)
                if !urls.isEmpty {
                    Task { await ImagePreloader.shared.preload(urls) }
                }
            }
            return
        }
        isPrefetchingIdle = true
        Task {
            defer { isPrefetchingIdle = false }
            let region = SettingsStore.shared.contentCountry
            let locale = YouTubeLocale(gl: region, hl: "en")
            guard let exploreJson = try? await InnerTubeClient.audiaShared.browse(
                browseId: HomePageParser.exploreBrowseId,
                formData: ["selectedValues": [region]],
                locale: locale
            ) else { return }
            let parsed = HomePageParser.parseExploreSections(from: exploreJson)
            guard let moodSection = parsed.first(where: { $0.kind == .moods }) else { return }
            saveMoodsToCache(moodSection.moods)
            await prefetchThumbnails(for: Array(moodSection.moods.prefix(12)))
        }
    }

    private static func saveMoodsToCache(_ items: [MoodItem]) {
        sharedMoods = items
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: cachedMoodsKey)
        }
    }

    static func saveThumbnailsToCache(_ map: [String: String]) {
        sharedMoodThumbnails.merge(map) { _, new in new }
        UserDefaults.standard.set(sharedMoodThumbnails, forKey: cachedMoodThumbnailsKey)
    }

    private static func prefetchThumbnails(for subset: [MoodItem]) async {
        let missing = subset.filter { sharedMoodThumbnails[$0.id] == nil }
        guard !missing.isEmpty else { return }
        var loaded: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for mood in missing {
                group.addTask {
                    let url = await fetchWikimediaThumbnail(for: mood.title)
                    return (mood.id, url)
                }
            }
            for await (id, url) in group {
                if let url {
                    loaded[id] = url
                }
            }
        }
        guard !loaded.isEmpty else { return }
        saveThumbnailsToCache(loaded)
        let urls = loaded.values.compactMap(URL.init)
        await ImagePreloader.shared.preload(urls)
    }

    func loadIdleContent() {
        if !Self.sharedMoods.isEmpty {
            moods = Self.sharedMoods
            moodThumbnails = Self.sharedMoodThumbnails
            if Self.sharedMoodThumbnails.count < min(12, moods.count) {
                loadMoodThumbnails(for: Array(moods.prefix(12)))
            }
            return
        }

        guard !isLoadingIdleBrowse else { return }
        isLoadingIdleBrowse = true

        Task {
            defer { isLoadingIdleBrowse = false }
            let region = SettingsStore.shared.contentCountry
            let locale = YouTubeLocale(gl: region, hl: "en")

            if let exploreJson = try? await InnerTubeClient.audiaShared.browse(
                browseId: HomePageParser.exploreBrowseId,
                formData: ["selectedValues": [region]],
                locale: locale
            ) {
                let parsed = HomePageParser.parseExploreSections(from: exploreJson)
                if let moodSection = parsed.first(where: { $0.kind == .moods }) {
                    Self.saveMoodsToCache(moodSection.moods)
                    moods = moodSection.moods
                    loadMoodThumbnails(for: Array(moodSection.moods.prefix(12)))
                }
            }
        }
    }

    private func loadMoodThumbnails(for subset: [MoodItem]) {
        let missing = subset.filter { Self.sharedMoodThumbnails[$0.id] == nil }
        guard !missing.isEmpty else { return }

        Task {
            await Self.prefetchThumbnails(for: missing)
            moodThumbnails = Self.sharedMoodThumbnails
        }
    }

    static func fetchWikimediaThumbnail(for moodTitle: String) async -> String? {
        let query = wikimediaQuery(for: moodTitle)
        var components = URLComponents(string: "https://commons.wikimedia.org/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrnamespace", value: "6"),
            URLQueryItem(name: "gsrsearch", value: "\(query) filetype:bitmap"),
            URLQueryItem(name: "gsrlimit", value: "1"),
            URLQueryItem(name: "prop", value: "imageinfo"),
            URLQueryItem(name: "iiprop", value: "url"),
            URLQueryItem(name: "iiurlwidth", value: "500"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Audia/1.0", forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = json["query"] as? [String: Any],
              let pages = queryObj["pages"] as? [String: Any] else {
            return nil
        }
        for value in pages.values {
            if let page = value as? [String: Any],
               let info = (page["imageinfo"] as? [[String: Any]])?.first,
               let thumb = info["thumburl"] as? String {
                return thumb
            }
        }
        return nil
    }

    private static func wikimediaQuery(for title: String) -> String {
        let lower = title.lowercased()
        if lower.contains("chill") || lower.contains("relax") { return "ocean sunset calm" }
        if lower.contains("commute") || lower.contains("drive") { return "city highway night lights" }
        if lower.contains("energ") { return "lightning storm sky" }
        if lower.contains("feel good") || lower.contains("happy") { return "sunlight golden meadow" }
        if lower.contains("focus") || lower.contains("study") { return "headphones music" }
        if lower.contains("gaming") { return "neon arcade" }
        if lower.contains("party") || lower.contains("dance") { return "concert crowd lights" }
        if lower.contains("romance") || lower.contains("love") { return "red rose" }
        if lower.contains("sleep") || lower.contains("night") { return "night sky stars" }
        if lower.contains("workout") || lower.contains("gym") { return "gym workout" }
        if lower.contains("sad") { return "rain window" }
        if lower.contains("rock") || lower.contains("metal") { return "electric guitar stage" }
        if lower.contains("jazz") { return "saxophone jazz" }
        if lower.contains("classical") || lower.contains("piano") { return "grand piano" }
        if lower.contains("hip-hop") || lower.contains("hip hop") || lower.contains("rap") { return "microphone studio" }
        if lower.contains("pop") { return "singer concert stage" }
        if lower.contains("electronic") || lower.contains("edm") { return "dj turntable club" }
        return "\(title) music"
    }

    // MARK: - Private helpers

    private func cancelTasks() {
        debounceTask?.cancel()
        suggestionsTask?.cancel()
        fetchTask?.cancel()
    }

    private static func isCancellation(_ error: Error) -> Bool {
        (error as? URLError)?.code == .cancelled || error is CancellationError
    }
}
