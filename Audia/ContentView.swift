//
//  ContentView.swift
//  Audia
//

import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var nowPlaying = NowPlaying.shared
    @ObservedObject private var podcastPlayer = PodcastPlayerController.shared
    @ObservedObject private var syncPlay = SyncPlayManager.shared
    @ObservedObject private var storyShareRouter = StoryShareRouter.shared
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var macUpdater = MacAppUpdater.shared
    @State private var isMacFullScreenPlayer = false
    #endif
    @State private var selectedTab = AppRouter.shared.selectedTabIndex
    @State private var visitedTabs: Set<Int> = [0, AppRouter.shared.selectedTabIndex]
    @State private var isExpanded = false
    @AppStorage("macPlayerPaneVisible") private var isPlayerPaneVisible = true
    #if targetEnvironment(macCatalyst)
    @AppStorage("macPlayerPaneWidth") private var macPlayerPaneWidth: Double = Double(DesktopLayout.playerWidth)
    @State private var isResizingPlayerPane = false
    #endif
    @State private var isSidebarHidden = false
    @AppStorage("macSidebarAutoHide") private var autoHideSidebar = false
    @State private var isSidebarHovered = false
    @State private var playerPanePodcastOverride: Bool?
    @State private var showDownloadStorageLimit = false
    @StateObject private var scrollState = MiniPlayerScrollState()

    private var shouldShowPodcastMiniPlayer: Bool {
        guard podcastPlayer.currentEpisode != nil else { return false }
        if selectedTab == 2 || podcastPlayer.isActiveAudioSession { return true }
        return !nowPlaying.isBarPresented
    }

    private var playerPaneShowsPodcast: Bool {
        guard podcastPlayer.currentEpisode != nil else { return false }
        return playerPanePodcastOverride ?? (podcastPlayer.isActiveAudioSession || !nowPlaying.isBarPresented)
    }

    var body: some View {
        GeometryReader { proxy in
            let isPad = PlatformCapabilities.usesDesktopLayout || UIDevice.current.userInterfaceIdiom == .pad
            let supportsSidebar = isPad && proxy.size.width >= 680
            let isNarrowAutoHidden = PlatformCapabilities.usesDesktopLayout && proxy.size.width < 880
            let usesSidebar: Bool = {
                guard supportsSidebar else { return false }
                if PlatformCapabilities.usesDesktopLayout {
                    if isSidebarHidden || isNarrowAutoHidden { return false }
                    if autoHideSidebar { return isSidebarHovered }
                }
                return true
            }()
            let supportsPlayerPane = supportsSidebar && (PlatformCapabilities.usesDesktopLayout || proxy.size.width >= 1_060)
            let hasPlayer = shouldShowPodcastMiniPlayer || nowPlaying.isBarPresented
            let showsPlayerPane = supportsPlayerPane && isPlayerPaneVisible && hasPlayer
            let showsPlayerOverlay = !supportsPlayerPane && (isExpanded || podcastPlayer.isFullPlayerPresented)
            let activeSidebarWidth: CGFloat = {
                guard usesSidebar else {
                    return (PlatformCapabilities.usesDesktopLayout && supportsSidebar) ? 72 : 0
                }
                return PlatformCapabilities.usesDesktopLayout
                    ? DesktopLayout.sidebarWidth + 16
                    : (proxy.size.width < 900 ? 172 : 200)
            }()
            #if targetEnvironment(macCatalyst)
            let effectiveMacPlayerWidth = DesktopLayout.clampedPlayerWidth(
                CGFloat(macPlayerPaneWidth),
                windowWidth: proxy.size.width,
                sidebarWidth: activeSidebarWidth
            )
            #endif

            HStack(spacing: 0) {
                if usesSidebar {
                    AudiaSidebar(
                        selectedTab: $selectedTab,
                        hasPlayer: hasPlayer,
                        isPlayerPaneVisible: showsPlayerPane,
                        isSettingsVisible: PlatformCapabilities.usesDesktopLayout && router.isSettingsActive,
                        isAutoHideEnabled: $autoHideSidebar,
                        onHide: {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                isSidebarHidden = true
                            }
                        },
                        onPlayer: {
                            if supportsPlayerPane {
                                if !isPlayerPaneVisible { playerPanePodcastOverride = nil }
                                isPlayerPaneVisible.toggle()
                            } else {
                                openPlayer(podcast: shouldShowPodcastMiniPlayer, inPane: false)
                            }
                        },
                        onSettings: {
                            if !router.isSettingsActive { router.open(.settings) }
                        }
                    )
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? DesktopLayout.sidebarWidth + 16 : (proxy.size.width < 900 ? 172 : 200))
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .onHover { hovering in
                        if PlatformCapabilities.usesDesktopLayout && autoHideSidebar {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                isSidebarHovered = hovering
                            }
                        }
                    }

                    if !PlatformCapabilities.usesDesktopLayout {
                        Divider()
                    }
                } else if PlatformCapabilities.usesDesktopLayout && supportsSidebar {
                    AudiaCompactSidebar(
                        selectedTab: $selectedTab,
                        isSettingsVisible: router.isSettingsActive,
                        onExpand: {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                isSidebarHidden = false
                                if autoHideSidebar { isSidebarHovered = true }
                            }
                        },
                        onSettings: {
                            if !router.isSettingsActive { router.open(.settings) }
                        }
                    )
                    .frame(width: 72)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if autoHideSidebar && !isSidebarHidden && hovering {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                isSidebarHovered = true
                            }
                        }
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }

                tabContent
                    .desktopContentBounds()
                    .environment(\.appBottomClearanceOverride, supportsSidebar ? (hasPlayer && !showsPlayerPane ? (PlatformCapabilities.usesDesktopLayout ? 24 : 104) : 24) : nil)
                    .overlay(alignment: .bottom) {
                        if PlatformCapabilities.usesDesktopLayout {
                            ZStack(alignment: .bottom) {
                                AudiaBottomFadeScrim(height: 88)
                                if !showsPlayerPane {
                                    bottomControls(
                                        showsTabBar: false,
                                        inPane: supportsPlayerPane,
                                        bottomInset: proxy.safeAreaInsets.bottom
                                    )
                                }
                            }
                        } else if showsPlayerPane {
                            AudiaBottomFadeScrim(height: 115)
                                .ignoresSafeArea(edges: .bottom)
                        } else {
                            bottomControls(
                                showsTabBar: !supportsSidebar && router.isAtRootTab,
                                inPane: supportsPlayerPane,
                                bottomInset: proxy.safeAreaInsets.bottom
                            )
                        }
                    }
                    .modifier(DesktopContentClipModifier(enabled: PlatformCapabilities.usesDesktopLayout))
                    .overlay {
                        if PlatformCapabilities.usesDesktopLayout {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08),
                                    lineWidth: 0.75
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.vertical, PlatformCapabilities.usesDesktopLayout ? 12 : 0)
                    .padding(.leading, PlatformCapabilities.usesDesktopLayout ? 10 : 0)
                    .padding(.trailing, PlatformCapabilities.usesDesktopLayout ? (showsPlayerPane ? 0 : 12) : 0)

                if showsPlayerPane {
                    #if targetEnvironment(macCatalyst)
                    MacPaneResizeHandle(
                        width: $macPlayerPaneWidth,
                        isDragging: $isResizingPlayerPane,
                        windowWidth: proxy.size.width,
                        sidebarWidth: activeSidebarWidth
                    )
                    #endif
                    playerPanel(
                        podcast: playerPaneShowsPodcast,
                        presentation: .sidebar,
                        onCollapse: {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                isPlayerPaneVisible = false
                            }
                        }
                    )
                    #if targetEnvironment(macCatalyst)
                    .frame(width: effectiveMacPlayerWidth)
                    .padding(.vertical, 12)
                    .padding(.trailing, 12)
                    #else
                    .frame(width: min(390, max(328, proxy.size.width * 0.30)))
                    .padding(.vertical, 12)
                    .padding(.leading, 8)
                    .padding(.trailing, 12)
                    #endif
                    .transition(.move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.97, anchor: .trailing)))
                    .accessibilityIdentifier("ipad-now-playing-pane")
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: usesSidebar)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: showsPlayerPane)
            .accessibilityHidden(showsPlayerOverlay)
            .overlay {
                if showsPlayerOverlay {
                    let isPodcast = podcastPlayer.isFullPlayerPresented
                    if isPad {
                        ZStack {
                            Color.black.opacity(0.44)
                                .ignoresSafeArea()
                                .onTapGesture { collapsePlayerOverlay() }
                                .accessibilityHidden(true)

                            playerPanel(podcast: isPodcast, presentation: .card, onCollapse: collapsePlayerOverlay)
                                .frame(
                                    width: max(1, min(492, proxy.size.width - 32)),
                                    height: max(1, min(740, proxy.size.height - 36))
                                )
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("ipad-now-playing-card")
                                .accessibilityAction(.escape, collapsePlayerOverlay)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    } else {
                        playerContent(podcast: isPodcast, onCollapse: collapsePlayerOverlay)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: showsPlayerOverlay)
            .background(AudiaTheme.background.ignoresSafeArea())
            .ignoresSafeArea(edges: .bottom)
            .onChange(of: supportsPlayerPane) { supportsPane in
                if supportsPane, isExpanded || podcastPlayer.isFullPlayerPresented {
                    playerPanePodcastOverride = podcastPlayer.isFullPlayerPresented
                    isPlayerPaneVisible = true
                    collapsePlayerOverlay()
                }
            }
            .onChange(of: podcastPlayer.isFullPlayerPresented) { isPresented in
                if supportsPlayerPane && isPresented {
                    playerPanePodcastOverride = true
                    isPlayerPaneVisible = true
                    podcastPlayer.isFullPlayerPresented = false
                }
            }
            .onReceive(router.$playerExpandToken.dropFirst()) { _ in
                guard nowPlaying.isBarPresented else { return }
                if PlatformCapabilities.usesDesktopLayout && supportsPlayerPane {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        isPlayerPaneVisible.toggle()
                    }
                } else {
                    openPlayer(podcast: false, inPane: supportsPlayerPane)
                }
            }
            #if targetEnvironment(macCatalyst)
            .onReceive(NotificationCenter.default.publisher(for: .macToggleLyrics)) { _ in
                if supportsPlayerPane && !isPlayerPaneVisible {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        isPlayerPaneVisible = true
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .macToggleQueue)) { _ in
                if supportsPlayerPane && !isPlayerPaneVisible {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        isPlayerPaneVisible = true
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .macToggleFullScreenPlayer)) { _ in
                guard nowPlaying.isBarPresented else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                    isMacFullScreenPlayer.toggle()
                }
            }
            .overlay {
                if isMacFullScreenPlayer {
                    MacFullScreenPlayerView {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                            isMacFullScreenPlayer = false
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(100)
                }
            }
            #endif
        }
        .toggleStyle(.amoled)
        #if targetEnvironment(macCatalyst)
        .sheet(isPresented: $macUpdater.isPromptPresented) {
            MacUpdateSheet()
        }
        #endif
        .sheet(item: $storyShareRouter.songToShare) { song in
            ShareSongSheet(song: song)
        }
        .onChange(of: nowPlaying.videoId) { _ in playerPanePodcastOverride = nil }
        .onChange(of: podcastPlayer.isActiveAudioSession) { _ in playerPanePodcastOverride = nil }
        .environmentObject(scrollState)
        .onAppear {
            if selectedTab != router.selectedTabIndex {
                selectedTab = router.selectedTabIndex
            }
            visitedTabs.insert(selectedTab)
            #if targetEnvironment(macCatalyst)
            MacAppUpdater.shared.checkOnLaunchIfNeeded()
            #endif
        }
        .onChange(of: selectedTab) { newValue in
            visitedTabs.insert(newValue)
            Haptics.selection()
            if router.selectedTabIndex != newValue {
                router.selectedTabIndex = newValue
            }
        }
        .onChange(of: router.selectedTabIndex) { newIndex in
            visitedTabs.insert(newIndex)
            if selectedTab != newIndex {
                selectedTab = newIndex
            }
        }
        .onReceive(AppRouter.shared.$activeRoute) { route in
            if route != nil {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    isExpanded = false
                    podcastPlayer.isFullPlayerPresented = false
                }
            }
        }
        .simultaneousGesture(backSwipeGesture)
        .font(.satoshi(.body))
        .overlay {
            if syncPlay.isModalPresented {
                ZStack {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                syncPlay.isModalPresented = false
                            }
                        }

                    SyncPlayModalView()
                        .padding(.horizontal, 18)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
                .zIndex(50)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: syncPlay.isModalPresented)
        .onReceive(NotificationCenter.default.publisher(for: .downloadStorageLimitReached)) { _ in
            showDownloadStorageLimit = true
        }
        .alert("Download Storage Limit", isPresented: $showDownloadStorageLimit) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Free up space or raise the storage limit in Settings to download this track.")
        }
        .alert(
            "Listen Together",
            isPresented: Binding(
                get: { syncPlay.sessionTerminationNotice != nil },
                set: { if !$0 { syncPlay.dismissSessionTerminationNotice() } }
            )
        ) {
            Button("OK", role: .cancel) {
                syncPlay.dismissSessionTerminationNotice()
            }
        } message: {
            Text(syncPlay.sessionTerminationNotice ?? "")
        }
    }

    private var tabContent: some View {
        ZStack {
            HomeScreenView()
                .opacity(selectedTab == 0 ? 1 : 0)
                .allowsHitTesting(selectedTab == 0)
                .accessibilityHidden(selectedTab != 0)

            if visitedTabs.contains(1) || selectedTab == 1 {
                SearchView()
                    .opacity(selectedTab == 1 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 1)
                    .accessibilityHidden(selectedTab != 1)
            }

            if visitedTabs.contains(2) || selectedTab == 2 {
                PodcastsView()
                    .opacity(selectedTab == 2 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 2)
                    .accessibilityHidden(selectedTab != 2)
            }

            if visitedTabs.contains(3) || selectedTab == 3 {
                LibraryView()
                    .opacity(selectedTab == 3 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 3)
                    .accessibilityHidden(selectedTab != 3)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: selectedTab)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func bottomControls(showsTabBar: Bool, inPane: Bool, bottomInset: CGFloat) -> some View {
        let hasMiniPlayer = shouldShowPodcastMiniPlayer || nowPlaying.isBarPresented
        if PlatformCapabilities.usesDesktopLayout, hasMiniPlayer {
            DesktopMiniPlayer(podcast: shouldShowPodcastMiniPlayer) {
                openPlayer(podcast: shouldShowPodcastMiniPlayer, inPane: inPane)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)))
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: hasMiniPlayer)
        } else if hasMiniPlayer || showsTabBar {
            let scrimHeight: CGFloat = hasMiniPlayer && showsTabBar ? 150 : 115

            ZStack(alignment: .bottom) {
                if !router.isImmersiveDetailActive {
                    AudiaBottomFadeScrim(height: scrimHeight)
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: scrimHeight)
                }

                VStack(spacing: 8) {
                    if shouldShowPodcastMiniPlayer {
                        PodcastMiniPlayerBar { openPlayer(podcast: true, inPane: inPane) }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if nowPlaying.isBarPresented {
                        let miniScheme: ColorScheme = router.isImmersiveDetailActive
                            ? (router.activeDetailColorScheme ?? .dark)
                            : colorScheme
                        MiniPlayerBarView(overrideColorScheme: miniScheme) {
                            openPlayer(podcast: false, inPane: inPane)
                        }
                        .environment(\.colorScheme, miniScheme)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showsTabBar {
                        AudiaSolidTabBar(selectedTab: $selectedTab)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.bottom, showsTabBar ? (bottomInset > 0 ? 18 : 10) : (bottomInset > 0 ? bottomInset + 6 : 14))
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: showsTabBar)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }

    @ViewBuilder
    private func playerContent(
        podcast: Bool,
        presentation: NowPlayingPanelPresentation? = nil,
        onCollapse: @escaping () -> Void
    ) -> some View {
        if podcast {
            PodcastFullPlayerView(onCollapse: onCollapse, panelPresentation: presentation) { showBrowseId in
                router.open(.podcast(browseId: showBrowseId))
            }
        } else {
            FullPlayerView(onCollapse: onCollapse, panelPresentation: presentation)
        }
    }

    private func playerPanel(
        podcast: Bool,
        presentation: NowPlayingPanelPresentation,
        onCollapse: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: (presentation == .card && !PlatformCapabilities.usesDesktopLayout) ? 20 : 24, style: .continuous)
        return playerContent(podcast: podcast, presentation: presentation, onCollapse: onCollapse)
            .background(PlatformCapabilities.usesDesktopLayout ? Color.clear : AudiaTheme.surfaceElevated)
            .clipShape(shape)
            .modifier(DesktopGlassPanelModifier(enabled: PlatformCapabilities.usesDesktopLayout, cornerRadius: 24))
            .overlay {
                if !PlatformCapabilities.usesDesktopLayout {
                    shape.strokeBorder(AudiaTheme.surfaceBorder.opacity(0.8))
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: (presentation == .card || PlatformCapabilities.usesDesktopLayout) ? .black.opacity(0.22) : .clear, radius: 24, y: 8)
    }

    private func openPlayer(podcast: Bool, inPane: Bool) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            if inPane {
                playerPanePodcastOverride = podcast
                isPlayerPaneVisible = true
            } else if podcast {
                podcastPlayer.isFullPlayerPresented = true
            } else {
                isExpanded = true
            }
        }
    }

    private func collapsePlayerOverlay() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            isExpanded = false
            podcastPlayer.isFullPlayerPresented = false
        }
    }

    private var backSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                let isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                guard !isExpanded,
                      value.startLocation.x <= 28,
                      isHorizontal,
                      value.translation.width > 80 else { return }

                let router = AppRouter.shared
                let depth = router.activePathDepth
                guard depth > 0 else { return }
                Haptics.light()
                router.popActiveRoute()
            }
    }
}

