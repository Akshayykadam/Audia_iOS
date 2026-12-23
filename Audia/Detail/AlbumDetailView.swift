//
//  AlbumDetailView.swift
//  Audia
//

import Combine
import SwiftUI

// MARK: - View Model

@MainActor
final class AlbumDetailViewModel: ObservableObject {
    let browseId: String
    @Published var album: AlbumDetailInfo?
    @Published var isLoading = true
    @Published var error: Error?
    @Published var isSaved = false

    private let innerTube = InnerTubeClient.audiaShared

    init(browseId: String) {
        self.browseId = browseId
    }

    /// Fetches album browse page from InnerTube and parses the response.
    func load() async {
        Log.albumDetailViewModel.debug("Loading album browseId=\(browseId)")
        isLoading = true
        error = nil

        do {
            let json = try await innerTube.browse(browseId: browseId)
            Log.albumDetailViewModel.debug("Got browse response, parsing...")
            let parsed = Self.parseAlbumDetail(from: json, browseId: browseId)
            album = parsed
            Log.albumDetailViewModel.debug("Parsed album: \(parsed.title), \(parsed.songs.count) songs")
            isLoading = false
            await refreshSavedState()
        } catch {
            Log.albumDetailViewModel.error("Failed: \(error)")
            self.error = error
            isLoading = false
        }
    }

    func refreshSavedState() async {
        let entity = try? await DatabaseService.shared.fetchOne(AlbumEntity.self, key: browseId)
        isSaved = entity?.bookmarkedAt != nil
    }

    func toggleSave() async {
        guard let album else { return }
        let currentlySaved = isSaved
        isSaved = !currentlySaved
        do {
            if currentlySaved {
                try await SyncBridge.mutations.unsaveAlbum(browseId: browseId)
            } else {
                try await SyncBridge.mutations.saveAlbum(
                    browseId: browseId,
                    title: album.title,
                    thumbnailUrl: album.thumbnailUrl,
                    playlistId: album.playlistId,
                    songCount: album.songCount,
                    duration: album.duration
                )
            }
        } catch {
            Log.albumDetailViewModel.error("Toggle save failed: \(error)")
        }
        await refreshSavedState()
    }
}

// MARK: - Parser

