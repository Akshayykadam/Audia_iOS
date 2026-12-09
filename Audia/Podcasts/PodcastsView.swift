//
//  PodcastsView.swift
//  Audia
//

import SwiftUI

struct PodcastsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @StateObject private var viewModel = PodcastsViewModel()
    @FocusState private var searchFocused: Bool

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    var body: some View {
        NavigationStack(path: $router.podcastsPath) {
            ZStack(alignment: .top) {
                if viewModel.hasActiveSearch {
                    searchResultsContent
                } else if viewModel.isLoading && viewModel.sections.isEmpty {
                    podcastsSkeleton
                        .transition(.opacity)
                } else if let error = viewModel.error, viewModel.sections.isEmpty {
                    errorView(error)
                } else {
                    podcastsContent
                        .transition(.opacity)
                }

                VStack(spacing: 8) {
                    TabHeaderView(
                        title: "Podcasts",
                        scrimHeight: 255,
                        showListenTogether: true,
                        onAccount: { router.podcastsPath.append(DetailRoute.settings) }
                    )

                    podcastSearchBar
                        .padding(.horizontal, 16)
                }
            }
            .animation(.easeOut(duration: 0.25), value: viewModel.isLoading)
            .frame(maxHeight: .infinity, alignment: .top)
            .audiaScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .detailRouteDestinations()
            .task {
                await viewModel.loadIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsUpdated)) { _ in
                Task { await viewModel.refreshLocalState() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .personalizationDataUpdated)) { _ in
                Task { await viewModel.refreshLocalState() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .podcastPlaybackUpdated)) { _ in
                Task { await viewModel.refreshLocalState() }
            }
        }
    }

    // MARK: - Search Bar

    private var podcastSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.satoshi(size: 14.5, weight: .semibold))
                .foregroundStyle(searchFocused ? effectiveAccent : AudiaTheme.textPrimary.opacity(0.85))

            TextField(
                "",
                text: $viewModel.searchQuery,
                prompt: Text("Search podcasts & episodes")
                    .foregroundColor(AudiaTheme.textPrimary.opacity(0.58))
            )
            .focused($searchFocused)
            .font(.satoshi(size: 15, weight: .medium))
            .submitLabel(.search)
            .autocorrectionDisabled()
            .foregroundStyle(AudiaTheme.textPrimary)
            .tint(effectiveAccent)
            .onSubmit {
                viewModel.submitSearch()
            }

            if !viewModel.searchQuery.isEmpty || viewModel.hasActiveSearch {
                Button {
                    Haptics.light()
                    searchFocused = false
                    viewModel.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(AudiaTheme.textPrimary.opacity(0.72))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .audiaGlassCapsule(isInteractive: true)
    }

    // MARK: - Search Results

    private var searchResultsContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 112)

                FilterChipBar(
                    items: PodcastSearchScope.allCases,
                    id: \.id,
                    title: { $0.rawValue },
                    isSelected: { viewModel.searchScope == $0 },
                    onTap: { scope in
                        viewModel.searchScope = scope
                    }
                )

                if viewModel.isSearching {
                    HStack {
                        Spacer()
                        ProgressView()
                            .padding(.vertical, 36)
                        Spacer()
                    }
                } else if let error = viewModel.searchError {
                    VStack(spacing: 12) {
                        AudiaUnavailableView(
                            "Search failed",
                            systemImage: "wifi.slash",
                            description: Text(error.localizedDescription)
                        )
                        Button("Try Again") {
                            viewModel.submitSearch()
                        }
                        .font(.satoshi(size: 14, weight: .semibold))
                        .foregroundStyle(effectiveAccent)
                    }
                } else if viewModel.searchShows.isEmpty && viewModel.searchEpisodes.isEmpty {
                    AudiaUnavailableView(
                        "No podcasts found",
                        systemImage: "mic.slash",
                        description: Text("Try searching for another show or topic.")
                    )
                    .padding(.top, 24)
                } else {
                    if (viewModel.searchScope == .all || viewModel.searchScope == .shows),
                       !viewModel.searchShows.isEmpty {
                        HorizontalSection(title: "Shows", vSpacing: 10, contentVerticalPadding: 2) {
                            LazyHStack(spacing: 12) {
                                ForEach(viewModel.searchShows, id: \.browseId) { show in
                                    PodcastShowCardView(show: show) {
                                        Haptics.light()
                                        searchFocused = false
                                        router.podcastsPath.append(DetailRoute.podcast(browseId: show.browseId))
                                    }
                                }
                            }
                        }
                    }

                    if (viewModel.searchScope == .all || viewModel.searchScope == .episodes),
                       !viewModel.searchEpisodes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            NavigationTitleView(title: "Episodes")

                            LazyVStack(spacing: 10) {
                                ForEach(viewModel.searchEpisodes) { item in
                                    let saved = viewModel.episodePositions[item.episode.videoId]
                                    let progress = (saved != nil && saved?.isFinished == false && (saved?.position ?? 0) >= 1) ? saved?.progress : nil
                                    PodcastFeedEpisodeRow(
                                        item: item,
                                        accentColor: effectiveAccent,
                                        isDownloaded: downloadManager.downloads[item.episode.videoId] == .completed,
                                        savedProgress: progress,
                                        onTap: {
                                            Haptics.playTrack()
                                            searchFocused = false
                                            viewModel.playEpisode(item, in: viewModel.searchEpisodes)
                                        },
                                        onOpenShow: { browseId in
                                            router.podcastsPath.append(DetailRoute.podcast(browseId: browseId))
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, DesignTokens.screenHPadding)
                        }
                    }
                }
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollIndicators(.automatic)
        .miniPlayerTracksScroll()
        .refreshable {
            await viewModel.refresh()
        }
    }

    // MARK: - Main Feed

    private var podcastsContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 112)

                if viewModel.filterChips.count > 1 {
                    FilterChipBar(
                        items: viewModel.filterChips,
                        id: \.self,
                        title: { $0 },
                        isSelected: { viewModel.selectedFilter == $0 },
                        onTap: { chip in
                            viewModel.selectedFilter = chip
                        }
                    )
                }

                if !viewModel.continueListening.isEmpty {
                    continueListeningSection
                }

                if !viewModel.subscribedPodcasts.isEmpty {
                    subscribedShowsSection
                }

                ForEach(viewModel.filteredSections) { section in
                    sectionView(section)
                }
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollIndicators(.automatic)
        .miniPlayerTracksScroll()
        .refreshable {
            await viewModel.refresh()
        }
    }

    // MARK: - Keep Listening

    private var continueListeningSection: some View {
        HorizontalSection(title: "Keep Listening", vSpacing: 10, contentVerticalPadding: 2) {
            LazyHStack(spacing: 12) {
                ForEach(viewModel.continueListening) { item in
                    Button {
                        Haptics.playTrack()
                        viewModel.resumeEpisode(item)
                    } label: {
                        HStack(spacing: 12) {
                            PodcastArtworkView(
                                explicitChannelURL: PodcastChannelArtworkStore.shared.thumbnailURL(
                                    forBrowseId: item.entity.podcastId,
                                    showTitle: item.entity.podcastName
                                ),
                                showBrowseId: item.entity.podcastId,
                                showTitle: item.entity.podcastName,
                                size: 68,
                                cornerRadius: 12
                            )

                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.entity.title)
                                    .font(.satoshi(size: 14, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.textPrimary)
                                    .lineLimit(2)

                                if let showName = item.entity.podcastName, !showName.isEmpty {
                                    Text(showName)
                                        .font(.satoshi(size: 12, weight: .medium))
                                        .foregroundStyle(AudiaTheme.textSecondary)
                                        .lineLimit(1)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    ProgressView(value: item.position.progress)
                                        .progressViewStyle(.linear)
                                        .tint(effectiveAccent)
                                        .scaleEffect(y: 0.75, anchor: .center)

                                    if !item.remainingText.isEmpty {
                                        Text(item.remainingText)
                                            .font(.satoshi(size: 11, weight: .medium))
                                            .foregroundStyle(AudiaTheme.textMuted)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 4)
                        .frame(width: 268, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.97))
                }
            }
        }
    }

    // MARK: - Subscribed Shows

    private var subscribedShowsSection: some View {
        HorizontalSection(title: "Your Shows", vSpacing: 10, contentVerticalPadding: 2) {
            LazyHStack(spacing: 12) {
                ForEach(viewModel.subscribedPodcasts, id: \.id) { show in
                    Button {
                        Haptics.light()
                        router.podcastsPath.append(DetailRoute.podcast(browseId: show.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PodcastArtworkView(
                                explicitChannelURL: show.thumbnailUrl,
                                showBrowseId: show.id,
                                showTitle: show.name,
                                size: 156,
                                cornerRadius: 18
                            )

                            Text(show.name)
                                .font(.satoshi(.subheadline, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textPrimary)
                                .lineLimit(2)
                        }
                        .frame(width: 156, alignment: .topLeading)
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.96))
                }
            }
        }
    }

    // MARK: - Feed Sections

    @ViewBuilder
    private func sectionView(_ section: PodcastFeedSection) -> some View {
        switch section.kind {
        case .shows(let shows):
            HorizontalSection(title: section.title, vSpacing: 10, contentVerticalPadding: 2) {
                LazyHStack(spacing: 12) {
                    ForEach(shows, id: \.browseId) { show in
                        PodcastShowCardView(show: show) {
                            Haptics.light()
                            router.podcastsPath.append(DetailRoute.podcast(browseId: show.browseId))
                        }
                    }
                }
            }

        case .episodes(let episodes):
            HorizontalSection(title: section.title, vSpacing: 10, contentVerticalPadding: 2) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(82), spacing: 10), count: min(3, max(1, episodes.count))),
                    spacing: 12
                ) {
                    ForEach(episodes) { feedEpisode in
                        let saved = viewModel.episodePositions[feedEpisode.episode.videoId]
                        let progress = (saved != nil && saved?.isFinished == false && (saved?.position ?? 0) >= 1) ? saved?.progress : nil
                        PodcastFeedEpisodeRow(
                            item: feedEpisode,
                            accentColor: effectiveAccent,
                            isDownloaded: downloadManager.downloads[feedEpisode.episode.videoId] == .completed,
                            savedProgress: progress,
                            onTap: {
                                Haptics.playTrack()
                                viewModel.playEpisode(feedEpisode, in: episodes)
                            },
                            onOpenShow: { browseId in
                                router.podcastsPath.append(DetailRoute.podcast(browseId: browseId))
                            }
                        )
                        .frame(width: 312)
                    }
                }
            }
        }
    }

    private func errorView(_ error: Error) -> some View {
        VStack(spacing: 14) {
            AudiaUnavailableView(
                "Couldn't load podcasts",
                systemImage: "mic.slash",
                description: Text(error.localizedDescription)
            )
            Button {
                Haptics.light()
                Task { await viewModel.refresh() }
            } label: {
                Text("Try Again")
                    .font(.satoshi(size: 15, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .audiaGlassCapsule()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.95))
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Loading Skeleton (matches actual Podcasts layout)

    private var podcastsSkeleton: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 112)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ShimmerBlock(width: 54, height: 34, radius: 17)
                        ShimmerBlock(width: 74, height: 34, radius: 17)
                        ShimmerBlock(width: 86, height: 34, radius: 17)
                        ShimmerBlock(width: 132, height: 34, radius: 17)
                    }
                    .padding(.horizontal, DesignTokens.screenHPadding)
                    .padding(.vertical, 2)
                }

                VStack(alignment: .leading, spacing: 10) {
                    ShimmerSectionTitle(width: 146)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(0..<3, id: \.self) { _ in
                                HStack(spacing: 12) {
                                    ShimmerBlock(width: 68, height: 68, radius: 12)
                                    VStack(alignment: .leading, spacing: 6) {
                                        ShimmerBlock(width: 164, height: 14, radius: 4)
                                        ShimmerBlock(width: 106, height: 12, radius: 4)
                                        ShimmerBlock(width: 176, height: 4, radius: 2)
                                        ShimmerBlock(width: 72, height: 11, radius: 4)
                                    }
                                }
                                .padding(.vertical, 4)
                                .frame(width: 268, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, DesignTokens.screenHPadding)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    ShimmerSectionTitle(width: 116)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(0..<3, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 6) {
                                    ShimmerBlock(width: 156, height: 156, radius: 18)
                                    ShimmerBlock(width: 124, height: 14, radius: 4)
                                }
                                .frame(width: 156, alignment: .topLeading)
                            }
                        }
                        .padding(.horizontal, DesignTokens.screenHPadding)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    ShimmerSectionTitle(width: 140)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(0..<3, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 6) {
                                    ShimmerBlock(width: 156, height: 156, radius: 18)
                                    ShimmerBlock(width: 132, height: 14, radius: 4)
                                    ShimmerBlock(width: 92, height: 12, radius: 4)
                                }
                                .frame(width: 156, alignment: .topLeading)
                            }
                        }
                        .padding(.horizontal, DesignTokens.screenHPadding)
                    }
                }
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Card & Episode Row Components

