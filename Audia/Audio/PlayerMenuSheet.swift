//
//  PlayerMenuSheet.swift
//  Audia
//

import SwiftUI
import Foundation
import Combine
import AVFoundation
import MediaPlayer
import GRDB
#if targetEnvironment(macCatalyst)
import CoreAudio
import AudioToolbox
#endif

/// library/download/details rows.
struct PlayerMenuSheet: View {
    let song: SongItem
    /// Collapses the Big Player so the pushed page is visible underneath.
    var onCollapseRequest: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = SettingsStore.shared

    enum Destination: Hashable {
        case eqList
    }

    @State private var showPlaylistPicker = false
    @State private var showArtistPicker = false
    @State private var showShareDialog = false
    @State private var showStoryShareSheet = false
    @State private var isResolvingArtist = false
    @State private var isResolvingAlbum = false
    @StateObject private var volumeObserver = SystemVolumeObserver()
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var sleepTimer = MusicSleepTimer.shared
    @State private var showSleepTimerDialog = false

    var body: some View {
        SheetChrome(detents: [.height(448)]) {
            Group {
                // Top 3 action boxes: Save, Download, Share
                topActionBoxes

                MenuCard {
                    // 1. View Artist
                    viewArtistRow

                    Divider()

                    // 2. View Album
                    viewAlbumRow

                    Divider()

                    // 3. Add to Queue
                    MenuRow(
                        icon: "list.bullet",
                        title: "Add to Queue",
                        subtitle: "Add to the end of the queue"
                    ) {
                        addToQueue()
                    }

                    Divider()

                    // 4. EQ
                    NavigationLink(value: Destination.eqList) {
                        MenuRowLabel(
                            icon: "slider.horizontal.3",
                            title: "EQ",
                            subtitle: settings.equalizerEnabled ? activeEQPresetName : "Off"
                        )
                    }
                    .buttonStyle(.plain)

                    Divider()

                    // 5. Listen Together
                    MenuRow(
                        icon: "person.2.wave.2.fill",
                        title: "Listen Together",
                        subtitle: SyncPlayManager.shared.session != nil
                            ? "Active session (\(SyncPlayManager.shared.participants.count) listening)"
                            : "Sync music with friends"
                    ) {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            SyncPlayManager.shared.isModalPresented = true
                        }
                    }

                    Divider()

                    // 6. Sleep Timer
                    MenuRow(
                        icon: sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz",
                        title: "Sleep Timer",
                        subtitle: sleepTimer.menuSubtitle
                    ) {
                        showSleepTimerDialog = true
                    }
                }
            }
            .navigationDestination(for: Destination.self) { dest in
                switch dest {
                case .eqList:
                    EqualizerPresetListView {
                        navigate(.equalizer)
                    }
                }
            }
        }
        .confirmationDialog("View Artist", isPresented: $showArtistPicker, titleVisibility: .visible) {
            ForEach(song.artists.filter { !$0.name.isEmpty }, id: \.self) { artist in
                Button(artist.name) {
                    openArtist(artist)
                }
            }
        }
        .sheet(isPresented: $showPlaylistPicker) {
            AddSongToPlaylistSheet(song: song)
        }
        .sheet(isPresented: $showStoryShareSheet) {
            ShareSongSheet(song: song)
        }
        .confirmationDialog("Sleep Timer", isPresented: $showSleepTimerDialog, titleVisibility: .visible) {
            ForEach(MusicSleepTimer.Option.allCases) { opt in
                Button(opt == sleepTimer.option ? "✓ \(opt.label)" : opt.label) {
                    Haptics.selection()
                    sleepTimer.set(opt)
                }
            }
        }
        .confirmationDialog("Share", isPresented: $showShareDialog, titleVisibility: .visible) {
            Button("Share Story / Card") {
                showStoryShareSheet = true
            }
            Button("Copy Link") {
                UIPasteboard.general.string = URL.songShareURL(videoId: song.videoId)?.absoluteString ?? song.webUrl
                dismiss()
            }
            Button("Share MP3 Audio") {
                shareSong(song, downloadManager: downloadManager, afterDismiss: { dismiss() })
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(song.title)
        }
    }

