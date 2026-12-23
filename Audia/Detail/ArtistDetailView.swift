//
//  ArtistDetailView.swift
//  Audia
//

import Combine
import Nuke
import SwiftUI

// MARK: - View Model

@MainActor
final class ArtistDetailViewModel: ObservableObject {
    let browseId: String
    @Published var artist: ArtistDetailInfo?
    @Published var isLoading = true
    @Published var error: Error?

    private let innerTube = InnerTubeClient.audiaShared

    init(browseId: String) {
        self.browseId = browseId
    }

    /// Fetches artist browse page from InnerTube and parses the response.
    func load() async {
        isLoading = true
        error = nil

        do {
            let json = try await innerTube.browse(browseId: browseId)
            let parsed = Self.parseArtistDetail(from: json, browseId: browseId)
            Self.preloadHeroArtwork(for: parsed.thumbnailUrl)
            artist = parsed
            isLoading = false
        } catch {
            self.error = error
            isLoading = false
        }
    }
}

// MARK: - Parser

extension ArtistDetailViewModel {
    /// Parses InnerTube browse JSON into an ArtistDetailInfo.
    /// Handles both musicImmersiveHeaderRenderer and musicResponsiveHeaderRenderer for the header,
    /// then extracts top songs from musicShelfRenderer and albums, singles, videos,
    /// playlists and related artists from musicCarouselShelfRenderer shelves.
    static func parseArtistDetail(from json: [String: Any], browseId: String) -> ArtistDetailInfo {
        var name = "Unknown Artist"
        var thumbnailUrl: String?
        var subscriberCountText: String?
        var descriptionText: String?
        var isSubscribed = false
        var songs: [SongItem] = []
        var buckets = ArtistCarouselBuckets()

        // --- Header ---
        // Artist pages can use either an immersive header (large background image)
        // or a responsive header (smaller, more compact).
        if let header = json["header"] as? [String: Any] {
            if let immersive = header["musicImmersiveHeaderRenderer"] as? [String: Any] {
                name = InnerTubeJSON.runsText(immersive["title"] as? [String: Any]) ?? "Unknown Artist"
                thumbnailUrl = InnerTubeJSON.musicThumbnailURL(immersive)
                let subscription = extractSubscriptionDetails(from: immersive)
                isSubscribed = subscription.isSubscribed ?? false
                subscriberCountText = subscription.subscriberCountText
            } else if let responsive = header["musicResponsiveHeaderRenderer"] as? [String: Any] {
                name = InnerTubeJSON.runsText(responsive["title"] as? [String: Any]) ?? "Unknown Artist"
                thumbnailUrl = InnerTubeJSON.musicThumbnailURL(responsive)
                let subscription = extractSubscriptionDetails(from: responsive)
                isSubscribed = subscription.isSubscribed ?? false
                subscriberCountText = subscription.subscriberCountText
            }
        }

        if name == "Unknown Artist" || thumbnailUrl == nil,
           let microformat = json["microformat"] as? [String: Any],
           let mfRenderer = microformat["microformatDataRenderer"] as? [String: Any] {
            if name == "Unknown Artist", let mfTitle = mfRenderer["title"] as? String {
                name = mfTitle
            }
            if thumbnailUrl == nil, let thumb = mfRenderer["thumbnail"] as? [String: Any],
               let thumbnails = thumb["thumbnails"] as? [[String: Any]],
               let last = thumbnails.last,
               let url = last["url"] as? String {
                thumbnailUrl = url
            }
            if descriptionText == nil, let desc = mfRenderer["description"] as? String {
                descriptionText = desc
            }
        }

        // --- Sections ---
        if let sections = BrowseLens.browseSections(json) {

            for sectionDict in sections {
                // musicShelfRenderer typically contains a list of songs
                if let shelf = sectionDict["musicShelfRenderer"] as? [String: Any],
                   let items = shelf["contents"] as? [[String: Any]] {
                    for itemDict in items {
                        if let renderer = itemDict["musicResponsiveListItemRenderer"] as? [String: Any],
                           let song = SongItem.from(renderer) {
                            songs.append(song)
                        }
                    }
                }

                // musicCarouselShelfRenderer holds albums, singles, videos,
                // playlists and related artists — classified per shelf below.
                if let carousel = sectionDict["musicCarouselShelfRenderer"] as? [String: Any],
                   let items = carousel["contents"] as? [[String: Any]] {
                    let shelfTitle = extractCarouselTitle(carousel)
                    for itemDict in items {
                        guard let twoRow = itemDict["musicTwoRowItemRenderer"] as? [String: Any] else { continue }
                        classifyCarouselItem(twoRow, shelfTitle: shelfTitle, buckets: &buckets)
                    }
                }
            }
        }

        return ArtistDetailInfo(
            name: name,
            thumbnailUrl: thumbnailUrl,
            subscriberCountText: subscriberCountText,
            descriptionText: descriptionText,
            isSubscribed: isSubscribed,
            browseId: browseId,
            songs: songs,
            albums: buckets.albums,
            singles: buckets.singles,
            videos: buckets.videos,
            playlists: buckets.playlists,
            relatedArtists: buckets.relatedArtists
        )
    }

