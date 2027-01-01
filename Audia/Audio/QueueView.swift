//
//  QueueView.swift
//  Audia
//
//  Apple Music-inspired Playing Next queue layout.
//

import SwiftUI

struct QueueView<ProgressSlider: View>: View {
    private let np = NowPlaying.shared
    private let player = PlayerController.shared
    private let syncPlay = SyncPlayManager.shared
    @ObservedObject private var likeStore = LikeStore.shared

    private var isSyncGuest: Bool {
        syncPlay.session != nil && !syncPlay.isHost
    }

    private var syncHostName: String {
        syncPlay.participants.first(where: { $0.isHost })?.name ?? "Host"
    }

    private var syncQueueTracks: [SyncTrack] {
        let q = syncPlay.session?.queue ?? []
        if !q.isEmpty { return q }
        if let current = syncPlay.session?.playbackState.currentTrack { return [current] }
        return []
    }

    private var syncActiveIndex: Int {
        let tracks = syncQueueTracks
        let activeId = syncPlay.session?.playbackState.currentTrack?.id
        let reported = syncPlay.session?.playbackState.currentIndex ?? -1
        if tracks.indices.contains(reported), tracks[reported].id == activeId {
            return reported
        }
        return tracks.firstIndex(where: { $0.id == activeId }) ?? 0
    }

    @Binding var showQueue: Bool
    @Binding var isShuffleOn: Bool
    @Binding var isRepeatOn: Bool
    @Binding var editingProgress: Float
    @Binding var isEditingSlider: Bool
    let pendingRoute: Binding<DetailRoute?>
    @ViewBuilder var progressSlider: () -> ProgressSlider
    var isVideoMode: Bool = false

    @State private var playlistSheetSong: SongItem?
    @State private var showPreviouslyPlayed = false

    private var adaptiveButtonTint: Color {
        if np.videoId != nil, let primary = np.dominantColors.first, primary != Color.black {
            return primary.opacity(0.32)
        }
        return Color.white.opacity(0.14)
    }

    var body: some View {
        queueContent
            .simultaneousGesture(backSwipeGesture)
            .sheet(item: $playlistSheetSong) { song in
                AddSongToPlaylistSheet(song: song)
            }
    }