    // MARK: - App Volume Slider

    private var cardBackground: some View {
        Color.clear
    }

    private var volumeCard: some View {
        HStack(spacing: 12) {
            Button {
                volumeObserver.toggleMute()
            } label: {
                Image(systemName: volumeIconName)
                    .font(.satoshi(.callout))
                    .foregroundStyle(settings.accentColor)
                    .frame(width: 24)
            }
            .buttonStyle(.plain)

            ModernVolumeSlider(volumeObserver: volumeObserver)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .accessibilityLabel(PlatformCapabilities.usesDesktopLayout ? "App volume" : "System volume")
        }
        .padding(16)
        .background(cardBackground)
    }

    private var volumeIconName: String {
        switch volumeObserver.volume {
        case ..<0.01: return "speaker.slash.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }


    // MARK: - Top Action Boxes (Save, Download, Share)

    private var topActionBoxes: some View {
        HStack(spacing: 10) {
            saveBox
            downloadBox
            shareBox
        }
    }

    private var saveBox: some View {
        Button {
            showPlaylistPicker = true
        } label: {
            topBoxContent(icon: "text.badge.plus", title: "Save")
        }
        .buttonStyle(.plain)
    }

    private var downloadBox: some View {
        let state = downloadManager.state(for: song.videoId)
        let icon: String
        let title: String
        let isLoading: Bool

        switch state {
        case .completed:
            icon = "checkmark.circle.fill"
            title = "Downloaded"
            isLoading = false
        case .downloading:
            icon = "arrow.down.circle"
            title = "Downloading"
            isLoading = true
        case .notStarted, .failed:
            icon = "arrow.down.circle"
            title = "Download"
            isLoading = false
        }

        return Button {
            switch state {
            case .completed:
                Task { await downloadManager.delete(videoId: song.videoId) }
            case .downloading:
                break
            case .notStarted, .failed:
                Task { await downloadManager.download(song: song) }
            }
        } label: {
            topBoxContent(icon: icon, title: title, isLoading: isLoading)
        }
        .buttonStyle(.plain)
    }

    private var shareBox: some View {
        Button {
            showShareDialog = true
        } label: {
            topBoxContent(icon: "arrowshape.turn.up.right", title: "Share")
        }
        .buttonStyle(.plain)
    }

    private func topBoxContent(icon: String, title: String, isLoading: Bool = false) -> some View {
        VStack(spacing: 6) {
            if isLoading {
                ProgressView()
                    .frame(height: 22)
            } else {
                Image(systemName: icon)
                    .font(.satoshi(size: 20, weight: .medium))
                    .foregroundStyle(settings.accentColor)
                    .frame(height: 22)
            }
            Text(title)
                .font(.satoshi(.footnote, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Library Rows

    private var viewArtistRow: some View {
        Button {
            handleViewArtist()
        } label: {
            HStack(spacing: DesignTokens.menuRowSpacing) {
                if isResolvingArtist {
                    ProgressView()
                        .frame(width: 26)
                } else {
                    Image(systemName: "music.mic")
                        .font(.satoshi(size: 18))
                        .foregroundStyle(settings.accentColor)
                        .frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("View Artist")
                        .font(.satoshi(.body))
                        .foregroundStyle(.primary)
                    Text(song.artistNamesDisplay.isEmpty ? "Artist details" : song.artistNamesDisplay)
                        .font(.satoshi(.footnote))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.satoshi(size: 14, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textSecondary.opacity(0.4))
            }
            .padding(.horizontal, DesignTokens.screenHPadding)
            .frame(height: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(song.artists.isEmpty || isResolvingArtist)
    }

    private var viewAlbumRow: some View {
        Button {
            handleViewAlbum()
        } label: {
            HStack(spacing: DesignTokens.menuRowSpacing) {
                if isResolvingAlbum {
                    ProgressView()
                        .frame(width: 26)
                } else {
                    Image(systemName: "record.circle")
                        .font(.satoshi(size: 18))
                        .foregroundStyle(settings.accentColor)
                        .frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("View Album")
                        .font(.satoshi(.body))
                        .foregroundStyle(.primary)
                    Text(song.album?.isEmpty == false ? song.album! : "Album details")
                        .font(.satoshi(.footnote))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.satoshi(size: 14, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textSecondary.opacity(0.4))
            }
            .padding(.horizontal, DesignTokens.screenHPadding)
            .frame(height: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled((song.firstAlbumBrowseId == nil && (song.album == nil || song.album!.isEmpty)) || isResolvingAlbum)
    }

    // MARK: - State

    private func addToQueue() {
        let np = NowPlaying.shared
        np.queueSongs.append(song)
        np.persistQueueState()
        dismiss()
    }

    private func startRadio() {
        PlaybackQueue.startRadio(for: song)
        dismiss()
    }

    private func navigate(_ route: DetailRoute) {
        dismiss()
        onCollapseRequest?()
        // Appends directly to the selected tab's NavigationPath — plain state
        // mutation, so it lands even while the player is tearing down.
        AppRouter.shared.open(route)
    }

    private func handleViewArtist() {
        guard !isResolvingArtist else { return }
        let namedArtists = song.artists.filter { !$0.name.isEmpty }
        if namedArtists.count > 1 {
            showArtistPicker = true
            return
        }
        guard let artist = namedArtists.first else { return }
        openArtist(artist)
    }

    private func openArtist(_ artist: YTArtist) {
        if let id = artist.id {
            navigate(.artist(browseId: id))
            return
        }
        resolveArtistByName(artist.name)
    }

    private func resolveArtistByName(_ name: String) {
        guard !name.isEmpty else { return }
        isResolvingArtist = true
        Task {
            defer { isResolvingArtist = false }
            var browseId: String?
            do {
                let json = try await SearchService.shared.search(query: name)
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
                navigate(.artist(browseId: browseId))
            }
        }
    }

    private func handleViewAlbum() {
        guard !isResolvingAlbum else { return }
        if let albumId = song.firstAlbumBrowseId, !albumId.isEmpty {
            navigate(.album(browseId: albumId))
            return
        }
        guard let albumTitle = song.album, !albumTitle.isEmpty else { return }
        resolveAlbumByName(albumTitle)
    }

    private func resolveAlbumByName(_ title: String) {
        isResolvingAlbum = true
        Task {
            defer { isResolvingAlbum = false }
            var browseId: String?
            do {
                let query = "\(title) \(song.artistNamesDisplay)"
                let json = try await SearchService.shared.search(query: query)
                browseId = SearchParser.parseSearchResults(from: json)
                    .flatMap(\.items)
                    .compactMap { item -> String? in
                        if case .album(let album) = item { return album.browseId }
                        return nil
                    }
                    .first
            } catch {
                browseId = nil
            }
            if let browseId {
                navigate(.album(browseId: browseId))
            }
        }
    }
}

// MARK: - Add to Playlist Picker

/// Lets the user pick which playlist to add `song` to, or create a new one.
struct AddSongToPlaylistSheet: View {
    let song: SongItem
    @Environment(\.dismiss) private var dismiss

    @State private var playlists: [PlaylistEntity] = []
    @State private var isLoading = true
    @State private var addedTo: Set<String> = []
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistTitle = ""
    @State private var isCreating = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    Haptics.light()
                    newPlaylistTitle = ""
                    showNewPlaylistAlert = true
                } label: {
                    Image(systemName: "plus")
                        .font(.satoshi(size: 17, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("New playlist")

                Spacer()

                Text("Add to Playlist")
                    .font(.satoshi(size: 16, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .audiaGlassCapsule(isInteractive: false)

                Spacer()

                Button {
                    Haptics.light()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("Done")
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)

            Group {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if playlists.isEmpty {
                    AudiaUnavailableView(
                        "No Playlists",
                        systemImage: "music.note.list",
                        description: Text("Create one below to start collecting songs.")
                    )
                } else {
                    List(playlists, id: \.id) { playlist in
                        Button {
                            addTo(playlist)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .foregroundStyle(AudiaTheme.textPrimary)
                                    if let count = playlist.remoteSongCount {
                                        Text("\(count) songs")
                                            .font(.satoshi(.footnote))
                                            .foregroundStyle(AudiaTheme.textSecondary)
                                    }
                                }
                                Spacer()
                                if addedTo.contains(playlist.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(AudiaTheme.primary)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .background(Color.clear)
        .textPrompt(
            "New Playlist",
            isPresented: $showNewPlaylistAlert,
            placeholder: "Playlist name",
            text: $newPlaylistTitle,
            okTitle: "Create",
            message: Text("Adds “\(song.title)” once created.")
        ) {
            Task { await createAndAdd() }
        }
        .task { await loadPlaylists() }
        .presentationDetents([.medium])
        .presentationDragIndicator(.hidden)
        .audiaSheetBackground()
    }

    private func loadPlaylists() async {
        playlists = (try? await DatabaseService.shared.fetchPlaylists(limit: 100)) ?? []
        let existingMaps = (try? await DatabaseService.shared.fetchAll(
            PlaylistSongMap.self,
            sql: "SELECT * FROM playlist_song_map WHERE song_id = ?",
            arguments: [song.videoId]
        )) ?? []
        addedTo = Set(existingMaps.map(\.playlistId))
        isLoading = false
    }

    private func addTo(_ playlist: PlaylistEntity) {
        guard !addedTo.contains(playlist.id) else { return }
        addedTo.insert(playlist.id)
        Task {
            do {
                try? await DatabaseService.shared.write { db in
                    let existing = try SongEntity.fetchOne(db, key: song.videoId)
                    let entity = SongEntity.merging(
                        existing: existing,
                        id: song.videoId,
                        title: song.title,
                        artistName: song.artists.first?.name,
                        albumName: song.album,
                        duration: song.duration,
                        thumbnailUrl: song.thumbnailUrl
                    )
                    try entity.save(db)
                    try db.execute(
                        sql: "UPDATE playlist SET bookmarked_at = ? WHERE id = ?",
                        arguments: [Date(), playlist.id]
                    )
                }
                try await SyncBridge.mutations.addToPlaylist(playlistId: playlist.id, songId: song.videoId)
                NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: playlist.id)
                dismiss()
            } catch {
                addedTo.remove(playlist.id)
            }
        }
    }

    private func createAndAdd() async {
        let title = newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isCreating else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            let playlistId = UUID().uuidString
            let entity = PlaylistEntity(
                id: playlistId,
                browseId: nil,
                name: title,
                thumbnailUrl: song.thumbnailUrl,
                isEditable: true,
                bookmarkedAt: Date(),
                remoteSongCount: 0,
                isAutoSync: false
            )
            try await DatabaseService.shared.insert(entity)
            try? await DatabaseService.shared.write { db in
                let existing = try SongEntity.fetchOne(db, key: song.videoId)
                let songEntity = SongEntity.merging(
                    existing: existing,
                    id: song.videoId,
                    title: song.title,
                    artistName: song.artists.first?.name,
                    albumName: song.album,
                    duration: song.duration,
                    thumbnailUrl: song.thumbnailUrl
                )
                try songEntity.save(db)
            }
            try await SyncBridge.mutations.addToPlaylist(playlistId: playlistId, songId: song.videoId)
            NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: playlistId)
            addedTo.insert(playlistId)
            newPlaylistTitle = ""
            dismiss()
        } catch {
            Log.sync.error("Failed to create and add to playlist: \(error)")
        }
    }
}

// MARK: - Details (Nerdy Metadata)

struct SongDetailsView: View {
    let song: SongItem

    @State private var stream: PlaybackResult?
    @State private var formatEntity: FormatEntity?
    @State private var viewCountText: String?
    @State private var resolvedDuration: Int = 0

    private var effectiveDuration: Int {
        song.duration > 0 ? song.duration : resolvedDuration
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                trackSection
                streamSection
                statsSection
            }
            .padding(16)
        }
        .background(AudiaTheme.sheetBackground)
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadMetadata() }
    }

    // MARK: Sections

    private var trackSection: some View {
        section("Track") {
            row("Title", song.title)
            row("Artists", song.artistNamesDisplay)
            if let album = song.album {
                row("Album", album)
            }
            row("Duration", effectiveDuration.formattedDuration)
            row("Video ID", song.videoId, monospaced: true)
        }
    }

    @ViewBuilder
    private var streamSection: some View {
        section("Stream") {
            if let s = stream {
                row("Client", s.clientName)
                row("ITAG", "\(s.itag)", monospaced: true)
                row("Bitrate", "\(s.bitrate / 1000) kbps")
                row("Audio quality", s.audioQuality.replacingOccurrences(of: "AUDIO_QUALITY_", with: ""))
                if let loudness = s.loudnessDb {
                    row("Loudness", String(format: "%.1f dB", loudness))
                }
                row("Expires in", "\(s.expiresInSeconds)s")
            } else if let f = formatEntity {
                row("Source", "Cached format")
                row("ITAG", "\(f.itag)", monospaced: true)
                row("Bitrate", "\(f.bitrate / 1000) kbps")
                if f.contentLength > 0 {
                    row("Size", ByteCountFormatter.string(fromByteCount: f.contentLength, countStyle: .file))
                }
            } else {
                row("Status", "Not resolved yet")
            }
        }
    }

    private var statsSection: some View {
        section("Stats") {
            row("Views", viewCountText ?? "Loading…")
        }
    }

    // MARK: Building Blocks

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LocalizedStringKey(title))
                .font(.satoshi(.footnote, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            VStack(spacing: 0) {
                content()
            }
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(AudiaTheme.sheetSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(AudiaTheme.sheetBorder, lineWidth: 1)
            )
        }
    }

    private func row(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(LocalizedStringKey(label))
                .font(.satoshi(.callout))
                .foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(value.isEmpty ? "—" : value)
                .font(monospaced ? .satoshi(.footnote).monospaced() : .satoshi(.callout))
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    // MARK: Helpers

    private func loadMetadata() async {
        if song.duration <= 0 {
            if let duration = await InnerTubeClient.audiaShared.resolveDuration(videoId: song.videoId) {
                resolvedDuration = duration
            }
        }
        stream = await StreamCache.shared.get(videoId: song.videoId)
        formatEntity = try? await DatabaseService.shared.fetchOne(FormatEntity.self, key: song.videoId)
        if let response: PlayerResponse = try? await InnerTubeClient.audiaShared.playerResponse(videoId: song.videoId),
           let raw = response.videoDetails?.viewCount,
           let count = Int(raw) {
            viewCountText = count.formattedViews()
        } else {
            viewCountText = "Unavailable"
        }
    }
}

// MARK: - System Volume Controls

#if targetEnvironment(macCatalyst)
@MainActor
final class SystemVolumeObserver: ObservableObject {
    @Published var volume: Float = 1.0
    private var lastNonZeroVolume: Float = 0.5
    private var observedDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var volumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    // Self.virtualMainVolumeSelector ('vmvc')
    private static let virtualMainVolumeSelector: AudioObjectPropertySelector = 0x766D7663

    init() {
        // Ensure app-level attenuation stays at 1.0 so macOS system volume is the single source of truth.
        if SettingsStore.shared.playerVolume != 1.0 {
            SettingsStore.shared.playerVolume = 1.0
            PlayerController.shared.applyPlayerVolume()
            PodcastPlayerController.shared.applyPlayerVolume()
        }
        refreshDefaultDeviceAndVolume()
        installDefaultDeviceListener()
    }

    deinit {
        if observedDeviceID != kAudioObjectUnknown, let block = volumeListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: Self.virtualMainVolumeSelector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, DispatchQueue.main, block)
        }
        if let block = defaultDeviceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
        }
    }

    func setVolume(_ value: Float) {
        let clamped = max(0, min(1, value))
        volume = clamped
        let device = defaultOutputDeviceID()
        guard device != kAudioObjectUnknown else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: Self.virtualMainVolumeSelector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var vol = Float32(clamped)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol)
    }

    func toggleMute() {
        if volume > 0.01 { lastNonZeroVolume = volume; setVolume(0) }
        else { setVolume(lastNonZeroVolume) }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : kAudioObjectUnknown
    }

    private func readSystemVolume(device: AudioDeviceID) -> Float? {
        guard device != kAudioObjectUnknown else { return nil }
        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: Self.virtualMainVolumeSelector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &vol)
        return status == noErr ? max(0, min(1, Float(vol))) : nil
    }

    private func refreshDefaultDeviceAndVolume() {
        if observedDeviceID != kAudioObjectUnknown, let block = volumeListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: Self.virtualMainVolumeSelector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, DispatchQueue.main, block)
            volumeListenerBlock = nil
        }

        let device = defaultOutputDeviceID()
        observedDeviceID = device
        if let current = readSystemVolume(device: device) {
            volume = current
        }

        guard device != kAudioObjectUnknown else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: Self.virtualMainVolumeSelector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if let updated = self.readSystemVolume(device: device) {
                self.volume = updated
            }
        }
        volumeListenerBlock = block
        AudioObjectAddPropertyListenerBlock(device, &addr, DispatchQueue.main, block)
    }

    private func installDefaultDeviceListener() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshDefaultDeviceAndVolume()
        }
        defaultDeviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
    }
}
#else
@MainActor
final class SystemVolumeObserver: ObservableObject {
    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume
    private var observation: NSKeyValueObservation?
    weak var activeSlider: UISlider?
    private var lastNonZeroVolume: Float = 0.5

    init() {
        let session = AVAudioSession.sharedInstance()
        self.volume = session.outputVolume
        self.observation = session.observe(\.outputVolume, options: [.new]) { [weak self] audioSession, _ in
            let newVolume = audioSession.outputVolume
            DispatchQueue.main.async {
                self?.volume = newVolume
            }
        }
    }

    deinit {
        observation?.invalidate()
    }

    func setVolume(_ newVolume: Float) {
        let clamped = max(0, min(1, newVolume))
        volume = clamped
        guard let slider = activeSlider else { return }
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
    }

    func toggleMute() {
        if volume > 0.01 {
            lastNonZeroVolume = volume
            setVolume(0)
        } else {
            let restoreVal = lastNonZeroVolume > 0.05 ? lastNonZeroVolume : 0.5
            setVolume(restoreVal)
        }
    }
}

#endif

private struct ModernVolumeSlider: View {
    @ObservedObject var volumeObserver: SystemVolumeObserver

    var body: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width)
            let thumbDiameter: CGFloat = 18
            let trackHeight: CGFloat = 6
            let usableWidth = max(0, width - thumbDiameter)
            let clampedValue = CGFloat(max(0, min(1, volumeObserver.volume)))
            let thumbX = clampedValue * usableWidth

            ZStack(alignment: .leading) {
                // Background track
                Capsule()
                    .fill(AudiaTheme.sheetTrack)
                    .frame(height: trackHeight)

                // Active fill
                Capsule()
                    .fill(AudiaTheme.primary)
                    .frame(width: thumbX + thumbDiameter / 2, height: trackHeight)

                // Circular thumb
                Circle()
                    .fill(AudiaTheme.primary)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .shadow(color: Color.black.opacity(0.18), radius: 3, y: 1.5)
                    .offset(x: thumbX)
            }
            .frame(height: geo.size.height, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let newValue = Float((gesture.location.x - thumbDiameter / 2) / usableWidth)
                        volumeObserver.setVolume(newValue)
                    }
            )
        }
        .frame(height: 32)
        #if !targetEnvironment(macCatalyst)
        .background(
            SystemVolumeSlider(volumeObserver: volumeObserver)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
        )
        #endif
    }
}

