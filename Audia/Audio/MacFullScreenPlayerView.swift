//
//  MacFullScreenPlayerView.swift
//  Audia
//

import SwiftUI

#if targetEnvironment(macCatalyst)
/// Apple Music-inspired macOS Full Screen Player with ambient mesh backdrop,
/// centered artwork + minimal transport controls, and large synced lyrics.
struct MacFullScreenPlayerView: View {
    let onExit: () -> Void

    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var np = NowPlaying.shared
    @ObservedObject private var likeStore = LikeStore.shared
    private let player = PlayerController.shared

    private var isLiked: Bool {
        guard let vid = np.videoId, !vid.isEmpty else { return false }
        return likeStore.isLiked(videoId: vid)
    }

    @State private var showLyrics = true
    @State private var showQueue = false
    @State private var showSongMenu = false
    @State private var showShareSheet = false
    @State private var showChrome = true
    @State private var hideChromeTask: Task<Void, Never>?
    @State private var editingProgress: Float = 0
    @State private var isEditingSlider = false

    private var currentSongItem: SongItem? {
        if np.queueSongs.indices.contains(np.queueIndex) {
            return np.queueSongs[np.queueIndex]
        }
        guard let videoId = np.videoId, !videoId.isEmpty else { return nil }
        return SongItem(
            videoId: videoId,
            title: np.title,
            artists: np.artists.isEmpty ? [YTArtist(name: np.displayArtist, id: nil)] : np.artists,
            album: np.albumTitle.isEmpty ? nil : np.albumTitle,
            albumId: nil,
            duration: Int(np.duration),
            thumbnailUrl: ArtworkURLs.fallback(for: videoId),
            isExplicit: false,
            playlistId: nil,
            likeStatus: nil
        )
    }

    private var displayDuration: TimeInterval {
        if np.duration > 0 { return np.duration }
        return TimeInterval(np.queueSongs.first(where: { $0.videoId == np.videoId })?.duration ?? 0)
    }

    var body: some View {
        GeometryReader { geo in
            let artSide = min(
                showLyrics || showQueue ? geo.size.width * 0.34 : geo.size.width * 0.44,
                geo.size.height * 0.50,
                440
            )
            let horizontalGap = max(44, min(96, geo.size.width * 0.06))

            ZStack {
                ambientBackdrop(size: geo.size)

                HStack(alignment: .center, spacing: (showLyrics || showQueue) ? horizontalGap : 0) {
                    leftPlayerColumn(artSide: artSide)
                        .frame(width: artSide)

                    if showQueue {
                        rightQueueColumn
                            .frame(maxWidth: min(560, geo.size.width * 0.44), maxHeight: geo.size.height * 0.78)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    } else if showLyrics {
                        LyricsScrollSection()
                            .frame(maxWidth: min(640, geo.size.width * 0.48), maxHeight: geo.size.height * 0.80)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .padding(.horizontal, max(48, geo.size.width * 0.06))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .animation(.spring(response: 0.42, dampingFraction: 0.86), value: showLyrics)
                .animation(.spring(response: 0.42, dampingFraction: 0.86), value: showQueue)

                topOverlayControls
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onAppear {
            revealChrome()
        }
        .onDisappear {
            hideChromeTask?.cancel()
        }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealChrome()
            case .ended:
                scheduleHideChrome(delay: 1.0)
            }
        }
        .onChange(of: showQueue) { isOpen in
            if isOpen {
                revealChrome(autoHide: false)
            } else {
                revealChrome()
            }
        }
        .onChange(of: showSongMenu) { isOpen in
            if !isOpen { revealChrome() }
        }
        .onChange(of: showShareSheet) { isOpen in
            if !isOpen { revealChrome() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macToggleLyrics)) { _ in
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                showQueue = false
                showLyrics.toggle()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macToggleQueue)) { _ in
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                showQueue.toggle()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macToggleShuffle)) { _ in
            np.isShuffleOn.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .macCycleRepeat)) { _ in
            np.cyclePlaybackMode()
        }
        .sheet(isPresented: $showSongMenu) {
            if let song = currentSongItem {
                PlayerMenuSheet(song: song, onCollapseRequest: onExit)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let song = currentSongItem {
                ShareSongSheet(song: song)
            }
        }
    }

    // MARK: - Ambient Backdrop

    private func ambientBackdrop(size: CGSize) -> some View {
        ZStack {
            Color(white: 0.05)

            if let image = np.thumbnailUIImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: 90, opaque: true)
                    .saturation(1.35)
                    .opacity(0.42)
            }