    /// Buckets for one artist page's carousel shelves.
    private struct ArtistCarouselBuckets {
        var albums: [AlbumItem] = []
        var singles: [AlbumItem] = []
        var videos: [SongItem] = []
        var playlists: [PlaylistItem] = []
        var relatedArtists: [ArtistItem] = []
    }

    /// Routes one carousel tile into albums, singles, videos, playlists or
    /// related artists based on its page type (and shelf/subtitle hints for
    /// singles & EPs, which share the album page type).
    private static func classifyCarouselItem(
        _ twoRow: [String: Any],
        shelfTitle: String,
        buckets: inout ArtistCarouselBuckets
    ) {
        let pageType = HomePageParser.extractPageType(twoRow)
        switch pageType {
        case "MUSIC_PAGE_TYPE_ALBUM", "MUSIC_PAGE_TYPE_AUDIOBOOK":
            guard let albumItem = AlbumItem.from(twoRow) else { return }
            if isSingleOrEP(shelfTitle: shelfTitle, renderer: twoRow) {
                buckets.singles.append(albumItem)
            } else {
                buckets.albums.append(albumItem)
            }
        case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL":
            if let artistItem = ArtistItem.from(twoRow) {
                buckets.relatedArtists.append(artistItem)
            }
        case "MUSIC_PAGE_TYPE_PLAYLIST":
            if let playlistItem = PlaylistItem.from(twoRow) {
                buckets.playlists.append(playlistItem)
            }
        default:
            // Music videos expose a watch endpoint instead of a browse page.
            if pageType == "MUSIC_PAGE_TYPE_VIDEO" || HomePageParser.hasWatchEndpoint(twoRow),
               let video = SongItem.from(twoRow) {
                buckets.videos.append(video)
            }
        }
    }

    /// Singles & EPs share the album page type, so the shelf title
    /// ("Singles & EPs") or subtitle ("Single • 2024") decides.
    private static let singleOrEPWords: Set<String> = ["single", "singles", "ep", "eps"]

    private static func words(in text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
    }

    private static func isSingleOrEP(shelfTitle: String, renderer: [String: Any]) -> Bool {
        if words(in: shelfTitle).contains(where: singleOrEPWords.contains) {
            return true
        }
        let subtitleWords = InnerTubeJSON.runsTexts(renderer["subtitle"] as? [String: Any])
            .flatMap { words(in: $0) }
        return subtitleWords.contains(where: singleOrEPWords.contains)
    }

    /// Warms Nuke's cache before the artist screen appears, avoiding a second
    /// visible loading state for the immersive header artwork.
    private static func preloadHeroArtwork(for thumbnailUrl: String?) {
        guard let artworkURL = ArtworkURLs.sized(thumbnailUrl, width: 1200, height: 1200),
              let url = URL(string: artworkURL) else {
            return
        }

        ArtworkLoader.warm(url)
    }