#if targetEnvironment(macCatalyst)
struct SystemVolumeSlider: View {
    @ObservedObject var volumeObserver: SystemVolumeObserver
    var body: some View { EmptyView() }
}
#else
struct SystemVolumeSlider: UIViewRepresentable {
    @ObservedObject var volumeObserver: SystemVolumeObserver

    func makeUIView(context: Context) -> CustomMPVolumeView {
        let volumeView = CustomMPVolumeView(frame: .zero)
        volumeView.showsRouteButton = false
        volumeView.showsVolumeSlider = true
        volumeView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        volumeView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let isLight = context.environment.colorScheme == .light
        applyTheme(to: volumeView, isLight: isLight)

        volumeView.onSliderFound = { [weak volumeObserver] slider in
            volumeObserver?.activeSlider = slider
            let isLightNow = context.environment.colorScheme == .light
            updateSliderTheme(slider: slider, isLight: isLightNow)
        }

        return volumeView
    }

    func updateUIView(_ uiView: CustomMPVolumeView, context: Context) {
        let isLight = context.environment.colorScheme == .light
        applyTheme(to: uiView, isLight: isLight)
        if let slider = uiView.slider {
            updateSliderTheme(slider: slider, isLight: isLight)
        }
    }

    private func applyTheme(to volumeView: CustomMPVolumeView, isLight: Bool) {
        let trackHeight: CGFloat = 6
        let thumbDiameter: CGFloat = 18

        let minColor: UIColor = isLight ? UIColor(white: 0.12, alpha: 1.0) : .white
        let maxColor: UIColor = isLight ? UIColor(white: 0.85, alpha: 1.0) : UIColor(white: 0.22, alpha: 1.0)

        let minTrack = makeCapsuleImage(color: minColor, height: trackHeight)
        let maxTrack = makeCapsuleImage(color: maxColor, height: trackHeight)
        let thumb = makeCircleImage(color: minColor, size: thumbDiameter)

        volumeView.setMinimumVolumeSliderImage(minTrack, for: .normal)
        volumeView.setMaximumVolumeSliderImage(maxTrack, for: .normal)
        volumeView.setVolumeThumbImage(thumb, for: .normal)
        volumeView.setVolumeThumbImage(thumb, for: .highlighted)
    }

