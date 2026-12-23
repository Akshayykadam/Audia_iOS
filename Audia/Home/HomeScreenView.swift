//
//  HomeScreenView.swift
//  Audia
//

import SwiftUI

struct HomeScreenView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var router = AppRouter.shared
    @StateObject private var viewModel = HomeViewModel()

    @State private var pendingRoute: DetailRoute?
    @State private var speedDialEntries: [SpeedDialEntry] = []

    var body: some View {
        NavigationStack(path: $router.homePath) {
            ZStack(alignment: .top) {
                HomeAmbientBackdrop()

                if viewModel.isLoading {
                    VStack {
                        Spacer()
                        ShimmerLoadingView()
                        Spacer()
                    }
                } else if let error = viewModel.error {
                    errorView(error)
                } else {
                    homescreenContent
                        .transition(.opacity)
                }

                if !PlatformCapabilities.usesDesktopLayout {
                    TabHeaderView(
                        title: "Home",
                        scrimHeight: 175,
                        showListenTogether: true,
                        useTranslucentScrim: false,
                        onAccount: { router.homePath.append(DetailRoute.settings) }
                    )
                } else {
                    AudiaTopFadeScrim(height: 56)
                }
            }
            .animation(.easeOut(duration: 0.28), value: viewModel.isLoading)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: viewModel.selectedChip?.title)
            .frame(maxHeight: .infinity, alignment: .top)
            .audiaScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .detailRouteDestinations()
            .onChange(of: pendingRoute) { route in
                if let route {
                    router.homePath.append(route)
                    pendingRoute = nil
                }
            }
            .task {
                viewModel.loadHomeData()
                SearchViewModel.prefetchIdleContent()
                await reloadSpeedDial()
                // Trigger library sync in background
                Task {
                    await SyncBridge.checkAndSyncIfStale()
                    await MainActor.run {
                        NotificationCenter.default.post(name: .personalizationDataUpdated, object: nil)
                    }
                }
            }
            .task(id: viewModel.homeSections.count) {
                let urls = viewModel.homeSections
                    .flatMap(\.items)
                    .compactMap(\.thumbnailUrl)
                    .compactMap(URL.init)
                await ImagePreloader.shared.preload(urls)
            }
        }
    }

    private var filterChips: [HomePage.Chip] {
        let raw = viewModel.homePage?.chips ?? []
        guard !raw.isEmpty else { return [] }
        if raw.contains(where: { $0.params == nil || $0.title == "Home" }) {
            return raw
        }
        return [HomePage.Chip(title: "All", params: nil)] + raw
    }

    private var homescreenContent: some View {
        ScrollView {
            LazyVStack(spacing: 22) {
                if !PlatformCapabilities.usesDesktopLayout {
                    Color.clear.frame(height: 54)
                }

                if !filterChips.isEmpty {
                    ChipsRowView(
                        chips: filterChips,
                        selectedChip: viewModel.selectedChip,
                        onChipTap: { chip in
                            if chip.params == nil {
                                viewModel.toggleChip(nil)
                            } else {
                                viewModel.toggleChip(chip)
                            }
                        }
                    )
                    .padding(.bottom, -10)
                }

                ForEach(viewModel.homeSections) { section in
                    sectionView(for: section)
                }

                GeometryReader { _ in
                    Color.clear
                        .onAppear {
                            let total = viewModel.homeSections.count
                            if total > 0 {
                                viewModel.loadMoreIfNeeded(
                                    currentIndex: total - 1,
                                    total: total
                                )
                            }
                        }
                }
                .frame(height: 1)
            }
            .padding(.top, PlatformCapabilities.usesDesktopLayout ? 10 : 0)
            .appBottomClearance(isRootTab: true)
        }
        .scrollIndicators(.automatic)
        .miniPlayerTracksScroll()
        .refreshable {
            await viewModel.refresh()
            await reloadSpeedDial()
            await SyncBridge.checkAndSyncIfStale()
        }
        .onChange(of: settings.hideExplicit) { _ in
            viewModel.syncSettings()
        }
        .onChange(of: settings.showQuickPicks) { _ in
            viewModel.syncSettings()
            Task { await viewModel.refresh() }
        }
        .onChange(of: settings.topListsLength) { _ in
            Task { await viewModel.refresh() }
        }
        .onChange(of: settings.contentCountry) { _ in
            Task { await viewModel.refresh() }
        }
    }

    @ViewBuilder
    private func sectionView(for section: HomeSection) -> some View {
        switch section {
        case .quickPicks:
            quickPicksSection(section)
        case .keepListening:
            mixedSection(section)
        case .homePageSection(let sectionData, _):
            if sectionData.isSongsOnly {
                songsSection(section)
            } else {
                mixedSection(section)
            }
        default:
            mixedSection(section)
        }
    }

    @ViewBuilder
    private func quickPicksSection(_ section: HomeSection) -> some View {
        let pinnedItems: [(item: YTItem, isPinned: Bool)] = speedDialEntries.map { (.song($0.toSongItem()), true) }
        let pinnedIds = Set(speedDialEntries.map(\.videoId))
        let visibleItems: [(item: YTItem, isPinned: Bool)] = section.items.compactMap { item in
            if case .song(let s) = item, pinnedIds.contains(s.videoId) { return nil }
            return (item, false)
        }
        let entries = pinnedItems + visibleItems
        let combinedQueue = entries.compactMap { entry -> SongItem? in
            if case .song(let s) = entry.item { return s }
            return nil
        }

        if entries.isEmpty {
            EmptyView()
        } else {
            songColumnsSection(
                title: section.displayTitle,
                entries: entries,
                combinedQueue: combinedQueue,
                rowsPerColumn: 4
            )
        }
    }

    private func songsSection(_ section: HomeSection) -> some View {
        let entries: [(item: YTItem, isPinned: Bool)] = section.items.map { ($0, false) }
        let queue = section.items.compactMap { if case .song(let s) = $0 { return s } else { return nil } }
        return songColumnsSection(title: section.displayTitle, entries: entries, combinedQueue: queue)
    }

    private func songColumnsSection(
        title: String,
        entries: [(item: YTItem, isPinned: Bool)],
        combinedQueue: [SongItem],
        rowsPerColumn: Int = 3
    ) -> some View {
        let step = max(1, rowsPerColumn)
        let columns = stride(from: 0, to: entries.count, by: step).map { start in
            Array(entries[start..<min(start + step, entries.count)])
        }

        return HorizontalSection(title: title, vSpacing: 4, contentVerticalPadding: 0, snapScroll: true) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(columns.indices, id: \.self) { colIdx in
                    let colEntries = columns[colIdx]
                    VStack(spacing: 2) {
                        ForEach(colEntries.indices, id: \.self) { rowIdx in
                            let entry = colEntries[rowIdx]
                            songEntryRow(entry.item, isPinned: entry.isPinned, queue: combinedQueue)
                        }
                    }
                    .frame(width: 288, alignment: .topLeading)
                    .audiaCarouselScrollTransition()
                }
            }
        }
    }

    @ViewBuilder
    private func songEntryRow(_ item: YTItem, isPinned: Bool, queue: [SongItem]) -> some View {
        let row = YouTubeListItemView(
            item: item,
            onTap: {
                if case .song(let s) = item {
                    handleSongTap(s, in: queue)
                } else {
                    handleItemTap(item)
                }
            },
            onNavigate: { pendingRoute = $0 }
        )

        if isPinned, case .song(let s) = item {
            row
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "pin.fill")
                        .font(.satoshi(size: 11, weight: .bold))
                        .foregroundStyle(settings.accentColor)
                        .padding(6)
                }
                .contextMenu {
                    Button(role: .destructive) {
                        unpinSpeedDial(videoId: s.videoId)
                    } label: {
                        Label("Unpin", systemImage: "pin.slash")
                    }
                }
        } else {
            row
        }
    }

    private func unpinSpeedDial(videoId: String) {
        Task {
            try? await DatabaseService.shared.removeFromSpeedDial(videoId: videoId)
            await reloadSpeedDial()
        }
    }

    private func mixedSection(_ section: HomeSection) -> some View {
        let queue = section.items.compactMap { if case .song(let s) = $0 { return s } else { return nil } }
        return HorizontalSection(title: section.displayTitle, vSpacing: 8, contentVerticalPadding: 2, snapScroll: true) {
            LazyHStack(spacing: 14) {
                ForEach(section.items.indices, id: \.self) { i in
                    let item = section.items[i]
                    if case .song(let s) = item, !queue.isEmpty {
                        YouTubeGridItemView(item: item, onTap: { handleSongTap(s, in: queue) })
                            .audiaCarouselScrollTransition()
                    } else {
                        YouTubeGridItemView(item: item, onTap: { handleItemTap(item) })
                            .audiaCarouselScrollTransition()
                    }
                }
            }
        }
    }

    // MARK: - Quick Picks (pinned)

    private func reloadSpeedDial() async {
        let entries = (try? await DatabaseService.shared.fetchSpeedDial()) ?? []
        let filter = await DatabaseService.shared.fetchPodcastFilterSnapshot()
        speedDialEntries = entries.filter { entry in
            !filter.isPodcastEpisode(
                videoId: entry.videoId,
                artistNames: [entry.artist],
                albumName: entry.album
            )
        }
    }

    private func handleSongTap(_ song: SongItem, in queue: [SongItem]) {
        Log.homeScreenView.debug("Tapped song for radio playback: \(song.title)")
        PlaybackQueue.playSingleWithRadio(song, log: Log.homeScreenView)
    }

    private func handleItemTap(_ item: YTItem) {
        Log.homeScreenView.debug("Tapped item: \(item.title) type=\(typeName(item))")
        YTItemRouter.route(
            item,
            playSong: { PlaybackQueue.playSingleWithRadio($0, log: Log.homeScreenView) },
            appendRoute: { router.homePath.append($0) }
        )
    }

    private func typeName(_ item: YTItem) -> String {
        switch item {
        case .song: return "song"
        case .album: return "album"
        case .artist: return "artist"
        case .playlist: return "playlist"
        case .podcast: return "podcast"
        case .episode: return "episode"
        }
    }

    private func errorView(_ error: Error) -> some View {
        AudiaUnavailableView(
            "Couldn't load your homescreen",
            systemImage: "wifi.slash",
            description: Text(error.localizedDescription)
        )
    }
}

#Preview {
    HomeScreenView()
}