    /// YouTube Music subscription payloads vary: the subscribed state is in `subscriptionButton`, 
    /// the count in `subscriptionButton2`, and older responses include a notification toggle.
    private static func extractSubscriptionDetails(
        from header: [String: Any]
    ) -> (isSubscribed: Bool?, subscriberCountText: String?) {
        var isSubscribed: Bool?
        var subscriberCountText: String?

        let buttons = ["subscriptionButton2", "subscriptionButton"]
            .compactMap { header[$0] as? [String: Any] }

        for button in buttons {
            if let subscribe = button["subscribeButtonRenderer"] as? [String: Any] {
                if isSubscribed == nil {
                    isSubscribed = subscribe["subscribed"] as? Bool
                }

                if subscriberCountText == nil {
                    for key in ["subscriberCountWithSubscribeText", "longSubscriberCountText", "shortSubscriberCountText"] {
                        if let count = InnerTubeJSON.runsText(subscribe[key] as? [String: Any]), !count.isEmpty {
                            subscriberCountText = count
                            break
                        }
                    }
                }
            }

            if let toggle = button["subscriptionNotificationToggleButtonRenderer"] as? [String: Any] {
                if isSubscribed == nil {
                    isSubscribed = toggle["subscribed"] as? Bool
                }
                if subscriberCountText == nil,
                   let count = InnerTubeJSON.runsText(toggle["subscribedText"] as? [String: Any]),
                   !count.isEmpty {
                    subscriberCountText = count
                }
            }
        }

        return (isSubscribed, subscriberCountText)
    }

    /// Extracts the title from a musicCarouselShelfBasicHeaderRenderer.
    private static func extractCarouselTitle(_ carousel: [String: Any]) -> String {
        guard let header = carousel["header"] as? [String: Any],
              let basicHeader = header["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any],
              let title = InnerTubeJSON.runsText(basicHeader["title"] as? [String: Any]) else {
            return "Unknown"
        }
        return title
    }
}

// MARK: - View

struct ArtistDetailView: View {
    let browseId: String
    @StateObject private var viewModel: ArtistDetailViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var settings: SettingsStore

    @State private var barProgress: CGFloat = 0
    @State private var linkCopied = false
    @State private var linkResetTask: Task<Void, Never>?
    @State private var artworkImage: UIImage?
    @State private var palette: DetailArtworkPalette?

    private static let barFadeStart: CGFloat = 80
    private static let barFadeDistance: CGFloat = 120

    private var useImmersiveChrome: Bool {
        !PlatformCapabilities.usesDesktopLayout
    }

    private var heroArtworkUrl: String? {
        guard let thumb = viewModel.artist?.thumbnailUrl, !thumb.isEmpty else { return nil }
        return ArtworkURLs.sized(thumb, width: 1200, height: 1200) ?? thumb
    }

    init(browseId: String) {
        self.browseId = browseId
        _viewModel = StateObject(wrappedValue: ArtistDetailViewModel(browseId: browseId))
        let seeded = DetailArtworkPalette.cached(entityKey: "artist_\(browseId)")
        _artworkImage = State(initialValue: seeded.image)
        _palette = State(initialValue: seeded.palette)
    }

    var body: some View {
        Group {
            if useImmersiveChrome {
                immersiveBody
            } else {
                standardBody
            }
        }
        .task {
            guard viewModel.isLoading else { return }
            await viewModel.load()
        }
        .task(id: heroArtworkUrl) {
            guard useImmersiveChrome, let urlString = heroArtworkUrl else { return }
            let entityKey = "artist_\(browseId)"
            let cached = DetailArtworkPalette.cached(urlString: urlString)
            if let img = cached.image, let pal = cached.palette {
                artworkImage = img
                palette = pal
                DetailArtworkPalette.store(entityKey: entityKey, urlString: urlString, image: img, palette: pal)
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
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
            linkResetTask?.cancel()
            if !AppRouter.shared.isImmersiveDetailActive {
                AppRouter.shared.activeDetailColorScheme = nil
            }
        }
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

                if viewModel.artist != nil || artworkImage != nil {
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
                        data: viewModel.artist,
                        noun: "artist",
                        emptyIcon: "music.mic"
                    ) { artist in
                        artistContent(for: artist)
                    }
                }
                .scrollDisabled(viewModel.isLoading || viewModel.error != nil || viewModel.artist == nil)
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

                customTopBar
                    .zIndex(4)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbarColorScheme(effectiveScheme, for: .navigationBar)
        .preferredColorScheme(effectiveScheme)
        .environment(\.colorScheme, effectiveScheme)
        .background((palette?.secondary ?? AudiaTheme.background).ignoresSafeArea())
    }

