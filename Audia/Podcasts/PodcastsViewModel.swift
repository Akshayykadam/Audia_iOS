//
//  PodcastsViewModel.swift
//  Audia
//

import Combine
import Foundation

/// A podcast episode surfaced on the Podcasts feed with optional show metadata.
struct PodcastFeedEpisode: Identifiable, Hashable {
    var id: String { episode.videoId }
    var episode: EpisodeItem
    var showTitle: String?
    var showBrowseId: String?

    @MainActor
    var songItem: SongItem {
        let channelUrl = PodcastChannelArtworkStore.shared.thumbnailURL(
            forBrowseId: showBrowseId,
            showTitle: showTitle
        )
        return SongItem(
            videoId: episode.videoId,
            title: episode.title,
            artists: showTitle.map { [YTArtist(name: $0, id: showBrowseId)] } ?? episode.artists,
            album: nil,
            albumId: nil,
            duration: episode.duration,
            thumbnailUrl: channelUrl,
            isExplicit: false,
            playlistId: nil,
            likeStatus: nil
        )
    }

    static func == (lhs: PodcastFeedEpisode, rhs: PodcastFeedEpisode) -> Bool {
        lhs.id == rhs.id && lhs.showTitle == rhs.showTitle && lhs.showBrowseId == rhs.showBrowseId
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(showTitle)
        hasher.combine(showBrowseId)
    }
}

/// An in-progress episode surfaced in Continue Listening.
struct ContinuePodcastEpisode: Identifiable {
    var id: String { entity.id }
    let entity: EpisodeEntity
    let position: EpisodePosition

    @MainActor
    var playbackEpisode: PodcastPlaybackEpisode {
        let channelUrl = PodcastChannelArtworkStore.shared.thumbnailURL(
            forBrowseId: entity.podcastId,
            showTitle: entity.podcastName
        ) ?? entity.thumbnailUrl
        return PodcastPlaybackEpisode(
            videoId: entity.id,
            title: entity.title,
            showTitle: entity.podcastName ?? "Podcast",
            showBrowseId: entity.podcastId,
            channelThumbnailUrl: channelUrl,
            duration: TimeInterval(entity.duration)
        )
    }

    var remainingText: String {
        let secs = Int(position.remaining.rounded())
        guard secs > 0 else { return "" }
        return "\(secs.wordsDuration) left"
    }
}

/// A parsed shelf from `FEmusic_podcasts`.
struct PodcastFeedSection: Identifiable {
    enum Kind {
        case shows([PodcastItem])
        case episodes([PodcastFeedEpisode])
    }

    let id: String
    let title: String
    let kind: Kind
}

enum PodcastSearchScope: String, CaseIterable, Identifiable {
    case all = "All"
    case shows = "Shows"
    case episodes = "Episodes"

    var id: String { rawValue }
}

@MainActor
final class PodcastsViewModel: ObservableObject {
    private static let podcastSearchParams = "EgWKAQJQAWoQEBEQEBAEEAMQBRAKEBUQCQ=="
    private static let episodeSearchParams = "EgWKAQJIAWoQEBEQEBAEEAMQBRAKEBUQCQ=="

    @Published var subscribedPodcasts: [PodcastEntity] = []
    @Published var continueListening: [ContinuePodcastEpisode] = []
    @Published var episodePositions: [String: EpisodePosition] = [:]
    @Published var sections: [PodcastFeedSection] = [] {
        didSet { rebuildFilterCache() }
    }
    @Published var selectedFilter: String = "All" {
        didSet { updateFilteredSections() }
    }
    @Published private(set) var cachedFilterChips: [String] = ["All"]
    @Published private(set) var cachedFilteredSections: [PodcastFeedSection] = []
    @Published var isLoading = true
    @Published var isRefreshing = false
    @Published var error: Error?

    // MARK: - Search State

    @Published var searchQuery: String = "" {
        didSet {
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty, hasActiveSearch {
                clearSearch()
            }
        }
    }
    @Published var submittedQuery: String = ""
    @Published var searchScope: PodcastSearchScope = .all
    @Published var searchShows: [PodcastItem] = []
    @Published var searchEpisodes: [PodcastFeedEpisode] = []
    @Published var isSearching = false
    @Published var searchError: Error?

