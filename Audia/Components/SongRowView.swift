//
//  SongRowView.swift
//  Audia
//

import Combine
import SwiftUI

/// Trailing ⋮ button shared by every song row.
struct MoreButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action, label: {
            Image(systemName: "ellipsis")
                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .semibold))
                .foregroundStyle(AudiaTheme.textSecondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }
}

/// Unified song actions menu content for popup Menu and contextMenu.
struct SongMenuActionsView: View {
    let song: SongItem
    var onNavigate: ((DetailRoute) -> Void)?
    var onAddToPlaylist: () -> Void
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @ObservedObject private var likeStore = LikeStore.shared
    @ObservedObject private var downloadManager = DownloadManager.shared

    var body: some View {
        Group {
            Button {
                PlaybackQueue.startRadio(for: song)
            } label: {
                Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
            }

            Button {
                let np = NowPlaying.shared
                let insertIndex = min(np.queueIndex + 1, np.queueSongs.count)
                np.queueSongs.insert(song, at: insertIndex)
                np.repairQueueIndex()
                np.persistQueueState()
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }

            Button {
                let np = NowPlaying.shared
                np.queueSongs.append(song)
                np.persistQueueState()
            } label: {
                Label("Add to Queue", systemImage: "text.badge.plus")
            }

            Divider()

            Button {
                Task { await likeStore.toggle(song: song) }
            } label: {
                if likeStore.isLiked(videoId: song.videoId) {
                    Label("Unlike", systemImage: "heart.slash")
                } else {
                    Label("Like", systemImage: "heart")
                }
            }

            Button {
                onAddToPlaylist()
            } label: {
                Label("Add to Playlist", systemImage: "plus.square.on.square")
            }

            if let onRemoveFromPlaylist {
                Button(role: .destructive) {
                    onRemoveFromPlaylist()
                } label: {
                    Label("Remove from Playlist", systemImage: "minus.circle")
                }
            }

            downloadButton

            Divider()

            let namedArtists = song.artists.filter { !$0.name.isEmpty }
            if namedArtists.count > 1 {
                Menu {
                    ForEach(namedArtists, id: \.self) { artist in
                        Button(artist.name) {
                            openArtist(artist)
                        }
                    }
                } label: {
                    Label("View Artist", systemImage: "music.mic")
                }
            } else if let artist = namedArtists.first {
                Button {
                    openArtist(artist)
                } label: {
                    Label("View Artist", systemImage: "music.mic")
                }
            }

            if let albumId = song.firstAlbumBrowseId {
                Button {
                    onNavigate?(.album(browseId: albumId))
                } label: {
                    Label("View Album", systemImage: "record.circle")
                }
            }

            Divider()

            Button {
                UIPasteboard.general.string = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
            } label: {
                Label("Copy Link", systemImage: "link")
            }

            Button {
                StoryShareRouter.shared.songToShare = song
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }

            Button {
                shareSong(song, downloadManager: downloadManager)
            } label: {
                Label("Share MP3", systemImage: "waveform")
            }
        }
    }

