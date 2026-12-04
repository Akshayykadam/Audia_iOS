//
//  PodcastDetailView.swift
//  Audia
//

import Nuke
import SwiftUI

// MARK: - View Model

@MainActor
@Observable
final class PodcastScrollBarState {
    var progress: CGFloat = 0
}

@MainActor
@Observable
final class PodcastDetailViewModel {
    let browseId: String
    var podcast: PodcastDetailInfo?
    var isLoading = true
    var error: Error?
    var isSubscribed = false
    var episodePositions: [String: EpisodePosition] = [:]

    private let innerTube = InnerTubeClient.audiaShared

    init(browseId: String) {
        self.browseId = browseId
    }

    func load() async {
        isLoading = true
        error = nil

        do {
            let json = try await innerTube.browse(browseId: browseId)
            let parsed = Self.parsePodcastDetail(from: json, browseId: browseId)
            Log.podcastDetail.debug("title=\(parsed.title) author=\(parsed.author ?? "nil") episodes=\(parsed.episodes.count)")
            PodcastChannelArtworkStore.shared.register(
                browseId: browseId,
                title: parsed.title,
                thumbnailUrl: parsed.thumbnailUrl
            )
            podcast = parsed
            let ids = parsed.episodes.map(\.videoId)
            episodePositions = await EpisodePlaybackStore.shared.positions(for: ids)
            isLoading = false
            if let thumb = parsed.thumbnailUrl, let url = URL(string: thumb) {
                Task { await ImagePreloader.shared.preload([url]) }
            }
            await refreshSubscribedState()
            // Seed from the remote subscribed state when nothing is stored locally yet.
            if parsed.isSubscribed {
                let local: PodcastEntity? = try? await DatabaseService.shared.fetchOne(PodcastEntity.self, key: browseId)
                if local?.subscribedAt == nil {
                    isSubscribed = true
                    let entity = PodcastEntity(
                        id: browseId,
                        name: parsed.title,
                        thumbnailUrl: parsed.thumbnailUrl ?? local?.thumbnailUrl,
                        subscribedAt: Date()
                    )
                    try? await DatabaseService.shared.save(entity)
                    NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
                }
            }

            let channelStampedEpisodes = parsed.episodes.map { ep -> EpisodeItem in
                var copy = ep
                copy.thumbnailUrl = parsed.thumbnailUrl
                return copy
            }
            let fresh = await EpisodePlaybackStore.shared.syncKnownEpisodes(
                channelStampedEpisodes, podcastId: browseId, podcastName: parsed.title
            )
            if SettingsStore.shared.autoDownloadNewEpisodes, !fresh.isEmpty {
                for episode in fresh.prefix(10) {
                    await DownloadManager.shared.download(song: episode.toSongItem())
                }
            }
        } catch {
            self.error = error
            isLoading = false
        }
    }

    func refreshEpisodePositions() async {
        guard let ids = podcast?.episodes.map(\.videoId), !ids.isEmpty else { return }
        episodePositions = await EpisodePlaybackStore.shared.positions(for: ids)
    }

    func refreshSubscribedState() async {
        let entity = try? await DatabaseService.shared.fetchOne(PodcastEntity.self, key: browseId)
        isSubscribed = entity?.subscribedAt != nil
    }

    func toggleSubscribe() async {
        guard let podcast else { return }
        let currentlySubscribed = isSubscribed
        isSubscribed = !currentlySubscribed
        do {
            if currentlySubscribed {
                try await SyncBridge.mutations.unsubscribePodcast(browseId: browseId)
            } else {
                try await SyncBridge.mutations.subscribePodcast(
                    browseId: browseId,
                    name: podcast.title,
                    thumbnailUrl: podcast.thumbnailUrl
                )
            }
        } catch {
            Log.podcastDetail.error("Remote toggle subscribe failed (falling back to local DB): \(error)")
            let existing: PodcastEntity? = try? await DatabaseService.shared.fetchOne(PodcastEntity.self, key: browseId)
            let updated = PodcastEntity(
                id: browseId,
                name: podcast.title,
                thumbnailUrl: podcast.thumbnailUrl ?? existing?.thumbnailUrl,
                subscribedAt: currentlySubscribed ? nil : Date()
            )
            try? await DatabaseService.shared.save(updated)
        }
        await refreshSubscribedState()
        NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
    }
}

// MARK: - Parser

/// Header fields extracted from the podcast browse response.
private struct ParsedPodcastHeader {
    var title = "Unknown Podcast"
    var author: String?
    var descriptionText: String?
    var thumbnailUrl: String?
    var isSubscribed = false
}