/// Icon-only Liquid Glass rail shown on Mac when the full sidebar is hidden.
private struct AudiaCompactSidebar: View {
    @Binding var selectedTab: Int
    let isSettingsVisible: Bool
    let onExpand: () -> Void
    let onSettings: () -> Void
    @Namespace private var railNamespace
    @State private var hoveredId: String?

    var body: some View {
        VStack(spacing: 8) {
            Button(action: onExpand) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textSecondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(DesktopControlStyle())
            .help("Show Sidebar")
            .padding(.top, 10)

            Divider()
                .opacity(0.35)
                .padding(.horizontal, 10)

            VStack(spacing: 6) {
                railTab(id: "tab-0", icon: "house", selectedIcon: "house.fill", title: "Home", index: 0)
                railTab(id: "tab-1", icon: "magnifyingglass", selectedIcon: "magnifyingglass", title: "Search", index: 1)
                railTab(id: "tab-2", icon: "mic", selectedIcon: "mic.fill", title: "Podcasts", index: 2)
                railTab(id: "tab-3", icon: "rectangle.stack", selectedIcon: "rectangle.stack.fill", title: "Library", index: 3)
            }

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                let syncActive = SyncPlayManager.shared.session != nil
                railButton(
                    id: "listen-together",
                    icon: "person.2.wave.2.fill",
                    title: "Listen Together",
                    isSelected: false,
                    iconColor: syncActive ? .green : nil
                ) {
                    Haptics.light()
                    SyncPlayManager.shared.isModalPresented = true
                }

                railButton(
                    id: "settings",
                    icon: "gearshape",
                    title: "Settings",
                    isSelected: isSettingsVisible,
                    matchedId: "compact-rail-pill"
                ) {
                    onSettings()
                }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .modifier(DesktopGlassPanelModifier(enabled: true, cornerRadius: 22))
        .shadow(color: .black.opacity(0.16), radius: 18, y: 6)
        .padding(.vertical, 12)
        .padding(.leading, 12)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: selectedTab)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: isSettingsVisible)
    }

    private func railTab(id: String, icon: String, selectedIcon: String, title: LocalizedStringKey, index: Int) -> some View {
        let isSelected = selectedTab == index && !isSettingsVisible
        return railButton(
            id: id,
            icon: isSelected ? selectedIcon : icon,
            title: title,
            isSelected: isSelected,
            matchedId: "compact-rail-pill"
        ) {
            if selectedTab == index {
                while AppRouter.shared.activePathDepth > 0 { AppRouter.shared.popActiveRoute() }
            }
            selectedTab = index
        }
    }

    private func railButton(
        id: String,
        icon: String,
        title: LocalizedStringKey,
        isSelected: Bool,
        matchedId: String? = nil,
        iconColor: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredId == id
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(iconColor ?? (isSelected ? AudiaTheme.textPrimary : (isHovered ? AudiaTheme.textPrimary.opacity(0.88) : AudiaTheme.textSecondary)))
                .frame(width: 38, height: 38)
                .background {
                    if isSelected {
                        let pill = Circle().fill(AudiaTheme.surfaceVariant)
                        if let matchedId {
                            pill.matchedGeometryEffect(id: matchedId, in: railNamespace)
                        } else {
                            pill
                        }
                    } else if isHovered {
                        Circle().fill(Color.primary.opacity(0.06))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.92))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hoveredId = hovering ? id : (hoveredId == id ? nil : hoveredId)
            }
        }
        .help(title)
    }
}