    private var backSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { value in
                let isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                guard value.startLocation.x <= 28,
                      isHorizontal,
                      value.translation.width > 80 else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    if isVideoMode {
                        np.isVideoMode = false
                    }
                    showQueue = false
                }
            }
    }

    // MARK: - Queue Content

    private var queueContent: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                if !isVideoMode {
                    nowPlayingTopHeader
                }

                playingNextHeader
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onEnded { value in
                        guard value.translation.height > 50,
                              value.translation.height > abs(value.translation.width) else { return }
                        Haptics.soft()
                        withAnimation(.easeInOut(duration: 0.24)) {
                            if isVideoMode {
                                np.isVideoMode = false
                            }
                            showQueue = false
                        }
                    }
            )

            List {
                if !isSyncGuest && !previousSongs.isEmpty {
                    previouslyPlayedSection
                }
                if isSyncGuest {
                    if syncQueueTracks.isEmpty {
                        emptyUpcomingView
                    } else {
                        ForEach(Array(syncQueueTracks.enumerated()), id: \.offset) { index, track in
                            syncGuestRow(track: track, index: index)
                        }
                    }
                } else if upcomingSongs.isEmpty {
                    emptyUpcomingView
                } else {
                    ForEach(Array(upcomingSongs.enumerated()), id: \.offset) { localIndex, song in
                        upcomingRow(song: song, localIndex: localIndex)
                    }
                    .onMove(perform: moveUpcomingSongs)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .layoutPriority(1)
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, .black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 14)

                    Color.black

                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 28)
                }
            )

            if isVideoMode {
                PlayerTransportAirPlayFooter(
                    isPlaying: np.isPlaying,
                    hasPrevious: np.hasPrevious,
                    hasNext: np.hasNext,
                    onPrevious: { np.playPrevious() },
                    onPlayPause: { player.togglePlayPause() },
                    onNext: { np.playNext() }
                )
            } else {
                VStack(spacing: 10) {
                    progressSlider()
                        .padding(.top, 4)

                    queueTransportFooter
                }
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - Now Playing Top Header

    private var currentSongItem: SongItem? {
        if np.queueSongs.indices.contains(np.queueIndex) {
            return np.queueSongs[np.queueIndex]
        }
        return nil
    }

    @ViewBuilder
    private var nowPlayingTopHeader: some View {
        if let song = currentSongItem {
            HStack(spacing: 12) {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) {
                        showQueue = false
                    }
                } label: {
                    HStack(spacing: 12) {
                        if let uiImage = np.thumbnailUIImage {
                            Image(uiImage: uiImage.centerCroppedSquare())
                                .resizable()
                                .scaledToFill()
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            AsyncImageView(url: song.thumbnailUrl)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title)
                                .font(.satoshi(size: 16, weight: .bold))
                                .foregroundStyle(AudiaTheme.textPrimary)
                                .lineLimit(1)

                            let artistStr = song.artists.map(\.name).joined(separator: ", ")
                            if !artistStr.isEmpty {
                                Text(artistStr)
                                    .font(.satoshi(size: 14, weight: .medium))
                                    .foregroundStyle(Color.primary.opacity(0.68))
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                let liked = likeStore.isLiked(videoId: song.videoId)
                Button {
                    Haptics.light()
                    Task { await likeStore.toggle(song: song) }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(liked ? Color.red : AudiaTheme.textPrimary)
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel(liked ? "Unlike" : "Like")

                Button {
                    Haptics.light()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        showQueue = false
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                        .audiaGlassCircle(isActive: false, tint: adaptiveButtonTint)
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("Minimize queue")
            }
        }
    }

    // MARK: - Playing Next Header

    private var upcomingSongsCount: Int {
        guard np.queueSongs.indices.contains(np.queueIndex) else { return 0 }
        return max(0, np.queueSongs.count - np.queueIndex - 1)
    }

    private var isRepeatActive: Bool {
        np.playbackMode == .repeatAll || np.playbackMode == .repeatOne
    }

    private var repeatIconName: String {
        np.playbackMode == .repeatOne ? "repeat.1" : "repeat"
    }

    private var playingNextHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if isSyncGuest {
                    Text("\(syncHostName)'s Playlist")
                        .font(.satoshi(size: 17, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)

                    Text("\(syncQueueTracks.count) \(syncQueueTracks.count == 1 ? "song" : "songs") • Listen Together")
                        .font(.satoshi(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.60))
                } else {
                    Text("Playing Next")
                        .font(.satoshi(size: 17, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)

                    Text(upcomingSongsCount > 0 ? "\(upcomingSongsCount) \(upcomingSongsCount == 1 ? "song" : "songs")" : "No upcoming songs")
                        .font(.satoshi(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.60))
                }
            }

            Spacer()

            if !isSyncGuest {
                HStack(spacing: 8) {
                    Button {
                        Haptics.selection()
                        isShuffleOn.toggle()
                    } label: {
                        modeToggleLabel(systemName: "shuffle", isActive: isShuffleOn)
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                    .accessibilityLabel("Shuffle")

                    Button {
                        Haptics.selection()
                        np.cyclePlaybackMode()
                    } label: {
                        modeToggleLabel(systemName: repeatIconName, isActive: isRepeatActive)
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                    .accessibilityLabel("Repeat")

                    if upcomingSongsCount > 0 {
                        Button {
                            Haptics.soft()
                            withAnimation(.spring(response: 0.3)) {
                                clearUpcomingQueue()
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.primary.opacity(0.72))
                                .frame(width: 34, height: 30)
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                        .accessibilityLabel("Clear upcoming queue")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func modeToggleLabel(systemName: String, isActive: Bool) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isActive ? Color.black : AudiaTheme.textPrimary.opacity(0.85))
            .frame(width: 36, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? Color.white.opacity(0.92) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Transport Footer

    private var canTransportPrevious: Bool {
        isSyncGuest ? (syncPlay.canControlPlayback && syncActiveIndex > 0) : np.hasPrevious
    }

    private var canTransportNext: Bool {
        isSyncGuest ? (syncPlay.canControlPlayback && syncActiveIndex + 1 < syncQueueTracks.count) : np.hasNext
    }

    private var queueTransportFooter: some View {
        HStack(spacing: 48) {
            Button {
                Haptics.light()
                np.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(canTransportPrevious ? AudiaTheme.textPrimary : AudiaTheme.textPrimary.opacity(0.32))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .disabled(!canTransportPrevious)
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
            .accessibilityLabel("Previous")

            Button {
                Haptics.light()
                player.togglePlayPause()
            } label: {
                Image(systemName: np.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 52, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
            .accessibilityLabel(np.isPlaying ? "Pause" : "Play")

            Button {
                Haptics.light()
                np.playNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(canTransportNext ? AudiaTheme.textPrimary : AudiaTheme.textPrimary.opacity(0.32))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .disabled(!canTransportNext)
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
            .accessibilityLabel("Next")
        }
    }

    // MARK: - Queue Data & Actions

    private var upcomingSongs: [SongItem] {
        guard np.queueSongs.indices.contains(np.queueIndex + 1) else { return [] }
        return Array(np.queueSongs[(np.queueIndex + 1)...])
    }

    private var previousSongs: [(actualIndex: Int, song: SongItem)] {
        guard np.queueIndex > 0, !np.queueSongs.isEmpty else { return [] }
        let upper = min(np.queueIndex, np.queueSongs.count)
        let start = max(0, upper - 30)
        return (start..<upper).reversed().map { ($0, np.queueSongs[$0]) }
    }

    @ViewBuilder
    private var previouslyPlayedSection: some View {
        Button {
            Haptics.selection()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                showPreviouslyPlayed.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                Text("Previously Played")
                    .font(.satoshi(size: 13, weight: .bold))
                Text("(\(previousSongs.count))")
                    .font(.satoshi(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.5))
                Spacer()
                Image(systemName: showPreviouslyPlayed ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.55))
            }
            .foregroundStyle(Color.primary.opacity(0.75))
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)

        if showPreviouslyPlayed {
            ForEach(previousSongs, id: \.actualIndex) { entry in
                Button {
                    playSong(at: entry.actualIndex)
                } label: {
                    QueueSongRow(song: entry.song, isPlayed: true, showDragHandle: false)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    private func syncGuestRow(track: SyncTrack, index: Int) -> some View {
        let isCurrent = index == syncActiveIndex
        let isPlayed = index < syncActiveIndex
        return Button {
            guard syncPlay.canControlPlayback else { return }
            if isCurrent {
                Haptics.light()
                player.togglePlayPause()
            } else {
                Haptics.playTrack()
                _ = syncPlay.handleUserPlayQueueIndex(index)
            }
        } label: {
            QueueSongRow(
                song: track.toSongItem(),
                isCurrent: isCurrent,
                isPlayed: isPlayed,
                showDragHandle: false
            )
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowBackground(isCurrent ? Color.white.opacity(0.08) : Color.clear)
        .listRowSeparator(.hidden)
    }

    private func upcomingRow(song: SongItem, localIndex: Int) -> some View {
        let actualIndex = np.queueIndex + 1 + localIndex
        return Button {
            playSong(at: actualIndex)
        } label: {
            QueueSongRow(song: song)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                withAnimation(.spring(response: 0.3)) {
                    removeSong(at: actualIndex)
                }
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private var emptyUpcomingView: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.satoshi(size: 26))
                .foregroundStyle(AudiaTheme.textMuted.opacity(0.4))
                .padding(.bottom, 2)
            Text("No upcoming tracks")
                .font(.satoshi(size: 16, weight: .semibold))
                .foregroundStyle(AudiaTheme.textMuted)
            Text("Songs you add will appear here.")
                .font(.satoshi(size: 14))
                .foregroundStyle(AudiaTheme.textMuted.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func moveUpcomingSongs(from source: IndexSet, to destination: Int) {
        Haptics.selection()
        let offset = np.queueIndex + 1
        let mappedSource = IndexSet(source.map { $0 + offset })
        let mappedDestination = destination + offset
        np.moveQueueSongs(from: mappedSource, to: mappedDestination)
    }

    private func clearUpcomingQueue() {
        guard np.queueSongs.indices.contains(np.queueIndex) else { return }
        np.queueSongs = Array(np.queueSongs[0...np.queueIndex])
        np.persistQueueState()
    }

    private func playSong(at index: Int) {
        guard np.queueSongs.indices.contains(index) else { return }
        Haptics.playTrack()
        np.lastManualSkipTime = Date()
        np.queueIndex = index
        np.playCurrentSong(logContext: "resolveAndPlay", manageResolvingFlag: false)
    }

    private func removeSong(at index: Int) {
        guard np.queueSongs.indices.contains(index) else { return }
        Haptics.warning()
        let wasCurrent = index == np.queueIndex
        let removedVideoId = np.queueSongs[index].videoId
        np.queueSongs.remove(at: index)
        if wasCurrent {
            if np.queueSongs.isEmpty {
                np.queueIndex = 0
                np.isPlaying = false
                np.persistQueueState()
                Task { @MainActor in PlayerController.shared.setPaused(true) }
                return
            }
            let nextIndex = min(index, np.queueSongs.count - 1)
            np.queueIndex = nextIndex
            let song = np.queueSongs[nextIndex]
            np.update(with: song)
            loggedTask(Log.nowPlaying, "removeSong auto-play failed") {
                try await PlaybackManager.shared.resolveAndPlay(videoId: song.videoId)
            }
        } else {
            np.repairQueueIndex()
        }
        np.persistQueueState()
        if !wasCurrent && removedVideoId == np.videoId {
            np.repairQueueIndex()
        }
    }
}

// MARK: - Queue Song Row

struct QueueSongRow: View {
    let song: SongItem
    var isCurrent = false
    var isPlayed = false
    var showDragHandle = true

    var body: some View {
        HStack(spacing: 12) {
            AsyncImageView(url: song.thumbnailUrl)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(isPlayed ? 0.45 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.satoshi(size: 16, weight: isCurrent ? .bold : .semibold))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                let artistStr = song.artists.map(\.name).joined(separator: ", ")
                if !artistStr.isEmpty {
                    Text(artistStr)
                        .font(.satoshi(size: 14))
                        .foregroundStyle(Color.primary.opacity(isPlayed ? 0.42 : 0.68))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer()

            if isCurrent {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.satoshi(size: 14, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .padding(.leading, 6)
            } else if showDragHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.satoshi(size: 16, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private var titleColor: Color {
        isPlayed ? Color.primary.opacity(0.45) : AudiaTheme.textPrimary
    }
}
