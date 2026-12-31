//
//  YouTubeGridItemView.swift
//  Audia
//

import SwiftUI

struct YouTubeGridItemView: View {
    var item: YTItem
    var onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var durations = DurationResolver()
    private let artworkSize: CGFloat = 166
    @ObservedObject private var np = NowPlaying.shared

    @ObservedObject private var artworkStore = AlbumArtworkStore.shared

    private var effectiveThumbnailUrl: String? {
        if case .song(let s) = item {
            return artworkStore.resolvedURL(for: s)
        }
        return item.thumbnailUrl
    }

    private var videoId: String? {
        switch item {
        case .song(let s): return s.videoId
        case .episode(let e): return e.videoId
        default: return nil
        }
    }

    private var isCurrentlyPlaying: Bool {
        guard let vid = videoId else { return false }
        return np.videoId == vid
    }

    private var subtitleText: String {
        switch item {
        case .song(let s):
            return s.subtitleLine(duration: durations.effectiveDuration(known: s.duration))
        case .episode(let e):
            return e.toSongItem().subtitleLine(duration: durations.effectiveDuration(known: e.duration))
        case .album(let a):
            let names = a.artists.map(\.name)
            return names.isEmpty ? "" : names.joined(separator: ", ")
        default:
            return ""
        }
    }

    var body: some View {
        Button(action: {
            if case .song = item {
                Haptics.playTrack()
            } else if case .episode = item {
                Haptics.playTrack()
            } else {
                Haptics.light()
            }
            onTap()
        }) {
            VStack(alignment: .leading, spacing: 8) {
                AsyncImageView(
                    url: effectiveThumbnailUrl,
                    targetSize: CGSize(width: artworkSize, height: artworkSize)
                )
                    .frame(width: artworkSize, height: artworkSize)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                Color.black.opacity(colorScheme == .dark ? 0.0 : 0.06),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.13),
                        radius: colorScheme == .dark ? 10 : 12,
                        y: colorScheme == .dark ? 5 : 6
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.satoshi(size: 14.5, weight: .semibold))
                        .foregroundStyle(isCurrentlyPlaying ? AudiaTheme.primary : AudiaTheme.textPrimary)
                        .lineLimit(1)

                    if !subtitleText.isEmpty {
                        Text(subtitleText)
                            .font(.satoshi(size: 12.5, weight: .medium))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: artworkSize, height: 214, alignment: .top)
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.96))
        .task {
            if case .song(let s) = item {
                artworkStore.resolveIfNeeded(for: s.thumbnailUrl, song: s)
            }
            guard let vid = videoId else { return }
            let known: Int
            switch item {
            case .song(let s): known = s.duration
            case .episode(let e): known = e.duration
            default: known = 0
            }
            await durations.resolve(videoId: vid, knownDuration: known)
        }
        .onReceive(NotificationCenter.default.publisher(for: .durationDidUpdate)) { notification in
            durations.handleUpdate(notification, videoId: videoId)
        }
    }
}

struct YouTubeListItemView: View {
    @EnvironmentObject private var settings: SettingsStore
    var item: YTItem
    var onTap: () -> Void
    var onNavigate: ((DetailRoute) -> Void)?

    private var songItem: SongItem? {
        switch item {
        case .song(let s): return s
        case .episode(let e): return e.toSongItem()
        default: return nil
        }
    }

    var body: some View {
        if let song = songItem {
            SongRowView(
                song: song,
                artSize: 48,
                onTap: onTap,
                onNavigate: onNavigate
            )
        } else {
            HStack(spacing: 12) {
                AsyncImageView(url: item.thumbnailUrl)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.satoshi(.subheadline))
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    Text(albumSubtitleText)
                        .font(.satoshi(.caption))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let url = item.shareUrl {
                    Button {
                        UIPasteboard.general.string = url
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.satoshi(size: 15, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private var albumSubtitleText: String {
        if case .album(let a) = item {
            return a.artists.map(\.name).joined(separator: ", ")
        }
        return ""
    }
}