/// Subtitle metadata for one episode row.
private struct ParsedEpisodeMeta {
    var publishDate: String?
    var viewsText: String?
    var duration = 0
}

extension PodcastDetailViewModel {
    static func parsePodcastDetail(from json: [String: Any], browseId: String) -> PodcastDetailInfo {
        let header = parsePodcastHeader(from: json)
        var episodes = collectPodcastEpisodes(from: json)

        // Episodes carry no artist runs; stamp the show name so queue rows,
        // the mini player and menus show it (matching the big player author).
        if !episodes.isEmpty {
            let showName = header.author ?? header.title
            episodes = episodes.map { episode in
                var stamped = episode
                if stamped.artists.isEmpty {
                    stamped.artists = [YTArtist(name: showName)]
                }
                return stamped
            }
        }

        return PodcastDetailInfo(
            title: header.title,
            author: header.author,
            descriptionText: header.descriptionText,
            thumbnailUrl: header.thumbnailUrl,
            browseId: browseId,
            isSubscribed: header.isSubscribed,
            episodes: episodes
        )
    }
}

// MARK: - Podcast header parsing

extension PodcastDetailViewModel {
    /// Reads title/author/description/artwork/subscribed state from the
    /// immersive header, responsive header and microformat fallbacks.
    private static func parsePodcastHeader(from json: [String: Any]) -> ParsedPodcastHeader {
        var header = ParsedPodcastHeader()

        let firstTabSection = BrowseLens.firstSectionItem(json)
            .flatMap { $0["itemSectionRenderer"] as? [String: Any] }
            .flatMap { ($0["contents"] as? [[String: Any]])?.first }
            ?? BrowseLens.firstSectionItem(json)

        // Podcast show pages render an immersive header at the top level
        // (title, show description, artwork) — this is where the full
        // show blurb lives.
        if let topHeader = json["header"] as? [String: Any],
           let immersive = topHeader["musicImmersiveHeaderRenderer"] as? [String: Any] {
            applyImmersiveHeader(immersive, to: &header)
        }

        let renderer: [String: Any]? =
            firstTabSection?["musicResponsiveHeaderRenderer"] as? [String: Any]
            ?? (json["header"] as? [String: Any]).flatMap {
                $0["musicDetailHeaderRenderer"] as? [String: Any]
                ?? $0["musicResponsiveHeaderRenderer"] as? [String: Any]
            }
        if let renderer {
            applyResponsiveHeader(renderer, to: &header)
        }

        // Last resort: microformat description (always present on browse pages).
        if header.descriptionText == nil || header.descriptionText?.isEmpty == true {
            let microformat = (json["microformat"] as? [String: Any])?["microformatDataRenderer"] as? [String: Any]
            header.descriptionText = microformat?["description"] as? String
        }
        return header
    }

    private static func applyImmersiveHeader(_ immersive: [String: Any], to header: inout ParsedPodcastHeader) {
        header.title = InnerTubeJSON.runsText(immersive["title"] as? [String: Any]) ?? header.title
        if header.thumbnailUrl == nil {
            header.thumbnailUrl = InnerTubeJSON.musicThumbnailURL(immersive)
        }
        if let descDict = immersive["description"] as? [String: Any] {
            let shelf = descDict["musicDescriptionShelfRenderer"] as? [String: Any]
            if let desc = ((shelf?["description"] as? [String: Any]).flatMap({ InnerTubeJSON.runsText($0) })
                ?? InnerTubeJSON.runsText(descDict)), !desc.isEmpty {
                header.descriptionText = desc
            }
        }
        if header.author == nil {
            header.author = InnerTubeJSON.runsTexts(immersive["subtitle"] as? [String: Any]).first
                ?? InnerTubeJSON.runsTexts(immersive["straplineTextOne"] as? [String: Any]).first
        }
    }