    @ViewBuilder
    private var downloadButton: some View {
        switch downloadManager.state(for: song.videoId) {
        case .completed:
            Button(role: .destructive) {
                Task { await downloadManager.delete(videoId: song.videoId) }
            } label: {
                Label("Remove Download", systemImage: "trash")
            }
        case .downloading:
            Button {} label: {
                Label("Downloading…", systemImage: "arrow.down.circle")
            }
            .disabled(true)
        case .notStarted, .failed:
            Button {
                Task { await downloadManager.download(song: song) }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
    }

    @MainActor
    private func openArtist(_ artist: YTArtist) {
        if let id = artist.id {
            onNavigate?(.artist(browseId: id))
            return
        }
        let name = artist.name
        guard !name.isEmpty else { return }
        Task {
            let json = try? await SearchService.shared.search(query: name)
            guard let json else { return }
            let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let browseId = SearchParser.parseSearchResults(from: json)
                .flatMap(\.items)
                .compactMap { item -> (String, String)? in
                    if case .artist(let artist) = item { return (artist.name, artist.browseId) }
                    return nil
                }
                .first {
                    $0.0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
                }?.1
            if let browseId {
                await MainActor.run {
                    onNavigate?(.artist(browseId: browseId))
                }
            }
        }
    }
}

/// Unified song row: artwork + title + artists • duration + overflow popup menu.
/// Replaces AlbumSongRow, PlaylistSongRow, PodcastEpisodeRow, DownloadedSongRow
/// and the song branch of YouTubeListItemView.
struct SongRowView: View {
    let song: SongItem
    var artSize: CGFloat = PlatformCapabilities.usesDesktopLayout ? 36 : 54
    var artRadius: CGFloat = PlatformCapabilities.usesDesktopLayout ? 9 : 12
    var showDownloadButton: Bool = false
    var onTap: () -> Void
    var onNavigate: ((DetailRoute) -> Void)?
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var durations = DurationResolver()
    @State private var showPlaylistPicker = false
    @ObservedObject private var artworkStore = AlbumArtworkStore.shared

    var body: some View {
        let resolvedURL = artworkStore.resolvedURL(for: song)
        HStack(spacing: 14) {
            AsyncImageView(
                url: resolvedURL,
                targetSize: CGSize(width: artSize, height: artSize)
            )
            .frame(width: artSize, height: artSize)
            .clipShape(RoundedRectangle(cornerRadius: artRadius, style: .continuous))
            .overlay(SongRowPlayingOverlay(videoId: song.videoId, cornerRadius: artRadius))
            .overlay(
                RoundedRectangle(cornerRadius: artRadius, style: .continuous)
                    .strokeBorder(AudiaTheme.textPrimary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(
                color: colorScheme == .light ? Color.black.opacity(0.06) : .clear,
                radius: 4,
                y: 2
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(song.title)
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .semibold))
                    .foregroundColor(AudiaTheme.textPrimary)
                    .lineLimit(1)

                Text(song.subtitleLine(duration: durations.effectiveDuration(known: song.duration)))
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 11 : 14, weight: .medium))
                    .foregroundColor(AudiaTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if showDownloadButton {
                SongDownloadButton(song: song)
            }

            Menu {
                SongMenuActionsView(
                    song: song,
                    onNavigate: onNavigate,
                    onAddToPlaylist: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            showPlaylistPicker = true
                        }
                    },
                    onRemoveFromPlaylist: onRemoveFromPlaylist
                )
            } label: {
                Image(systemName: "ellipsis")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textSecondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
        }
        .background(DownloadCellProgressView(song: song))
        .padding(.horizontal, DesignTokens.screenHPadding)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .modifier(SongRowSwipeModifier(song: song, enabled: !PlatformCapabilities.usesDesktopLayout))
        .onTapGesture {
            Haptics.playTrack()
            onTap()
        }
        .contextMenu {
            SongMenuActionsView(
                song: song,
                onNavigate: onNavigate,
                onAddToPlaylist: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        showPlaylistPicker = true
                    }
                },
                onRemoveFromPlaylist: onRemoveFromPlaylist
            )
        } preview: {
            SongContextMenuPreview(
                song: song,
                artworkURL: resolvedURL,
                durationText: durations.effectiveDuration(known: song.duration).formattedDuration
            )
        }
        .sheet(isPresented: $showPlaylistPicker) {
            AddSongToPlaylistSheet(song: song)
        }
        .task(id: song.videoId) {
            artworkStore.resolveIfNeeded(for: song.thumbnailUrl, song: song)
            if song.duration <= 0 {
                await durations.resolve(videoId: song.videoId, knownDuration: song.duration)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .durationDidUpdate)) { notification in
            durations.handleUpdate(notification, videoId: song.videoId)
        }
    }
}

/// Full-cell progress background shown while a song is downloading.
struct DownloadCellProgressView: View {
    let song: SongItem
    @ObservedObject private var downloadManager = DownloadManager.shared

    var body: some View {
        let state = downloadManager.state(for: song.videoId)
        if case .downloading(let fraction) = state {
            GeometryReader { geo in
                Color.accentColor.opacity(0.25)
                    .frame(
                        width: geo.size.width * CGFloat(min(max(fraction, 0), 1)),
                        height: geo.size.height
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .animation(.easeInOut(duration: 0.3), value: state)
        }
    }
}

/// Compact per-row download button showing download / live progress ring / downloaded icon.
struct SongDownloadButton: View {
    let song: SongItem
    @ObservedObject private var downloadManager = DownloadManager.shared

    var body: some View {
        let state = downloadManager.state(for: song.videoId)
        Button {
            Haptics.light()
            switch state {
            case .notStarted, .failed:
                Task { await downloadManager.download(song: song) }
            case .downloading:
                downloadManager.cancel(videoId: song.videoId)
            case .completed:
                break
            }
        } label: {
            ZStack {
                switch state {
                case .completed:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.satoshi(size: 18, weight: .medium))
                        .foregroundStyle(AudiaTheme.textPrimary.opacity(0.62))
                        .audiaSymbolReplaceTransition()
                        .audiaSymbolBounce(value: state == .completed)
                case .downloading(let fraction):
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.18), lineWidth: 2.2)
                        Circle()
                            .trim(from: 0, to: CGFloat(min(max(fraction, 0.05), 1)))
                            .stroke(AudiaTheme.primary, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.easeOut(duration: 0.2), value: fraction)
                        Image(systemName: "stop.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(AudiaTheme.primary)
                    }
                    .frame(width: 20, height: 20)
                case .notStarted, .failed:
                    Image(systemName: "arrow.down.circle")
                        .font(.satoshi(size: 18, weight: .medium))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .audiaSymbolReplaceTransition()
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .completed ? "Downloaded" : "Download")
    }
}

// MARK: - Active Playing Bars Badge (#4)

/// Lightweight 3-bar equalizer overlay rendered only on the currently playing track's artwork.
/// Subscribes strictly to `videoId` and `isPlaying` changes so rows never re-render on time ticks.
private struct SongRowPlayingOverlay: View {
    let videoId: String
    let cornerRadius: CGFloat