    var hasActiveSearch: Bool {
        !submittedQuery.isEmpty || isSearching || searchError != nil
    }

    private var hasLoadedOnce = false
    private var searchTask: Task<Void, Never>?
    private let innerTube = InnerTubeClient.audiaShared

    var filterChips: [String] { cachedFilterChips }

    var filteredSections: [PodcastFeedSection] { cachedFilteredSections }

    private func rebuildFilterCache() {
        var chips = ["All"]
        if sections.contains(where: { if case .shows = $0.kind { return true } else { return false } }) {
            chips.append("Shows")
        }
        if sections.contains(where: { if case .episodes = $0.kind { return true } else { return false } }) {
            chips.append("Episodes")
        }
        for section in sections {
            if case .episodes = section.kind, !chips.contains(section.title) {
                chips.append(section.title)
            }
        }
        cachedFilterChips = chips
        if !chips.contains(selectedFilter) {
            selectedFilter = "All"
        }
        updateFilteredSections()
    }

    private func updateFilteredSections() {
        switch selectedFilter {
        case "All":
            cachedFilteredSections = sections
        case "Shows":
            cachedFilteredSections = sections.filter {
                if case .shows = $0.kind { return true }
                return false
            }
        case "Episodes":
            cachedFilteredSections = sections.filter {
                if case .episodes = $0.kind { return true }
                return false
            }
        default:
            cachedFilteredSections = sections.filter { $0.title == selectedFilter }
        }
    }

    func loadIfNeeded() async {
        await refreshLocalState()
        guard !hasLoadedOnce else { return }
        hasLoadedOnce = true
        await fetchPodcastsFeed()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        await refreshLocalState()
        if hasActiveSearch {
            await performSearch(query: submittedQuery)
        } else {
            await fetchPodcastsFeed()
        }
        isRefreshing = false
    }

    func refreshLocalState() async {
        async let showsTask = try? DatabaseService.shared.fetchAllPodcasts()
        async let positionsTask = EpisodePlaybackStore.shared.inProgressPositions(limit: 12)

        let shows = (await showsTask) ?? []
        let positions = await positionsTask
        subscribedPodcasts = shows

        for show in shows {
            PodcastChannelArtworkStore.shared.register(
                browseId: show.id,
                title: show.name,
                thumbnailUrl: show.thumbnailUrl
            )
        }

        let ids = positions.map(\.videoId)
        if let entities = try? await DatabaseService.shared.fetchEpisodes(ids: ids), !entities.isEmpty {
            let byId = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
            continueListening = positions.compactMap { entry in
                guard let entity = byId[entry.videoId], !entity.isPlayed else { return nil }
                return ContinuePodcastEpisode(entity: entity, position: entry.position)
            }
        } else {
            continueListening = []
        }

        let feedEpisodeIds = sections.flatMap { section -> [String] in
            if case .episodes(let eps) = section.kind { return eps.map(\.episode.videoId) }
            return []
        } + searchEpisodes.map(\.episode.videoId)
        if !feedEpisodeIds.isEmpty {
            episodePositions = await EpisodePlaybackStore.shared.positions(for: feedEpisodeIds)
        }
    }

    // MARK: - Playback (Dedicated Podcast Player Only)

    func playEpisode(_ feedEpisode: PodcastFeedEpisode, in shelfEpisodes: [PodcastFeedEpisode]) {
        let artworkStore = PodcastChannelArtworkStore.shared
        let items = shelfEpisodes.map { ep in
            PodcastPlaybackEpisode(
                feedEpisode: ep,
                channelThumbnailUrl: artworkStore.thumbnailURL(
                    forBrowseId: ep.showBrowseId,
                    showTitle: ep.showTitle
                )
            )
        }
        let target = PodcastPlaybackEpisode(
            feedEpisode: feedEpisode,
            channelThumbnailUrl: artworkStore.thumbnailURL(
                forBrowseId: feedEpisode.showBrowseId,
                showTitle: feedEpisode.showTitle
            )
        )
        PodcastPlayerController.shared.play(target, in: items)
    }