    private static func applyResponsiveHeader(_ renderer: [String: Any], to header: inout ParsedPodcastHeader) {
        header.title = InnerTubeJSON.runsText(renderer["title"] as? [String: Any]) ?? header.title
        header.thumbnailUrl = header.thumbnailUrl ?? InnerTubeJSON.musicThumbnailURL(renderer)

        // The show blurb is usually nested one level deeper:
        // description.musicDescriptionShelfRenderer.description.runs.
        // Never clobber the immersive-header description already found.
        if header.descriptionText == nil {
            let shelf = (renderer["description"] as? [String: Any])?["musicDescriptionShelfRenderer"] as? [String: Any]
            header.descriptionText = (shelf?["description"] as? [String: Any])
                .flatMap { InnerTubeJSON.runsText($0) }
                ?? (renderer["description"] as? [String: Any])
                .flatMap { InnerTubeJSON.runsText($0) }
                ?? (renderer["descriptionText"] as? [String: Any])
                .flatMap { InnerTubeJSON.runsText($0) }
                ?? renderer["description"] as? String
        }

        applyHeaderButtons(renderer, to: &header)
        applyHeaderSubtitle(renderer, to: &header)
    }

    /// Subscribed state from the header action buttons, when present.
    private static func applyHeaderButtons(_ renderer: [String: Any], to header: inout ParsedPodcastHeader) {
        guard let buttons = renderer["buttons"] as? [[String: Any]] else { return }
        for button in buttons {
            if let toggle = button["toggleButtonRenderer"] as? [String: Any],
               let toggled = toggle["isToggled"] as? Bool, toggled {
                header.isSubscribed = true
            }
            if let subscribe = button["subscribeButtonRenderer"] as? [String: Any],
               let subscribed = subscribe["subscribed"] as? Bool {
                header.isSubscribed = subscribed
            }
        }
    }

    private static func applyHeaderSubtitle(_ renderer: [String: Any], to header: inout ParsedPodcastHeader) {
        if header.author == nil,
           let strapline = renderer["straplineTextOne"] as? [String: Any],
           let runs = strapline["runs"] as? [[String: Any]],
           let text = runs.first?["text"] as? String {
            header.author = text
        }

        if header.author == nil || header.descriptionText == nil,
           let subtitle = renderer["subtitle"] as? [String: Any],
           let runs = subtitle["runs"] as? [[String: Any]] {
            for run in runs {
                guard let text = run["text"] as? String else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed == "•" { continue }
                if header.author == nil {
                    header.author = trimmed
                } else if header.descriptionText == nil, trimmed.count > 3 {
                    // Second distinct subtitle run is often the show blurb.
                    header.descriptionText = trimmed
                }
            }
        }

        if header.descriptionText == nil,
           let secondSubtitle = renderer["secondSubtitle"] as? [String: Any],
           let text = InnerTubeJSON.runsText(secondSubtitle),
           !text.isEmpty,
           !text.localizedCaseInsensitiveContains("episode") {
            header.descriptionText = text
        }
    }
}

// MARK: - Podcast episode parsing

