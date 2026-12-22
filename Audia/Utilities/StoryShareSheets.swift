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
    @State private var backgroundImage: UIImage?
    @State private var previewComposite: UIImage?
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
            subtitle: "Instagram Story, link, or MP3 audio",
            palette: palette,
            previewImage: previewComposite,
            isLoadingPreview: previewComposite == nil,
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
        let bg = await Task.detached(priority: .userInitiated) {
            StoryShareHelper.renderBlurredBackground(palette: extracted, artwork: loaded)
        }.value
        self.artwork = loaded
        self.palette = extracted
        self.backgroundImage = bg
        await rebuildPreview()
    }

    @MainActor
    private func rebuildPreview() async {
        guard let artwork, let bg = backgroundImage else { return }
        let currentTheme = theme
        let currentPalette = palette
        let currentSong = song
        let composite = await Task.detached(priority: .userInitiated) {
            let sticker = StoryShareHelper.renderSongSticker(
                song: currentSong,
                artwork: artwork,
                theme: currentTheme,
                palette: currentPalette
            )
            return StoryShareHelper.renderCompositeImage(background: bg, sticker: sticker)
        }.value
        self.previewComposite = composite
    }

    private func cycleTheme() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = theme.next()
        theme = next
        StoryCardTheme.saved = next
        Task { await rebuildPreview() }
    }

    private func handleInstagram() {
        guard activeAction == nil else { return }
        activeAction = .instagram
        Task { @MainActor in
            let art: UIImage
            if let artwork { art = artwork } else { art = await StoryShareHelper.loadArtwork(for: song) }
            let pal = palette
            let bg = backgroundImage ?? StoryShareHelper.renderBlurredBackground(palette: pal, artwork: art)
            let currentTheme = theme
            let currentSong = song
            let (sticker, composite) = await Task.detached(priority: .userInitiated) {
                let s = StoryShareHelper.renderSongSticker(song: currentSong, artwork: art, theme: currentTheme, palette: pal)
                let c = StoryShareHelper.renderCompositeImage(background: bg, sticker: s)
                return (s, c)
            }.value
            let link = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
            let fallbackText = "\(song.title) — \(song.artistNamesDisplay)\n\(link)"
            dismiss()
            try? await Task.sleep(for: .milliseconds(250))
            await StoryShareHelper.shareToInstagramStories(
                background: bg,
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
    @State private var backgroundImage: UIImage?
    @State private var previewComposite: UIImage?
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
            subtitle: hasWhatsApp ? "Instagram Story or WhatsApp" : "Instagram Story or image",
            palette: palette,
            previewImage: previewComposite,
            isLoadingPreview: previewComposite == nil,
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
        let bg = await Task.detached(priority: .userInitiated) {
            StoryShareHelper.renderBlurredBackground(palette: extracted, artwork: loaded)
        }.value
        self.artwork = loaded
        self.palette = extracted
        self.backgroundImage = bg
        await rebuildPreview()
    }

    @MainActor
    private func rebuildPreview() async {
        guard let artwork, let bg = backgroundImage else { return }
        let currentTheme = theme
        let currentPalette = palette
        let currentSong = song
        let currentLines = lines
        let composite = await Task.detached(priority: .userInitiated) {
            let sticker = StoryShareHelper.renderLyricsSticker(
                song: currentSong,
                lines: currentLines,
                artwork: artwork,
                theme: currentTheme,
                palette: currentPalette
            )
            return StoryShareHelper.renderCompositeImage(background: bg, sticker: sticker)
        }.value
        self.previewComposite = composite
    }

    private func cycleTheme() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = theme.next()
        theme = next
        StoryCardTheme.saved = next
        Task { await rebuildPreview() }
    }

    private func handleInstagram() {
        guard activeAction == nil else { return }
        activeAction = .instagram
        Task { @MainActor in
            let art: UIImage
            if let artwork { art = artwork } else { art = await StoryShareHelper.loadArtwork(for: song) }
            let pal = palette
            let bg = backgroundImage ?? StoryShareHelper.renderBlurredBackground(palette: pal, artwork: art)
            let currentTheme = theme
            let currentSong = song
            let currentLines = lines
            let (sticker, composite) = await Task.detached(priority: .userInitiated) {
                let s = StoryShareHelper.renderLyricsSticker(
                    song: currentSong,
                    lines: currentLines,
                    artwork: art,
                    theme: currentTheme,
                    palette: pal
                )
                let c = StoryShareHelper.renderCompositeImage(background: bg, sticker: s)
                return (s, c)
            }.value
            let link = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
            let fallbackText = "\(song.title) — \(song.artistNamesDisplay)\n\(link)"
            dismiss()
            try? await Task.sleep(for: .milliseconds(250))
            await StoryShareHelper.shareToInstagramStories(
                background: bg,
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
            let bg = backgroundImage ?? StoryShareHelper.renderBlurredBackground(palette: pal, artwork: art)
            let currentTheme = theme
            let currentSong = song
            let currentLines = lines
            let composite = await Task.detached(priority: .userInitiated) {
                let s = StoryShareHelper.renderLyricsSticker(
                    song: currentSong,
                    lines: currentLines,
                    artwork: art,
                    theme: currentTheme,
                    palette: pal
                )
                return StoryShareHelper.renderCompositeImage(background: bg, sticker: s)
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
    let previewImage: UIImage?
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
        Group {
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                    .onTapGesture(perform: onCycleTheme)
                    .accessibilityLabel("Poster preview, tap to switch theme")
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
