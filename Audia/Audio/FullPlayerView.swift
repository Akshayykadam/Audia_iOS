//
//  FullPlayerView.swift
//  Audia
//

import SwiftUI
import UniformTypeIdentifiers

struct FullPlayerView: View {
    let onCollapse: () -> Void
    var panelPresentation: NowPlayingPanelPresentation? = nil
    private var inSidebar: Bool { panelPresentation != nil }

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: SettingsStore
    private let player = PlayerController.shared
    @ObservedObject private var np = NowPlaying.shared
    @State private var editingProgress: Float = 0
    @State private var isEditingSlider = false
    @State private var collapseOffset: CGFloat = 0

    @ObservedObject private var likeStore = LikeStore.shared
    private var isLiked: Bool {
        guard let vid = np.videoId, !vid.isEmpty else { return false }
        return likeStore.isLiked(videoId: vid)
    }

    private var currentSongItem: SongItem? {
        if np.queueSongs.indices.contains(np.queueIndex) {
            let s = np.queueSongs[np.queueIndex]
            if s.videoId == np.videoId { return s }
        }
        if let idx = np.queueSongs.firstIndex(where: { $0.videoId == np.videoId }) {
            return np.queueSongs[idx]
        }
        guard let vid = np.videoId, !vid.isEmpty else { return nil }
        return SongItem(
            videoId: vid,
            title: np.title,
            artists: np.artists.isEmpty ? [YTArtist(name: np.displayArtist, id: nil)] : np.artists,
            album: np.albumTitle.isEmpty ? nil : np.albumTitle,
            albumId: nil,
            duration: Int(np.duration),
            thumbnailUrl: ArtworkURLs.fallback(for: vid),
            isExplicit: false,
            playlistId: nil,
            likeStatus: nil
        )
    }
    @State private var showQueue = false
    @AppStorage("playerShowLyrics") private var showLyrics = false
    @State private var pendingRoute: DetailRoute?
    @State private var showSongMenu = false
    @State private var showShareSheet = false
    @State private var showArtistPicker = false
    @State private var isResolvingArtist = false
    @State private var artworkEntryOffset: CGFloat = 0

    private var adaptiveButtonTint: Color {
        if np.videoId != nil, let primary = np.dominantColors.first, primary != Color.black {
            return primary.opacity(0.32)
        }
        return Color.white.opacity(0.14)
    }