private struct PodcastShowCardView: View {
    let show: PodcastItem
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                PodcastArtworkView(
                    explicitChannelURL: show.thumbnailUrl,
                    showBrowseId: show.browseId,
                    showTitle: show.title,
                    size: 156,
                    cornerRadius: 18
                )

                Text(show.title)
                    .font(.satoshi(.subheadline, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(2)

                if let author = show.author, !author.isEmpty, author != show.title {
                    Text(author)
                        .font(.satoshi(.footnote))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 156, height: 214, alignment: .topLeading)
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.96))
    }
}

private struct PodcastFeedEpisodeRow: View {
    let item: PodcastFeedEpisode
    let accentColor: Color
    let isDownloaded: Bool
    let savedProgress: Double?
    let onTap: () -> Void
    let onOpenShow: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var podcastPlayer = PodcastPlayerController.shared

    private var isCurrentEpisode: Bool {
        podcastPlayer.currentEpisode?.videoId == item.episode.videoId
    }

    private var isPlayingCurrent: Bool {
        isCurrentEpisode && podcastPlayer.isPlaying
    }

    private var subtitleLine: String {
        var parts: [String] = []
        if let showTitle = item.showTitle, !showTitle.isEmpty {
            parts.append(showTitle)
        }
        if let date = item.episode.publishDate, !date.isEmpty {
            parts.append(date)
        }
        let duration = item.episode.duration.wordsDuration
        if !duration.isEmpty {
            parts.append(duration)
        }
        return parts.joined(separator: " • ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                Haptics.playTrack()
                if !isCurrentEpisode {
                    onTap()
                } else if !podcastPlayer.isPlaying {
                    podcastPlayer.togglePlayPause()
                }
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    podcastPlayer.isFullPlayerPresented = true
                }
            } label: {
                HStack(spacing: 12) {
                    PodcastArtworkView(
                        explicitChannelURL: nil,
                        showBrowseId: item.showBrowseId,
                        showTitle: item.showTitle,
                        size: 64,
                        cornerRadius: 12
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.episode.title)
                            .font(.satoshi(size: 14, weight: .semibold))
                            .foregroundStyle(isCurrentEpisode ? accentColor : AudiaTheme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !subtitleLine.isEmpty {
                            Text(subtitleLine)
                                .font(.satoshi(size: 12, weight: .regular))
                                .foregroundStyle(AudiaTheme.textSecondary)
                                .lineLimit(1)
                        }

                        if let savedProgress {
                            ProgressView(value: savedProgress)
                                .progressViewStyle(.linear)
                                .tint(accentColor)
                                .scaleEffect(y: 0.75, anchor: .center)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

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
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(isPlayingCurrent ? accentColor : AudiaTheme.textPrimary)
                            .offset(x: isPlayingCurrent ? 0 : 1)
                    }
                }
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(
                        isPlayingCurrent
                            ? accentColor.opacity(0.16)
                            : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    )
                )
                .contentShape(Circle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .accessibilityLabel(isPlayingCurrent ? "Pause episode" : "Play episode")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            if let showBrowseId = item.showBrowseId {
                Button {
                    onOpenShow(showBrowseId)
                } label: {
                    Label(item.showTitle ?? "View Show", systemImage: "mic")
                }
            }
            if isDownloaded {
                Button(role: .destructive) {
                    Task { await DownloadManager.shared.delete(videoId: item.episode.videoId) }
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } else {
                Button {
                    Task { await DownloadManager.shared.download(song: item.songItem) }
                } label: {
                    Label("Download Episode", systemImage: "arrow.down.circle")
                }
            }
        }
    }
}