private struct AudiaSidebar: View {
    @Binding var selectedTab: Int
    let hasPlayer: Bool
    let isPlayerPaneVisible: Bool
    let isSettingsVisible: Bool
    @Binding var isAutoHideEnabled: Bool
    let onHide: () -> Void
    let onPlayer: () -> Void
    let onSettings: () -> Void
    @Namespace private var pillNamespace
    @State private var hoveredItem: String?
    #if targetEnvironment(macCatalyst)
    @State private var sidebarPlaylists: [PlaylistEntity] = []
    @State private var targetedPlaylistId: String?
    @State private var dropFeedbackText: String?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Audia")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 21 : 28, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                if PlatformCapabilities.usesDesktopLayout {
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                            isAutoHideEnabled.toggle()
                        }
                    } label: {
                        Image(systemName: isAutoHideEnabled ? "pin.slash" : "pin")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isAutoHideEnabled ? AudiaTheme.primary : AudiaTheme.textSecondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(DesktopControlStyle())
                    .help(isAutoHideEnabled ? "Disable Auto-Hide Sidebar" : "Auto-Hide Sidebar")

                    Button(action: onHide) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(DesktopControlStyle())
                    .help("Hide Sidebar")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, PlatformCapabilities.usesDesktopLayout ? 14 : 10)

            ScrollView {
                VStack(spacing: 4) {
                    section("Home", icon: "house", selectedIcon: "house.fill", index: 0)
                    section("Search", icon: "magnifyingglass", selectedIcon: "magnifyingglass", index: 1)
                    section("Podcasts", icon: "mic", selectedIcon: "mic.fill", index: 2)
                    section("Library", icon: "rectangle.stack", selectedIcon: "rectangle.stack.fill", index: 3)

                    #if targetEnvironment(macCatalyst)
                    if !sidebarPlaylists.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("Playlists")
                                    .font(.satoshi(size: 10, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundStyle(AudiaTheme.textSecondary.opacity(0.75))
                                Spacer()
                                if let dropFeedbackText {
                                    Text(dropFeedbackText)
                                        .font(.satoshi(size: 10, weight: .bold))
                                        .foregroundStyle(AudiaTheme.primary)
                                        .lineLimit(1)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 14)
                            .padding(.bottom, 2)

                            ForEach(sidebarPlaylists, id: \.id) { playlist in
                                sidebarPlaylistDropRow(playlist)
                            }
                        }
                    }
                    #endif
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("ipad-sidebar")
            #if targetEnvironment(macCatalyst)
            .task {
                sidebarPlaylists = (try? await DatabaseService.shared.fetchPlaylists(limit: 20)) ?? []
            }
            .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsUpdated)) { _ in
                Task {
                    sidebarPlaylists = (try? await DatabaseService.shared.fetchPlaylists(limit: 20)) ?? []
                }
            }
            #endif

            VStack(spacing: 4) {
                if PlatformCapabilities.usesDesktopLayout {
                    listenTogetherSidebarButton
                }
                if hasPlayer && !PlatformCapabilities.usesDesktopLayout {
                    sidebarButton("Now Playing", icon: "play.rectangle", isSelected: isPlayerPaneVisible, action: onPlayer)
                        .accessibilityIdentifier("ipad-now-playing-toggle")
                }
                sidebarButton("Settings", id: "settings", icon: "gearshape", isSelected: isSettingsVisible, action: onSettings)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, PlatformCapabilities.usesDesktopLayout ? 14 : 24)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            if !PlatformCapabilities.usesDesktopLayout {
                ZStack {
                    AudiaTheme.surface

                    VStack(spacing: 0) {
                        AudiaTopFadeScrim(height: 175)
                        Spacer(minLength: 0)
                        AudiaBottomFadeScrim(height: hasPlayer ? 115 : 72)
                    }
                }
                .ignoresSafeArea(edges: [.top, .bottom])
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: PlatformCapabilities.usesDesktopLayout ? 22 : 0, style: .continuous))
        .modifier(DesktopGlassPanelModifier(enabled: PlatformCapabilities.usesDesktopLayout, cornerRadius: 22))
        .shadow(color: PlatformCapabilities.usesDesktopLayout ? .black.opacity(0.16) : .clear, radius: 18, y: 6)
        .padding(.vertical, PlatformCapabilities.usesDesktopLayout ? 12 : 0)
        .padding(.leading, PlatformCapabilities.usesDesktopLayout ? 12 : 0)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: selectedTab)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isSettingsVisible)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isPlayerPaneVisible)
    }

    private var listenTogetherSidebarButton: some View {
        let isActive = SyncPlayManager.shared.session != nil
        let isHovered = hoveredItem == "listen-together"
        return Button {
            Haptics.light()
            SyncPlayManager.shared.isModalPresented = true
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "person.2.wave.2.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isActive ? Color.green : (isHovered ? AudiaTheme.textPrimary : AudiaTheme.textSecondary))
                    .frame(width: 22)
                    .accessibilityHidden(true)

                Text("Listen Together")
                    .font(.satoshi(size: 13, weight: isActive ? .bold : .medium))
                    .foregroundStyle(isActive ? AudiaTheme.textPrimary : (isHovered ? AudiaTheme.textPrimary.opacity(0.88) : AudiaTheme.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background {
                if isHovered {
                    Capsule().fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.97, pressedOpacity: 0.92))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hoveredItem = hovering ? "listen-together" : (hoveredItem == "listen-together" ? nil : hoveredItem)
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    private func sidebarPlaylistDropRow(_ playlist: PlaylistEntity) -> some View {
        let isTargeted = targetedPlaylistId == playlist.id
        let isHovered = hoveredItem == "pl-\(playlist.id)"
        return Button {
            AppRouter.shared.open(.playlist(playlistId: playlist.id))
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isTargeted ? "plus.circle.fill" : "music.note.list")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isTargeted ? AudiaTheme.primary : AudiaTheme.textSecondary)
                    .frame(width: 20)
                Text(playlist.name)
                    .font(.satoshi(size: 12.5, weight: isTargeted ? .bold : .medium))
                    .foregroundStyle(isTargeted ? AudiaTheme.textPrimary : AudiaTheme.textPrimary.opacity(0.86))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AudiaTheme.primary.opacity(0.18))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AudiaTheme.primary.opacity(0.65), lineWidth: 1)
                        )
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredItem = hovering ? "pl-\(playlist.id)" : (hoveredItem == "pl-\(playlist.id)" ? nil : hoveredItem)
        }
        .onDrop(
            of: [.plainText, .text],
            isTargeted: Binding(
                get: { targetedPlaylistId == playlist.id },
                set: { targeted in
                    if targeted {
                        targetedPlaylistId = playlist.id
                    } else if targetedPlaylistId == playlist.id {
                        targetedPlaylistId = nil
                    }
                }
            )
        ) { providers in
            AudiaSongDrag.loadString(from: providers) { payload in
                guard let song = AudiaSongDrag.decodeSong(from: payload) else { return }
                Task {
                    await AudiaSongDrag.addSong(song, toPlaylistId: playlist.id)
                    await MainActor.run {
                        withAnimation { dropFeedbackText = "Added!" }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            withAnimation {
                                if dropFeedbackText == "Added!" { dropFeedbackText = nil }
                            }
                        }
                    }
                }
            }
        }
    }
    #endif

    private func section(_ title: LocalizedStringKey, icon: String, selectedIcon: String, index: Int) -> some View {
        let isSelected = selectedTab == index && !isSettingsVisible
        return sidebarButton(title, id: "tab-\(index)", icon: isSelected ? selectedIcon : icon, isSelected: isSelected, matchedId: "sidebar-nav-pill") {
            if PlatformCapabilities.usesDesktopLayout, selectedTab == index {
                while AppRouter.shared.activePathDepth > 0 { AppRouter.shared.popActiveRoute() }
            }
            selectedTab = index
        }
    }

    private func sidebarButton(
        _ title: LocalizedStringKey,
        id: String = UUID().uuidString,
        icon: String,
        isSelected: Bool = false,
        matchedId: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredItem == id
        return Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: PlatformCapabilities.usesDesktopLayout ? 15 : 17, weight: .medium))
                    .frame(width: 22)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: isSelected ? .bold : .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isSelected ? AudiaTheme.textPrimary : (isHovered ? AudiaTheme.textPrimary.opacity(0.88) : AudiaTheme.textSecondary))
            .padding(.horizontal, 12)
            .padding(.vertical, PlatformCapabilities.usesDesktopLayout ? 6 : 9)
            .frame(maxWidth: .infinity, minHeight: PlatformCapabilities.usesDesktopLayout ? 32 : 44, alignment: .leading)
            .background {
                if isSelected {
                    if PlatformCapabilities.usesDesktopLayout {
                        let pill = Capsule().fill(AudiaTheme.surfaceVariant)
                        if let matchedId {
                            pill.matchedGeometryEffect(id: matchedId, in: pillNamespace)
                        } else {
                            pill
                        }
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AudiaTheme.surfaceVariant)
                    }
                } else if PlatformCapabilities.usesDesktopLayout && isHovered {
                    Capsule().fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.97, pressedOpacity: 0.92))
        .onHover { hovering in
            if PlatformCapabilities.usesDesktopLayout {
                withAnimation(.easeOut(duration: 0.14)) {
                    hoveredItem = hovering ? id : (hoveredItem == id ? nil : hoveredItem)
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// iOS 26 Liquid Glass floating tab bar with interactive sliding glass pill and detached Search circle button.
struct AudiaSolidTabBar: View {
    @Binding var selectedTab: Int
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var dragLocationX: CGFloat?
    @State private var hoveredPillSlot: Int?

    private let pillTabs: [(index: Int, title: String, icon: String, selectedIcon: String)] = [
        (0, "Home", "house", "house.fill"),
        (2, "Podcasts", "asset:PodcastIcon", "asset:PodcastIconFill"),
        (3, "Library", "rectangle.stack", "rectangle.stack.fill")
    ]
    private let itemWidth: CGFloat = 74
    private let itemSpacing: CGFloat = 4
    private let pillPadding: CGFloat = 5

    private var activeTint: Color {
        settings.accentName == AccentPreset.all.first?.name
            ? (colorScheme == .dark ? Color.white : Color(red: 0.06, green: 0.06, blue: 0.06))
            : settings.accentColor
    }

    private var selectedSlot: Int? {
        if let hoveredPillSlot { return hoveredPillSlot }
        return pillTabs.firstIndex(where: { $0.index == selectedTab })
    }

    private var sliderOffsetX: CGFloat? {
        let step = itemWidth + itemSpacing
        let maxOffset = step * CGFloat(pillTabs.count - 1)
        if let dragX = dragLocationX {
            let centered = dragX - pillPadding - itemWidth / 2
            return min(max(0, centered), maxOffset)
        }
        guard let slot = pillTabs.firstIndex(where: { $0.index == selectedTab }) else { return nil }
        return step * CGFloat(slot)
    }

    var body: some View {
        tabBarContent
    }

    private var tabBarContent: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .leading) {
                // Real iOS 26 Liquid Glass base bar (sized by invisible slot placeholders so icons stay on top & bubble isn't clipped)
                HStack(spacing: itemSpacing) {
                    ForEach(pillTabs, id: \.index) { _ in
                        Color.clear
                            .frame(width: itemWidth, height: 48)
                    }
                }
                .padding(pillPadding)
                .audiaGlassCapsule()
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.14), radius: 16, y: 6)

                // Sliding Liquid Glass lens bubble (unclipped, can overflow bar height while dragging)
                if let offsetX = sliderOffsetX {
                    let isDragging = dragLocationX != nil
                    let lensWidth = itemWidth + (isDragging ? 14 : 2)
                    let lensHeight: CGFloat = isDragging ? 64 : 48
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.13), Color.white.opacity(0.05)]
                                    : [Color.white.opacity(0.92), Color.white.opacity(0.60)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: lensWidth, height: lensHeight)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(colorScheme == .dark ? 0.26 : 1.0),
                                            Color.white.opacity(colorScheme == .dark ? 0.06 : 0.35),
                                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.80)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1.0
                                )
                        )
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.14), radius: isDragging ? 10 : 5, y: 2)
                        .offset(x: pillPadding + offsetX - (isDragging ? 7 : 1))
                        .allowsHitTesting(false)
                        .animation(.spring(response: 0.26, dampingFraction: 0.76), value: offsetX)
                        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isDragging)
                }

                // Crisp icons always on top
                HStack(spacing: itemSpacing) {
                    ForEach(Array(pillTabs.enumerated()), id: \.element.index) { slot, item in
                        tabIcon(
                            slot: slot,
                            title: item.title,
                            icon: item.icon,
                            selectedIcon: item.selectedIcon
                        )
                    }
                }
                .padding(pillPadding)
            }
            .fixedSize(horizontal: true, vertical: true)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let slot = nearestSlot(forX: value.location.x)
                        if abs(value.translation.width) >= 6 || dragLocationX != nil {
                            dragLocationX = value.location.x
                        }
                        if hoveredPillSlot != slot {
                            hoveredPillSlot = slot
                            Haptics.selection()
                        }
                    }
                    .onEnded { value in
                        let slot = nearestSlot(forX: value.location.x)
                        let targetTab = pillTabs[slot].index
                        if selectedTab != targetTab && hoveredPillSlot == nil {
                            Haptics.selection()
                        }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            dragLocationX = nil
                            hoveredPillSlot = nil
                            selectedTab = targetTab
                        }
                    }
            )

            searchCircleButton
        }
    }

    private func nearestSlot(forX x: CGFloat) -> Int {
        let step = itemWidth + itemSpacing
        let normalized = (x - pillPadding - itemWidth / 2) / step
        let slot = Int(normalized.rounded())
        return min(max(0, slot), pillTabs.count - 1)
    }

    @ViewBuilder
    private func tabIcon(slot: Int, title: String, icon: String, selectedIcon: String) -> some View {
        let isSelected = selectedSlot == slot
        let name = isSelected ? selectedIcon : icon
        VStack(spacing: 2) {
            Group {
                if name.hasPrefix("asset:") {
                    let assetName = String(name.dropFirst(6))
                    Image(assetName)
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 21, height: 21)
                } else {
                    Image(systemName: name)
                        .font(.system(size: 19, weight: isSelected ? .semibold : .medium))
                        .frame(height: 21)
                }
            }

            Text(title)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(isSelected ? activeTint : AudiaTheme.textSecondary)
        .frame(width: itemWidth, height: 48)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
    }

    private var searchCircleButton: some View {
        let isSelected = selectedTab == 1
        return Button {
            if selectedTab != 1 {
                Haptics.selection()
            }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                selectedTab = 1
            }
        } label: {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.13), Color.white.opacity(0.05)]
                                    : [Color.white.opacity(0.92), Color.white.opacity(0.60)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(colorScheme == .dark ? 0.26 : 1.0),
                                            Color.white.opacity(colorScheme == .dark ? 0.06 : 0.35),
                                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.80)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1.0
                                )
                        )
                        .padding(5)
                }

                Image(systemName: "magnifyingglass")
                    .font(.system(size: 21, weight: isSelected ? .bold : .semibold))
                    .foregroundStyle(isSelected ? activeTint : AudiaTheme.textSecondary)
            }
            .frame(width: 58, height: 58)
            .contentShape(Circle())
            .audiaGlassCircle(isActive: false, isInteractive: true)
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.10), radius: 16, y: 6)
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
        .accessibilityLabel("Search")
    }
}

#Preview {
    ContentView()
}

private struct DesktopContentClipModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            content
        }
    }
}
