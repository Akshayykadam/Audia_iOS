//
//  PodcastPlayerView.swift
//  Audia
//

import Nuke
import SwiftUI

/// Dedicated mini player bar for Podcasts matching `MiniPlayerBarView` aesthetics
/// (circular channel artwork, podcast title/show, ±15s/30s + play/pause controls).
struct PodcastMiniPlayerBar: View {
    let onExpand: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var player = PodcastPlayerController.shared

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    private var titleColor: Color {
        colorScheme == .dark ? .white : .black
    }

    private var subtitleColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.70) : Color.black.opacity(0.78)
    }

    var body: some View {
        if let episode = player.currentEpisode {
            HStack(spacing: 10) {
                Button {
                    Haptics.light()
                    onExpand()
                } label: {
                    HStack(spacing: 10) {
                        PodcastArtworkView(
                            explicitChannelURL: episode.channelThumbnailUrl,
                            showBrowseId: episode.showBrowseId,
                            showTitle: episode.showTitle,
                            size: 42,
                            cornerRadius: 21
                        )

                        VStack(alignment: .leading, spacing: 1) {
                            MarqueeText(
                                text: episode.title,
                                font: .satoshi(size: 15, weight: .semibold),
                                frameHeight: 20,
                                textColor: titleColor
                            )

                            HStack(spacing: 5) {
                                Text(episode.showTitle)
                                    .font(.satoshi(size: 12))
                                    .foregroundStyle(subtitleColor)
                                    .lineLimit(1)

                                if abs(player.playbackSpeed - 1.0) > 0.05 {
                                    Text(String(format: "%.2gx", player.playbackSpeed))
                                        .font(.satoshi(size: 10.5, weight: .bold))
                                        .foregroundStyle(effectiveAccent)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 2) {
                    Button {
                        Haptics.light()
                        player.skipBackward(15)
                    } label: {
                        Image(systemName: "gobackward.15")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(titleColor)
                            .frame(width: 34, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                    .accessibilityLabel("Rewind 15 seconds")

                    Button {
                        Haptics.light()
                        player.togglePlayPause()
                    } label: {
                        Group {
                            if player.isLoading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(titleColor)
                                    .audiaSymbolReplaceTransition()
                            }
                        }
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                    Button {
                        Haptics.light()
                        player.skipForward(30)
                    } label: {
                        Image(systemName: "goforward.30")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(titleColor)
                            .frame(width: 34, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                    .accessibilityLabel("Forward 30 seconds")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .frame(height: 60)
            .frame(maxWidth: .infinity)
            .clipShape(Capsule())
            .audiaGlassCapsule()
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.08), radius: 14, y: 5)
            .padding(.horizontal, 16)
        }
    }
}

/// Dedicated full-screen Podcast Player matching Audia's immersive Music `FullPlayerView` UI/UX.
struct PodcastFullPlayerView: View {
    let onCollapse: () -> Void
    var panelPresentation: NowPlayingPanelPresentation? = nil
    var onOpenShow: ((String) -> Void)? = nil
    private var inSidebar: Bool { panelPresentation != nil }

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var player = PodcastPlayerController.shared

    @State private var collapseOffset: CGFloat = 0
    @State private var showNotes = false
    @State private var showQueue = false
    @State private var backdropImage: UIImage?
    @State private var dominantColors: [Color] = []
    @State private var loadedBackdropUrl: String?

    private var adaptiveButtonTint: Color {
        if inSidebar { return .clear }
        if let primary = dominantColors.first {
            return primary.opacity(0.32)
        }
        return Color.white.opacity(0.14)
    }

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    private var currentSongForDownload: SongItem? {
        guard let ep = player.currentEpisode else { return nil }
        return SongItem(
            videoId: ep.videoId,
            title: ep.title,
            artists: [YTArtist(name: ep.showTitle, id: ep.showBrowseId)],
            album: nil,
            albumId: nil,
            duration: Int(player.duration > 0 ? player.duration : ep.duration),
            thumbnailUrl: player.resolvedChannelThumbnailUrl,
            isExplicit: false,
            playlistId: nil,
            likeStatus: nil
        )
    }

    var body: some View {
        Group {
            if let panelPresentation {
                panelPlayer(presentation: panelPresentation)
            } else {
                immersivePlayer
            }
        }
        .task(id: player.resolvedChannelThumbnailUrl) {
            await loadBackdropImage()
        }
        .sheet(isPresented: $showQueue) {
            podcastQueueSheet
        }
    }

    private var immersivePlayer: some View {
        GeometryReader { geometry in
            let horizontalPadding: CGFloat = geometry.size.width < 375 ? 24 : 32
            let isCompact = geometry.size.height < 700
            let dragCornerRadius: CGFloat = collapseOffset > 0
                ? min(40, (collapseOffset / 24) * 40)
                : 0
            let isImmersiveArtwork = !showNotes
            let totalH = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom

            ZStack(alignment: .top) {
                Color(white: 0.10)
                    .zIndex(0)

                PodcastAmbientBackgroundView(
                    isNotesMode: showNotes,
                    dominantColors: dominantColors,
                    uiImage: backdropImage,
                    episodeId: player.currentEpisode?.videoId
                )
                .zIndex(1)

                immersiveChannelArtwork
                    .frame(width: geometry.size.width, height: totalH * 0.64)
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
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.24),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: geometry.safeAreaInsets.top + 64)
                        .allowsHitTesting(false)
                    }
                    .scaleEffect(isImmersiveArtwork ? 1.0 : 1.06, anchor: .top)
                    .blur(radius: isImmersiveArtwork ? 0 : 18)
                    .opacity(isImmersiveArtwork ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.42), value: isImmersiveArtwork)
                    .zIndex(2)

                VStack(spacing: 0) {
                    mainPlayerLayout(
                        horizontalPadding: horizontalPadding,
                        isCompact: isCompact
                    )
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
            .animation(.spring(response: 0.42, dampingFraction: 0.88), value: showNotes)
            .simultaneousGesture(collapseDrag)
        }
    }

    // MARK: - Main Layout (mirrors Music FullPlayerView)

    private func panelPlayer(presentation: NowPlayingPanelPresentation) -> some View {
        VStack(spacing: 0) {
            NowPlayingPaneHeader(onCollapse: onCollapse, presentation: presentation) {
                sleepTimerButton
                NowPlayingPaneButton(
                    title: showNotes ? "Hide episode notes" : "Episode notes",
                    icon: showNotes ? "doc.text.fill" : "doc.text"
                ) {
                    showNotes.toggle()
                }
            }

            if showNotes {
                sidebarEpisodeDetails
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                episodeNotesScrollSection
                    .frame(maxHeight: .infinity)
            } else {
                NowPlayingPaneArtwork(image: backdropImage, placeholderIcon: "mic") {
                    sidebarEpisodeDetails
                }
            }

            NowPlayingPaneFooter {
                PodcastProgressSlider(horizontalPadding: 0, accentColor: effectiveAccent, inSidebar: true)
                podcastTransportRow(isCompact: false)
                FullPlayerVolumeSlider(inSidebar: true)
            }
        }
        .background {
            NowPlayingPaneBackground(image: backdropImage, colors: dominantColors)
        }
        .environment(\.colorScheme, PlatformCapabilities.usesDesktopLayout ? colorScheme : .dark)
    }

    @ViewBuilder
    private var sidebarEpisodeDetails: some View {
        if let episode = player.currentEpisode {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(episode.title)
                        .font(.satoshi(.title3, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .lineLimit(showNotes ? 2 : 3)
                        .fixedSize(horizontal: false, vertical: true)

                    let showTitle = Text(episode.showTitle)
                        .font(.satoshi(.subheadline, weight: .medium))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let showID = episode.showBrowseId, let onOpenShow {
                        Button {
                            Haptics.light()
                            onOpenShow(showID)
                        } label: {
                            showTitle
                        }
                        .buttonStyle(.plain)
                    } else {
                        showTitle
                    }

                    if let date = episode.publishDate, !date.isEmpty {
                        Text(date)
                            .font(.satoshi(.caption))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }
                    if let error = player.errorMessage {
                        Text(error)
                            .font(.satoshi(.footnote))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !showNotes {
                    downloadEpisodeButton(for: episode)
                }
            }
        }
    }

    @ViewBuilder
    private func mainPlayerLayout(horizontalPadding: CGFloat, isCompact: Bool) -> some View {
        let heroLayout = showNotes
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .center, spacing: 12))

        if !showNotes {
            topBar
                .transition(.move(edge: .top).combined(with: .opacity))
        }

        heroLayout {
            if showNotes, let ep = player.currentEpisode {
                PodcastArtworkView(
                    explicitChannelURL: ep.channelThumbnailUrl,
                    showBrowseId: ep.showBrowseId,
                    showTitle: ep.showTitle,
                    size: 54,
                    cornerRadius: 10
                )
                .shadow(color: Color.black.opacity(0.35), radius: 8, y: 4)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                .onTapGesture {
                    Haptics.light()
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                        showNotes = false
                    }
                }
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }

            titleAndActionsRow
                .padding(.horizontal, showNotes ? 0 : horizontalPadding)

            if showNotes {
                notesHeaderButtons
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
            }
        }
        .padding(.horizontal, showNotes ? 16 : 0)
        .padding(.top, showNotes ? 1 : 0)
        .padding(.bottom, showNotes ? 4 : (isCompact ? 14 : 24))

        if showNotes {
            episodeNotesScrollSection
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }

        PodcastProgressSlider(
            horizontalPadding: horizontalPadding,
            accentColor: dominantColors.first ?? effectiveAccent
        )
        .padding(.bottom, isCompact ? 14 : 24)

        podcastTransportRow(isCompact: isCompact)

        if !showNotes {
            FullPlayerVolumeSlider()
                .padding(.horizontal, horizontalPadding)
                .padding(.bottom, isCompact ? 14 : 22)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            Button {
                Haptics.light()
                onCollapse()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
            .accessibilityLabel("Collapse player")

            Spacer()

            HStack(spacing: 8) {
                sleepTimerButton

                Button {
                    Haptics.light()
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                        showNotes = true
                    }
                } label: {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                .accessibilityLabel("Episode notes")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var notesHeaderButtons: some View {
        HStack(spacing: 8) {
            sleepTimerButton

            Button {
                Haptics.light()
                withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                    showNotes = false
                }
            } label: {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle(isActive: true, tint: adaptiveButtonTint)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
            .accessibilityLabel("Hide episode notes")
        }
    }

    private var sleepTimerButton: some View {
        Menu {
            let options: [PodcastPlayerController.SleepTimerOption] = [
                .off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfEpisode
            ]
            ForEach(options) { option in
                Button {
                    Haptics.selection()
                    player.setSleepTimer(option)
                } label: {
                    if player.sleepTimerOption == option {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            Group {
                if let rem = player.sleepTimerRemaining, rem > 0 {
                    Text("\(Int(ceil(rem / 60)))m")
                        .font(.satoshi(size: 12.5, weight: .bold))
                        .monospacedDigit()
                } else {
                    Image(systemName: player.sleepTimerOption == .off ? "moon" : "moon.fill")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(player.sleepTimerOption == .off ? AudiaTheme.textPrimary : effectiveAccent)
            .frame(width: 40, height: 40)
            .contentShape(Circle())
            .audiaGlassCircle(isActive: player.sleepTimerOption != .off, tint: adaptiveButtonTint)
        }
        .accessibilityLabel("Sleep timer")
    }

    // MARK: - Immersive Channel Artwork

    @ViewBuilder
    private var immersiveChannelArtwork: some View {
        if let uiImage = backdropImage {
            GeometryReader { geo in
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
        } else if let url = player.resolvedChannelThumbnailUrl {
            GeometryReader { geo in
                AsyncImageView(url: url)
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
        } else {
            ZStack {
                AudiaTheme.surfaceVariant
                Image(systemName: "mic.fill")
                    .font(.system(size: 64, design: .rounded))
                    .foregroundStyle(AudiaTheme.textMuted)
            }
        }
    }

    // MARK: - Title & Actions

    private var titleAndActionsRow: some View {
        VStack(alignment: .leading, spacing: showNotes ? 2 : 4) {
            if let ep = player.currentEpisode {
                HStack(alignment: .center, spacing: 12) {
                    MarqueeText(
                        text: ep.title,
                        font: .system(size: showNotes ? 17.5 : 22, weight: .bold, design: .rounded),
                        frameHeight: showNotes ? 24 : 28,
                        textColor: AudiaTheme.textPrimary
                    )
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if !showNotes {
                        downloadEpisodeButton(for: ep)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        if let showId = ep.showBrowseId {
                            Haptics.light()
                            onCollapse()
                            onOpenShow?(showId)
                        }
                    } label: {
                        Text(ep.showTitle)
                            .font(.system(size: showNotes ? 14.5 : 15, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.white.opacity(ep.showBrowseId != nil ? 0.76 : 0.56))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .buttonStyle(.plain)
                    .disabled(ep.showBrowseId == nil)

                    if let date = ep.publishDate, !date.isEmpty {
                        Text("• \(date)")
                            .font(.system(size: 14, weight: .regular, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }

                if let error = player.errorMessage {
                    Text(error)
                        .font(.satoshi(size: 12, weight: .medium))
                        .foregroundStyle(.red.opacity(0.9))
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func downloadEpisodeButton(for ep: PodcastPlaybackEpisode) -> some View {
        let state = downloadManager.state(for: ep.videoId)
        let label: LocalizedStringKey = switch state {
        case .completed: "Remove download"
        case .downloading: "Stop download"
        case .notStarted, .failed: "Download episode"
        }
        Button {
            Haptics.light()
            guard let song = currentSongForDownload else { return }
            switch state {
            case .completed:
                Task { await downloadManager.delete(videoId: ep.videoId) }
            case .downloading:
                downloadManager.cancel(videoId: ep.videoId)
            case .notStarted, .failed:
                Task { await downloadManager.download(song: song) }
            }
        } label: {
            Group {
                switch state {
                case .completed:
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(effectiveAccent)
                case .downloading(let pct):
                    ProgressView(value: pct)
                        .progressViewStyle(.circular)
                        .tint(effectiveAccent)
                        .scaleEffect(0.72)
                case .notStarted, .failed:
                    Image(systemName: "arrow.down")
                        .foregroundStyle(AudiaTheme.textPrimary)
                }
            }
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .frame(width: inSidebar ? 44 : 36, height: inSidebar ? 44 : 36)
            .contentShape(Circle())
            .audiaGlassCircle(isActive: state == .completed, isInteractive: true, tint: adaptiveButtonTint)
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
        .accessibilityLabel(label)
    }

    // MARK: - Transport Controls Row (Matches PlaybackControlsRow Geometry)

    private func podcastTransportRow(isCompact: Bool) -> some View {
        HStack(spacing: 0) {
            // Speed selector
            Menu {
                ForEach(PodcastPlayerController.availableSpeeds, id: \.self) { speed in
                    Button {
                        Haptics.selection()
                        player.setSpeed(speed)
                    } label: {
                        if abs(player.playbackSpeed - speed) < 0.05 {
                            Label(String(format: "%.2gx", speed), systemImage: "checkmark")
                        } else {
                            Text(String(format: "%.2gx", speed))
                        }
                    }
                }
            } label: {
                Text(String(format: "%.2gx", player.playbackSpeed))
                    .font(.satoshi(size: 14, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(abs(player.playbackSpeed - 1.0) > 0.05 ? effectiveAccent : AudiaTheme.textPrimary)
                    .frame(width: 50, height: 34)
                    .contentShape(Capsule())
                    .audiaGlassCapsule(isActive: abs(player.playbackSpeed - 1.0) > 0.05, isInteractive: true, tint: adaptiveButtonTint)
            }
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Playback speed")

            // Rewind 15s
            Button {
                Haptics.light()
                player.skipBackward(15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Rewind 15 seconds")

            // Center Play/Pause matching PlayerPlayPauseButton
            Button {
                Haptics.medium()
                player.togglePlayPause()
            } label: {
                Group {
                    if player.isLoading {
                        ProgressView()
                            .tint(inSidebar ? AudiaTheme.background : AudiaTheme.textPrimary)
                            .scaleEffect(1.15)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: inSidebar ? 23 : 38, weight: .bold))
                            .foregroundStyle(inSidebar ? AudiaTheme.background : AudiaTheme.textPrimary)
                            .audiaSymbolReplaceTransition()
                    }
                }
                .frame(width: inSidebar ? 54 : 64, height: inSidebar ? 54 : 64)
                .background {
                    if inSidebar { Circle().fill(AudiaTheme.textPrimary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
            .frame(width: 56, height: inSidebar ? 54 : 48)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            // Forward 30s
            Button {
                Haptics.light()
                player.skipForward(30)
            } label: {
                Image(systemName: "goforward.30")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Forward 30 seconds")

            // Episode Queue
            Button {
                Haptics.light()
                showQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(showQueue ? effectiveAccent : AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle(isActive: showQueue, isInteractive: true, tint: adaptiveButtonTint)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Episode queue")
        }
        .padding(.horizontal, inSidebar ? 0 : 16)
        .scaleEffect(isCompact ? 0.94 : 1)
        .padding(.bottom, inSidebar ? 0 : (isCompact ? 22 : 36))
    }

    // MARK: - Inline Notes View (mirrors LyricsScrollSection slot)

    private var episodeNotesScrollSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let desc = player.currentEpisode?.descriptionText, !desc.isEmpty {
                    Text(desc)
                        .font(.satoshi(size: 16, weight: .medium))
                        .foregroundStyle(AudiaTheme.textPrimary.opacity(0.9))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                } else {
                    Text("No episode notes available.")
                        .font(.satoshi(size: 15, weight: .medium))
                        .foregroundStyle(AudiaTheme.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Queue Sheet (Native Liquid Glass)

    private var podcastQueueSheet: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Episode Queue")
                        .font(.satoshi(size: 20, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                    Text("\(player.queue.count) \(player.queue.count == 1 ? "episode" : "episodes")")
                        .font(.satoshi(size: 13, weight: .medium))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }

                Spacer()

                Button {
                    Haptics.light()
                    showQueue = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, isInteractive: true)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("Close queue")
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, item in
                        let isCurrent = index == player.currentIndex
                        Button {
                            Haptics.playTrack()
                            player.play(item, in: player.queue)
                            showQueue = false
                        } label: {
                            HStack(spacing: 12) {
                                PodcastArtworkView(
                                    explicitChannelURL: item.channelThumbnailUrl,
                                    showBrowseId: item.showBrowseId,
                                    showTitle: item.showTitle,
                                    size: 48,
                                    cornerRadius: 10
                                )

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.satoshi(size: 14.5, weight: isCurrent ? .bold : .semibold))
                                        .foregroundStyle(isCurrent ? effectiveAccent : AudiaTheme.textPrimary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    HStack(spacing: 6) {
                                        Text(item.showTitle)
                                            .font(.satoshi(size: 12.5, weight: .medium))
                                            .foregroundStyle(AudiaTheme.textSecondary)
                                            .lineLimit(1)

                                        if item.duration > 0 {
                                            Text("• \(DurationFormat.playbackTime(item.duration))")
                                                .font(.satoshi(size: 12))
                                                .foregroundStyle(AudiaTheme.textMuted)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                    }
                                }

                                Spacer(minLength: 4)

                                if isCurrent {
                                    Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(effectiveAccent)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .modifier(QueueRowGlassModifier(isCurrent: isCurrent))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
        }
        .background(Color.clear)
        .appSheetChrome([.medium, .large])
    }

    // MARK: - Gestures & Helpers

    private var collapseDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !showNotes else { return }
                guard value.translation.height > 0,
                      value.translation.height > abs(value.translation.width) else { return }
                collapseOffset = value.translation.height
            }
            .onEnded { value in
                guard !showNotes else { return }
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

    private func loadBackdropImage() async {
        guard let urlStr = player.resolvedChannelThumbnailUrl,
              !urlStr.isEmpty,
              let url = URL(string: urlStr) else {
            backdropImage = nil
            dominantColors = []
            loadedBackdropUrl = nil
            return
        }
        guard urlStr != loadedBackdropUrl else { return }
        if inSidebar { backdropImage = nil }
        if let img = try? await ImagePipeline.shared.image(for: url) {
            guard !Task.isCancelled, player.resolvedChannelThumbnailUrl == urlStr else { return }
            if inSidebar {
                let colors = await Task.detached(priority: .userInitiated) {
                    img.extractDominantColors()
                }.value
                guard !Task.isCancelled, player.resolvedChannelThumbnailUrl == urlStr else { return }
                loadedBackdropUrl = urlStr
                backdropImage = img
                dominantColors = colors
                return
            }
            let processed = await Task.detached(priority: .userInitiated) {
                (cropped: img.centerCroppedSquare(), colors: img.extractDominantColors())
            }.value
            guard player.resolvedChannelThumbnailUrl == urlStr else { return }
            loadedBackdropUrl = urlStr
            backdropImage = processed.cropped
            dominantColors = processed.colors
        }
    }
}

private struct PodcastProgressSlider: View {
    let horizontalPadding: CGFloat
    let accentColor: Color
    var inSidebar = false
    @ObservedObject private var player = PodcastPlayerController.shared
    @State private var editingProgress: Float = 0
    @State private var isEditingSlider = false

    var body: some View {
        let current = isEditingSlider ? TimeInterval(editingProgress) * player.duration : player.currentTime
        let remaining = max(0, player.duration - current)
        VStack(spacing: 6) {
            ProgressBar(
                progress: Binding(
                    get: { isEditingSlider ? editingProgress : Float(player.progress) },
                    set: { editingProgress = $0 }
                ),
                accentColor: accentColor,
                isPlaying: player.isPlaying,
                onEditingChanged: { editing in
                    if editing {
                        editingProgress = Float(player.progress)
                    } else {
                        let target = TimeInterval(editingProgress) * player.duration
                        player.seek(to: target)
                    }
                    isEditingSlider = editing
                }
            )

            HStack {
                Text(DurationFormat.playbackTime(current))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(inSidebar ? AudiaTheme.textSecondary : .white.opacity(0.76))

                Spacer()

                Text(inSidebar
                     ? DurationFormat.playbackTime(player.duration)
                     : (player.duration > 0 ? "-\(DurationFormat.playbackTime(remaining))" : "0:00"))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(inSidebar ? AudiaTheme.textSecondary : .white.opacity(0.76))
            }
        }
        .padding(.horizontal, horizontalPadding)
    }
}

private struct PodcastAmbientBackgroundView: View {
    let isNotesMode: Bool
    let dominantColors: [Color]
    let uiImage: UIImage?
    let episodeId: String?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let primary = dominantColors.first {
                    let secondary = dominantColors.count > 1 ? dominantColors[1] : primary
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

                if let uiImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .saturation(isNotesMode ? 1.4 : 1.3)
                        .blur(radius: 80)
                        .scaleEffect(isNotesMode ? 1.32 : 1.22)
                        .opacity(isNotesMode ? 0.36 : 0.24)
                }

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(isNotesMode ? 0.24 : 0.14), location: 0.0),
                        .init(color: Color.black.opacity(isNotesMode ? 0.08 : 0.0), location: 0.35),
                        .init(color: Color.black.opacity(isNotesMode ? 0.22 : 0.12), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .drawingGroup()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.65), value: episodeId)
        .animation(.easeInOut(duration: 0.42), value: isNotesMode)
    }
}

private struct QueueRowGlassModifier: ViewModifier {
    let isCurrent: Bool
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if isCurrent {
            content
                .audiaGlassCard(cornerRadius: 16, isInteractive: true)
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.03))
                )
        }
    }
}