extension PodcastDetailViewModel {
    /// Podcast episodes use musicMultiRowListItemRenderer inside
    /// secondaryContents.sectionListRenderer.contents[].musicShelfRenderer.contents
    /// or musicPlaylistShelfRenderer.contents.
    static func collectPodcastEpisodes(from json: [String: Any]) -> [EpisodeItem] {
        var episodes: [EpisodeItem] = []

        // Primary: twoColumnBrowseResultsRenderer.secondaryContents
        if let twoCol = (json["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any],
           let secondary = twoCol["secondaryContents"] as? [String: Any],
           let sectionList = secondary["sectionListRenderer"] as? [String: Any],
           let sectionContents = sectionList["contents"] as? [[String: Any]] {
            for section in sectionContents {
                if let isr = section["itemSectionRenderer"] as? [String: Any],
                   let innerContents = isr["contents"] as? [[String: Any]] {
                    for inner in innerContents {
                        episodes += parseShelfContents(inner)
                    }
                } else {
                    episodes += parseShelfContents(section)
                }
            }
        }

        // Fallback: singleColumnBrowseResultsRenderer
        if episodes.isEmpty,
           let sections = BrowseLens.browseSections(json) {
            for section in sections {
                if let isr = section["itemSectionRenderer"] as? [String: Any],
                   let innerContents = isr["contents"] as? [[String: Any]] {
                    for inner in innerContents {
                        episodes += parseShelfContents(inner)
                    }
                } else {
                    episodes += parseShelfContents(section)
                }
            }
        }
        return episodes
    }

    private static func parseShelfContents(_ shelfDict: [String: Any]) -> [EpisodeItem] {
        if let shelf = shelfDict["musicShelfRenderer"] as? [String: Any],
           let contents = shelf["contents"] as? [[String: Any]] {
            return parseContentItems(contents)
        }
        if let shelf = shelfDict["musicPlaylistShelfRenderer"] as? [String: Any],
           let contents = shelf["contents"] as? [[String: Any]] {
            return parseContentItems(contents)
        }
        return []
    }

    private static func parseContentItems(_ contentItems: [[String: Any]]) -> [EpisodeItem] {
        var result: [EpisodeItem] = []
        for item in contentItems {
            if let multiRow = item["musicMultiRowListItemRenderer"] as? [String: Any],
               let episode = parseMultiRowEpisode(multiRow) {
                result.append(episode)
            } else if let responsive = item["musicResponsiveListItemRenderer"] as? [String: Any],
                      let episode = EpisodeItem.from(responsive) {
                result.append(episode)
            }
        }
        return result
    }

    static func parseMultiRowEpisode(_ renderer: [String: Any]) -> EpisodeItem? {
        guard let onTap = renderer["onTap"] as? [String: Any],
              let watch = onTap["watchEndpoint"] as? [String: Any],
              let videoId = watch["videoId"] as? String else { return nil }

        let title = InnerTubeJSON.runsText(renderer["title"] as? [String: Any]) ?? "Unknown"
        let thumbnailUrl = multiRowThumbnailUrl(renderer)
        var duration = progressRendererDuration(renderer)
        let meta = episodeSubtitleMeta(renderer, fallbackDuration: duration == 0)
        if duration == 0 { duration = meta.duration }

        // Per-episode description snippet (shown under the title like YTM).
        let episodeDescription = (renderer["description"] as? [String: Any])
            .flatMap { InnerTubeJSON.runsText($0) }
            ?? renderer["description"] as? String

        return EpisodeItem(
            videoId: videoId,
            title: title,
            artists: [],
            duration: duration,
            thumbnailUrl: thumbnailUrl,
            publishDate: meta.publishDate,
            descriptionText: episodeDescription,
            viewsText: meta.viewsText
        )
    }

    private static func multiRowThumbnailUrl(_ renderer: [String: Any]) -> String? {
        guard let thumbRenderer = renderer["thumbnail"] as? [String: Any],
              let musicThumb = thumbRenderer["musicThumbnailRenderer"] as? [String: Any],
              let thumb = musicThumb["thumbnail"] as? [String: Any],
              let thumbnails = thumb["thumbnails"] as? [[String: Any]],
              let last = thumbnails.last,
              let url = last["url"] as? String else { return nil }
        return url
    }

    /// Most reliable duration source: the playback progress renderer.
    private static func progressRendererDuration(_ renderer: [String: Any]) -> Int {
        guard let progress = renderer["playbackProgress"] as? [String: Any],
              let progressRenderer = progress["musicPlaybackProgressRenderer"] as? [String: Any],
              let durationText = InnerTubeJSON.runsText(progressRenderer["durationText"] as? [String: Any]),
              !durationText.isEmpty else { return 0 }
        return DurationFormat.parseClock(durationText)
            ?? DurationFormat.parseSpoken(durationText)
            ?? 0
    }

    /// Subtitle format: "17k views • 4 hr ago • 1 hr 23 mins".
    private static func episodeSubtitleMeta(
        _ renderer: [String: Any],
        fallbackDuration: Bool
    ) -> ParsedEpisodeMeta {
        var meta = ParsedEpisodeMeta()
        guard let subtitle = renderer["subtitle"] as? [String: Any],
              let runs = subtitle["runs"] as? [[String: Any]] else {
            return meta
        }
        let texts = runs.compactMap { $0["text"] as? String }
        let separated = texts.filter { $0.trimmingCharacters(in: .whitespaces) != "•" }
        for text in separated {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let lower = trimmed.lowercased()
            if lower.contains("ago") {
                // Relative date ("4 hr ago") — never a duration.
                if meta.publishDate == nil { meta.publishDate = trimmed }
            } else if trimmed.contains(":") {
                if fallbackDuration, meta.duration == 0 { meta.duration = DurationFormat.parseClock(trimmed) ?? 0 }
            } else if fallbackDuration, meta.duration == 0, let spoken = DurationFormat.parseSpoken(trimmed) {
                meta.duration = spoken
            } else if lower.contains("view") || lower.contains("listening") || lower.contains("download") {
                meta.viewsText = trimmed
            } else if meta.publishDate == nil {
                meta.publishDate = trimmed
            }
        }
        return meta
    }
}

// MARK: - View

struct PodcastDetailView: View {
    let browseId: String
    @State private var viewModel: PodcastDetailViewModel
    @State private var pendingRoute: DetailRoute?
    @State private var showMoreSheet = false
    @State private var scrollBarState = PodcastScrollBarState()
    @State private var heroAmbientImage: UIImage?

    @ObservedObject private var downloadManager = DownloadManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(SettingsStore.self) private var settings

    private static let barFadeStart: CGFloat = 200
    private static let barFadeDistance: CGFloat = 60
    private static let iPadBannerHeight: CGFloat = 400

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    init(browseId: String) {
        self.browseId = browseId
        _viewModel = State(initialValue: PodcastDetailViewModel(browseId: browseId))
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                DetailStateContainer(
                    isLoading: viewModel.isLoading,
                    error: viewModel.error,
                    data: viewModel.podcast,
                    noun: "podcast",
                    emptyIcon: "antenna.radiowaves.left.and.right"
                ) { podcast in
                    podcastContent(for: podcast)
                }
            }
            .scrollDisabled(viewModel.isLoading || viewModel.error != nil || viewModel.podcast == nil)
            .miniPlayerTracksScroll()
            .onScrollGeometryChange(
                for: CGFloat.self,
                of: {
                    let raw = min(max(($0.contentOffset.y - Self.barFadeStart) / Self.barFadeDistance, 0), 1)
                    return (raw * 24).rounded() / 24
                },
                action: { _, newProgress in
                    if scrollBarState.progress != newProgress {
                        scrollBarState.progress = newProgress
                    }
                }
            )
            .ignoresSafeArea(edges: .top)
            .toolbar(.hidden, for: .navigationBar)

            PodcastShowTopBar(
                title: viewModel.podcast?.title,
                hasOptions: viewModel.podcast != nil,
                scrollState: scrollBarState,
                onBack: { dismiss() },
                onMore: { showMoreSheet = true }
            )
        }
        .audiaScreenBackground()
        .task {
            if viewModel.isLoading {
                await viewModel.load()
            } else {
                await viewModel.refreshEpisodePositions()
            }
            await loadHeroAmbientImage()
        }
        .onChange(of: viewModel.podcast?.thumbnailUrl) { _, _ in
            Task { await loadHeroAmbientImage() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .podcastPlaybackUpdated)) { _ in
            Task { await viewModel.refreshEpisodePositions() }
        }
        .sheet(isPresented: $showMoreSheet) {
            if let podcast = viewModel.podcast {
                PodcastMoreSheet(
                    podcast: podcast,
                    isSubscribed: viewModel.isSubscribed,
                    onToggleSubscribe: { Task { await viewModel.toggleSubscribe() } },
                    onPlayAll: { playAll(podcast) }
                )
            }
        }
        .detailRouteSheet(item: $pendingRoute)
    }

