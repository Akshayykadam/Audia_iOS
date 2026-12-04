//
//  PodcastLibraryView.swift
//  Audia
//

import SwiftUI

/// Dedicated Library destination for subscribed podcast shows and downloaded episodes,
/// styled identically to Liked Songs / Auto-Playlists with a full-bleed hero banner.
struct PodcastLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(SettingsStore.self) private var settings
    @ObservedObject private var downloadManager = DownloadManager.shared

    @State private var subscribedShows: [PodcastEntity] = []
    @State private var downloadedEpisodes: [DownloadedTrackEntity] = []
    @State private var episodeEntitiesById: [String: EpisodeEntity] = [:]
    @State private var isLoading = true
    @State private var barProgress: CGFloat = 0

    private static let barFadeStart: CGFloat = 160
    private static let barFadeDistance: CGFloat = 60
    private static let iPadBannerHeight: CGFloat = 400

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if isLoading {
                    LoadingStateView("Loading podcasts...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    contentView
                }
            }

            customTopBar
        }
        .audiaScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadContent() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsUpdated)) { _ in
            Task { await loadContent() }
        }
        .onChange(of: downloadManager.tracks) { _, _ in
            Task { await loadContent() }
        }
    }

    // MARK: - Top Bar (matches PlaylistDetailView)

    private var customTopBar: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.light()
                dismiss()
            } label: {
                ZStack {
                    Image(systemName: "chevron.left")
                        .font(.satoshi(size: 16, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                }
                .frame(width: 40, height: 40)
                .audiaGlassCircle(isActive: false, isInteractive: true)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")

            Spacer(minLength: 0)

            Text("Podcasts")
                .font(.satoshi(.headline))
                .foregroundStyle(AudiaTheme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .audiaGlassCapsule(isInteractive: false)
                .opacity(barProgress)

            Spacer(minLength: 0)

            Color.clear.frame(width: 44, height: 44)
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
            .opacity(barProgress)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Content

    private var contentView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                header

                VStack(alignment: .leading, spacing: 14) {
                    let meta = metaSummary
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.satoshi(.subheadline, weight: .medium))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }

                    if !downloadedEpisodes.isEmpty {
                        Button {
                            Haptics.playTrack()
                            playAllDownloaded()
                        } label: {
                            Label("Play Downloads", systemImage: "play.fill")
                                .font(.satoshi(.subheadline, weight: .bold))
                                .foregroundStyle(AudiaTheme.onPrimary)
                                .padding(.horizontal, 20)
                                .frame(height: 42)
                                .background(effectiveAccent, in: Capsule())
                        }
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.95))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, horizontalSizeClass == .regular ? 32 : DesignTokens.screenHPadding)
                .padding(.top, 8)
                .padding(.bottom, 16)

                if subscribedShows.isEmpty && downloadedEpisodes.isEmpty {
                    VStack(spacing: 8) {
                        Spacer().frame(height: 36)
                        ContentUnavailableView {
                            Label {
                                Text("No Podcasts Yet")
                            } icon: {
                                Image("PodcastIconFill")
                                    .renderingMode(.template)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 34, height: 34)
                            }
                        } description: {
                            Text("Subscribe to shows or download episodes from the Podcasts tab.")
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        if !downloadedEpisodes.isEmpty {
                            downloadedSection
                        }

                        if !subscribedShows.isEmpty {
                            subscribedSection
                        }
                    }
                }
            }
            .appBottomClearance()
        }
        .refreshable { await loadContent() }
        .miniPlayerTracksScroll()
        .onScrollGeometryChange(
            for: CGFloat.self,
            of: {
                let raw = min(max(($0.contentOffset.y - Self.barFadeStart) / Self.barFadeDistance, 0), 1)
                return (raw * 40).rounded() / 40
            },
            action: { _, newProgress in
                if barProgress != newProgress {
                    barProgress = newProgress
                }
            }
        )
        .ignoresSafeArea(edges: .top)
    }

    private var metaSummary: String {
        var parts: [String] = []
        if !subscribedShows.isEmpty {
            parts.append("\(subscribedShows.count) \(subscribedShows.count == 1 ? "show" : "shows")")
        }
        if !downloadedEpisodes.isEmpty {
            parts.append("\(downloadedEpisodes.count) downloaded")
        }
        return parts.joined(separator: " • ")
    }

    // MARK: - Hero Header (matches Liked Songs bannerArtwork)

    @ViewBuilder
    private var header: some View {
        if horizontalSizeClass == .regular {
            GeometryReader { proxy in
                headerBanner(size: CGSize(width: proxy.size.width, height: Self.iPadBannerHeight))
            }
            .frame(height: Self.iPadBannerHeight)
            .accessibilityElement(children: .contain)
        } else {
            GeometryReader { proxy in
                headerBanner(size: proxy.size)
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .contain)
        }
    }

    private func headerBanner(size: CGSize) -> some View {
        let iconSize = min(size.width, size.height) * 0.28
        return ZStack(alignment: .bottomLeading) {
            AudiaTheme.background

            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.66, green: 0.24, blue: 0.96),
                        Color(red: 0.44, green: 0.14, blue: 0.78),
                        Color(red: 0.20, green: 0.08, blue: 0.45)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color.white.opacity(0.22), Color.clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: size.width * 0.75
                )
                Image("PodcastIconFill")
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
                    .offset(y: -16)
            }
            .frame(width: size.width, height: size.height)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.0),
                        .init(color: .white, location: 0.65),
                        .init(color: .white.opacity(0.4), location: 0.88),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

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
                Text("Podcasts")
                    .font(.satoshi(size: 38, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .shadow(color: AudiaTheme.background.opacity(0.4), radius: 6, y: 2)
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 32 : DesignTokens.screenHPadding)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Sections

    private var downloadedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Downloaded Episodes")
                    .font(.satoshi(.title3, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                Spacer()
                Text("\(downloadedEpisodes.count)")
                    .font(.satoshi(.callout, weight: .medium))
                    .foregroundStyle(AudiaTheme.textSecondary)
            }
            .padding(.horizontal, DesignTokens.screenHPadding)

            ForEach(downloadedEpisodes, id: \.id) { track in
                downloadedEpisodeRow(track)
            }
        }
    }

    private func downloadedEpisodeRow(_ track: DownloadedTrackEntity) -> some View {
        let epEntity = episodeEntitiesById[track.id]
        let channelUrl = PodcastChannelArtworkStore.shared.thumbnailURL(
            forBrowseId: epEntity?.podcastId,
            showTitle: epEntity?.podcastName ?? track.artist
        )
        return Button {
            Haptics.playTrack()
            let queue = downloadedQueue()
            if let target = queue.first(where: { $0.videoId == track.id }) {
                PodcastPlayerController.shared.play(target, in: queue)
            }
        } label: {
            HStack(spacing: 12) {
                PodcastArtworkView(
                    explicitChannelURL: channelUrl,
                    showBrowseId: epEntity?.podcastId,
                    showTitle: epEntity?.podcastName ?? track.artist,
                    size: 52,
                    cornerRadius: 10
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .lineLimit(2)

                    HStack(spacing: 5) {
                        Text(epEntity?.podcastName ?? track.artist)
                            .font(.satoshi(size: 13))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .lineLimit(1)

                        if track.duration > 0 {
                            Text("• \(track.duration.formattedDuration)")
                                .font(.satoshi(size: 12))
                                .foregroundStyle(AudiaTheme.textMuted)
                                .monospacedDigit()
                        }
                    }
                }

                Spacer()

                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(effectiveAccent)
            }
            .padding(.horizontal, DesignTokens.screenHPadding)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                Task {
                    await downloadManager.delete(videoId: track.id)
                    await loadContent()
                }
            } label: {
                Label("Remove Download", systemImage: "trash")
            }
        }
    }

    private var subscribedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Subscribed Shows")
                    .font(.satoshi(.title3, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                Spacer()
                Text("\(subscribedShows.count)")
                    .font(.satoshi(.callout, weight: .medium))
                    .foregroundStyle(AudiaTheme.textSecondary)
            }
            .padding(.horizontal, DesignTokens.screenHPadding)

            ForEach(subscribedShows, id: \.id) { show in
                NavigationLink(value: DetailRoute.podcast(browseId: show.id)) {
                    HStack(spacing: 14) {
                        PodcastArtworkView(
                            explicitChannelURL: show.thumbnailUrl,
                            showBrowseId: show.id,
                            showTitle: show.name,
                            size: 54,
                            cornerRadius: 10
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(show.name)
                                .font(.satoshi(size: 16, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textPrimary)
                                .lineLimit(1)

                            Text("Podcast")
                                .font(.satoshi(size: 13.5))
                                .foregroundStyle(AudiaTheme.textSecondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textMuted)
                    }
                    .padding(.horizontal, DesignTokens.screenHPadding)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        Task {
                            try? await SyncBridge.mutations.unsubscribePodcast(browseId: show.id)
                            await loadContent()
                            NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
                        }
                    } label: {
                        Label("Unsubscribe", systemImage: "bookmark.slash")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func downloadedQueue() -> [PodcastPlaybackEpisode] {
        downloadedEpisodes.map { item -> PodcastPlaybackEpisode in
            let ent = episodeEntitiesById[item.id]
            let showName = ent?.podcastName ?? item.artist
            let showId = ent?.podcastId
            let art = PodcastChannelArtworkStore.shared.thumbnailURL(
                forBrowseId: showId,
                showTitle: showName
            )
            return PodcastPlaybackEpisode(
                videoId: item.id,
                title: item.title,
                showTitle: showName,
                showBrowseId: showId,
                channelThumbnailUrl: art,
                duration: TimeInterval(item.duration)
            )
        }
    }

    private func playAllDownloaded() {
        let queue = downloadedQueue()
        guard let first = queue.first else { return }
        PodcastPlayerController.shared.play(first, in: queue)
    }

    private func loadContent() async {
        if !downloadManager.isLoaded {
            await downloadManager.reload()
        }
        async let showsTask = try? DatabaseService.shared.fetchAllPodcasts()
        async let filterTask = DatabaseService.shared.fetchPodcastFilterSnapshot()

        let shows = (await showsTask) ?? []
        let filter = await filterTask

        for show in shows {
            PodcastChannelArtworkStore.shared.register(
                browseId: show.id,
                title: show.name,
                thumbnailUrl: show.thumbnailUrl
            )
        }

        let episodes = downloadManager.tracks.filter { track in
            filter.isPodcastEpisode(videoId: track.id, artistNames: [track.artist])
        }
        let episodeIds = episodes.map(\.id)
        let entities = (try? await DatabaseService.shared.fetchEpisodes(ids: episodeIds)) ?? []

        subscribedShows = shows
        downloadedEpisodes = episodes
        episodeEntitiesById = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        isLoading = false
    }
}