    func resumeEpisode(_ item: ContinuePodcastEpisode) {
        PodcastPlayerController.shared.play(
            item.playbackEpisode,
            in: [item.playbackEpisode],
            resumeOverride: item.position.position
        )
    }

    // MARK: - Podcast Search

    func submitSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return
        }
        searchTask?.cancel()
        submittedQuery = trimmed
        searchTask = Task {
            await performSearch(query: trimmed)
        }
    }

    func clearSearch() {
        searchTask?.cancel()
        searchQuery = ""
        submittedQuery = ""
        searchShows = []
        searchEpisodes = []
        isSearching = false
        searchError = nil
    }

    private func performSearch(query: String) async {
        isSearching = true
        searchError = nil

        do {
            async let showsJSON = innerTube.search(query: query, params: Self.podcastSearchParams)
            async let episodesJSON = innerTube.search(query: query, params: Self.episodeSearchParams)

            let (sJson, eJson) = try await (showsJSON, episodesJSON)
            guard !Task.isCancelled, submittedQuery == query else { return }

            let parsedShows = Self.parseSearchShows(from: sJson)
            let parsedEpisodes = Self.parseSearchEpisodes(from: eJson)

            for show in parsedShows {
                PodcastChannelArtworkStore.shared.register(
                    browseId: show.browseId,
                    title: show.title,
                    thumbnailUrl: show.thumbnailUrl
                )
            }

            searchShows = parsedShows
            searchEpisodes = parsedEpisodes
            let searchEpIds = parsedEpisodes.map(\.episode.videoId)
            if !searchEpIds.isEmpty {
                let searchPos = await EpisodePlaybackStore.shared.positions(for: searchEpIds)
                episodePositions.merge(searchPos) { _, new in new }
            }
            isSearching = false

            let missingIds = Set(parsedEpisodes.compactMap(\.showBrowseId))
            Task {
                for id in missingIds.prefix(10) {
                    await PodcastChannelArtworkStore.shared.resolveIfNeeded(browseId: id)
                }
                for (showId, group) in Dictionary(grouping: parsedEpisodes, by: { $0.showBrowseId ?? "" }) {
                    _ = await EpisodePlaybackStore.shared.syncKnownEpisodes(
                        group.map(\.episode),
                        podcastId: showId.isEmpty ? nil : showId,
                        podcastName: group.first?.showTitle
                    )
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            searchError = error
            isSearching = false
            Log.podcasts.error("Podcast search failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Feed Fetching & Parsing

    private func fetchPodcastsFeed() async {
        if sections.isEmpty {
            isLoading = true
        }
        error = nil
        do {
            let json = try await innerTube.browse(browseId: "FEmusic_podcasts")
            let parsed = Self.parsePodcastFeed(from: json)
            for section in parsed {
                switch section.kind {
                case .shows(let shows):
                    for show in shows {
                        PodcastChannelArtworkStore.shared.register(
                            browseId: show.browseId,
                            title: show.title,
                            thumbnailUrl: show.thumbnailUrl
                        )
                    }
                case .episodes(let feedEpisodes):
                    let models = feedEpisodes.map { feedEp -> EpisodeItem in
                        var ep = feedEp.episode
                        if let chUrl = PodcastChannelArtworkStore.shared.thumbnailURL(
                            forBrowseId: feedEp.showBrowseId,
                            showTitle: feedEp.showTitle
                        ) {
                            ep.thumbnailUrl = chUrl
                        }
                        return ep
                    }
                    let grouped = Dictionary(grouping: feedEpisodes) { $0.showBrowseId ?? "" }
                    for (showId, group) in grouped {
                        let items = group.map { feedEp -> EpisodeItem in
                            models.first(where: { $0.videoId == feedEp.episode.videoId }) ?? feedEp.episode
                        }
                        let showName = group.first?.showTitle
                        Task {
                            _ = await EpisodePlaybackStore.shared.syncKnownEpisodes(
                                items,
                                podcastId: showId.isEmpty ? nil : showId,
                                podcastName: showName
                            )
                        }
                    }
                }
            }
            sections = parsed
            let feedEpisodeIds = parsed.flatMap { section -> [String] in
                if case .episodes(let eps) = section.kind { return eps.map(\.episode.videoId) }
                return []
            }
            if !feedEpisodeIds.isEmpty {
                let feedPos = await EpisodePlaybackStore.shared.positions(for: feedEpisodeIds)
                episodePositions.merge(feedPos) { _, new in new }
            }
            let artworkURLs = parsed.flatMap { section -> [URL] in
                switch section.kind {
                case .shows(let shows):
                    return shows.compactMap(\.thumbnailUrl).compactMap(URL.init)
                case .episodes(let eps):
                    return eps.compactMap {
                        PodcastChannelArtworkStore.shared.thumbnailURL(forBrowseId: $0.showBrowseId, showTitle: $0.showTitle)
                    }.compactMap(URL.init)
                }
            } + subscribedPodcasts.compactMap(\.thumbnailUrl).compactMap(URL.init)
            if !artworkURLs.isEmpty {
                Task { await ImagePreloader.shared.preload(artworkURLs) }
            }
            isLoading = false
            Log.podcasts.debug("Loaded FEmusic_podcasts: \(parsed.count) section(s)")
        } catch {
            self.error = error
            isLoading = false
            Log.podcasts.error("Failed to load FEmusic_podcasts: \(error.localizedDescription)")
        }
    }

    static func parsePodcastFeed(from json: [String: Any]) -> [PodcastFeedSection] {
        guard let sectionList = BrowseLens.sectionList(json),
              let rawSections = sectionList["contents"] as? [[String: Any]] else {
            return []
        }

        var result: [PodcastFeedSection] = []
        for (index, item) in rawSections.enumerated() {
            guard let carousel = item["musicCarouselShelfRenderer"] as? [String: Any],
                  let header = carousel["header"] as? [String: Any],
                  let basicHeader = header["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any],
                  let title = InnerTubeJSON.runsText(basicHeader["title"] as? [String: Any]),
                  !title.isEmpty,
                  let contents = carousel["contents"] as? [[String: Any]] else {
                continue
            }

            var shows: [PodcastItem] = []
            var episodes: [PodcastFeedEpisode] = []

            for entry in contents {
                if let twoRow = entry["musicTwoRowItemRenderer"] as? [String: Any],
                   let show = PodcastItem.from(twoRow) {
                    shows.append(show)
                } else if let multiRow = entry["musicMultiRowListItemRenderer"] as? [String: Any],
                          let parsed = parseFeedMultiRowEpisode(multiRow) {
                    episodes.append(parsed)
                }
            }

            if !shows.isEmpty {
                result.append(PodcastFeedSection(id: "shows_\(index)_\(title)", title: title, kind: .shows(shows)))
            } else if !episodes.isEmpty {
                result.append(PodcastFeedSection(id: "episodes_\(index)_\(title)", title: title, kind: .episodes(episodes)))
            }
        }
        return result
    }

    private static func parseFeedMultiRowEpisode(_ renderer: [String: Any]) -> PodcastFeedEpisode? {
        guard var episode = PodcastDetailViewModel.parseMultiRowEpisode(renderer) else {
            return nil
        }

        var showTitle: String?
        var showBrowseId: String?
        if let secondTitle = renderer["secondTitle"] as? [String: Any],
           let runs = secondTitle["runs"] as? [[String: Any]],
           let first = runs.first {
            showTitle = (first["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let nav = first["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let bid = browse["browseId"] as? String {
                showBrowseId = bid
            }
        }

        if episode.artists.isEmpty, let showTitle, !showTitle.isEmpty {
            episode.artists = [YTArtist(name: showTitle, id: showBrowseId)]
        }

        return PodcastFeedEpisode(
            episode: episode,
            showTitle: showTitle,
            showBrowseId: showBrowseId
        )
    }

    // MARK: - Search Parsers

    private static func parseSearchShows(from json: [String: Any]) -> [PodcastItem] {
        guard let items = searchShelfItems(from: json) else { return [] }
        return items.compactMap { entry in
            guard let renderer = entry["musicResponsiveListItemRenderer"] as? [String: Any],
                  let nav = renderer["navigationEndpoint"] as? [String: Any],
                  let browse = nav["browseEndpoint"] as? [String: Any],
                  let browseId = browse["browseId"] as? String,
                  let flex = renderer["flexColumns"] as? [[String: Any]] else {
                return nil
            }
            let title = flexColumnText(flex, index: 0) ?? "Unknown Podcast"
            let author = flexColumnText(flex, index: 1)
            let thumb = extractListThumbnail(renderer)
            return PodcastItem(browseId: browseId, title: title, author: author, thumbnailUrl: thumb)
        }
    }

    private static func parseSearchEpisodes(from json: [String: Any]) -> [PodcastFeedEpisode] {
        guard let items = searchShelfItems(from: json) else { return [] }
        return items.compactMap { entry in
            guard let renderer = entry["musicResponsiveListItemRenderer"] as? [String: Any],
                  var episode = EpisodeItem.from(renderer) else {
                return nil
            }
            var showTitle: String?
            var showBrowseId: String?
            if let flex = renderer["flexColumns"] as? [[String: Any]], flex.count > 1 {
                let col = flex[1]
                let flexRenderer = (col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])
                    ?? (col["musicResponsiveListItemColumnRenderer"] as? [String: Any])
                if let runs = (flexRenderer?["text"] as? [String: Any])?["runs"] as? [[String: Any]] {
                    for run in runs {
                        if let nav = run["navigationEndpoint"] as? [String: Any],
                           let browse = nav["browseEndpoint"] as? [String: Any],
                           let bid = browse["browseId"] as? String {
                            showBrowseId = bid
                            showTitle = (run["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                            break
                        }
                    }
                    if showTitle == nil {
                        let cleanRuns = runs
                            .compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty && $0 != "•" }
                        if cleanRuns.count >= 2 {
                            showTitle = cleanRuns.last
                        }
                    }
                }
            }
            if episode.artists.isEmpty, let showTitle, !showTitle.isEmpty {
                episode.artists = [YTArtist(name: showTitle, id: showBrowseId)]
            }
            return PodcastFeedEpisode(
                episode: episode,
                showTitle: showTitle,
                showBrowseId: showBrowseId
            )
        }
    }

    private static func searchShelfItems(from json: [String: Any]) -> [[String: Any]]? {
        guard let contents = json["contents"] as? [String: Any],
              let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
              let tabs = tabbed["tabs"] as? [[String: Any]],
              let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
              let tabContent = firstTab["content"] as? [String: Any],
              let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
              let sections = sectionList["contents"] as? [[String: Any]] else {
            return nil
        }
        var collected: [[String: Any]] = []
        for sec in sections {
            if let shelf = sec["musicShelfRenderer"] as? [String: Any],
               let items = shelf["contents"] as? [[String: Any]] {
                collected.append(contentsOf: items)
            }
        }
        return collected
    }

    private static func flexColumnText(_ columns: [[String: Any]], index: Int) -> String? {
        guard columns.indices.contains(index) else { return nil }
        let col = columns[index]
        let renderer = (col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])
            ?? (col["musicResponsiveListItemColumnRenderer"] as? [String: Any])
        guard let text = renderer?["text"] as? [String: Any] else { return nil }
        return InnerTubeJSON.runsText(text)
    }

    private static func extractListThumbnail(_ renderer: [String: Any]) -> String? {
        guard let thumbContainer = renderer["thumbnail"] as? [String: Any],
              let musicThumb = thumbContainer["musicThumbnailRenderer"] as? [String: Any],
              let thumb = musicThumb["thumbnail"] as? [String: Any],
              let list = thumb["thumbnails"] as? [[String: Any]],
              let url = list.last?["url"] as? String else {
            return nil
        }
        return url
    }
}
