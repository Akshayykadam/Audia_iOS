//
//  SongRowView.swift
//  Audia
//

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

    @StateObject private var durations = DurationResolver()
    @State private var showPlaylistPicker = false
    @ObservedObject private var artworkStore = AlbumArtworkStore.shared

    var body: some View {
        HStack(spacing: 14) {
            AsyncImageView(
                url: artworkStore.resolvedURL(for: song),
                targetSize: CGSize(width: artSize, height: artSize)
            )
                .frame(width: artSize, height: artSize)
                .clipShape(RoundedRectangle(cornerRadius: artRadius, style: .continuous))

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
                    Image(systemName: "arrow.down.circle")
                        .font(.satoshi(size: 18, weight: .medium))
                        .foregroundStyle(AudiaTheme.textSecondary.opacity(0.35))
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
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .completed ? "Downloaded" : "Download")
    }
}
