//
//  StoryShareSheets.swift
//  Audia
//

import SwiftUI
import UIKit

// MARK: - Share Song Sheet

struct ShareSongSheet: View {
    let song: SongItem

    @Environment(\.dismiss) private var dismiss
    @State private var theme: StoryCardTheme = .saved
    @State private var artwork: UIImage?
    @State private var palette: StorySharePalette = .fallback
    @State private var stickerImage: UIImage?
    @State private var activeAction: ShareAction?

    private enum ShareAction {
        case instagram
        case link
        case mp3
    }

    var body: some View {
        StoryShareSheetContainer(
            icon: "square.and.arrow.up",
            title: "Share Song",
            subtitle: "Animated Story, link, or MP3 audio",
            palette: palette,
            stickerImage: stickerImage,
            isLoadingPreview: stickerImage == nil,
            buttons: [
                StoryActionButtonSpec(
                    title: "Instagram",
                    icon: "camera.aperture",
                    isLoading: activeAction == .instagram,
                    action: handleInstagram
                ),
                StoryActionButtonSpec(
                    title: "Share Link",
                    icon: "link",
                    isLoading: activeAction == .link,
                    action: handleShareLink
                ),
                StoryActionButtonSpec(
                    title: "Share MP3",
                    icon: "waveform",
                    isLoading: activeAction == .mp3,
                    action: handleShareMP3
                )
            ],
            isBusy: activeAction != nil,
            onCycleTheme: cycleTheme,
            onClose: { dismiss() }
        )
        .task(id: song.videoId) {
            await loadInitialAssets()
        }
    }

    @MainActor
    private func loadInitialAssets() async {
        let loaded = await StoryShareHelper.loadArtwork(for: song)
        let extracted = StorySharePalette.extract(from: loaded)
        self.artwork = loaded
        self.palette = extracted
        await rebuildSticker()
    }

    @MainActor
    private func rebuildSticker() async {
        guard let artwork else { return }
        let currentTheme = theme
        let currentPalette = palette
        let currentSong = song
        let sticker = await Task.detached(priority: .userInitiated) {
            StoryShareHelper.renderSongSticker(
                song: currentSong,
                artwork: artwork,
                theme: currentTheme,
                palette: currentPalette
            )
        }.value
        self.stickerImage = sticker
    }

    private func cycleTheme() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = theme.next()
        theme = next
        StoryCardTheme.saved = next
        Task { await rebuildSticker() }
    }

    private func handleInstagram() {
        guard activeAction == nil else { return }
        activeAction = .instagram
        Task { @MainActor in
            let art: UIImage
            if let artwork { art = artwork } else { art = await StoryShareHelper.loadArtwork(for: song) }
            let pal = palette
            let currentTheme = theme
            let currentSong = song
            let canOpenIG = StoryShareHelper.canOpenInstagramStories
            let (bg, sticker, composite, videoURL) = await Task.detached(priority: .userInitiated) {
                let b = StoryShareHelper.renderMeshBackground(palette: pal)
                let s = StoryShareHelper.renderSongSticker(song: currentSong, artwork: art, theme: currentTheme, palette: pal)
                let c = StoryShareHelper.renderCompositeImage(background: b, sticker: s)
                let v = canOpenIG ? StoryShareHelper.renderMeshVideo(palette: pal) : nil
                return (b, s, c, v)
            }.value
            let link = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
            let fallbackText = "\(song.title) — \(song.artistNamesDisplay)\n\(link)"
            activeAction = nil
            dismiss()
            try? await Task.sleep(for: .milliseconds(250))
            await StoryShareHelper.shareToInstagramStories(
                background: bg,
                backgroundVideoURL: videoURL,
                sticker: sticker,
                composite: composite,
                palette: pal,
                contentURL: link,
                fallbackText: fallbackText
            )
        }
    }

    private func handleShareLink() {
        guard activeAction == nil else { return }
        activeAction = .link
        let linkURL = URL.songShareURL(videoId: song.videoId) ?? URL(string: song.webUrl)
        let title = song.artistNamesDisplay.isEmpty ? song.title : "\(song.title) – \(song.artistNamesDisplay)"
        let item: Any = linkURL.map { SongShareActivityItemSource(url: $0, title: title, thumbnail: artwork) } ?? song.webUrl
        presentShareSheet(items: [item], afterDismiss: { dismiss() })
    }

    private func handleShareMP3() {
        guard activeAction == nil else { return }
        activeAction = .mp3
        shareSong(song, downloadManager: .shared, afterDismiss: { dismiss() })
    }
}