    private var standardBody: some View {
        ZStack(alignment: .top) {
            ScrollView {
                DetailStateContainer(
                    isLoading: viewModel.isLoading,
                    error: viewModel.error,
                    data: viewModel.artist,
                    noun: "artist",
                    emptyIcon: "music.mic"
                ) { artist in
                    artistContent(for: artist)
                }
            }
            .scrollDisabled(viewModel.isLoading || viewModel.error != nil || viewModel.artist == nil)
            .miniPlayerTracksScroll()
            .audiaOnScrollFadeProgress(start: Self.barFadeStart, distance: Self.barFadeDistance, steps: 40) { newProgress in
                if barProgress != newProgress {
                    barProgress = newProgress
                }
            }
            .mobileHeroSafeArea()
            .toolbar(.hidden, for: .navigationBar)

            customTopBar
        }
        .audiaScreenBackground()
    }

    private var customTopBar: some View {
        HStack(spacing: 8) {
            topBarBackButton

            Spacer(minLength: 0)

            if let artist = viewModel.artist {
                Text(artist.name)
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

            topBarCopyLinkButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(alignment: .top) {
            if !useImmersiveChrome {
                AudiaTopFadeScrim(height: 155, opacity: barProgress)
            }
        }
    }

    private var topBarBackButton: some View {
        topBarCircleButton(
            systemName: "chevron.left",
            accessibilityLabel: "Back",
            action: { dismiss() }
        )
    }

    private var topBarCopyLinkButton: some View {
        topBarCircleButton(
            systemName: linkCopied ? "checkmark" : "link",
            fadedColor: linkCopied ? Color.accentColor : .primary,
            accessibilityLabel: linkCopied ? "Artist link copied" : "Copy artist link",
            action: { copyArtistLink() }
        )
        .disabled(viewModel.artist == nil)
    }

    /// Round top-bar button with dynamic material background adapting to the artwork underneath.
    private func topBarCircleButton(
        systemName: String,
        fadedColor: Color = .primary,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action, label: {
            ZStack {
                Image(systemName: systemName)
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .semibold))
                    .foregroundStyle(fadedColor == .primary ? AudiaTheme.textPrimary : fadedColor)
                    .audiaSymbolReplaceTransition()
                    .audiaSymbolBounce(value: systemName)
            }
            .frame(width: PlatformCapabilities.usesDesktopLayout ? 30 : 40, height: PlatformCapabilities.usesDesktopLayout ? 30 : 40)
            .audiaGlassCircle(isActive: false)
            .frame(width: PlatformCapabilities.usesDesktopLayout ? 34 : 44, height: PlatformCapabilities.usesDesktopLayout ? 34 : 44)
            .contentShape(Rectangle())
        })
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.92))
        .accessibilityLabel(accessibilityLabel)
    }

    private func copyArtistLink() {
        guard let artist = viewModel.artist,
              let url = URL.artistShareURL(id: artist.browseId) else { return }
        UIPasteboard.general.string = url.absoluteString
        linkCopied = true
        linkResetTask?.cancel()
        linkResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            linkCopied = false
        }
    }

    @ViewBuilder
    private func artistContent(for artist: ArtistDetailInfo) -> some View {
        LazyVStack(spacing: 0) {
            header(for: artist)

            if !artist.songs.isEmpty {
                let songs = settings.audioOnlyMode ? artist.songs.filter { !$0.isMusicVideo } : artist.songs
                if !songs.isEmpty {
                    songsSection(songs: songs)
                }
            }

            if !artist.albums.isEmpty {
                albumsSection(albums: artist.albums)
            }

            if !artist.singles.isEmpty {
                singlesSection(singles: artist.singles)
            }

            if !artist.videos.isEmpty && !settings.audioOnlyMode {
                videosSection(videos: artist.videos)
            }

            if !artist.playlists.isEmpty {
                playlistsSection(playlists: artist.playlists)
            }

            if !artist.relatedArtists.isEmpty {
                relatedArtistsSection(artists: artist.relatedArtists)
            }

            if let description = artist.descriptionText, !description.isEmpty {
                aboutSection(description: description)
            }

            if artist.songs.isEmpty && artist.albums.isEmpty && artist.singles.isEmpty
                && artist.videos.isEmpty && artist.playlists.isEmpty && artist.relatedArtists.isEmpty {
                VStack(spacing: 8) {
                    Spacer().frame(height: 40)
                    Text("No content found")
                        .font(.satoshi(.subheadline))
                        .foregroundColor(.secondary)
                }
            }
        }
        .appBottomClearance()
    }

    @ViewBuilder
    private func header(for artist: ArtistDetailInfo) -> some View {
        if PlatformCapabilities.usesDesktopLayout {
            VStack(alignment: .leading, spacing: 0) {
                DesktopCollectionHeader(title: artist.name, kind: "ARTIST") {
                    AsyncImageView(url: artist.thumbnailUrl).scaledToFill()
                }

                if !artist.songs.isEmpty {
                    HStack(spacing: 10) {
                        Button { handlePlayAction(artist) } label: {
                            Label(isPlayingCurrentArtist ? "Pause" : "Play", systemImage: isPlayingCurrentArtist ? "pause.fill" : "play.fill")
                                .font(.satoshi(size: 13, weight: .semibold))
                                .foregroundStyle(AudiaTheme.onPrimary)
                                .padding(.horizontal, 18)
                                .frame(height: 36)
                                .background(AudiaTheme.primary, in: Capsule())
                        }
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))

                        Button { shufflePlay(artist) } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.satoshi(size: 13, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textPrimary)
                                .padding(.horizontal, 16)
                                .frame(height: 36)
                                .audiaGlassCapsule(isInteractive: true)
                        }
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))
                    }
                    .padding(.horizontal, DesignTokens.screenHPadding)
                    .padding(.bottom, 8)
                }
            }
        } else if horizontalSizeClass == .regular {
            GeometryReader { proxy in
                headerBanner(
                    for: artist,
                    size: CGSize(width: proxy.size.width, height: Self.iPadBannerHeight)
                )
            }
            .frame(height: Self.iPadBannerHeight)
            .accessibilityElement(children: .contain)
        } else {
            // iPhone: full-width square banner.
            GeometryReader { proxy in
                headerBanner(for: artist, size: proxy.size)
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .contain)
        }
    }

    private static let iPadBannerHeight: CGFloat = 400

    private func headerBanner(for artist: ArtistDetailInfo, size: CGSize) -> some View {
        let baseColor = useImmersiveChrome ? (palette?.primary ?? Color.black) : AudiaTheme.background
        let isLight = useImmersiveChrome ? (palette?.isLight ?? (colorScheme == .light)) : (colorScheme == .light)
        return ZStack(alignment: .bottomLeading) {
            if !useImmersiveChrome {
                AudiaTheme.background
                AsyncImageView(
                    url: ArtworkURLs.sized(artist.thumbnailUrl, width: 1200, height: 1200),
                    contentMode: .fill
                )
                .frame(width: size.width, height: size.height)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.65),
                            .init(color: .white.opacity(0.4), location: 0.88),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            } else {
                Color.clear
            }

            Text(artist.name)
                .font(.satoshi(size: 46, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .shadow(color: (isLight ? Color.white : Color.black).opacity(0.45), radius: 12, y: 2)
                .shadow(color: baseColor.opacity(0.55), radius: 6, y: 1)
                .padding(.horizontal, horizontalSizeClass == .regular ? 32 : 20)
                .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func aboutSection(description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey("About"))
                .font(.satoshi(.title3))
                .fontWeight(.bold)
                .padding(.horizontal, 16)

            Text(description)
                .font(.satoshi(.body))
                .foregroundColor(.primary)
                .lineLimit(5)
                .padding(.horizontal, 16)
        }
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private func songsSection(songs: [SongItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey("Songs"))
                .font(.satoshi(.title2))
                .fontWeight(.bold)
                .padding(.horizontal, DesignTokens.screenHPadding)
                .padding(.top, 20)

            VStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    Button(action: { playSong(song) }, label: {
                        HStack(spacing: 12) {
                            AsyncImageView(url: song.thumbnailUrl)
                                .frame(width: PlatformCapabilities.usesDesktopLayout ? 38 : 40, height: PlatformCapabilities.usesDesktopLayout ? 38 : 40)
                                .clipShape(RoundedRectangle(cornerRadius: PlatformCapabilities.usesDesktopLayout ? 9 : 4, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.satoshi(.subheadline))
                                    .fontWeight(.medium)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)

                                Text(song.artists.map(\.name).joined(separator: ", "))
                                    .font(.satoshi(.caption))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Text(song.duration.formattedDuration)
                                .font(.satoshi(.caption))
                                .foregroundStyle(AudiaTheme.textSecondary)
                        }
                        .padding(.horizontal, PlatformCapabilities.usesDesktopLayout ? 12 : 16)
                        .padding(.vertical, PlatformCapabilities.usesDesktopLayout ? 8 : 6)
                    })
                    .buttonStyle(SongRowButtonStyle())

                    if index < songs.count - 1 {
                        if useImmersiveChrome {
                            DetailAdaptiveDivider(palette: palette, leadingPadding: 72)
                        } else {
                            Divider()
                                .opacity(PlatformCapabilities.usesDesktopLayout ? 0.35 : 1.0)
                                .padding(.leading, PlatformCapabilities.usesDesktopLayout ? 62 : 72)
                        }
                    }
                }
            }
            .padding(.horizontal, PlatformCapabilities.usesDesktopLayout ? 12 : 0)
        }
    }

    @ViewBuilder
    private func albumsSection(albums: [AlbumItem]) -> some View {
        carouselSection(title: "Albums") {
            ForEach(albums.indices, id: \.self) { i in
                let album = albums[i]
                NavigationLink(value: DetailRoute.album(browseId: album.browseId)) {
                    MediaGridCell(
                        thumbnailUrl: album.thumbnailUrl,
                        title: album.title,
                        subtitle: album.artists.map(\.name).joined(separator: ", "),
                        size: 156
                    )
                }
                .buttonStyle(.plain)
                .audiaCarouselScrollTransition()
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "album_\(album.browseId)", urlString: album.thumbnailUrl)
                }
            }
        }
    }

    @ViewBuilder
    private func singlesSection(singles: [AlbumItem]) -> some View {
        carouselSection(title: "Singles & EPs") {
            ForEach(singles.indices, id: \.self) { i in
                let single = singles[i]
                NavigationLink(value: DetailRoute.album(browseId: single.browseId)) {
                    MediaGridCell(
                        thumbnailUrl: single.thumbnailUrl,
                        title: single.title,
                        subtitle: single.artists.map(\.name).joined(separator: ", "),
                        size: 156
                    )
                }
                .buttonStyle(.plain)
                .audiaCarouselScrollTransition()
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "album_\(single.browseId)", urlString: single.thumbnailUrl)
                }
            }
        }
    }

    @ViewBuilder
    private func videosSection(videos: [SongItem]) -> some View {
        carouselSection(title: "Videos") {
            ForEach(videos.indices, id: \.self) { i in
                let video = videos[i]
                Button(action: { playVideo(video) }, label: {
                    VStack(alignment: .leading, spacing: 6) {
                        AsyncImageView(url: video.thumbnailUrl)
                            .frame(width: 200, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text(video.title)
                            .font(.satoshi(.caption))
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .frame(width: 200, alignment: .leading)
                        if !video.duration.formattedDuration.isEmpty {
                            Text(video.duration.formattedDuration)
                                .font(.satoshi(.caption2))
                                .foregroundColor(.secondary)
                        }
                    }
                })
                .buttonStyle(.plain)
                .audiaCarouselScrollTransition()
            }
        }
    }

    @ViewBuilder
    private func playlistsSection(playlists: [PlaylistItem]) -> some View {
        carouselSection(title: "Playlists") {
            ForEach(playlists.indices, id: \.self) { i in
                let playlist = playlists[i]
                NavigationLink(value: DetailRoute.playlist(playlistId: playlist.id)) {
                    MediaGridCell(
                        thumbnailUrl: playlist.thumbnailUrl,
                        title: playlist.title,
                        subtitle: playlistSubtitle(playlist.author),
                        size: 156
                    )
                }
                .buttonStyle(.plain)
                .audiaCarouselScrollTransition()
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "playlist_\(playlist.id)", urlString: playlist.thumbnailUrl)
                }
            }
        }
    }

    @ViewBuilder
    private func relatedArtistsSection(artists: [ArtistItem]) -> some View {
        carouselSection(title: "Fans Also Like", spacing: 16) {
            ForEach(artists.indices, id: \.self) { i in
                let related = artists[i]
                NavigationLink(value: DetailRoute.artist(browseId: related.browseId)) {
                    VStack(spacing: 8) {
                        AsyncImageView(url: related.thumbnailUrl)
                            .frame(width: 120, height: 120)
                            .clipShape(Circle())
                        Text(related.name)
                            .lineLimit(1)
                            .font(.satoshi(.callout))
                    }
                    .frame(width: 120)
                }
                .buttonStyle(.plain)
                .audiaCarouselScrollTransition()
                .onAppear {
                    DetailArtworkPalette.prime(entityKey: "artist_\(related.browseId)", urlString: related.thumbnailUrl)
                }
            }
        }
    }

    /// Shared shell for the artist page's horizontal carousels.
    @ViewBuilder
    private func carouselSection<Content: View>(
        title: String,
        spacing: CGFloat = 12,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title))
                .font(.satoshi(.title2))
                .fontWeight(.bold)
                .padding(.horizontal, DesignTokens.screenHPadding)
                .padding(.top, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: spacing) {
                    content()
                }
                .padding(.horizontal, DesignTokens.screenHPadding)
            }
        }
        .padding(.bottom, 8)
    }

    // MARK: - Actions

    private var isPlayingCurrentArtist: Bool {
        guard let artist = viewModel.artist else { return false }
        let np = NowPlaying.shared
        guard np.isPlaying else { return false }
        if let vid = np.videoId, artist.songs.contains(where: { $0.videoId == vid }) {
            return true
        }
        if !np.artist.isEmpty && np.artist.localizedCaseInsensitiveContains(artist.name) {
            return true
        }
        return false
    }

    private var isCurrentArtistActive: Bool {
        guard let artist = viewModel.artist else { return false }
        let np = NowPlaying.shared
        if let vid = np.videoId, artist.songs.contains(where: { $0.videoId == vid }) {
            return true
        }
        if !np.artist.isEmpty && np.artist.localizedCaseInsensitiveContains(artist.name) {
            return true
        }
        return false
    }

    private func handlePlayAction(_ artist: ArtistDetailInfo) {
        if isCurrentArtistActive {
            PlayerController.shared.togglePlayPause()
        } else {
            playAll(artist)
        }
    }

    private func playAll(_ artist: ArtistDetailInfo) {
        guard !artist.songs.isEmpty else { return }
        PlaybackQueue.play(artist.songs, log: Log.artistDetail, context: "Play artist")
    }

    private func shufflePlay(_ artist: ArtistDetailInfo) {
        PlaybackQueue.playShuffled(artist.songs, log: Log.artistDetail, context: "Shuffle playback")
    }

    private func playSong(_ song: SongItem) {
        guard let artist = viewModel.artist else { return }
        PlaybackQueue.play(song, in: artist.songs, log: Log.artistDetail, context: "Playback")
    }

    private func playVideo(_ video: SongItem) {
        guard let artist = viewModel.artist else { return }
        PlaybackQueue.play(video, in: artist.videos, log: Log.artistDetail, context: "Video playback")
    }

    /// The tile subtitle's first run is the generic "Playlist" type label —
    /// redundant under the Playlists header, so only show a real author.
    private func playlistSubtitle(_ author: String?) -> String? {
        guard let author, !author.isEmpty,
              author.localizedCaseInsensitiveCompare("playlist") != .orderedSame else { return nil }
        return author
    }

    private func toggleSubscribe(_ artist: ArtistDetailInfo) {
        loggedTask(Log.artistDetail, "Subscribe failed") {
            let channelId = artist.browseId
            let entity = ArtistEntity(
                id: artist.browseId,
                name: artist.name,
                thumbnailUrl: artist.thumbnailUrl,
                bookmarkedAt: artist.isSubscribed ? nil : Date(),
                isPodcastChannel: false,
                channelId: channelId
            )
            try await DatabaseService.shared.insertOrReplace(entity)

            if artist.isSubscribed {
                try await SyncBridge.mutations.unsubscribeArtist(channelId: channelId, artistId: artist.browseId)
            } else {
                try await SyncBridge.mutations.subscribeArtist(channelId: channelId, artistId: artist.browseId)
            }

            await MainActor.run {
                if let current = viewModel.artist {
                    viewModel.artist = ArtistDetailInfo(
                        name: current.name,
                        thumbnailUrl: current.thumbnailUrl,
                        subscriberCountText: current.subscriberCountText,
                        descriptionText: current.descriptionText,
                        isSubscribed: !current.isSubscribed,
                        browseId: current.browseId,
                        songs: current.songs,
                        albums: current.albums,
                        singles: current.singles,
                        videos: current.videos,
                        playlists: current.playlists,
                        relatedArtists: current.relatedArtists
                    )
                }
            }
        }
    }
}