    @State private var isCurrentTrack = NowPlaying.shared.videoId == ""
    @State private var isPlaying = NowPlaying.shared.isPlaying

    var body: some View {
        Group {
            if isCurrentTrack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.46))
                    .overlay {
                        NowPlayingMiniBars(isPlaying: isPlaying)
                    }
                    .transition(.opacity)
            }
        }
        .onAppear {
            isCurrentTrack = (NowPlaying.shared.videoId == videoId)
            isPlaying = NowPlaying.shared.isPlaying
        }
        .onReceive(NowPlaying.shared.$videoId.removeDuplicates()) { currentId in
            let matches = (currentId == videoId)
            if isCurrentTrack != matches {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isCurrentTrack = matches
                }
            }
        }
        .onReceive(NowPlaying.shared.$isPlaying.removeDuplicates()) { playing in
            if isPlaying != playing {
                isPlaying = playing
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct NowPlayingMiniBars: View {
    let isPlaying: Bool

    var body: some View {
        if isPlaying {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                HStack(alignment: .bottom, spacing: 2.5) {
                    bar(height: 5 + 10 * abs(sin(t * 5.2)))
                    bar(height: 5 + 12 * abs(sin(t * 6.4 + 1.1)))
                    bar(height: 5 + 9 * abs(sin(t * 4.7 + 2.3)))
                }
                .frame(height: 17, alignment: .bottom)
            }
        } else {
            HStack(alignment: .bottom, spacing: 2.5) {
                bar(height: 5)
                bar(height: 7)
                bar(height: 5)
            }
            .frame(height: 17, alignment: .bottom)
        }
    }

    private func bar(height: CGFloat) -> some View {
        Capsule()
            .fill(Color.white)
            .frame(width: 3, height: height)
    }
}

// MARK: - Context Menu Artwork Preview (#6)

private struct SongContextMenuPreview: View {
    let song: SongItem
    let artworkURL: String?
    let durationText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AsyncImageView(url: artworkURL, targetSize: CGSize(width: 260, height: 260))
                .frame(width: 240, height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.satoshi(size: 16, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(2)

                let artistLine = song.artists.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
                let subtitle = [artistLine, durationText].filter { !$0.isEmpty }.joined(separator: " • ")
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.satoshi(size: 13, weight: .medium))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 240, alignment: .leading)
        }
        .padding(14)
        .background(AudiaTheme.surface)
    }
}

// MARK: - Swipe-to-Play-Next & Swipe-to-Like (#6)

private struct SongRowSwipeModifier: ViewModifier {
    let song: SongItem
    let enabled: Bool

    @State private var offsetX: CGFloat = 0
    @State private var didTrigger = false

    private let triggerThreshold: CGFloat = 68

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            ZStack {
                if offsetX > 6 {
                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: "text.insert")
                                .font(.system(size: 14, weight: .bold))
                            Text("Play Next")
                                .font(.satoshi(size: 12, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(Color.blue.opacity(min(1, Double(offsetX / triggerThreshold))))
                        )
                        Spacer()
                    }
                    .padding(.leading, 12)
                } else if offsetX < -6 {
                    let liked = LikeStore.shared.isLiked(videoId: song.videoId)
                    HStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Text(liked ? "Unlike" : "Like")
                                .font(.satoshi(size: 12, weight: .bold))
                            Image(systemName: liked ? "heart.slash.fill" : "heart.fill")
                                .font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(Color.pink.opacity(min(1, Double(-offsetX / triggerThreshold))))
                        )
                    }
                    .padding(.trailing, 12)
                }

                content
                    .offset(x: offsetX)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { value in
                        let tx = value.translation.width
                        let ty = value.translation.height
                        guard abs(tx) > abs(ty) * 1.35 else { return }
                        let clamped = max(-100, min(100, tx * 0.72))
                        offsetX = clamped
                        if !didTrigger && abs(clamped) >= triggerThreshold {
                            didTrigger = true
                            Haptics.selection()
                        } else if didTrigger && abs(clamped) < triggerThreshold - 8 {
                            didTrigger = false
                        }
                    }
                    .onEnded { value in
                        let tx = value.translation.width
                        let ty = value.translation.height
                        if abs(tx) > abs(ty) * 1.35 {
                            if offsetX >= triggerThreshold {
                                let np = NowPlaying.shared
                                let insertIndex = min(np.queueIndex + 1, np.queueSongs.count)
                                np.queueSongs.insert(song, at: insertIndex)
                                np.repairQueueIndex()
                                np.persistQueueState()
                                Haptics.success()
                            } else if offsetX <= -triggerThreshold {
                                Task { await LikeStore.shared.toggle(song: song) }
                                Haptics.success()
                            }
                        }
                        didTrigger = false
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) {
                            offsetX = 0
                        }
                    }
            )
        } else {
            content
        }
    }
}