// MARK: - Share Lyrics Sheet

struct ShareLyricsSheet: View {
    let song: SongItem
    let lines: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var theme: StoryCardTheme = .saved
    @State private var artwork: UIImage?
    @State private var palette: StorySharePalette = .fallback
    @State private var stickerImage: UIImage?
    @State private var activeAction: ShareAction?

    private enum ShareAction {
        case instagram
        case secondary
    }

    private var hasWhatsApp: Bool {
        StoryShareHelper.canOpenWhatsApp
    }

    var body: some View {
        StoryShareSheetContainer(
            icon: "quote.bubble.fill",
            title: "Share Lyrics",
            subtitle: hasWhatsApp ? "Animated Story or WhatsApp" : "Animated Story or image",
            palette: palette,
            stickerImage: stickerImage,
            isLoadingPreview: stickerImage == nil,
            buttons: [
                StoryActionButtonSpec(
                    title: "Instagram",
                    icon: "camera.aperture",
                    isLoading: activeAction == .instagram,
                    action: handleInstagram
                ),
                StoryActionButtonSpec(
                    title: hasWhatsApp ? "WhatsApp" : "Image",
                    icon: hasWhatsApp ? "message.fill" : "photo.fill",
                    isLoading: activeAction == .secondary,
                    action: handleImageShare
                )
            ],
            isBusy: activeAction != nil,
            onCycleTheme: cycleTheme,
            onClose: { dismiss() }
        )
        .task(id: song.videoId) {
            await loadInitialAssets()
        }
    }

    @MainActor
    private func loadInitialAssets() async {
        let loaded = await StoryShareHelper.loadArtwork(for: song)
        let extracted = StorySharePalette.extract(from: loaded)
        self.artwork = loaded
        self.palette = extracted
        await rebuildSticker()
    }

    @MainActor
    private func rebuildSticker() async {
        guard let artwork else { return }
        let currentTheme = theme
        let currentPalette = palette
        let currentSong = song
        let currentLines = lines
        let sticker = await Task.detached(priority: .userInitiated) {
            StoryShareHelper.renderLyricsSticker(
                song: currentSong,
                lines: currentLines,
                artwork: artwork,
                theme: currentTheme,
                palette: currentPalette
            )
        }.value
        self.stickerImage = sticker
    }