    private func updateSliderTheme(slider: UISlider, isLight: Bool) {
        let trackHeight: CGFloat = 6
        let thumbDiameter: CGFloat = 18

        let minColor: UIColor = isLight ? UIColor(white: 0.12, alpha: 1.0) : .white
        let maxColor: UIColor = isLight ? UIColor(white: 0.85, alpha: 1.0) : UIColor(white: 0.22, alpha: 1.0)

        let minTrack = makeCapsuleImage(color: minColor, height: trackHeight)
        let maxTrack = makeCapsuleImage(color: maxColor, height: trackHeight)
        let thumb = makeCircleImage(color: minColor, size: thumbDiameter)

        slider.minimumTrackTintColor = minColor
        slider.maximumTrackTintColor = maxColor
        slider.thumbTintColor = minColor

        slider.setMinimumTrackImage(minTrack, for: .normal)
        slider.setMaximumTrackImage(maxTrack, for: .normal)
        slider.setThumbImage(thumb, for: .normal)
        slider.setThumbImage(thumb, for: .highlighted)
    }

    private func makeCapsuleImage(color: UIColor, height: CGFloat) -> UIImage {
        let cornerRadius = height / 2.0
        let width = height * 2
        let size = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            color.setFill()
            let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: cornerRadius)
            path.fill()
        }
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: cornerRadius, bottom: 0, right: cornerRadius), resizingMode: .stretch)
    }

    private func makeCircleImage(color: UIColor, size: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in
            color.setFill()
            let path = UIBezierPath(ovalIn: CGRect(origin: .zero, size: CGSize(width: size, height: size)))
            path.fill()
        }
    }
}