    var body: some View {
        Group {
            if let panelPresentation {
                panelPlayer(presentation: panelPresentation)
            } else {
                immersivePlayer
            }
        }
        .onAppear {
            if CommandLine.arguments.contains("-openQueue") {
                showQueue = true
            }
        }
        .onChange(of: np.videoId) { _ in
            np.isVideoMode = false
            showQueue = false
        }
        .onChange(of: settings.audioOnlyMode) { newValue in
            if newValue {
                np.isVideoMode = false
            }
        }
        .onChange(of: np.queueSongs.count) { _ in
            np.preloadNeighborArtwork()
        }
        .onChange(of: np.queueIndex) { _ in
            np.preloadNeighborArtwork()
        }
        .onChange(of: showQueue) { newValue in
            if newValue { np.preloadNeighborArtwork() }
        }
        .task { np.preloadNeighborArtwork() }
        .modifier(MacPlayerShortcutsModifier(
            isPanel: panelPresentation != nil,
            showLyrics: $showLyrics,
            showQueue: $showQueue,
            onToggleShuffle: { np.isShuffleOn.toggle() },
            onCycleRepeat: { np.cyclePlaybackMode() }
        ))
        .sheet(isPresented: $showSongMenu) {
            if let song = currentSongItem {
                PlayerMenuSheet(song: song, onCollapseRequest: {
                    if !PlatformCapabilities.usesDesktopLayout || panelPresentation == .card {
                        onCollapse()
                    }
                })
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let song = currentSongItem {
                ShareSongSheet(song: song)
            }
        }
        .confirmationDialog("View Artist", isPresented: $showArtistPicker, titleVisibility: .visible) {
            ForEach(availableArtists, id: \.self) { artist in
                Button(artist.name) {
                    openArtist(artist)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .background(
            Color.clear
                .detailRouteSheet(item: $pendingRoute)
        )
    }

    private var immersivePlayer: some View {
        GeometryReader { geometry in
            let horizontalPadding: CGFloat = geometry.size.width < 375 ? 24 : 32
            let isCompact = geometry.size.height < 700

            let dragCornerRadius: CGFloat = collapseOffset > 0
                ? min(40, (collapseOffset / 24) * 40)
                : 0

            let isImmersiveArtwork = !showLyrics && !showQueue && !(!settings.audioOnlyMode && np.isVideoMode && np.hasVideo)
            let totalH = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom

            ZStack(alignment: .top) {
                Color(white: 0.10)
                    .zIndex(0)

                LyricsAmbientBackgroundView(isLyricsMode: showLyrics)
                    .zIndex(1)

                artwork
                    .frame(
                        width: geometry.size.width,
                        height: totalH * 0.64
                    )
                    .clipped()
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.0),
                                .init(color: .black, location: 0.68),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(alignment: .top) {
                        let topFadeHeight = geometry.safeAreaInsets.top + 92
                        let coverTint = (np.videoId != nil && np.dominantColors.first != Color.black)
                            ? (np.dominantColors.first ?? Color.black)
                            : Color.black
                        ZStack(alignment: .top) {
                            artworkImage
                                .frame(
                                    width: geometry.size.width,
                                    height: totalH * 0.64
                                )
                                .clipped()
                                .saturation(1.15)
                                .blur(radius: 24)
                                .frame(height: topFadeHeight, alignment: .top)
                                .clipped()
                                .mask(
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0.0),
                                            .init(color: .black.opacity(0.78), location: 0.50),
                                            .init(color: .clear, location: 1.0)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            LinearGradient(
                                stops: [
                                    .init(color: coverTint.opacity(0.58), location: 0.0),
                                    .init(color: coverTint.opacity(0.24), location: 0.54),
                                    .init(color: Color.clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: topFadeHeight)

                            LinearGradient(
                                stops: [
                                    .init(color: Color.black.opacity(0.18), location: 0.0),
                                    .init(color: Color.clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: geometry.safeAreaInsets.top + 36)
                        }
                        .frame(height: topFadeHeight, alignment: .top)
                        .allowsHitTesting(false)
                    }
                    .scaleEffect(isImmersiveArtwork ? 1.0 : 1.06, anchor: .top)
                    .blur(radius: isImmersiveArtwork ? 0 : 18)
                    .opacity(isImmersiveArtwork ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.42), value: isImmersiveArtwork)
                    .zIndex(2)

                VStack(spacing: 0) {
                    if !settings.audioOnlyMode && np.isVideoMode && np.hasVideo {
                        musicVideoContent
                    } else if showQueue {
                        queueContent(horizontalPadding: horizontalPadding)
                            .transition(.opacity)
                    } else {
                        mainPlayerLayout(geometry: geometry, horizontalPadding: horizontalPadding, isCompact: isCompact)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, geometry.safeAreaInsets.top)
                .padding(.bottom, geometry.safeAreaInsets.bottom)
                .zIndex(3)
            }
            .environment(\.colorScheme, .dark)
            .frame(
                width: geometry.size.width,
                height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
            )
            .clipShape(RoundedRectangle(cornerRadius: dragCornerRadius, style: .continuous))
            .offset(y: -geometry.safeAreaInsets.top + collapseOffset)
            .animation(.easeInOut(duration: 0.24), value: showQueue)
            .animation(.spring(response: 0.42, dampingFraction: 0.88), value: showLyrics)
            .simultaneousGesture(collapseDrag)
        }
    }

    // MARK: - Subviews

    private func panelPlayer(presentation: NowPlayingPanelPresentation) -> some View {
        VStack(spacing: 0) {
            if !settings.audioOnlyMode && np.isVideoMode && np.hasVideo {
                musicVideoContent
            } else if showQueue {
                queueContent(horizontalPadding: 22)
            } else if PlatformCapabilities.usesDesktopLayout, !showLyrics {
                desktopPlayer(presentation: presentation)
            } else {
                NowPlayingPaneHeader(onCollapse: onCollapse, presentation: presentation) {
                    if !settings.audioOnlyMode, np.hasVideo, !showLyrics {
                        NowPlayingPaneButton(title: "Music video", icon: "play.rectangle") {
                            showQueue = true
                            player.setVideoMode()
                        }
                    }
                    NowPlayingPaneButton(
                        title: showLyrics ? "Hide lyrics" : "Lyrics",
                        icon: showLyrics ? "quote.bubble.fill" : "quote.bubble"
                    ) {
                        showLyrics.toggle()
                    }
                    if PlatformCapabilities.usesDesktopLayout {
                        NowPlayingPaneButton(title: "Full Screen", icon: "arrow.up.left.and.arrow.down.right") {
                            NotificationCenter.default.post(name: .macToggleFullScreenPlayer, object: nil)
                        }
                    }
                    NowPlayingPaneButton(title: "Share", icon: "square.and.arrow.up") {
                        showShareSheet = true
                    }
                    NowPlayingPaneButton(title: "More options", icon: "ellipsis") {
                        showSongMenu = true
                    }
                }

                if showLyrics {
                    sidebarTrackDetails
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                    LyricsScrollSection()
                        .frame(maxHeight: .infinity)
                } else {
                    NowPlayingPaneArtwork(image: np.thumbnailUIImage, placeholderIcon: "music.note") {
                        sidebarTrackDetails
                    }
                    .simultaneousGesture(artworkSwipe)
                }

                NowPlayingPaneFooter {
                    FullPlayerProgressSlider(horizontalPadding: 0, inSidebar: true)
                    playbackControls(isCompact: false)
                    FullPlayerVolumeSlider(inSidebar: true)
                }
            }
        }
        .background {
            NowPlayingPaneBackground(image: np.thumbnailUIImage, colors: np.dominantColors)
        }
        .environment(\.colorScheme, PlatformCapabilities.usesDesktopLayout ? colorScheme : .dark)
    }

    /// A natural-height inspector; the phone player should not stretch to fill a Mac window.
    private func desktopPlayer(presentation: NowPlayingPanelPresentation) -> some View {
        GeometryReader { geometry in
            let side = min(400, geometry.size.width - 56, max(140, geometry.size.height * 0.42))
            VStack(spacing: 0) {
                NowPlayingPaneHeader(onCollapse: onCollapse, presentation: presentation) {
                    if !settings.audioOnlyMode, np.hasVideo {
                        NowPlayingPaneButton(title: "Music video", icon: "play.rectangle") {
                            player.setVideoMode()
                        }
                    }
                    NowPlayingPaneButton(title: "Lyrics", icon: "quote.bubble") { showLyrics = true }
                    NowPlayingPaneButton(title: "Full Screen", icon: "arrow.up.left.and.arrow.down.right") {
                        NotificationCenter.default.post(name: .macToggleFullScreenPlayer, object: nil)
                    }
                    NowPlayingPaneButton(title: "More options", icon: "ellipsis") { showSongMenu = true }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Group {
                            if let image = np.thumbnailUIImage {
                                Image(uiImage: image).resizable().scaledToFit()
                            } else {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(.white.opacity(0.06))
                                    .overlay { Image(systemName: "music.note").font(.system(size: 38)).foregroundStyle(.secondary) }
                            }
                        }
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(np.isPlaying ? 0.24 : 0.10), radius: np.isPlaying ? 16 : 8, y: np.isPlaying ? 8 : 4)
                        .scaleEffect(np.isPlaying ? 1.0 : 0.92)
                        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: np.isPlaying)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                        .accessibilityHidden(true)

                        sidebarTrackDetails
                        VStack(spacing: 12) {
                            FullPlayerProgressSlider(horizontalPadding: 0, inSidebar: true)
                            playbackControls(isCompact: false)
                            FullPlayerVolumeSlider(inSidebar: true)
                        }
                        .padding(.bottom, 4)
                        desktopQueuePreview
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.automatic)
            }
        }
    }

    private var desktopQueuePreview: some View {
        let startIndex = max(0, np.queueIndex + 1)
        let upcoming = Array(np.queueSongs.dropFirst(startIndex).prefix(6))
        return VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.bottom, 4)
            HStack {
                Text("Up Next").font(.satoshi(size: 12, weight: .bold))
                Spacer()
                Button("Queue") { showQueue = true }
                    .font(.satoshi(size: 11)).buttonStyle(DesktopControlStyle()).foregroundStyle(.secondary)
            }
            .padding(.bottom, 2)
            ForEach(Array(upcoming.enumerated()), id: \.offset) { offset, song in
                let targetIndex = startIndex + offset
                Button {
                    guard np.queueSongs.indices.contains(targetIndex) else { return }
                    Haptics.playTrack()
                    np.lastManualSkipTime = Date()
                    np.queueIndex = targetIndex
                    np.playCurrentSong(logContext: "desktopQueuePreview", manageResolvingFlag: false)
                } label: {
                    HStack(spacing: 9) {
                        AsyncImageView(url: song.thumbnailUrl)
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).font(.satoshi(size: 12, weight: .medium)).lineLimit(1)
                            Text(song.artists.map(\.name).joined(separator: ", "))
                                .font(.satoshi(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if PlatformCapabilities.usesDesktopLayout {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.55))
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SongRowButtonStyle())
                .onDrag {
                    AudiaSongDrag.provider(forQueueIndex: targetIndex)
                }
                .onDrop(of: [.plainText, .text], isTargeted: nil) { providers in
                    AudiaSongDrag.loadString(from: providers) { payload in
                        Task { @MainActor in
                            if let fromIndex = AudiaSongDrag.decodeQueueIndex(from: payload),
                               fromIndex != targetIndex,
                               np.queueSongs.indices.contains(fromIndex),
                               np.queueSongs.indices.contains(targetIndex) {
                                let dest = fromIndex < targetIndex ? targetIndex + 1 : targetIndex
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    np.moveQueueSongs(from: IndexSet(integer: fromIndex), to: dest)
                                }
                            } else if let dropped = AudiaSongDrag.decodeSong(from: payload) {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    np.queueSongs.insert(dropped, at: min(targetIndex, np.queueSongs.count))
                                    np.repairQueueIndex()
                                    np.persistQueueState()
                                }
                            }
                        }
                    }
                }
            }
            if upcoming.isEmpty {
                Text("Drag songs here or add from any track menu.")
                    .font(.satoshi(size: 12)).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
        }
        .onDrop(of: [.plainText, .text], isTargeted: nil) { providers in
            AudiaSongDrag.loadString(from: providers) { payload in
                guard let dropped = AudiaSongDrag.decodeSong(from: payload) else { return }
                Task { @MainActor in
                    let insertIndex = min(np.queueIndex + 1, np.queueSongs.count)
                    np.queueSongs.insert(dropped, at: insertIndex)
                    np.repairQueueIndex()
                    np.persistQueueState()
                }
            }
        }
    }

    private var sidebarTrackDetails: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .trailing) {
                VStack(spacing: 3) {
                    Text(np.title)
                        .font(.satoshi(.title3, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(PlatformCapabilities.usesDesktopLayout ? 2 : (showLyrics ? 2 : 3))
                        .fixedSize(horizontal: false, vertical: true)

                    Button(action: handleArtistTap) {
                        Text(np.displayArtist)
                            .font(.satoshi(.subheadline))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(isResolvingArtist || np.displayArtist.isEmpty)
                }
                .padding(.horizontal, 36)
                .frame(maxWidth: .infinity, alignment: .center)

                NowPlayingPaneButton(title: isLiked ? "Unlike" : "Like", icon: isLiked ? "heart.fill" : "heart") {
                    guard let song = currentSongItem else { return }
                    Haptics.success()
                    Task { await likeStore.toggle(song: song) }
                }
            }

            MusicSleepTimerBadge(alignment: .center)
        }
    }

    private var topBar: some View {
        HStack {
            Button(action: {
                Haptics.light()
                onCollapse()
            }) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))

            Spacer()

            HStack(spacing: 8) {
                Button {
                    Haptics.light()
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                        showQueue = false
                        showLyrics = true
                    }
                } label: {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                .accessibilityLabel("Lyrics")

                Button {
                    Haptics.light()
                    showShareSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                .accessibilityLabel("Share")

                Button {
                    Haptics.light()
                    showSongMenu = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                .accessibilityLabel("More options")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func queueContent(horizontalPadding: CGFloat) -> some View {
        VStack(spacing: 0) {
            QueueView(
                showQueue: $showQueue,
                isShuffleOn: $np.isShuffleOn,
                isRepeatOn: $np.isRepeatOn,
                editingProgress: $editingProgress,
                isEditingSlider: $isEditingSlider,
                pendingRoute: $pendingRoute,
                progressSlider: { FullPlayerProgressSlider(horizontalPadding: horizontalPadding, inSidebar: inSidebar) }
            )
        }
    }

    @ViewBuilder
    private func mainPlayerLayout(geometry: GeometryProxy, horizontalPadding: CGFloat, isCompact: Bool) -> some View {
        let heroLayout = showLyrics
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .center, spacing: 12))

        if !showLyrics {
            topBar
                .transition(.move(edge: .top).combined(with: .opacity))
        }

        heroLayout {
            if showLyrics {
                artwork
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Color.black.opacity(0.35), radius: 8, y: 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    .onTapGesture {
                        Haptics.light()
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                            showLyrics = false
                        }
                    }
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(artworkSwipe)
            }

            titleAndActionsRow
                .padding(.horizontal, showLyrics ? 0 : horizontalPadding)

            if !showLyrics {
                MusicSleepTimerBadge(alignment: .leading)
                    .padding(.horizontal, horizontalPadding)
            }

            if showLyrics {
                lyricsHeaderButtons
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
            }
        }
        .padding(.horizontal, showLyrics ? 16 : 0)
        .padding(.top, showLyrics ? 1 : 0)
        .padding(.bottom, showLyrics ? 4 : (isCompact ? 14 : 24))

        if showLyrics {
            LyricsScrollSection()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }

        FullPlayerProgressSlider(horizontalPadding: horizontalPadding)
            .padding(.bottom, isCompact ? 14 : 24)

        playbackControls(isCompact: isCompact)

        if !showLyrics {
            FullPlayerVolumeSlider()
                .padding(.horizontal, horizontalPadding)
                .padding(.bottom, isCompact ? 14 : 22)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var lyricsHeaderButtons: some View {
        Button {
            Haptics.light()
            withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                showLyrics = false
            }
        } label: {
            Image(systemName: "quote.bubble.fill")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(AudiaTheme.textPrimary)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                .audiaGlassCircle(isActive: true, tint: adaptiveButtonTint)
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
        .accessibilityLabel("Hide lyrics")
    }

private struct LyricsAmbientBackgroundView: View {
    let isLyricsMode: Bool
    @ObservedObject private var np = NowPlaying.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let primary = np.dominantColors.first {
                    let secondary = np.dominantColors.count > 1 ? np.dominantColors[1] : primary
                    LinearGradient(
                        stops: [
                            .init(color: primary, location: 0.0),
                            .init(color: primary, location: 0.42),
                            .init(color: secondary, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    Color(white: 0.12)
                }

                if let uiImage = np.thumbnailUIImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .saturation(isLyricsMode ? 1.4 : 1.3)
                        .blur(radius: 80)
                        .scaleEffect(isLyricsMode ? 1.32 : 1.22)
                        .opacity(isLyricsMode ? 0.36 : 0.24)
                }

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(isLyricsMode ? 0.24 : 0.14), location: 0.0),
                        .init(color: Color.black.opacity(isLyricsMode ? 0.08 : 0.0), location: 0.35),
                        .init(color: Color.black.opacity(isLyricsMode ? 0.22 : 0.12), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .drawingGroup()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.65), value: np.videoId)
        .animation(.easeInOut(duration: 0.42), value: isLyricsMode)
    }
}

    private func playbackControls(isCompact: Bool) -> some View {
        PlaybackControlsRow(
            isPlaying: np.isPlaying,
            hasPrevious: np.hasPrevious,
            hasNext: np.hasNext,
            playbackMode: np.playbackMode,
            onPrevious: { np.playPrevious() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { np.playNext() },
            onCyclePlaybackMode: { np.cyclePlaybackMode() },
            onQueue: {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                    showLyrics = false
                    showQueue = true
                }
            },
            inSidebar: inSidebar
        )
        .scaleEffect(isCompact ? 0.94 : 1)
        .padding(.bottom, inSidebar ? 0 : (isCompact ? 22 : 36))
    }

    // MARK: - Gestures

    /// Swipe left/right on the artwork to skip tracks (toggleable in Settings).
    /// Blocked at the queue's ends (no movement); on skip, the incoming
    /// artwork slides in from the swipe direction.
    private var artworkSwipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard settings.artworkSwipeNavigation else { return }
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                if value.translation.width < -60, np.hasNext {
                    Haptics.trackChanged()
                    np.playNext()
                    slideInArtwork(fromLeft: false)
                } else if value.translation.width > 60, np.hasPrevious {
                    Haptics.trackChanged()
                    np.playPrevious()
                    slideInArtwork(fromLeft: true)
                }
            }
    }

    private func slideInArtwork(fromLeft: Bool) {
        artworkEntryOffset = fromLeft ? -600 : 600
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            artworkEntryOffset = 0
        }
    }

    /// Swipe down anywhere to collapse. Vertical-dominant drags only.
    private var collapseDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !showQueue else { return }
                guard value.translation.height > 0,
                      value.translation.height > abs(value.translation.width) else { return }
                collapseOffset = value.translation.height
            }
            .onEnded { value in
                guard !showQueue else { return }
                let isVertical = value.translation.height > abs(value.translation.width)
                let shouldCollapse = isVertical && (
                    value.translation.height > 140 ||
                    value.predictedEndTranslation.height > 260
                )
                if shouldCollapse {
                    Haptics.soft()
                    onCollapse()
                } else {
                    withAnimation(.interactiveSpring(response: 0.32, dampingFraction: 0.84)) {
                        collapseOffset = 0
                    }
                }
            }
    }

    // MARK: - Player Content

    private var titleAndActionsRow: some View {
        VStack(alignment: .leading, spacing: showLyrics ? 2 : 4) {
            HStack(alignment: .center, spacing: 12) {
                MarqueeText(
                    text: np.title,
                    font: .system(size: showLyrics ? 17.5 : 22, weight: .bold, design: .rounded),
                    frameHeight: showLyrics ? 24 : 28,
                    textColor: AudiaTheme.textPrimary
                )
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if !showLyrics {
                    Button {
                        Haptics.success()
                        guard let song = currentSongItem else { return }
                        Task { await likeStore.toggle(song: song) }
                    } label: {
                        Image(systemName: isLiked ? "heart.fill" : "heart")
                            .font(.satoshi(size: 22, weight: .medium))
                            .foregroundStyle(isLiked ? Color.white : Color.white.opacity(0.76))
                            .audiaSymbolReplaceTransition()
                            .audiaSymbolBounce(value: isLiked)
                            .frame(width: 36, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.82))
                    .accessibilityLabel("Like")
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }

            Button(action: handleArtistTap) {
                Text(np.displayArtist)
                    .font(.system(size: showLyrics ? 14.5 : 15, weight: .medium, design: .rounded))
                    .foregroundColor(Color.white.opacity(0.76))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ArtistTapButtonStyle())
            .disabled(isResolvingArtist || np.displayArtist.isEmpty)
        }
    }

    private var musicVideoContent: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        np.isVideoMode = false
                        showQueue = false
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .medium, design: .rounded))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(AudiaTheme.surfaceVariant))
                        .overlay(Circle().stroke(AudiaTheme.surfaceBorder, lineWidth: 1))
                }
                .accessibilityLabel("Return to artwork player")

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)

            musicVideoStage

            QueueView(
                showQueue: $showQueue,
                isShuffleOn: $np.isShuffleOn,
                isRepeatOn: $np.isRepeatOn,
                editingProgress: $editingProgress,
                isEditingSlider: $isEditingSlider,
                pendingRoute: $pendingRoute,
                progressSlider: { FullPlayerProgressSlider(horizontalPadding: 32) },
                isVideoMode: true
            )
            .frame(maxHeight: .infinity)
        }
    }

    private var musicVideoStage: some View {
        artwork
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipped()
    }

    @ViewBuilder
    private var artwork: some View {
        Group {
            if !settings.audioOnlyMode, np.isVideoMode, np.hasVideo {
                ZStack {
                    VideoPlayerView()
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .white, location: 0.12),
                                    .init(color: .white, location: 0.95),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                    if !np.isVideoReady {
                        artworkImage
                            .transition(.opacity)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .animation(.easeOut(duration: 0.2), value: np.isVideoReady)
            } else {
                artworkImage
                    .onTapGesture {
                        guard !settings.audioOnlyMode, np.hasVideo else { return }
                        showQueue = true
                        player.setVideoMode()
                    }
            }
        }
        .offset(x: artworkEntryOffset)
        .gesture(artworkSwipe)
    }

    /// Song artwork (or placeholder), filling its container.
    private var artworkImage: some View {
        ZStack {
            if let uiImage = np.thumbnailUIImage {
                GeometryReader { geo in
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            } else {
                ZStack {
                    AudiaTheme.surfaceVariant
                    Image(systemName: "music.note")
                        .font(.system(size: 64, design: .rounded))
                        .foregroundStyle(AudiaTheme.textMuted)
                }
            }
        }
    }

}

// MARK: - Progress Slider (Isolated from parent view re-evaluations)

private struct FullPlayerProgressSlider: View {
    let horizontalPadding: CGFloat
    var inSidebar = false
    @ObservedObject private var np = NowPlaying.shared
    private let player = PlayerController.shared
    @State private var editingProgress: Float = 0
    @State private var isEditingSlider = false

    private var displayDuration: TimeInterval {
        if np.duration > 0 { return np.duration }
        return TimeInterval(np.queueSongs.first(where: { $0.videoId == np.videoId })?.duration ?? 0)
    }

    var body: some View {
        VStack(spacing: 6) {
            ProgressBar(
                progress: Binding(
                    get: { isEditingSlider ? editingProgress : np.progress },
                    set: { editingProgress = $0 }
                ),
                accentColor: np.dominantColors.first ?? AudiaTheme.primary,
                isPlaying: np.isPlaying,
                onEditingChanged: { editing in
                    if editing {
                        editingProgress = np.progress
                    } else {
                        let target = TimeInterval(editingProgress) * np.duration
                        player.seek(to: target)
                        np.currentTime = target
                        player.updateNowPlayingProgress()
                    }
                    isEditingSlider = editing
                }
            )

            HStack {
                Text(DurationFormat.playbackTime(isEditingSlider
                    ? TimeInterval(editingProgress) * np.duration
                    : np.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(inSidebar ? AudiaTheme.textSecondary : .white.opacity(0.76))

                Spacer()

                Text(DurationFormat.playbackTime(PlatformCapabilities.usesDesktopLayout ? displayDuration : np.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(inSidebar ? AudiaTheme.textSecondary : .white.opacity(0.76))
            }
        }
        .padding(.horizontal, horizontalPadding)
    }
}

extension FullPlayerView {

    // MARK: - Artist Navigation

    private var availableArtists: [YTArtist] {
        let currentSong = np.queueSongs.indices.contains(np.queueIndex) ? np.queueSongs[np.queueIndex] : nil
        if let songArtists = currentSong?.artists, !songArtists.isEmpty {
            let filtered = songArtists.filter { !$0.name.isEmpty }
            if !filtered.isEmpty { return filtered }
        }
        if !np.artists.isEmpty {
            let filtered = np.artists.filter { !$0.name.isEmpty }
            if !filtered.isEmpty { return filtered }
        }
        if !np.artist.isEmpty {
            return [YTArtist(name: np.artist, id: nil)]
        }
        if !np.displayArtist.isEmpty {
            return [YTArtist(name: np.displayArtist, id: nil)]
        }
        return []
    }

    private func handleArtistTap() {
        guard !isResolvingArtist else { return }
        Haptics.light()
        let artists = availableArtists
        if artists.count > 1 {
            showArtistPicker = true
            return
        }
        guard let artist = artists.first else { return }
        openArtist(artist)
    }

    private func openArtist(_ artist: YTArtist) {
        if let id = artist.id, !id.isEmpty {
            navigateToArtist(browseId: id)
            return
        }
        resolveArtistByName(artist.name)
    }

    private func resolveArtistByName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isResolvingArtist = true
        Task {
            defer { isResolvingArtist = false }
            var browseId: String?
            do {
                let json = try await SearchService.shared.search(query: trimmed)
                browseId = SearchParser.parseSearchResults(from: json)
                    .flatMap(\.items)
                    .compactMap { item -> String? in
                        if case .artist(let artist) = item { return artist.browseId }
                        return nil
                    }
                    .first
            } catch {
                browseId = nil
            }
            if let browseId {
                await MainActor.run {
                    navigateToArtist(browseId: browseId)
                }
            }
        }
    }

    private func navigateToArtist(browseId: String) {
        if !PlatformCapabilities.usesDesktopLayout || panelPresentation == .card {
            onCollapse()
        }
        AppRouter.shared.open(.artist(browseId: browseId))
    }
}

private struct ArtistTapButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1.0)
    }
}

struct FullPlayerVolumeSlider: View {
    var inSidebar = false
    @StateObject private var volumeObserver = SystemVolumeObserver()
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 12) {
            Button {
                Haptics.light()
                volumeObserver.setVolume(max(0, volumeObserver.volume - 0.1))
            } label: {
                Image(systemName: volumeObserver.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.1.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(inSidebar ? AudiaTheme.textSecondary : .white.opacity(0.76))
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Decrease volume")

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let clamped = CGFloat(max(0, min(1, volumeObserver.volume)))
                let trackHeight: CGFloat = isDragging ? 9 : 6

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AudiaTheme.textPrimary.opacity(0.18))
                        .frame(height: trackHeight)

                    Capsule()
                        .fill(AudiaTheme.textPrimary.opacity(isDragging ? 0.95 : 0.72))
                        .frame(width: max(trackHeight, clamped * width), height: trackHeight)
                }
                .frame(height: geo.size.height, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                Haptics.selection()
                            }
                            let next = Float(max(0, min(1, value.location.x / width)))
                            volumeObserver.setVolume(next)
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(height: 24)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isDragging)
            .background(
                SystemVolumeSlider(volumeObserver: volumeObserver)
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .allowsHitTesting(false)
            )
            .accessibilityLabel("Volume")

            Button {
                Haptics.light()
                volumeObserver.setVolume(min(1, volumeObserver.volume + 0.1))
            } label: {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(inSidebar ? AudiaTheme.textSecondary : .white.opacity(0.76))
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Increase volume")
        }
    }
}

private struct MacPlayerShortcutsModifier: ViewModifier {
    let isPanel: Bool
    @Binding var showLyrics: Bool
    @Binding var showQueue: Bool
    let onToggleShuffle: () -> Void
    let onCycleRepeat: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .onReceive(NotificationCenter.default.publisher(for: .macToggleLyrics)) { _ in
                if isPanel {
                    showQueue = false
                    showLyrics.toggle()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .macToggleQueue)) { _ in
                if isPanel {
                    showLyrics = false
                    showQueue.toggle()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .macToggleShuffle)) { _ in
                onToggleShuffle()
            }
            .onReceive(NotificationCenter.default.publisher(for: .macCycleRepeat)) { _ in
                onCycleRepeat()
            }
        #else
        content
        #endif
    }
}