    private func cycleTheme() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = theme.next()
        theme = next
        StoryCardTheme.saved = next
        Task { await rebuildSticker() }
    }

    private func handleInstagram() {
        guard activeAction == nil else { return }
        activeAction = .instagram
        Task { @MainActor in
            let art: UIImage
            if let artwork { art = artwork } else { art = await StoryShareHelper.loadArtwork(for: song) }
            let pal = palette
            let currentTheme = theme
            let currentSong = song
            let currentLines = lines
            let canOpenIG = StoryShareHelper.canOpenInstagramStories
            let (bg, sticker, composite, videoURL) = await Task.detached(priority: .userInitiated) {
                let b = StoryShareHelper.renderMeshBackground(palette: pal)
                let s = StoryShareHelper.renderLyricsSticker(
                    song: currentSong,
                    lines: currentLines,
                    artwork: art,
                    theme: currentTheme,
                    palette: pal
                )
                let c = StoryShareHelper.renderCompositeImage(background: b, sticker: s)
                let v = canOpenIG ? StoryShareHelper.renderMeshVideo(palette: pal) : nil
                return (b, s, c, v)
            }.value
            let link = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
            let fallbackText = "\(song.title) — \(song.artistNamesDisplay)\n\(link)"
            activeAction = nil
            dismiss()
            try? await Task.sleep(for: .milliseconds(250))
            await StoryShareHelper.shareToInstagramStories(
                background: bg,
                backgroundVideoURL: videoURL,
                sticker: sticker,
                composite: composite,
                palette: pal,
                contentURL: link,
                fallbackText: fallbackText
            )
        }
    }

    private func handleImageShare() {
        guard activeAction == nil else { return }
        activeAction = .secondary
        Task { @MainActor in
            let art: UIImage
            if let artwork { art = artwork } else { art = await StoryShareHelper.loadArtwork(for: song) }
            let pal = palette
            let currentTheme = theme
            let currentSong = song
            let currentLines = lines
            let composite = await Task.detached(priority: .userInitiated) {
                let b = StoryShareHelper.renderMeshBackground(palette: pal)
                let s = StoryShareHelper.renderLyricsSticker(
                    song: currentSong,
                    lines: currentLines,
                    artwork: art,
                    theme: currentTheme,
                    palette: pal
                )
                return StoryShareHelper.renderCompositeImage(background: b, sticker: s)
            }.value
            let link = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
            let text = "\(song.title) — \(song.artistNamesDisplay)\n\(link)"
            dismiss()
            try? await Task.sleep(for: .milliseconds(250))
            StoryShareHelper.shareImage(composite, text: text)
        }
    }
}

// MARK: - Shared Sheet UI

private struct StoryActionButtonSpec {
    let title: String
    let icon: String
    let isLoading: Bool
    let action: () -> Void
}

private struct StoryShareSheetContainer: View {
    let icon: String
    let title: String
    let subtitle: String
    let palette: StorySharePalette
    let stickerImage: UIImage?
    let isLoadingPreview: Bool
    let buttons: [StoryActionButtonSpec]
    let isBusy: Bool
    let onCycleTheme: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(uiColor: palette.topBg).opacity(0.95),
                    Color(uiColor: palette.bottomBg),
                    Color.black
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                header
                    .padding(.top, 18)

                Spacer(minLength: 4)

                previewCard

                Spacer(minLength: 4)

                actionRow
                    .padding(.bottom, 22)
            }
            .padding(.horizontal, 20)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                    )
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.satoshi(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.satoshi(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
            .accessibilityLabel("Close")
        }
    }

    private var previewCard: some View {
        ZStack {
            if let stickerImage {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: isBusy)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let phase = (t / 4.0).truncatingRemainder(dividingBy: 1.0)
                    Canvas { context, size in
                        context.withCGContext { cg in
                            StoryShareHelper.drawMeshFrame(
                                in: cg,
                                size: size,
                                palette: palette,
                                phase: phase
                            )
                        }
                    }
                }
                .overlay {
                    GeometryReader { geo in
                        let widthScale = geo.size.width / 1080.0
                        Image(uiImage: stickerImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: stickerImage.size.width * widthScale)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .aspectRatio(9.0 / 16.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                .onTapGesture(perform: onCycleTheme)
                .accessibilityLabel("Animated poster preview, tap to switch card theme")
                .accessibilityAddTraits(.isButton)
            } else if isLoadingPreview {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .aspectRatio(9.0 / 16.0, contentMode: .fit)
                    .overlay {
                        ProgressView()
                            .tint(.white)
                    }
            }
        }
        .frame(maxHeight: 460)
    }

    @ViewBuilder
    private var actionRow: some View {
        let row = HStack(spacing: 10) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, spec in
                pillButton(spec)
            }
        }
        .disabled(isBusy)

        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 10) {
                row
            }
        } else {
            row
        }
    }

    private func pillButton(_ spec: StoryActionButtonSpec) -> some View {
        Button(action: spec.action) {
            HStack(spacing: 6) {
                if spec.isLoading {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.85)
                } else {
                    Image(systemName: spec.icon)
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(spec.title)
                    .font(.satoshi(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(Capsule())
            .audiaGlassCapsule(isInteractive: true, tint: Color.white.opacity(0.08))
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.95))
    }
}
