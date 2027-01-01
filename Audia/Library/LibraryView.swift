//
//  LibraryView.swift
//  Audia
//

import SwiftUI
import GRDB
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var artists: [ArtistEntity] = []
    @State private var playlists: [PlaylistEntity] = []
    @State private var albums: [AlbumEntity] = []
    @State private var podcasts: [PodcastEntity] = []
    @State private var likedSongCount = 0
    @State private var isLoading = true
    @State private var selectedFilter: LibraryFilter?
    @State private var showCreateDialog = false
    @State private var showPlaylistFileImporter = false
    @State private var importFileMessage = ""
    @State private var showImportFileAlert = false
    @State private var playlistToDelete: PlaylistEntity?
    @State private var playlistSongIDs: [String: [String]] = [:]
    @AppStorage("macPinnedLibraryIDs") private var pinnedIDsRaw = ""
    @ObservedObject private var nowPlaying = NowPlaying.shared

    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var likeStore = LikeStore.shared

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var gridColumns: [GridItem] {
        let count = horizontalSizeClass == .regular ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 16), count: count)
    }
    private var autoPlaylists: [AutoPlaylistInfo] {
        [
            AutoPlaylistInfo(id: "liked", title: "Liked", icon: "heart.fill", subtitle: "Your favorite tracks", route: .likedSongs),
            AutoPlaylistInfo(id: "history", title: "History", icon: "clock.arrow.circlepath", subtitle: "Recently played tracks", route: nil, detailRoute: .history),
            AutoPlaylistInfo(id: "downloads", title: "Downloads", icon: "arrow.down.circle.fill",
                             subtitle: downloadsSubtitle, route: nil, detailRoute: .downloads),
            AutoPlaylistInfo(id: "top50", title: "My top 50", icon: "chart.line.uptrend.xyaxis", subtitle: "Your most played tracks", route: .topSongs(limit: 50)),
            AutoPlaylistInfo(id: "recap", title: "Listening Recap", icon: "sparkles.rectangle.stack.fill", subtitle: "Your stats & shareable card", route: nil, detailRoute: .recap),
            AutoPlaylistInfo(id: "podcasts", title: "Podcasts", icon: "asset:PodcastIconFill", subtitle: podcastsSubtitle, route: nil, detailRoute: .podcastLibrary)
        ]
    }

    private var podcastsSubtitle: String {
        podcasts.isEmpty
            ? "Your subscribed shows"
            : "\(podcasts.count) \(podcasts.count == 1 ? "subscribed show" : "subscribed shows")"
    }

    private var downloadsSubtitle: String {
        downloadManager.persistedDownloadCount == 0
            ? "Offline songs and downloads"
            : "\(downloadManager.persistedDownloadCount) offline songs"
    }

    enum LibraryFilter: String, CaseIterable {
        case songs = "SONGS"
        case albums = "ALBUMS"
        case artists = "ARTISTS"
        case playlists = "PLAYLISTS"
        case podcasts = "PODCASTS"
    }

    var body: some View {
        NavigationStack(path: $router.libraryPath) {
            ZStack(alignment: .top) {
                Group {
                    if isLoading {
                        librarySkeleton
                            .padding(.top, 62)
                    } else {
                        feedContent
                    }
                }

                TabHeaderView(
                    title: "Library",
                    onAdd: { showCreateDialog = true },
                    onAccount: { router.libraryPath.append(DetailRoute.settings) }
                )
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .audiaScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .detailRouteDestinations()
            .overlay {
                if showCreateDialog {
                    CreatePlaylistDialog(
                        isPresented: $showCreateDialog,
                        onImportFile: {
                            showCreateDialog = false
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(250))
                                showPlaylistFileImporter = true
                            }
                        },
                        onCreated: { await loadContent() }
                    )
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .fileImporter(
                isPresented: $showPlaylistFileImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    Task {
                        do {
                            let imported = try await PlaylistShareService.importPlaylistFile(from: url)
                            await loadContent()
                            importFileMessage = "Imported \"\(imported.title)\" (\(imported.count) \(imported.count == 1 ? "song" : "songs"))."
                        } catch {
                            importFileMessage = error.localizedDescription
                        }
                        showImportFileAlert = true
                    }
                case .failure(let error):
                    importFileMessage = "Could not open file: \(error.localizedDescription)"
                    showImportFileAlert = true
                }
            }
            .alert("Playlist Import", isPresented: $showImportFileAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importFileMessage)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showCreateDialog)
            .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsUpdated)) { _ in
                Task { await loadContent() }
            }
            .task {
                await loadContent()
                await SyncBridge.checkAndSyncIfStale()
                await loadContent()
            }
            .onChange(of: likeStore.liked) { _ in
                Task {
                    likedSongCount = (try? await DatabaseService.shared.fetchAllLikedSongCount()) ?? 0
                }
            }
            .task(id: isLoading) {
                guard !isLoading else { return }
                let urls = (playlists.map(\.thumbnailUrl) + albums.map(\.thumbnailUrl) + artists.map(\.thumbnailUrl) + podcasts.map(\.thumbnailUrl))
                    .compactMap { $0 }
                    .compactMap(URL.init)
                await ImagePreloader.shared.preload(urls)
            }
            .refreshable {
                await SyncBridge.forceFullSync()
                await loadContent()
            }
            .alert(
                "Delete Playlist",
                isPresented: .init(
                    get: { playlistToDelete != nil },
                    set: { if !$0 { playlistToDelete = nil } }
                )
            ) {
                Button("Delete") {
                    if let p = playlistToDelete {
                        Task { await deletePlaylist(p) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    playlistToDelete = nil
                }
            } message: {
                Text("Are you sure you want to delete \"\(playlistToDelete?.name ?? "")\"? This action cannot be undone.")
            }
        }
        .audiaScreenBackground()
    }

    // MARK: - Feed Content

    @ViewBuilder
    private var feedContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 62)
                if PlatformCapabilities.usesDesktopLayout {
                    pinnedDesktopSection
                }
                autoPlaylistsList
                playlistsAndAlbumsSection
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollIndicators(.automatic)
        .miniPlayerTracksScroll()
    }

    private var pinnedIDs: [String] {
        pinnedIDsRaw.split(separator: ",").map(String.init)
    }

    private func isPinned(_ id: String) -> Bool {
        pinnedIDs.contains(id)
    }

    private func togglePinned(_ id: String) {
        var current = pinnedIDs
        if let idx = current.firstIndex(of: id) {
            current.remove(at: idx)
        } else {
            if current.count >= 6 { current.removeLast() }
            current.insert(id, at: 0)
        }
        pinnedIDsRaw = current.joined(separator: ",")
    }

    @ViewBuilder
    private var pinnedDesktopSection: some View {
        let pinnedPlaylists = playlists.filter { isPinned($0.id) }
        let pinnedAlbums = albums.filter { isPinned($0.id) }
        if !pinnedPlaylists.isEmpty || !pinnedAlbums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pinned")
                    .font(.satoshi(size: 18, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .padding(.horizontal, 24)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 14)], spacing: 14) {
                    ForEach(pinnedPlaylists, id: \.id) { playlist in
                        NavigationLink(value: DetailRoute.playlist(playlistId: playlist.id)) {
                            VStack(alignment: .leading, spacing: 6) {
                                AsyncImageView(url: playlist.thumbnailUrl)
                                    .aspectRatio(1, contentMode: .fill)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Text(playlist.name)
                                    .font(.satoshi(size: 13, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.textPrimary)
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .audiaGlassCard(cornerRadius: 16, isInteractive: true)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            DetailArtworkPalette.prime(entityKey: "playlist_\(playlist.id)", urlString: playlist.thumbnailUrl)
                        }
                        .contextMenu {
                            Button { togglePinned(playlist.id) } label: {
                                Label("Unpin", systemImage: "pin.slash")
                            }
                        }
                    }

                    ForEach(pinnedAlbums, id: \.id) { album in
                        NavigationLink(value: DetailRoute.album(browseId: album.id)) {
                            VStack(alignment: .leading, spacing: 6) {
                                AsyncImageView(url: album.thumbnailUrl)
                                    .aspectRatio(1, contentMode: .fill)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Text(album.title)
                                    .font(.satoshi(size: 13, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.textPrimary)
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .audiaGlassCard(cornerRadius: 16, isInteractive: true)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            DetailArtworkPalette.prime(entityKey: "album_\(album.id)", urlString: album.thumbnailUrl)
                        }
                        .contextMenu {
                            Button { togglePinned(album.id) } label: {
                                Label("Unpin", systemImage: "pin.slash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
    }

    private var podcastsListSection: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Podcasts")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 18 : 26, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                Spacer()
                Text("\(podcasts.count)")
                    .font(.satoshi(.callout, weight: .medium))
                    .foregroundStyle(AudiaTheme.textSecondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            ForEach(podcasts, id: \.id) { podcast in
                podcastRow(podcast: podcast)
            }
        }
    }

    private func podcastRow(podcast: PodcastEntity) -> some View {
        NavigationLink(value: DetailRoute.podcast(browseId: podcast.id)) {
            HStack(spacing: 14) {
                PodcastArtworkView(
                    explicitChannelURL: podcast.thumbnailUrl,
                    showBrowseId: podcast.id,
                    showTitle: podcast.name,
                    size: 52,
                    cornerRadius: 8
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(podcast.name)
                        .font(.satoshi(size: 16, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .lineLimit(1)
                    Text("Podcast")
                        .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 11 : 14))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .contextMenu {
            Button(role: .destructive) {
                Task {
                    try? await SyncBridge.mutations.unsubscribePodcast(browseId: podcast.id)
                    await loadContent()
                    NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
                }
            } label: {
                Label("Unsubscribe", systemImage: "bookmark.slash")
            }
        }
    }

    // MARK: - Auto Playlists List (Audia style)

    @ViewBuilder
    private var autoPlaylistsList: some View {
        if PlatformCapabilities.usesDesktopLayout {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                autoPlaylistLinks
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        } else {
            VStack(spacing: 2) { autoPlaylistLinks }
                .padding(.vertical, 4)
        }
    }

    private var autoPlaylistLinks: some View {
        ForEach(autoPlaylists) { info in
            if let detailRoute = info.detailRoute {
                NavigationLink(value: detailRoute) { autoPlaylistRow(info: info) }
                    .buttonStyle(.plain)
            } else if let route = info.route {
                NavigationLink(value: DetailRoute.autoPlaylist(route)) { autoPlaylistRow(info: info) }
                    .buttonStyle(.plain)
            } else {
                autoPlaylistRow(info: info)
            }
        }
    }

    private func autoPlaylistRow(info: AutoPlaylistInfo) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(AudiaTheme.surfaceVariant)
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 34 : 48, height: PlatformCapabilities.usesDesktopLayout ? 34 : 48)
                    .overlay(Circle().stroke(AudiaTheme.surfaceBorder, lineWidth: 1))
                if info.icon.hasPrefix("asset:") {
                    Image(String(info.icon.dropFirst(6)))
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20, height: 20)
                        .foregroundStyle(AudiaTheme.primary)
                } else {
                    Image(systemName: info.icon)
                        .font(.satoshi(size: 20))
                        .foregroundStyle(AudiaTheme.primary)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(LocalizedStringKey(info.title))
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16.5, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                if let subtitle = info.subtitle {
                    Text(LocalizedStringKey(subtitle))
                        .font(.satoshi(size: 14))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: PlatformCapabilities.usesDesktopLayout ? 64 : nil)
        .modifier(DesktopGlassPanelModifier(enabled: PlatformCapabilities.usesDesktopLayout, cornerRadius: 18))
        .contentShape(Rectangle())
    }

    // MARK: - Playlists & Albums Section (Audia style)

    private var playlistsAndAlbumsSection: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Playlists & Albums")
                    .font(.satoshi(size: 26, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            if PlatformCapabilities.usesDesktopLayout && playlists.isEmpty && albums.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No playlists yet")
                        .font(.satoshi(size: 14, weight: .semibold))
                    Text("Create a playlist or import one using its link.")
                        .font(.satoshi(size: 12)).foregroundStyle(.secondary)
                    Button("Create Playlist") { showCreateDialog = true }
                        .buttonStyle(.bordered).padding(.top, 4)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AudiaTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 24)
            }

            ForEach(playlists, id: \.id) { playlist in
                playlistRow(playlist: playlist)
            }

            ForEach(albums, id: \.id) { album in
                albumRow(album: album)
            }
        }
    }

    private func playlistRow(playlist: PlaylistEntity) -> some View {
        HStack(spacing: 14) {
            NavigationLink(value: DetailRoute.playlist(playlistId: playlist.id)) {
                HStack(spacing: 14) {
                    AsyncImageView(url: playlist.thumbnailUrl)
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(playlist.name)
                            .font(.satoshi(size: 16, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textPrimary)
                            .lineLimit(1)
                        Text(playlistSubtitle(playlist) ?? String(localized: "Playlist"))
                            .font(.satoshi(size: 14))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            playlistMenu(playlist: playlist)
        }
        .onAppear {
            DetailArtworkPalette.prime(entityKey: "playlist_\(playlist.id)", urlString: playlist.thumbnailUrl)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .contextMenu {
            if PlatformCapabilities.usesDesktopLayout {
                Button { togglePinned(playlist.id) } label: {
                    Label(isPinned(playlist.id) ? "Unpin" : "Pin to Top", systemImage: isPinned(playlist.id) ? "pin.slash" : "pin")
                }
            }
            Button { Task { await playPlaylist(playlist) } } label: {
                Label("Play", systemImage: "play.fill")
            }
            Button { Task { await addPlaylistToQueue(playlist) } } label: {
                Label("Add to Queue", systemImage: "text.badge.plus")
            }
        }
    }

    private func playlistSubtitle(_ playlist: PlaylistEntity) -> String? {
        guard let songs = playlistSongIDs[playlist.id], !songs.isEmpty else { return nil }
        if songs.count >= (playlist.remoteSongCount ?? 0),
           songs.allSatisfy({ downloadManager.isDownloaded(videoId: $0) }) {
            return String(localized: "Available offline")
        }
        return "\(songs.count) songs"
    }

    private func albumRow(album: AlbumEntity) -> some View {
        HStack(spacing: 14) {
            NavigationLink(value: DetailRoute.album(browseId: album.id)) {
                HStack(spacing: 14) {
                    AsyncImageView(url: album.thumbnailUrl)
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(album.title)
                            .font(.satoshi(size: 16, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textPrimary)
                            .lineLimit(1)
                        Text(album.songCount > 0 ? "\(album.songCount) songs" : "Album")
                            .font(.satoshi(size: 14))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            albumMenu(album: album)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .contextMenu {
            if PlatformCapabilities.usesDesktopLayout {
                Button { togglePinned(album.id) } label: {
                    Label(isPinned(album.id) ? "Unpin" : "Pin to Top", systemImage: isPinned(album.id) ? "pin.slash" : "pin")
                }
            }
        }
    }

    private func playlistMenu(playlist: PlaylistEntity) -> some View {
        Menu {
            Button {
                Task { await playPlaylist(playlist) }
            } label: {
                Label("Play", systemImage: "play.fill")
            }

            Button {
                Task { await addPlaylistToQueue(playlist) }
            } label: {
                Label("Add to Queue", systemImage: "text.badge.plus")
            }

            Menu {
                Button {
                    Task {
                        let songs = await fetchPlaylistSongs(for: playlist)
                        PlaylistShareService.presentLinkShare(
                            playlistId: playlist.id,
                            title: playlist.name,
                            songs: songs
                        )
                    }
                } label: {
                    Label("Share Link", systemImage: "link")
                }

                Button {
                    Task {
                        let songs = await fetchPlaylistSongs(for: playlist)
                        guard !songs.isEmpty else { return }
                        PlaylistShareService.presentFileShare(
                            title: playlist.name,
                            songs: songs
                        )
                    }
                } label: {
                    Label("Export Playlist File", systemImage: "doc.badge.arrow.up")
                }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }

            Divider()

            Button {
                playlistToDelete = playlist
            } label: {
                Label("Delete Playlist", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.satoshi(size: 16, weight: .semibold))
                .foregroundStyle(AudiaTheme.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func albumMenu(album: AlbumEntity) -> some View {
        Menu {
            Button {
                if let shareUrl = URL.albumShareURL(id: album.id) {
                    presentShareSheet(items: [shareUrl])
                } else {
                    presentShareSheet(items: [album.title])
                }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }

            Divider()

            Button {
                Task {
                    try? await SyncBridge.mutations.unsaveAlbum(browseId: album.id)
                    await loadContent()
                }
            } label: {
                Label("Remove from Library", systemImage: "bookmark.slash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.satoshi(size: 16, weight: .semibold))
                .foregroundStyle(AudiaTheme.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Playlists (Auto + User)

    private var playlistsSection: some View {
        librarySection(title: "Playlists", count: playlists.count) {
            ForEach(autoPlaylists) { info in
                if let detailRoute = info.detailRoute {
                    NavigationLink(value: detailRoute) {
                        autoPlaylistCell(info: info)
                    }
                    .buttonStyle(.plain)
                } else if let route = info.route {
                    NavigationLink(value: DetailRoute.autoPlaylist(route)) {
                        autoPlaylistCell(info: info)
                    }
                    .buttonStyle(.plain)
                }
            }

            ForEach(playlists, id: \.id) { playlist in
                NavigationLink(value: DetailRoute.playlist(playlistId: playlist.id)) {
                    itemCell(
                        url: playlist.thumbnailUrl,
                        title: playlist.name,
                        subtitle: playlistSubtitle(playlist)
                    )
                }
                .buttonStyle(.plain)
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "playlist_\(playlist.id)", urlString: playlist.thumbnailUrl)
                }
                .contextMenu {
                    if playlist.isEditable {
                        Button(role: .destructive) {
                            playlistToDelete = playlist
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Artists

    private var artistsSection: some View {
        librarySection(title: "Artists", count: artists.count) {
            ForEach(artists, id: \.id) { artist in
                NavigationLink(value: DetailRoute.artist(browseId: artist.id)) {
                    artistCell(
                        url: artist.thumbnailUrl,
                        name: artist.name
                    )
                }
                .buttonStyle(.plain)
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "artist_\(artist.id)", urlString: artist.thumbnailUrl)
                }
            }
        }
    }

    // MARK: - Albums

    private var albumsSection: some View {
        librarySection(title: "Albums", count: albums.count) {
            ForEach(albums, id: \.id) { album in
                NavigationLink(value: DetailRoute.album(browseId: album.id)) {
                    itemCell(
                        url: album.thumbnailUrl,
                        title: album.title,
                        subtitle: album.songCount > 0 ? "\(album.songCount) songs" : nil
                    )
                }
                .buttonStyle(.plain)
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "album_\(album.id)", urlString: album.thumbnailUrl)
                }
            }
        }
    }

    // MARK: - Podcasts

    private var podcastsSection: some View {
        librarySection(title: "Podcasts", count: podcasts.count) {
            ForEach(podcasts, id: \.id) { podcast in
                NavigationLink(value: DetailRoute.podcast(browseId: podcast.id)) {
                    itemCell(
                        url: podcast.thumbnailUrl,
                        title: podcast.name,
                        subtitle: nil
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Components

    private func librarySection<Content: View>(
        title: String,
        count: Int,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.sectionSpacing) {
            sectionTitle(title, count: count)

            LazyVGrid(columns: gridColumns, spacing: 16) {
                content()
            }
            .padding(.horizontal, DesignTokens.screenHPadding)
        }
        .padding(.bottom, 24)
    }

    private func sectionTitle(_ title: String, count: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .font(.satoshi(.title3))
                .fontWeight(.bold)
            Spacer()
            if let count {
                Text("\(count)")
                    .font(.satoshi(.callout))
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DesignTokens.screenHPadding)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func autoPlaylistCell(info: AutoPlaylistInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(autoPlaylistGradient())
                    .aspectRatio(1, contentMode: .fill)
                if info.icon.hasPrefix("asset:") {
                    Image(String(info.icon.dropFirst(6)))
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 34, height: 34)
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                } else {
                    Image(systemName: info.icon)
                        .font(.satoshi(.largeTitle))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)

            Text(LocalizedStringKey(info.title))
                .lineLimit(1)
                .font(.satoshi(.callout))
            if let subtitle = info.subtitle {
                Text(LocalizedStringKey(subtitle))
                    .font(.satoshi(.caption))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func autoPlaylistGradient() -> LinearGradient {
        let accent = settings.accentColor
        return LinearGradient(
            colors: [accent.opacity(0.55), accent],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func itemCell(url: String?, title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImageView(url: url)
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(title).lineLimit(1).font(.satoshi(.callout))
            if let subtitle {
                Text(subtitle).font(.satoshi(.caption)).foregroundColor(.secondary)
            }
        }
    }

    private func artistCell(url: String?, name: String) -> some View {
        VStack(spacing: 8) {
            AsyncImageView(url: url)
                .frame(width: 120, height: 120)
                .clipShape(Circle())
            Text(name).lineLimit(1).font(.satoshi(.callout))
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Loading Skeleton

    private var librarySkeleton: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ShimmerChips(count: 4, width: 88)

                ForEach(0..<2, id: \.self) { _ in
                    ShimmerSectionTitle(width: 130)
                        .padding(.top, 8)
                        .padding(.bottom, 4)

                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        ForEach(0..<6, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 6) {
                                ShimmerFill(radius: 12)
                                    .aspectRatio(1, contentMode: .fit)
                                ShimmerBlock(width: 110, height: 15, radius: 4)
                                ShimmerBlock(width: 70, height: 12, radius: 4)
                            }
                        }
                    }
                    .padding(.horizontal, DesignTokens.screenHPadding)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Data Loading

    private func loadContent() async {
        do {
            async let artistsFetch = DatabaseService.shared.fetchAll(
                ArtistEntity.self,
                sql: """
                    SELECT * FROM artist
                    WHERE bookmarked_at IS NOT NULL
                      AND is_podcast_channel = 0
                      AND id NOT IN (SELECT id FROM podcast)
                    ORDER BY name LIMIT 50
                    """
            )
            async let playlistsFetch = DatabaseService.shared.fetchAll(
                PlaylistEntity.self,
                sql: """
                    SELECT id, browse_id, name,
                           COALESCE(
                               NULLIF(thumbnail_url, ''),
                               (SELECT s.thumbnail_url FROM song s
                                INNER JOIN playlist_song_map m ON m.song_id = s.id
                                WHERE m.playlist_id = playlist.id
                                  AND s.thumbnail_url IS NOT NULL AND s.thumbnail_url != ''
                                ORDER BY m.position, m.id LIMIT 1)
                           ) AS thumbnail_url,
                           is_editable, bookmarked_at, remote_song_count, is_auto_sync
                    FROM playlist
                    WHERE bookmarked_at IS NOT NULL
                      AND id NOT IN ('SE', 'VLSE')
                      AND id NOT LIKE 'MPSP%'
                      AND LOWER(name) != 'episodes for later'
                    ORDER BY name LIMIT 50
                    """
            )
            async let albumsFetch = DatabaseService.shared.fetchAllAlbums()
            async let podcastsFetch = DatabaseService.shared.fetchAllPodcasts()
            async let countFetch = DatabaseService.shared.fetchAllLikedSongCount()
            artists = try await artistsFetch
            playlists = try await playlistsFetch
            albums = try await albumsFetch
            podcasts = try await podcastsFetch
            likedSongCount = try await countFetch

            let rows: [(String, String)] = try await DatabaseService.shared.read { db in
                try Row.fetchAll(
                    db,
                    sql: "SELECT playlist_id, song_id "
                        + "FROM playlist_song_map "
                        + "WHERE EXISTS (SELECT 1 FROM song WHERE id = song_id) "
                        + "AND EXISTS (SELECT 1 FROM playlist WHERE id = playlist_id AND bookmarked_at IS NOT NULL)"
                )
                .map { ($0["playlist_id"] as String, $0["song_id"] as String) }
            }
            playlistSongIDs = Dictionary(grouping: rows, by: { $0.0 }).mapValues { $0.map { $0.1 } }

            isLoading = false
        } catch {
            Log.libraryView.error("Failed to load: \(error)")
            isLoading = false
        }
    }

    private func fetchPlaylistSongs(for playlist: PlaylistEntity) async -> [SongItem] {
        if let localSongs = try? await DatabaseService.shared.fetchAll(
            SongEntity.self,
            sql: """
                SELECT s.* FROM song s
                INNER JOIN playlist_song_map m ON m.song_id = s.id
                WHERE m.playlist_id = ?
                ORDER BY m.position, m.id
                """,
            arguments: [playlist.id]
        ), !localSongs.isEmpty {
            return localSongs.toSongItems()
        }

        do {
            let (firstPage, rows) = try await SyncBridge.playlistDetail.fetchPlaylistRows(playlistId: playlist.id)
            let parsed = PlaylistDetailViewModel.parsePlaylistDetail(firstPage: firstPage, rows: rows, playlistId: playlist.id)
            return parsed.songs
        } catch {
            Log.libraryView.error("Failed to fetch songs for playlist \(playlist.id): \(error)")
            return []
        }
    }

    private func playPlaylist(_ playlist: PlaylistEntity) async {
        let songs = await fetchPlaylistSongs(for: playlist)
        guard !songs.isEmpty else { return }
        PlaybackQueue.play(songs, log: Log.libraryView, context: "playPlaylist")
    }

    private func addPlaylistToQueue(_ playlist: PlaylistEntity) async {
        let songs = await fetchPlaylistSongs(for: playlist)
        guard !songs.isEmpty else { return }
        let np = NowPlaying.shared
        np.queueSongs.append(contentsOf: songs)
        np.persistQueueState()
    }

    private func deletePlaylist(_ playlist: PlaylistEntity) async {
        playlists.removeAll { $0.id == playlist.id }
        PlaylistCoverStorage.delete(urlString: playlist.thumbnailUrl)
        do {
            try await DatabaseService.shared.deletePlaylist(id: playlist.id)
            let auth = await InnerTubeClient.audiaShared.currentAuth()
            if !auth.cookies.isEmpty {
                try? await SyncBridge.mutations.deletePlaylist(playlistId: playlist.id)
            }
            NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
            await loadContent()
        } catch {
            Log.libraryView.error("Failed to delete playlist: \(error)")
            await loadContent()
        }
    }
}

// MARK: - Create Playlist Dialog

enum PlaylistDialogTab: String, CaseIterable {
    case create = "New Playlist"
    case importLink = "Import Link"
}

struct CreatePlaylistDialog: View {
    @EnvironmentObject private var settings: SettingsStore
    @Binding var isPresented: Bool
    var prefilledLink: String? = nil
    var initialTab: PlaylistDialogTab = .create
    var onImportFile: (() -> Void)? = nil
    let onCreated: () async -> Void

    @State private var selectedTab: PlaylistDialogTab = .create

    // Create state
    @State private var name = ""
    @State private var isCreating = false
    @FocusState private var isNameFocused: Bool

    // Import state
    @State private var linkText = ""
    @State private var detectedType: PlaylistLinkType?
    @State private var detectedWatchVideos: (title: String, videoIds: [String])?
    @State private var previewInfo: PlaylistPreviewInfo?
    @State private var isPreviewLoading = false
    @State private var isImporting = false
    @State private var importProgress: Double = 0
    @State private var importStatus: String = ""
    @State private var previewTask: Task<Void, Never>?
    @FocusState private var isLinkFocused: Bool

    @State private var error: Error?

    init(
        isPresented: Binding<Bool>,
        prefilledLink: String? = nil,
        initialTab: PlaylistDialogTab = .create,
        onImportFile: (() -> Void)? = nil,
        onCreated: @escaping () async -> Void
    ) {
        self._isPresented = isPresented
        self.prefilledLink = prefilledLink
        self.initialTab = initialTab
        self.onImportFile = onImportFile
        self._selectedTab = State(initialValue: prefilledLink != nil ? .importLink : initialTab)
        self._linkText = State(initialValue: prefilledLink ?? "")
        self.onCreated = onCreated
    }

    var body: some View {
        VStack(spacing: 0) {
            // Segmented Tab Picker
            tabPicker
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 16)

            if selectedTab == .create {
                createContent
            } else {
                importContent
            }

            if let error {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.satoshi(.caption))
                    Text(error.localizedDescription)
                        .font(.satoshi(.caption))
                        .lineLimit(2)
                }
                .foregroundColor(.red)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }

            Divider()
                .padding(.top, 8)
                .padding(.bottom, 4)

            actionButtons
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 20)
        }
        .frame(width: 340)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(AudiaTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(AudiaTheme.surfaceBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 30, y: 10)
        .onTapGesture { }
        .onAppear {
            if let prefilled = prefilledLink, !prefilled.isEmpty {
                handleLinkChange(prefilled)
            } else if selectedTab == .create {
                isNameFocused = true
            } else {
                isLinkFocused = true
            }
        }
    }

    // MARK: - Tab Picker

    private var accentTextColor: Color {
        if settings.accentName == "White" {
            return AudiaTheme.onPrimary
        }
        return .white
    }

    private var tabPicker: some View {
        HStack(spacing: 0) {
            ForEach(PlaylistDialogTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        selectedTab = tab
                        error = nil
                        if tab == .create {
                            isNameFocused = true
                        } else {
                            isLinkFocused = true
                        }
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.satoshi(.subheadline, weight: selectedTab == tab ? .bold : .medium))
                        .foregroundColor(selectedTab == tab ? accentTextColor : AudiaTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selectedTab == tab ? settings.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AudiaTheme.surfaceVariant)
        )
    }

    // MARK: - Create Content

    @ViewBuilder
    private var createContent: some View {
        TextField("Playlist name", text: $name)
            .font(.satoshi(.body))
            .focused($isNameFocused)
            .padding(.horizontal, DesignTokens.screenHPadding)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AudiaTheme.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isNameFocused ? settings.accentColor : AudiaTheme.surfaceBorder, lineWidth: 1)
            )
            .autocorrectionDisabled()
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
    }

    // MARK: - Import Content

    @ViewBuilder
    private var importContent: some View {
        VStack(spacing: 12) {
            // Link input field with Paste button
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.satoshi(size: 14))
                    .foregroundColor(detectedType != nil ? settings.accentColor : AudiaTheme.textSecondary)

                TextField("YouTube or Spotify link", text: $linkText)
                    .font(.satoshi(.body))
                    .focused($isLinkFocused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: linkText) { newText in
                        handleLinkChange(newText)
                    }

                if !linkText.isEmpty {
                    Button {
                        linkText = ""
                        detectedType = nil
                        detectedWatchVideos = nil
                        previewInfo = nil
                        previewTask?.cancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.satoshi(size: 14))
                            .foregroundColor(AudiaTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if let clipboard = UIPasteboard.general.string {
                        linkText = clipboard
                        handleLinkChange(clipboard)
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.satoshi(size: 14, weight: .semibold))
                        .foregroundColor(settings.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Paste from clipboard")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AudiaTheme.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isLinkFocused ? settings.accentColor : AudiaTheme.surfaceBorder, lineWidth: 1)
            )
            .padding(.horizontal, 24)

            // Detected Badge / Hint
            HStack(spacing: 6) {
                if let shared = detectedWatchVideos {
                    Image(systemName: "play.rectangle.fill")
                        .font(.satoshi(size: 12, weight: .semibold))
                        .foregroundColor(.red)
                    Text("Shared Playlist • \(shared.videoIds.count) \(shared.videoIds.count == 1 ? "song" : "songs")")
                        .font(.satoshi(.caption, weight: .semibold))
                        .foregroundColor(.red)
                } else if let detected = detectedType {
                    Image(systemName: detected.systemIcon)
                        .font(.satoshi(size: 12, weight: .semibold))
                        .foregroundColor(detected.serviceName == "Spotify" ? .green : .red)
                    Text("\(detected.serviceName) Playlist")
                        .font(.satoshi(.caption, weight: .semibold))
                        .foregroundColor(detected.serviceName == "Spotify" ? .green : .red)
                } else {
                    Image(systemName: "info.circle")
                        .font(.satoshi(size: 12))
                        .foregroundColor(AudiaTheme.textSecondary)
                    Text("Paste link from Audia, YouTube Music, or Spotify")
                        .font(.satoshi(.caption))
                        .foregroundColor(AudiaTheme.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 26)

            if let onImportFile, !isImporting {
                Button {
                    onImportFile()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.badge.plus")
                            .font(.satoshi(size: 13, weight: .semibold))
                        Text("Import Playlist File (.json)")
                            .font(.satoshi(.subheadline, weight: .semibold))
                    }
                    .foregroundColor(AudiaTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AudiaTheme.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(AudiaTheme.surfaceBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
            }

            // Playlist preview card
            if isPreviewLoading {
                HStack(spacing: 12) {
                    ProgressView()
                        .tint(settings.accentColor)
                        .scaleEffect(0.8)
                    Text("Loading playlist details...")
                        .font(.satoshi(.caption))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AudiaTheme.surfaceVariant.opacity(0.6))
                )
                .padding(.horizontal, 24)
            } else if let preview = previewInfo {
                HStack(spacing: 12) {
                    if let artworkUrl = preview.artworkUrl {
                        AsyncImageView(url: artworkUrl)
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AudiaTheme.surfaceVariant)
                            .frame(width: 44, height: 44)
                            .overlay(
                                Image(systemName: "music.note.list")
                                    .foregroundColor(AudiaTheme.textSecondary)
                            )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(preview.title)
                            .font(.satoshi(.subheadline, weight: .bold))
                            .lineLimit(1)
                        Text("\(preview.trackCount) track\(preview.trackCount != 1 ? "s" : "")\(preview.author != nil ? " • \(preview.author!)" : "")")
                            .font(.satoshi(.caption))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AudiaTheme.surfaceVariant)
                )
                .padding(.horizontal, 24)
            }

            // Progress indicator while importing
            if isImporting {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: importProgress, total: 1.0)
                        .tint(settings.accentColor)
                    Text(importStatus.isEmpty ? "Importing playlist..." : importStatus)
                        .font(.satoshi(.caption))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Action Buttons

    private var actionButtons: some View {
        HStack(spacing: 12) {
            Button(action: { isPresented = false }, label: {
                Text("Cancel")
                    .font(.satoshi(.body, weight: .medium))
                    .foregroundColor(AudiaTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AudiaTheme.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(AudiaTheme.surfaceBorder, lineWidth: 1)
                    )
            })
            .buttonStyle(.plain)
            .disabled(isCreating || isImporting)

            if selectedTab == .create {
                let canCreate = !name.trimmingCharacters(in: .whitespaces).isEmpty
                Button(action: {
                    guard canCreate else { return }
                    Task {
                        isCreating = true
                        do {
                            try await createPlaylist()
                            await onCreated()
                            isPresented = false
                        } catch {
                            self.error = error
                        }
                        isCreating = false
                    }
                }, label: {
                    HStack(spacing: 6) {
                        if isCreating {
                            ProgressView()
                                .tint(canCreate ? accentTextColor : AudiaTheme.textSecondary)
                                .scaleEffect(0.8)
                        }
                        Text("Create")
                            .font(.satoshi(.body, weight: .semibold))
                    }
                    .foregroundColor(canCreate ? accentTextColor : AudiaTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(canCreate ? settings.accentColor : AudiaTheme.surfaceVariant)
                    )
                })
                .buttonStyle(.plain)
                .disabled(!canCreate || isCreating)
            } else {
                let canImport = (detectedType != nil || detectedWatchVideos != nil) && !isImporting
                Button(action: {
                    Task { await startImport() }
                }, label: {
                    HStack(spacing: 6) {
                        if isImporting {
                            ProgressView()
                                .tint(accentTextColor)
                                .scaleEffect(0.8)
                        }
                        Text(isImporting ? "Importing" : "Import")
                            .font(.satoshi(.body, weight: .semibold))
                    }
                    .foregroundColor(canImport ? accentTextColor : AudiaTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(canImport ? settings.accentColor : AudiaTheme.surfaceVariant)
                    )
                })
                .buttonStyle(.plain)
                .disabled(!canImport)
            }
        }
    }

    // MARK: - Logic

    private func handleLinkChange(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        guard !trimmed.isEmpty else {
            detectedType = nil
            detectedWatchVideos = nil
            previewInfo = nil
            previewTask?.cancel()
            return
        }

        if let url = URL(string: trimmed),
           let shared = PlaylistShareService.parseWatchVideosURL(url) {
            detectedType = nil
            detectedWatchVideos = shared
            previewInfo = nil
            previewTask?.cancel()
            return
        }

        detectedWatchVideos = nil
        if let detected = PlaylistLinkParser.parse(trimmed) {
            detectedType = detected
            previewTask?.cancel()
            previewTask = Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await loadPreview(for: trimmed)
            }
        } else {
            detectedType = nil
            previewInfo = nil
            previewTask?.cancel()
        }
    }

    private func loadPreview(for link: String) async {
        isPreviewLoading = true
        defer { isPreviewLoading = false }
        do {
            let preview = try await PlaylistImportService.shared.previewPlaylist(from: link)
            previewInfo = preview
        } catch {
            Log.search.error("Playlist preview error: \(error.localizedDescription)")
        }
    }

    private func startImport() async {
        if let shared = detectedWatchVideos {
            isImporting = true
            error = nil
            importProgress = 0.05
            importStatus = "Looking up tracks..."
            do {
                let customTitle = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = customTitle.isEmpty ? shared.title : customTitle
                _ = try await PlaylistShareService.resolveAndImportWatchVideos(
                    title: title,
                    videoIds: shared.videoIds
                ) { progress, status in
                    Task { @MainActor in
                        self.importProgress = progress
                        self.importStatus = status
                    }
                }
                await onCreated()
                isPresented = false
            } catch {
                self.error = error
            }
            isImporting = false
            return
        }

        guard detectedType != nil else { return }
        isImporting = true
        error = nil
        importProgress = 0.05
        importStatus = "Starting import..."

        do {
            _ = try await PlaylistImportService.shared.importPlaylist(
                from: linkText,
                customName: name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name
            ) { progress, status in
                Task { @MainActor in
                    self.importProgress = progress
                    self.importStatus = status
                }
            }
            await onCreated()
            isPresented = false
        } catch {
            self.error = error
        }
        isImporting = false
    }

    private func createPlaylist() async throws {
        let title = name.trimmingCharacters(in: .whitespaces)
        let id = UUID().uuidString
        let entity = PlaylistEntity(
            id: id,
            browseId: nil,
            name: title,
            thumbnailUrl: nil,
            isEditable: true,
            bookmarkedAt: Date(),
            remoteSongCount: 0
        )
        try await DatabaseService.shared.insert(entity)
    }
}

// MARK: - AutoPlaylist Info

struct AutoPlaylistInfo: Identifiable {
    let id: String
    let title: String
    let icon: String
    let subtitle: String?
    let route: AutoPlaylistRoute?
    var detailRoute: DetailRoute?
}