            if #available(iOS 18.0, *) {
                DesktopAmbientMesh(colors: np.dominantColors, isLight: false)
                    .opacity(0.72)
            }

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.24), location: 0.0),
                    .init(color: .black.opacity(0.12), location: 0.45),
                    .init(color: .black.opacity(0.44), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.7), value: np.videoId)
        .animation(.easeInOut(duration: 0.7), value: np.thumbnailVersion)
    }

    // MARK: - Top Overlay Controls

    private func revealChrome(autoHide: Bool = true) {
        if !showChrome {
            withAnimation(.easeInOut(duration: 0.22)) {
                showChrome = true
            }
        }
        if autoHide {
            scheduleHideChrome(delay: 2.8)
        } else {
            hideChromeTask?.cancel()
        }
    }

    private func scheduleHideChrome(delay: TimeInterval) {
        hideChromeTask?.cancel()
        guard !showQueue && !showSongMenu && !showShareSheet else { return }
        hideChromeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, !showQueue, !showSongMenu, !showShareSheet else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                showChrome = false
            }
        }
    }

    private var topOverlayControls: some View {
        VStack {
            HStack(spacing: 10) {
                Spacer()

                Button {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                        showQueue.toggle()
                    }
                } label: {
                    Image(systemName: showQueue ? "list.bullet.circle.fill" : "list.bullet")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(showQueue ? .white : .white.opacity(0.88))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(showQueue ? 0.24 : 0.14), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                }
                .buttonStyle(DesktopControlStyle())
                .help("Up Next Queue")
                .accessibilityLabel("Queue")

                Button {
                    showShareSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                }
                .buttonStyle(DesktopControlStyle())
                .help("Share")
                .accessibilityLabel("Share")

                Button(action: onExit) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                }
                .buttonStyle(DesktopControlStyle())
                .keyboardShortcut(.escape, modifiers: [])
                .help("Exit Full Screen (Esc)")
                .accessibilityLabel("Exit Full Screen")
            }
            .padding(.trailing, 24)
            .padding(.top, 18)
            .opacity(showChrome ? 1.0 : 0.0)
            .allowsHitTesting(showChrome)

            Spacer()
        }
    }

    // MARK: - Left Column (Artwork + Scrubber + Transport)

    private func leftPlayerColumn(artSide: CGFloat) -> some View {
        VStack(spacing: 22) {
            Group {
                if let image = np.thumbnailUIImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.white.opacity(0.08))
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: 54))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                }
            }
            .frame(width: artSide, height: artSide)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.75)
            )
            .shadow(
                color: .black.opacity(np.isPlaying ? 0.44 : 0.22),
                radius: np.isPlaying ? 30 : 14,
                y: np.isPlaying ? 14 : 6
            )
            .scaleEffect(np.isPlaying ? 1.0 : 0.94)
            .animation(.spring(response: 0.45, dampingFraction: 0.78), value: np.isPlaying)

            VStack(spacing: 3) {
                Text(np.title)
                    .font(.satoshi(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(np.displayArtist)
                    .font(.satoshi(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
            }
            .frame(maxWidth: artSide)

            scrubberSection(width: artSide)

            transportRow(width: artSide)
        }
    }

    private func scrubberSection(width: CGFloat) -> some View {
        let total = max(displayDuration, 0)
        let current = isEditingSlider ? TimeInterval(editingProgress) * total : np.currentTime
        let remaining = max(0, total - current)

        return VStack(spacing: 8) {
            HStack {
                Text(DurationFormat.playbackTime(current))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))

                Spacer()

                Text("-\(DurationFormat.playbackTime(remaining))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
            }

            ProgressBar(
                progress: Binding(
                    get: { isEditingSlider ? editingProgress : np.progress },
                    set: { editingProgress = $0 }
                ),
                accentColor: .white,
                isPlaying: np.isPlaying,
                onEditingChanged: { editing in
                    if editing {
                        editingProgress = np.progress
                    } else if total > 0 {
                        let target = TimeInterval(editingProgress) * total
                        player.seek(to: target)
                        np.currentTime = target
                        player.updateNowPlayingProgress()
                    }
                    isEditingSlider = editing
                }
            )
        }
        .frame(width: width)
    }

    private func transportRow(width: CGFloat) -> some View {
        HStack {
            Button {
                showSongMenu = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(DesktopControlStyle())
            .accessibilityLabel("More options")

            Spacer()

            HStack(spacing: 30) {
                Button {
                    np.playPrevious()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(np.hasPrevious ? .white : .white.opacity(0.35))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(DesktopControlStyle())
                .disabled(!np.hasPrevious)
                .accessibilityLabel("Previous")

                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: np.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .audiaSymbolReplaceTransition()
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(DesktopControlStyle())
                .accessibilityLabel(np.isPlaying ? "Pause" : "Play")

                Button {
                    np.playNext()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(np.hasNext ? .white : .white.opacity(0.35))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(DesktopControlStyle())
                .disabled(!np.hasNext)
                .accessibilityLabel("Next")
            }

            Spacer()

            Button {
                guard let song = currentSongItem else { return }
                Haptics.success()
                Task { await likeStore.toggle(song: song) }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isLiked ? Color.red : .white.opacity(0.86))
                    .audiaSymbolReplaceTransition()
                    .audiaSymbolBounce(value: isLiked)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(DesktopControlStyle())
            .accessibilityLabel(isLiked ? "Unlike" : "Like")
        }
        .frame(width: width)
    }

    // MARK: - Right Queue Column

    private var rightQueueColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Up Next")
                .font(.satoshi(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(np.queueSongs.enumerated()), id: \.offset) { index, song in
                        let isCurrent = index == np.queueIndex
                        Button {
                            guard np.queueSongs.indices.contains(index) else { return }
                            Haptics.playTrack()
                            np.lastManualSkipTime = Date()
                            np.queueIndex = index
                            np.playCurrentSong(logContext: "macFullScreenQueue", manageResolvingFlag: false)
                        } label: {
                            HStack(spacing: 12) {
                                AsyncImageView(url: song.thumbnailUrl)
                                    .frame(width: 42, height: 42)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.satoshi(size: 14, weight: isCurrent ? .bold : .semibold))
                                        .foregroundStyle(isCurrent ? AudiaTheme.primary : .white)
                                        .lineLimit(1)

                                    Text(song.artists.map(\.name).joined(separator: ", "))
                                        .font(.satoshi(size: 12, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.62))
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                if isCurrent {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(AudiaTheme.primary)
                                } else if song.duration > 0 {
                                    Text(DurationFormat.playbackTime(TimeInterval(song.duration)))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isCurrent ? .white.opacity(0.10) : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.vertical, 16)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.white.opacity(0.10), lineWidth: 0.75)
        )
    }
}
#endif