#endif

extension PlayerMenuSheet {
    private var activeEQPresetName: String {
        if let builtIn = EqualizerPresets.all.first(where: { $0.id == settings.equalizerPresetID }) {
            return builtIn.name
        }
        if let custom = settings.equalizerCustomPresets.first(where: { $0.id == settings.equalizerPresetID }) {
            return custom.name
        }
        return "Custom"
    }
}

/// Minimal preset list pushed inside `PlayerMenuSheet` so users can pick EQ presets
/// without leaving the player, with an option to open the full custom Equalizer page.
private struct EqualizerPresetListView: View {
    let onOpenFullEqualizer: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: SettingsStore

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    VStack(spacing: 0) {
                        presetRow(
                            title: "Off",
                            isSelected: !settings.equalizerEnabled
                        ) {
                            Haptics.light()
                            settings.equalizerEnabled = false
                            settings.saveCurrentEqualizerProfileIfNeeded()
                            PlayerController.shared.applyPlaybackSettings()
                        }

                        if !settings.equalizerCustomPresets.isEmpty {
                            ForEach(settings.equalizerCustomPresets, id: \.id) { preset in
                                Divider().opacity(0.45).padding(.horizontal, 14)
                                presetRow(
                                    title: preset.name,
                                    isSelected: settings.equalizerEnabled && settings.equalizerPresetID == preset.id
                                ) {
                                    applyPreset(preset)
                                }
                            }
                        }

                        if settings.equalizerEnabled && settings.equalizerPresetID == "custom" {
                            Divider().opacity(0.45).padding(.horizontal, 14)
                            presetRow(
                                title: "Custom",
                                isSelected: true
                            ) {
                                onOpenFullEqualizer()
                            }
                        }

                        ForEach(EqualizerPresets.all, id: \.id) { preset in
                            Divider().opacity(0.45).padding(.horizontal, 14)
                            presetRow(
                                title: preset.name,
                                isSelected: settings.equalizerEnabled && settings.equalizerPresetID == preset.id
                            ) {
                                applyPreset(preset)
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(
                                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07),
                                        lineWidth: 0.8
                                    )
                            )
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 64)
                .padding(.bottom, 16)
            }

            HStack(spacing: 10) {
                Button {
                    Haptics.light()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.satoshi(size: 16, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("Back")

                Text("EQ")
                    .font(.satoshi(size: 20, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .audiaGlassCapsule(isInteractive: false)

                Spacer()

                Button {
                    Haptics.light()
                    onOpenFullEqualizer()
                } label: {
                    Image(systemName: "slider.vertical.3")
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .audiaGlassCircle()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("Customize Equalizer")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
        }
        .background(Color.clear)
        .audiaNavigationClearBackground()
        .toolbar(.hidden, for: .navigationBar)
    }

    private func presetRow(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(LocalizedStringKey(title))
                    .font(.satoshi(size: 15.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(AudiaTheme.textPrimary)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(effectiveAccent)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func applyPreset(_ preset: EqualizerPreset) {
        Haptics.selection()
        settings.equalizerGains = preset.gains
        settings.equalizerPresetID = preset.id
        settings.equalizerEnabled = true
        settings.saveCurrentEqualizerProfileIfNeeded()
        PlayerController.shared.applyPlaybackSettings()
    }
}

#if !targetEnvironment(macCatalyst)
final class CustomMPVolumeView: MPVolumeView {
    var onSliderFound: ((UISlider) -> Void)?
    private(set) var slider: UISlider?

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let found = subviews.first(where: { $0 is UISlider }) as? UISlider {
            if slider !== found {
                slider = found
                onSliderFound?(found)
            }
        }
    }
}

#endif