extension AlbumDetailViewModel {
    // swiftlint:disable cyclomatic_complexity
    /// Parses InnerTube browse JSON into an AlbumDetailInfo.
    /// Extracts header metadata (title, artists, year, song count, duration, thumbnail)
    /// from musicDetailHeaderRenderer and songs from musicPlaylistShelfRenderer.
    /// Branch count is inherent to tolerant InnerTube JSON parsing.
    static func parseAlbumDetail(from json: [String: Any], browseId: String) -> AlbumDetailInfo {
        var title = "Unknown Album"
        var artists: [YTArtist] = []
        var year: Int?
        var songCount = 0
        var duration = 0
        var thumbnailUrl: String?
        var playlistId: String?
        var songs: [SongItem] = []

        // Resolve first tab section (exists in both layouts)
        let firstTabSection: [String: Any]? = BrowseLens.firstSectionItem(json)

        // --- Header: musicResponsiveHeaderRenderer (modern two-column albums) ---
        if let responsiveHeader = firstTabSection?["musicResponsiveHeaderRenderer"] as? [String: Any] {
            title = InnerTubeJSON.runsText(responsiveHeader["title"] as? [String: Any]) ?? title

            // Artists from straplineTextOne
            if let strapline = responsiveHeader["straplineTextOne"] as? [String: Any],
               let runs = strapline["runs"] as? [[String: Any]] {
                artists = ArtistCredits.parse(runs: runs).map { YTArtist(name: $0.name, id: $0.browseId) }
            }
            // Artist fallback from subtitle runs
            if artists.isEmpty,
               let subtitle = responsiveHeader["subtitle"] as? [String: Any],
               let runs = subtitle["runs"] as? [[String: Any]] {
                artists = ArtistCredits.parse(runs: runs).map { YTArtist(name: $0.name, id: $0.browseId) }
            }

            // Year / songCount / duration from secondSubtitle
            if let secondSubtitle = responsiveHeader["secondSubtitle"] as? [String: Any],
               let runs = secondSubtitle["runs"] as? [[String: Any]] {
                for run in runs {
                    guard let text = run["text"] as? String else { continue }
                    let trimmed = text.trimmingCharacters(in: .whitespaces)
                    if let yearVal = Int(trimmed), trimmed.count == 4, yearVal > 1900, yearVal < 2100 {
                        year = yearVal
                    } else if trimmed.contains("song") || trimmed.contains("Song") ||
                              trimmed.contains("track") || trimmed.contains("Track") {
                        let nums = trimmed.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
                        if let count = nums.first { songCount = count }
                    } else if trimmed.contains(":") {
                        duration = DurationFormat.parseClock(trimmed) ?? 0
                    }
                }
            }

            thumbnailUrl = InnerTubeJSON.musicThumbnailURL(responsiveHeader)
        }

        // --- Header fallback: musicDetailHeaderRenderer (legacy / single-column) ---
        if title == "Unknown Album" {
            let legacyHeader: [String: Any]? =
                (json["header"] as? [String: Any])?["musicDetailHeaderRenderer"] as? [String: Any]

            if let detailHeader = legacyHeader {
                title = InnerTubeJSON.runsText(detailHeader["title"] as? [String: Any]) ?? title

                if let subtitle = detailHeader["subtitle"] as? [String: Any],
                   let runs = subtitle["runs"] as? [[String: Any]] {
                    artists += ArtistCredits.parse(runs: runs).map { YTArtist(name: $0.name, id: $0.browseId) }
                }

                if let secondSubtitle = detailHeader["secondSubtitle"] as? [String: Any],
                   let runs = secondSubtitle["runs"] as? [[String: Any]] {
                    for run in runs {
                        guard let text = run["text"] as? String else { continue }
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        if let yearVal = Int(trimmed), trimmed.count == 4, yearVal > 1900, yearVal < 2100 {
                            year = yearVal
                        } else if trimmed.contains("song") || trimmed.contains("Song") ||
                                  trimmed.contains("track") || trimmed.contains("Track") {
                            let nums = trimmed.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
                            if let count = nums.first { songCount = count }
                        } else if trimmed.contains(":") {
                            duration = DurationFormat.parseClock(trimmed) ?? 0
                        }
                    }
                }

                if thumbnailUrl == nil { thumbnailUrl = InnerTubeJSON.musicThumbnailURL(detailHeader) }

                // Extract playlistId from menu items (needed for playback queue)
                if let menu = detailHeader["menu"] as? [String: Any],
                   let menuRenderer = menu["menuRenderer"] as? [String: Any],
                   let items = menuRenderer["items"] as? [[String: Any]] {
                    for item in items {
                        if let menuNav = item["menuNavigationItemRenderer"] as? [String: Any],
                           let nav = menuNav["navigationEndpoint"] as? [String: Any],
                           let watch = nav["watchEndpoint"] as? [String: Any],
                           let pid = watch["playlistId"] as? String {
                            playlistId = pid
                        }
                    }
                }
            }
        }

        // Fallback: extract playlistId from microformat URL query parameter
        // URL format: https://music.youtube.com/playlist?list=OLAK5uy_...
        if playlistId == nil,
           let microformat = json["microformat"] as? [String: Any],
           let mfRenderer = microformat["microformatDataRenderer"] as? [String: Any],
           let urlCanonical = mfRenderer["urlCanonical"] as? String,
           let components = URLComponents(string: urlCanonical) {
            if let listParam = components.queryItems?.first(where: { $0.name == "list" })?.value {
                playlistId = listParam
            }
        }

        // --- Songs ---
        // Album track rows carry no per-row thumbnail; fall back to the album art (same as Metrolist).
        func parseSongsFromShelf(_ shelfDict: [String: Any], fallbackThumbnail: String?) -> [SongItem] {
            var result: [SongItem] = []
            let items: [[String: Any]]? =
                (shelfDict["musicPlaylistShelfRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]
                ?? (shelfDict["musicShelfRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]
            for itemDict in items ?? [] {
                if let renderer = itemDict["musicResponsiveListItemRenderer"] as? [String: Any],
                   var song = SongItem.from(renderer) {
                    if song.thumbnailUrl == nil { song.thumbnailUrl = fallbackThumbnail }
                    result.append(song)
                }
            }
            return result
        }

        if let twoCol = (json["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any] {
            // Songs are in secondaryContents for two-column albums
            if let secondary = twoCol["secondaryContents"] as? [String: Any],
               let sectionList = secondary["sectionListRenderer"] as? [String: Any],
               let secondarySections = sectionList["contents"] as? [[String: Any]] {
                for section in secondarySections {
                    songs += parseSongsFromShelf(section, fallbackThumbnail: thumbnailUrl)
                }
            }
            // Fallback: songs might still be in first tab section (e.g. musicShelfRenderer)
            if songs.isEmpty, let firstSection = firstTabSection {
                songs += parseSongsFromShelf(firstSection, fallbackThumbnail: thumbnailUrl)
            }
        } else if let sections = BrowseLens.browseSections(json) {
            for section in sections {
                songs += parseSongsFromShelf(section, fallbackThumbnail: thumbnailUrl)
            }
        }

        // Set songCount from actual count if header value wasn't parsed
        if songCount == 0 { songCount = songs.count }

        return AlbumDetailInfo(
            title: title,
            artists: artists,
            year: year,
            songCount: songCount,
            duration: duration,
            thumbnailUrl: thumbnailUrl,
            playlistId: playlistId,
            browseId: browseId,
            songs: songs
        )
    }
    // swiftlint:enable cyclomatic_complexity
}

// MARK: - View

struct AlbumDetailView: View {
    let browseId: String
    @StateObject private var viewModel: AlbumDetailViewModel
    @State private var pendingRoute: DetailRoute?
    @State private var showMoreSheet = false
    @State private var barProgress: CGFloat = 0
    @State private var artworkImage: UIImage?
    @State private var palette: DetailArtworkPalette?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private static let barFadeStart: CGFloat = 150
    private static let barFadeDistance: CGFloat = 70

    init(browseId: String) {
        self.browseId = browseId
        _viewModel = StateObject(wrappedValue: AlbumDetailViewModel(browseId: browseId))
        let seeded = DetailArtworkPalette.cached(entityKey: "album_\(browseId)")
        _artworkImage = State(initialValue: seeded.image)
        _palette = State(initialValue: seeded.palette)
    }

    private var useImmersiveChrome: Bool {
        !PlatformCapabilities.usesDesktopLayout
    }

    private var heroArtworkUrl: String? {
        guard let thumb = viewModel.album?.thumbnailUrl, !thumb.isEmpty else { return nil }
        return ArtworkURLs.sized(thumb, width: 1200, height: 1200) ?? thumb
    }

    var body: some View {
        Group {
            if useImmersiveChrome {
                immersiveBody
            } else {
                desktopBody
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: Binding(
            get: { useImmersiveChrome && showMoreSheet },
            set: { showMoreSheet = $0 }
        )) {
            if let album = viewModel.album {
                AlbumMoreSheet(
                    album: album,
                    isSaved: viewModel.isSaved,
                    onToggleSave: { Task { await viewModel.toggleSave() } }
                )
            }
        }
        .task {
            guard viewModel.isLoading else { return }
            await viewModel.load()
        }
        .task(id: heroArtworkUrl) {
            guard useImmersiveChrome, let urlString = heroArtworkUrl else { return }
            let entityKey = "album_\(browseId)"
            let cached = DetailArtworkPalette.cached(urlString: urlString)
            if let img = cached.image, let pal = cached.palette {
                artworkImage = img
                palette = pal
                DetailArtworkPalette.store(entityKey: entityKey, urlString: urlString, image: img, palette: pal)
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
                // If cached image was a small card rung, quietly upgrade to 1200px in background
                if img.size.width * img.scale < 800 {
                    let hiRes = await DetailArtworkPalette.resolve(urlString: urlString)
                    if let hiImg = hiRes.image {
                        artworkImage = hiImg
                        DetailArtworkPalette.store(entityKey: entityKey, urlString: urlString, image: hiImg, palette: pal)
                    }
                }
                return
            }
            let resolved = await DetailArtworkPalette.resolve(urlString: urlString)
            if let img = resolved.image, let pal = resolved.palette {
                DetailArtworkPalette.store(entityKey: entityKey, urlString: urlString, image: img, palette: pal)
                withAnimation(.easeInOut(duration: 0.32)) {
                    artworkImage = img
                    palette = pal
                }
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
            }
        }
        .onAppear {
            if useImmersiveChrome, let pal = palette {
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
            }
        }
        .onDisappear {
            if !AppRouter.shared.isImmersiveDetailActive {
                AppRouter.shared.activeDetailColorScheme = nil
            }
        }
        .detailRouteSheet(item: $pendingRoute)
    }

    private var immersiveBody: some View {
        let effectiveScheme = palette?.preferredColorScheme ?? colorScheme
        return GeometryReader { screenGeo in
            ZStack(alignment: .top) {
                Group {
                    if let palette {
                        DetailAmbientBackgroundView(palette: palette, artworkImage: artworkImage)
                    } else {
                        AudiaTheme.background
                    }
                }
                .ignoresSafeArea()
                .zIndex(0)

                if viewModel.album != nil || artworkImage != nil {
                    DetailFullBleedHeroView(
                        artworkImage: artworkImage,
                        artworkURL: heroArtworkUrl,
                        palette: palette,
                        safeAreaTop: screenGeo.safeAreaInsets.top,
                        width: screenGeo.size.width,
                        scrollProgress: barProgress
                    )
                    .ignoresSafeArea(edges: .top)
                    .zIndex(1)
                }

                ScrollView {
                    DetailStateContainer(
                        isLoading: viewModel.isLoading,
                        error: viewModel.error,
                        data: viewModel.album,
                        noun: "album",
                        emptyIcon: "music.note"
                    ) { album in
                        albumContent(for: album)
                    }
                }
                .scrollDisabled(viewModel.isLoading || viewModel.error != nil || viewModel.album == nil)
                .miniPlayerTracksScroll()
                .audiaOnScrollFadeProgress(start: Self.barFadeStart, distance: Self.barFadeDistance, steps: 40) { newProgress in
                    if barProgress != newProgress {
                        barProgress = newProgress
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .zIndex(2)

                VStack(spacing: 0) {
                    DetailTopBlurScrim(
                        palette: palette,
                        artworkImage: artworkImage,
                        scrollProgress: barProgress,
                        height: screenGeo.safeAreaInsets.top + 88
                    )
                    Spacer()
                    DetailBottomBlurScrim(palette: palette)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(3)

                mobileTopBar
                    .zIndex(4)
            }
        }
        .toolbarColorScheme(effectiveScheme, for: .navigationBar)
        .preferredColorScheme(effectiveScheme)
        .environment(\.colorScheme, effectiveScheme)
        .background((palette?.secondary ?? AudiaTheme.background).ignoresSafeArea())
    }

    private var desktopBody: some View {
        ZStack(alignment: .top) {
            ScrollView {
                DetailStateContainer(
                    isLoading: viewModel.isLoading,
                    error: viewModel.error,
                    data: viewModel.album,
                    noun: "album",
                    emptyIcon: "music.note"
                ) { album in
                    albumContent(for: album)
                }
            }
            .scrollDisabled(viewModel.isLoading || viewModel.error != nil || viewModel.album == nil)
            .miniPlayerTracksScroll()

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.satoshi(size: 13, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                        .audiaGlassCircle()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
                .accessibilityLabel("Back")

                Spacer()

                if let album = viewModel.album {
                    Menu {
                        Button {
                            Task { await viewModel.toggleSave() }
                        } label: {
                            Label(viewModel.isSaved ? "Saved" : "Save to Library", systemImage: viewModel.isSaved ? "bookmark.fill" : "bookmark")
                        }

                        Button {
                            let np = NowPlaying.shared
                            np.queueSongs.append(contentsOf: album.songs)
                            np.persistQueueState()
                        } label: {
                            Label("Add to Queue", systemImage: "list.bullet")
                        }

                        Button {
                            for song in album.songs {
                                Task { await DownloadManager.shared.download(song: song) }
                            }
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }

                        Divider()

                        Button {
                            let shareItem: Any = URL.albumShareURL(id: album.browseId) ?? "\(album.title) — \(album.artists.map(\.name).joined(separator: ", "))"
                            presentShareSheet(items: [shareItem])
                        } label: {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.satoshi(size: 13, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textPrimary)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                            .audiaGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More options")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
        .background(AudiaTheme.background)
    }

    private var mobileTopBar: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .audiaGlassCircle(isActive: false)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.92))
            .accessibilityLabel("Back")

            Spacer(minLength: 0)

            if let album = viewModel.album {
                Text(album.title)
                    .font(.satoshi(.headline))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .audiaGlassCapsule(isInteractive: false)
                    .scaleEffect(0.94 + 0.06 * barProgress)
                    .opacity(barProgress)
            }

            Spacer(minLength: 0)

            Button { showMoreSheet = true } label: {
                Image(systemName: "ellipsis")
                    .font(.satoshi(size: 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .audiaGlassCircle(isActive: false)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.92))
            .accessibilityLabel("More options")
            .disabled(viewModel.album == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func albumContent(for album: AlbumDetailInfo) -> some View {
        LazyVStack(spacing: 0) {
            header(for: album)
                .padding(.bottom, 8)

            if album.songs.isEmpty {
                VStack(spacing: 8) {
                    Spacer().frame(height: 40)
                    Text("No songs found")
                        .font(.satoshi(.subheadline))
                        .foregroundColor(.secondary)
                }
            } else {
                songList(for: album)
            }
        }
        .appBottomClearance()
    }

    @ViewBuilder
    private func header(for album: AlbumDetailInfo) -> some View {
        if PlatformCapabilities.usesDesktopLayout {
            VStack(spacing: 12) {
                DesktopCollectionHeader(title: album.title, kind: "ALBUM", topPadding: 66) {
                    AsyncImageView(url: album.thumbnailUrl).scaledToFill()
                }
                albumMetaAndControls(for: album, horizontalPadding: 16, centered: true)
            }
            .padding(.vertical, 16)
        } else {
            let baseColor = palette?.primary ?? Color.black
            let isLight = palette?.isLight ?? (colorScheme == .light)
            VStack(spacing: 12) {
                ZStack(alignment: .bottomLeading) {
                    Color.clear

                    VStack(alignment: .leading, spacing: 6) {
                        Text(album.title)
                            .font(.satoshi(size: 34, weight: .bold))
                            .foregroundStyle(AudiaTheme.textPrimary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .shadow(color: (isLight ? Color.white : Color.black).opacity(0.45), radius: 12, y: 2)
                            .shadow(color: baseColor.opacity(0.55), radius: 6, y: 1)
                    }
                    .padding(.horizontal, DesignTokens.screenHPadding)
                    .padding(.bottom, 12)
                }
                .aspectRatio(1, contentMode: .fit)

                albumMetaAndControls(for: album, horizontalPadding: DesignTokens.screenHPadding, centered: false)
                    .padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder
    private func albumMetaAndControls(for album: AlbumDetailInfo, horizontalPadding: CGFloat, centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 10) {
            // Clickable artist names
            if !album.artists.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(album.artists.enumerated()), id: \.offset) { i, artist in
                        if i > 0 {
                            Text(", ")
                                .foregroundStyle(AudiaTheme.textSecondary)
                        }
                        if let artistId = artist.id {
                            NavigationLink(value: DetailRoute.artist(browseId: artistId)) {
                                Text(artist.name)
                                    .font(.satoshi(.body, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.textPrimary.opacity(0.88))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(artist.name)
                                .font(.satoshi(.body, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textPrimary.opacity(0.88))
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
            }

            // Metadata: year • song count • duration
            let metaParts = metaStrings(for: album)
            if !metaParts.isEmpty {
                Text(metaParts.joined(separator: " • "))
                    .font(.satoshi(.subheadline, weight: .medium))
                    .foregroundStyle(AudiaTheme.textSecondary)
                    .padding(.horizontal, horizontalPadding)
            }

            // Action buttons: crisp Play pill + Shuffle glass circle
            PlaybackControlsView(
                showsMore: false,
                horizontalPadding: horizontalPadding,
                playFill: useImmersiveChrome ? palette?.primaryButtonFill : nil,
                playForeground: useImmersiveChrome ? palette?.primaryButtonForeground : nil,
                onPlay: { playAll(album) },
                onShuffle: { shufflePlay(album) }
            )
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }

    @ViewBuilder
    private func songList(for album: AlbumDetailInfo) -> some View {
        ForEach(Array(album.songs.enumerated()), id: \.element.id) { index, song in
            SongRowView(
                song: song,
                onTap: { playSong(song, in: album) },
                onNavigate: { pendingRoute = $0 }
            )

            if index < album.songs.count - 1 {
                if useImmersiveChrome {
                    DetailAdaptiveDivider(palette: palette, leadingPadding: 84)
                } else {
                    Divider()
                        .padding(.leading, 84)
                }
            }
        }
    }

    // MARK: - Actions

    private func playAll(_ album: AlbumDetailInfo) {
        PlaybackQueue.play(album.songs, log: Log.albumDetail, context: "Playing from album \(album.title)")
    }

    private func shufflePlay(_ album: AlbumDetailInfo) {
        PlaybackQueue.playShuffled(album.songs, log: Log.albumDetail, context: "Shuffle playing from album \(album.title)")
    }

    private func playSong(_ song: SongItem, in album: AlbumDetailInfo) {
        PlaybackQueue.play(song, in: album.songs, log: Log.albumDetail, context: "Playing \(song.title)")
    }

    // MARK: - Helpers

    /// Builds metadata strings like "2024 • 12 songs • 45:30"
    private func metaStrings(for album: AlbumDetailInfo) -> [String] {
        var parts: [String] = []
        if let year = album.year { parts.append("\(year)") }
        if album.songCount > 0 { parts.append("\(album.songCount) song\(album.songCount != 1 ? "s" : "")") }
        if album.duration > 0 { parts.append(album.duration.formattedDuration) }
        return parts
    }
}

// MARK: - Album More Sheet

/// Overflow menu matching PlaylistMoreSheet, with Save to Library as the
/// first row (mirrors album.bookmarked_at).
struct AlbumMoreSheet: View {
    let album: AlbumDetailInfo
    let isSaved: Bool
    var onToggleSave: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloadManager = DownloadManager.shared

    private var isAlbumDownloading: Bool {
        guard !album.songs.isEmpty else { return false }
        return album.songs.contains { song in
            if case .downloading = downloadManager.state(for: song.videoId) {
                return true
            }
            return false
        }
    }

    private var isAlbumDownloaded: Bool {
        guard !album.songs.isEmpty else { return false }
        return album.songs.allSatisfy { song in
            downloadManager.state(for: song.videoId) == .completed
        }
    }

    var body: some View {
        SheetChrome {
            MenuCard {
                MenuRow(
                    icon: isSaved ? "bookmark.fill" : "bookmark",
                    title: isSaved ? "Saved" : "Save to Library",
                    subtitle: isSaved ? "Remove from your library" : "Add to your library"
                ) {
                    onToggleSave?()
                    dismiss()
                }
                Divider()
                MenuRow(
                    icon: "list.bullet",
                    title: "Add to Queue",
                    subtitle: "Add to the end of the queue"
                ) {
                    addToQueue()
                    dismiss()
                }
                Divider()
                if isAlbumDownloading {
                    MenuRow(
                        icon: "arrow.down.circle.fill",
                        title: "Downloading…",
                        subtitle: "Downloading songs for offline playback"
                    ) { }
                } else if isAlbumDownloaded {
                    MenuRow(
                        icon: "checkmark.circle.fill",
                        title: "Downloaded",
                        subtitle: "All songs downloaded"
                    ) { }
                } else {
                    MenuRow(
                        icon: "square.and.arrow.down",
                        title: "Download",
                        subtitle: "Download all songs for offline playback"
                    ) {
                        downloadAll()
                        dismiss()
                    }
                }
                Divider()
                MenuRow(
                    icon: "square.and.arrow.up",
                    title: "Share",
                    subtitle: "Share this album with others"
                ) {
                    share()
                    dismiss()
                }
            }
        }
    }

    private func addToQueue() {
        let np = NowPlaying.shared
        np.queueSongs.append(contentsOf: album.songs)
        np.persistQueueState()
    }

    private func downloadAll() {
        for song in album.songs {
            Task { await DownloadManager.shared.download(song: song) }
        }
    }

    private func share() {
        guard let url = URL.albumShareURL(id: album.browseId) else { return }
        presentShareSheet(items: [url])
        dismiss()
    }
}