    @ViewBuilder
    private func podcastContent(for podcast: PodcastDetailInfo) -> some View {
        LazyVStack(spacing: 0) {
            heroHeader(for: podcast)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    if let author = podcast.author, !author.isEmpty {
                        Text(author)
                            .font(.satoshi(.subheadline, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textPrimary)
                    }

                    if !podcast.episodes.isEmpty {
                        if let author = podcast.author, !author.isEmpty {
                            Text("•")
                                .font(.satoshi(.subheadline, weight: .medium))
                                .foregroundStyle(AudiaTheme.textMuted)
                        }
                        Text("\(podcast.episodes.count) episode\(podcast.episodes.count != 1 ? "s" : "")")
                            .font(.satoshi(.subheadline, weight: .medium))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }
                }

                if let desc = podcast.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !desc.isEmpty {
                    Text(desc)
                        .font(.satoshi(.subheadline))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(3)
                }

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        if !podcast.episodes.isEmpty {
                            Button {
                                Haptics.playTrack()
                                playAll(podcast)
                            } label: {
                                Label("Play Latest", systemImage: "play.fill")
                                    .font(.satoshi(.subheadline, weight: .bold))
                                    .foregroundStyle(AudiaTheme.onPrimary)
                                    .padding(.horizontal, 18)
                                    .frame(height: 42)
                                    .background(effectiveAccent, in: Capsule())
                            }
                            .buttonStyle(BouncyScaleButtonStyle(scale: 0.95))
                        }

                        Button {
                            Haptics.selection()
                            Task { await viewModel.toggleSubscribe() }
                        } label: {
                            Label(
                                viewModel.isSubscribed ? "Subscribed" : "Subscribe",
                                systemImage: viewModel.isSubscribed ? "bookmark.fill" : "bookmark"
                            )
                            .font(.satoshi(.subheadline, weight: .semibold))
                            .foregroundStyle(viewModel.isSubscribed ? effectiveAccent : AudiaTheme.textPrimary)
                            .padding(.horizontal, 18)
                            .frame(height: 42)
                            .contentShape(Capsule())
                            .audiaGlassCapsule(isActive: viewModel.isSubscribed, isInteractive: true)
                        }
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.95))
                        .accessibilityLabel(viewModel.isSubscribed ? "Unsubscribe from podcast" : "Subscribe to podcast")

                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalSizeClass == .regular ? 32 : DesignTokens.screenHPadding)
            .padding(.top, 4)
            .padding(.bottom, 18)

            if podcast.episodes.isEmpty {
                VStack(spacing: 8) {
                    Spacer().frame(height: 40)
                    Text("No episodes found")
                        .font(.satoshi(.subheadline))
                        .foregroundColor(.secondary)
                }
            } else {
                episodeList(for: podcast)
            }
        }
        .appBottomClearance()
    }

    @ViewBuilder
    private func heroHeader(for podcast: PodcastDetailInfo) -> some View {
        if horizontalSizeClass == .regular {
            GeometryReader { proxy in
                heroBanner(
                    for: podcast,
                    size: CGSize(width: proxy.size.width, height: Self.iPadBannerHeight)
                )
            }
            .frame(height: Self.iPadBannerHeight)
            .accessibilityElement(children: .contain)
        } else {
            GeometryReader { proxy in
                heroBanner(for: podcast, size: proxy.size)
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .contain)
        }
    }

    private func heroBanner(for podcast: PodcastDetailInfo, size: CGSize) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear

            Group {
                if let heroAmbientImage {
                    Image(uiImage: heroAmbientImage.centerCroppedSquare())
                        .resizable()
                        .scaledToFill()
                } else {
                    AsyncImageView(url: podcast.thumbnailUrl)
                        .scaledToFill()
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.0),
                        .init(color: .white, location: 0.62),
                        .init(color: .white.opacity(0.35), location: 0.86),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(alignment: .top) {
                LinearGradient(
                    colors: [
                        Color.black.opacity(colorScheme == .dark ? 0.35 : 0.16),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 96)
                .allowsHitTesting(false)
            }

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .clear, location: 0.35),
                    .init(color: AudiaTheme.background.opacity(0.35), location: 0.60),
                    .init(color: AudiaTheme.background.opacity(0.85), location: 0.88),
                    .init(color: AudiaTheme.background, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                Text(podcast.title)
                    .font(.satoshi(size: 34, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .shadow(color: AudiaTheme.background.opacity(0.45), radius: 6, y: 2)
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 32 : DesignTokens.screenHPadding)
            .padding(.bottom, 16)
        }
    }

    private func loadHeroAmbientImage() async {
        guard let urlStr = viewModel.podcast?.thumbnailUrl,
              let url = URL(string: urlStr) else {
            return
        }
        if let img = try? await ImagePipeline.shared.image(for: url) {
            heroAmbientImage = img
        }
    }

    @ViewBuilder
    private func episodeList(for podcast: PodcastDetailInfo) -> some View {
        let downloads = downloadManager.downloads
        let positions = viewModel.episodePositions
        LazyVStack(spacing: 10) {
            ForEach(podcast.episodes, id: \.id) { episode in
                let saved = positions[episode.videoId]
                EpisodeRowView(
                    episode: episode,
                    channelThumbnailUrl: podcast.thumbnailUrl,
                    showBrowseId: podcast.browseId,
                    showTitle: podcast.title,
                    isDownloaded: downloads[episode.videoId] == .completed,
                    savedProgress: (saved != nil && saved?.isFinished == false && (saved?.position ?? 0) >= 1) ? saved?.progress : nil,
                    onTap: { playEpisode(episode, in: podcast) }
                )
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Actions

    private func playAll(_ podcast: PodcastDetailInfo) {
        let items = podcast.episodes.map {
            PodcastPlaybackEpisode(
                episode: $0,
                showTitle: podcast.author ?? podcast.title,
                showBrowseId: podcast.browseId,
                channelThumbnailUrl: podcast.thumbnailUrl
            )
        }
        guard let first = items.first else { return }
        PodcastPlayerController.shared.play(first, in: items)
    }

    private func playEpisode(_ episode: EpisodeItem, in podcast: PodcastDetailInfo) {
        let items = podcast.episodes.map {
            PodcastPlaybackEpisode(
                episode: $0,
                showTitle: podcast.author ?? podcast.title,
                showBrowseId: podcast.browseId,
                channelThumbnailUrl: podcast.thumbnailUrl
            )
        }
        let target = PodcastPlaybackEpisode(
            episode: episode,
            showTitle: podcast.author ?? podcast.title,
            showBrowseId: podcast.browseId,
            channelThumbnailUrl: podcast.thumbnailUrl
        )
        PodcastPlayerController.shared.play(target, in: items)
    }
}

// MARK: - Podcast More Sheet

/// Overflow menu matching PlaylistMoreSheet, with Subscribe as the
/// first row (mirrors podcast.subscribed_at).
struct PodcastMoreSheet: View {
    let podcast: PodcastDetailInfo
    let isSubscribed: Bool
    var onToggleSubscribe: (() -> Void)?
    var onPlayAll: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetChrome(detents: [.height(355)]) {
            MenuCard {
                MenuRow(
                    icon: isSubscribed ? "checkmark.circle.fill" : "plus.circle",
                    title: isSubscribed ? "Subscribed" : "Subscribe",
                    subtitle: isSubscribed ? "Unsubscribe from this podcast" : "Get new episodes in your library"
                ) {
                    onToggleSubscribe?()
                    dismiss()
                }
                Divider()
                MenuRow(
                    icon: "play.fill",
                    title: "Play All",
                    subtitle: "Play episodes from the top"
                ) {
                    onPlayAll?()
                    dismiss()
                }
                Divider()
                MenuRow(
                    icon: "list.bullet",
                    title: "Add to Queue",
                    subtitle: "Add to the end of the queue"
                ) {
                    addToQueue()
                    dismiss()
                }
                Divider()
                MenuRow(
                    icon: "square.and.arrow.down",
                    title: "Download",
                    subtitle: "Download episodes for offline playback"
                ) {
                    downloadAll()
                    dismiss()
                }
                Divider()
                MenuRow(
                    icon: "square.and.arrow.up",
                    title: "Share",
                    subtitle: "Share this podcast with others"
                ) {
                    share()
                    dismiss()
                }
            }
        }
    }

    private func addToQueue() {
        let items = podcast.episodes.map {
            PodcastPlaybackEpisode(
                episode: $0,
                showTitle: podcast.author ?? podcast.title,
                showBrowseId: podcast.browseId,
                channelThumbnailUrl: podcast.thumbnailUrl
            )
        }
        PodcastPlayerController.shared.queue.append(contentsOf: items)
    }

    private func downloadAll() {
        for episode in podcast.episodes {
            Task { await DownloadManager.shared.download(song: episode.toSongItem()) }
        }
    }

    private func share() {
        guard let url = URL(string: "https://music.youtube.com/browse/\(podcast.browseId)") else { return }
        presentShareSheet(items: [url])
        dismiss()
    }
}

// MARK: - Inline expandable description ("… More" right after the text)

/// Shows a truncated prefix with an inline tappable More suffix, expanding
/// to the full text with a Less suffix. The toggle sits immediately after
/// the text instead of on a separate row below it.
private struct ExpandableDescriptionText: View {
    let text: String
    var collapsedLimit: Int = 140
    var alignment: TextAlignment = .leading
    /// Tapping non-truncated text falls through here (e.g. play the episode).
    var onInactiveTap: (() -> Void)?

    @State private var expanded = false

    private var isTruncated: Bool { text.count > collapsedLimit }

    var body: some View {
        Text(styledText)
            .font(.satoshi(.caption))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(alignment)
            .onTapGesture {
                if isTruncated {
                    expanded.toggle()
                } else {
                    onInactiveTap?()
                }
            }
            .accessibilityLabel(isTruncated ? (expanded ? "Show less" : "Show more") : "Description")
    }

    private var styledText: AttributedString {
        var str = AttributedString(displayText)
        guard isTruncated else { return str }
        var toggle = AttributedString(toggleLabel)
        toggle.foregroundColor = .accentColor
        toggle.font = .satoshi(.footnote, weight: .semibold)
        str.append(toggle)
        return str
    }

    private var displayText: String {
        guard !expanded, isTruncated else { return text }
        return String(text.prefix(collapsedLimit)) + "… "
    }

    private var toggleLabel: String {
        guard isTruncated else { return "" }
        return expanded ? " Less" : "More"
    }
}

// MARK: - Isolated Scroll Top Bar (prevents scroll progress from re-rendering the LazyVStack)

private struct PodcastShowTopBar: View {
    let title: String?
    let hasOptions: Bool
    let scrollState: PodcastScrollBarState
    let onBack: () -> Void
    let onMore: () -> Void

    var body: some View {
        let progress = scrollState.progress
        HStack(spacing: 8) {
            Button {
                Haptics.light()
                onBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle(isActive: false, isInteractive: true)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
            .accessibilityLabel("Back")

            Spacer(minLength: 0)

            if let title {
                Text(title)
                    .font(.satoshi(.headline))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .audiaGlassCapsule(isInteractive: false)
                    .opacity(progress)
            }

            Spacer(minLength: 0)

            if hasOptions {
                Button {
                    Haptics.light()
                    onMore()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.satoshi(size: 16, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, isInteractive: true)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
                .accessibilityLabel("More options")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: AudiaTheme.background, location: 0.0),
                    .init(color: AudiaTheme.background.opacity(0.85), location: 0.55),
                    .init(color: AudiaTheme.background.opacity(0.0), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 110)
            .opacity(progress)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Episode Card Row (fast 120fps scrolling — no per-row glassEffect compositor shaders)

private struct EpisodeRowView: View {
    let episode: EpisodeItem
    let channelThumbnailUrl: String?
    let showBrowseId: String
    let showTitle: String
    let isDownloaded: Bool
    let savedProgress: Double?
    var onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(SettingsStore.self) private var settings
    @State private var podcastPlayer = PodcastPlayerController.shared

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    private var isCurrentEpisode: Bool {
        podcastPlayer.currentEpisode?.videoId == episode.videoId
    }

    private var isPlayingCurrent: Bool {
        isCurrentEpisode && podcastPlayer.isPlaying
    }

    private var channelStampedSong: SongItem {
        var song = episode.toSongItem()
        song.thumbnailUrl = channelThumbnailUrl
        return song
    }

    private var conciseMetaLine: String {
        var parts: [String] = []
        if let date = episode.publishDate, !date.isEmpty {
            parts.append(date)
        }
        if episode.duration > 0 {
            parts.append(episode.duration.wordsDuration)
        }
        if parts.isEmpty {
            return episode.metaLine
        }
        return parts.joined(separator: " • ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PodcastArtworkView(
                explicitChannelURL: channelThumbnailUrl,
                showBrowseId: showBrowseId,
                showTitle: showTitle,
                size: 64,
                cornerRadius: 12
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(episode.title)
                    .font(.satoshi(size: 15, weight: .bold))
                    .foregroundStyle(isCurrentEpisode ? effectiveAccent : AudiaTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let desc = episode.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !desc.isEmpty {
                    Text(desc)
                        .font(.satoshi(size: 13))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 5) {
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(effectiveAccent)
                            .accessibilityLabel("Downloaded")
                    }
                    if !conciseMetaLine.isEmpty {
                        Text(conciseMetaLine)
                            .font(.satoshi(size: 12, weight: .medium))
                            .foregroundStyle(AudiaTheme.textMuted)
                            .lineLimit(1)
                    }
                }

                if let savedProgress {
                    ProgressView(value: savedProgress)
                        .progressViewStyle(.linear)
                        .tint(effectiveAccent)
                        .scaleEffect(y: 0.75, anchor: .center)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Haptics.playTrack()
                if isCurrentEpisode {
                    podcastPlayer.togglePlayPause()
                } else {
                    onTap()
                }
            } label: {
                Group {
                    if isCurrentEpisode && podcastPlayer.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: isPlayingCurrent ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(isPlayingCurrent ? effectiveAccent : AudiaTheme.textPrimary)
                            .offset(x: isPlayingCurrent ? 0 : 1)
                    }
                }
                .frame(width: 38, height: 38)
                .background(
                    Circle().fill(
                        isPlayingCurrent
                            ? effectiveAccent.opacity(0.16)
                            : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    )
                )
                .contentShape(Circle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .accessibilityLabel(isPlayingCurrent ? "Pause episode" : "Play episode")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture {
            Haptics.playTrack()
            if isCurrentEpisode {
                podcastPlayer.togglePlayPause()
            } else {
                onTap()
            }
        }
        .contextMenu {
            Button {
                onTap()
            } label: {
                Label("Play Episode", systemImage: "play.fill")
            }
            if isDownloaded {
                Button(role: .destructive) {
                    Task { await DownloadManager.shared.delete(videoId: episode.videoId) }
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } else {
                Button {
                    Task { await DownloadManager.shared.download(song: channelStampedSong) }
                } label: {
                    Label("Download Episode", systemImage: "arrow.down.circle")
                }
            }
        }
    }
}
