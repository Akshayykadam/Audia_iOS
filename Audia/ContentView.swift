//
//  ContentView.swift
//  Audia
//

import Combine
import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var nowPlaying = NowPlaying.shared
    @ObservedObject private var podcastPlayer = PodcastPlayerController.shared
    @ObservedObject private var syncPlay = SyncPlayManager.shared
    @State private var selectedTab = 0
    @State private var visitedTabs: Set<Int> = [0]
    @State private var isExpanded = false
    @State private var isPlayerPaneVisible = true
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
            let isPad = UIDevice.current.userInterfaceIdiom == .pad
            let usesSidebar = isPad && proxy.size.width >= 680
            let supportsPlayerPane = usesSidebar && proxy.size.width >= 1_060
            let hasPlayer = shouldShowPodcastMiniPlayer || nowPlaying.isBarPresented
            let showsPlayerPane = supportsPlayerPane && isPlayerPaneVisible && hasPlayer
            let showsPlayerOverlay = !supportsPlayerPane && (isExpanded || podcastPlayer.isFullPlayerPresented)

            HStack(spacing: 0) {
                if usesSidebar {
                    AudiaSidebar(
                        selectedTab: $selectedTab,
                        hasPlayer: hasPlayer,
                        isPlayerPaneVisible: showsPlayerPane,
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
                    .frame(width: proxy.size.width < 900 ? 172 : 200)

                    Divider()
                }

                tabContent
                    .environment(\.appBottomClearanceOverride, usesSidebar ? (hasPlayer && !showsPlayerPane ? 104 : 24) : nil)
                    .overlay(alignment: .bottom) {
                        if showsPlayerPane {
                            AudiaBottomFadeScrim(height: 115)
                                .ignoresSafeArea(edges: .bottom)
                        } else {
                            bottomControls(
                                showsTabBar: !usesSidebar && router.isAtRootTab,
                                inPane: supportsPlayerPane,
                                bottomInset: proxy.safeAreaInsets.bottom
                            )
                        }
                    }

                if showsPlayerPane {
                    playerPanel(
                        podcast: playerPaneShowsPodcast,
                        presentation: .sidebar,
                        onCollapse: { isPlayerPaneVisible = false }
                    )
                    .frame(width: min(390, max(328, proxy.size.width * 0.30)))
                    .padding(.vertical, 12)
                    .padding(.leading, 8)
                    .padding(.trailing, 12)
                    .accessibilityIdentifier("ipad-now-playing-pane")
                }
            }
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
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    } else {
                        playerContent(podcast: isPodcast, onCollapse: collapsePlayerOverlay)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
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
                openPlayer(podcast: false, inPane: supportsPlayerPane)
            }
        }
        .toggleStyle(.amoled)
        .onChange(of: nowPlaying.videoId) { _ in playerPanePodcastOverride = nil }
        .onChange(of: podcastPlayer.isActiveAudioSession) { _ in playerPanePodcastOverride = nil }
        .environmentObject(scrollState)
        .onAppear { AppRouter.shared.selectedTabIndex = selectedTab }
        .onChange(of: selectedTab) { newValue in
            visitedTabs.insert(newValue)
            Haptics.selection()
            if router.selectedTabIndex != newValue {
                router.selectedTabIndex = newValue
            }
        }
        .onChange(of: router.selectedTabIndex) { newIndex in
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
        .animation(.easeInOut(duration: 0.16), value: selectedTab)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func bottomControls(showsTabBar: Bool, inPane: Bool, bottomInset: CGFloat) -> some View {
        let hasMiniPlayer = shouldShowPodcastMiniPlayer || nowPlaying.isBarPresented
        if hasMiniPlayer || showsTabBar {
            let scrimHeight: CGFloat = hasMiniPlayer && showsTabBar ? 150 : 115

            ZStack(alignment: .bottom) {
                AudiaBottomFadeScrim(height: scrimHeight)
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: scrimHeight)

                VStack(spacing: 8) {
                    if shouldShowPodcastMiniPlayer {
                        PodcastMiniPlayerBar { openPlayer(podcast: true, inPane: inPane) }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if nowPlaying.isBarPresented {
                        MiniPlayerBarView(overrideColorScheme: colorScheme) {
                            openPlayer(podcast: false, inPane: inPane)
                        }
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
        let shape = RoundedRectangle(cornerRadius: presentation == .card ? 28 : 24)
        return playerContent(podcast: podcast, presentation: presentation, onCollapse: onCollapse)
            .background(AudiaTheme.surfaceElevated)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(AudiaTheme.surfaceBorder.opacity(0.8))
                    .allowsHitTesting(false)
            }
            .shadow(color: presentation == .card ? .black.opacity(0.22) : .clear, radius: 24, y: 8)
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

private struct AudiaSidebar: View {
    @Binding var selectedTab: Int
    let hasPlayer: Bool
    let isPlayerPaneVisible: Bool
    let onPlayer: () -> Void
    let onSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Audia")
                .font(.satoshi(.title, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            ScrollView {
                VStack(spacing: 4) {
                    section("Home", icon: "house", selectedIcon: "house.fill", index: 0)
                    section("Search", icon: "magnifyingglass", selectedIcon: "magnifyingglass", index: 1)
                    section("Podcasts", icon: "mic", selectedIcon: "mic.fill", index: 2)
                    section("Library", icon: "rectangle.stack", selectedIcon: "rectangle.stack.fill", index: 3)
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("ipad-sidebar")

            VStack(spacing: 4) {
                if hasPlayer {
                    sidebarButton("Now Playing", icon: "play.rectangle", isSelected: isPlayerPaneVisible, action: onPlayer)
                        .accessibilityIdentifier("ipad-now-playing-toggle")
                }
                sidebarButton("Settings", icon: "gearshape", action: onSettings)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 24)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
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

    private func section(_ title: LocalizedStringKey, icon: String, selectedIcon: String, index: Int) -> some View {
        let isSelected = selectedTab == index
        return sidebarButton(title, icon: isSelected ? selectedIcon : icon, isSelected: isSelected) {
            selectedTab = index
        }
    }

    private func sidebarButton(
        _ title: LocalizedStringKey,
        icon: String,
        isSelected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 22)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.satoshi(.callout, weight: isSelected ? .bold : .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isSelected ? AudiaTheme.textPrimary : AudiaTheme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12).fill(AudiaTheme.surfaceVariant)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.10), radius: 16, y: 6)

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
        Group {
            if name.hasPrefix("asset:") {
                let assetName = String(name.dropFirst(6))
                Image(assetName)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: name)
                    .font(.system(size: 22, weight: isSelected ? .semibold : .medium))
            }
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
                    .foregroundStyle(isSelected ? activeTint : AudiaTheme.textPrimary)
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
