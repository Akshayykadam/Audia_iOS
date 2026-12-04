//
//  RadioView.swift
//  Audia
//
//  Personalized Radio stations & style-driven mixes.
//

import SwiftUI

struct RadioView: View {
    @Environment(SettingsStore.self) private var settings
    @ObservedObject private var router = AppRouter.shared

    @State private var selectedStyle: RadioStyle = .similar
    @State private var seedSongs: [SongItem] = []
    @State private var topArtists: [ArtistEntity] = []
    @State private var stationThumbnails: [String: String] = SearchViewModel.sharedMoodThumbnails
    @State private var isLoading = true
    @State private var pendingRoute: DetailRoute?

    private struct StationCard: Identifiable {
        let id: String
        let title: String
        let imageQuery: String
        let icon: String
        let colors: [Color]
        let style: RadioStyle
    }

    private let stations: [StationCard] = [
        StationCard(
            id: "radio_my_mix",
            title: "My Mix",
            imageQuery: "concert crowd lights",
            icon: "dot.radiowaves.left.and.right",
            colors: [Color(red: 0.94, green: 0.30, blue: 0.42), Color(red: 0.72, green: 0.16, blue: 0.34)],
            style: .variety
        ),
        StationCard(
            id: "radio_discovery",
            title: "Discovery",
            imageQuery: "night sky stars",
            icon: "sparkles",
            colors: [Color(red: 0.22, green: 0.56, blue: 0.94), Color(red: 0.14, green: 0.34, blue: 0.76)],
            style: .deepCuts
        ),
        StationCard(
            id: "radio_favorites",
            title: "Favorites Radio",
            imageQuery: "red rose",
            icon: "heart.fill",
            colors: [Color(red: 0.64, green: 0.28, blue: 0.92), Color(red: 0.44, green: 0.18, blue: 0.72)],
            style: .similar
        ),
        StationCard(
            id: "radio_surprise",
            title: "Surprise Me",
            imageQuery: "neon arcade",
            icon: "shuffle",
            colors: [Color(red: 0.16, green: 0.74, blue: 0.62), Color(red: 0.10, green: 0.52, blue: 0.48)],
            style: .variety
        )
    ]

    var body: some View {
        NavigationStack(path: $router.podcastsPath) {
            ZStack(alignment: .top) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        Color.clear.frame(height: 62)

                        stationsGrid

                        stylePickerSection

                        if !seedSongs.isEmpty {
                            songStationsSection
                        } else if !isLoading {
                            emptySeedView
                        }

                        if !topArtists.isEmpty {
                            artistStationsSection
                        }
                    }
                    .appBottomClearance(isRootTab: true)
                }
                .scrollIndicators(.automatic)
                .miniPlayerTracksScroll()
                .refreshable { await loadData() }

                TabHeaderView(
                    title: "Radio",
                    onAccount: { router.podcastsPath.append(DetailRoute.settings) }
                )
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .audiaScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .detailRouteDestinations()
            .onChange(of: pendingRoute) { _, route in
                if let route {
                    router.podcastsPath.append(route)
                    pendingRoute = nil
                }
            }
            .task {
                selectedStyle = settings.lastRadioStyle
                await loadData()
            }
        }
    }

    // MARK: - Stations Grid

    private var stationsGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(stations) { station in
                Button {
                    Haptics.light()
                    startStation(station)
                } label: {
                    Color.clear
                        .frame(height: 104)
                        .background(
                            LinearGradient(
                                colors: station.colors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            if let thumbnailUrl = stationThumbnails[station.id] {
                                AsyncImageView(url: thumbnailUrl)
                                    .scaledToFill()
                                    .opacity(0.55)
                                    .allowsHitTesting(false)
                            } else {
                                Image(systemName: station.icon)
                                    .font(.system(size: 46, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.20))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                    .padding(.top, 10)
                                    .padding(.trailing, 12)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.52)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 62)
                            .allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottomLeading) {
                            Text(station.title)
                                .font(.satoshi(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 10)
                                .allowsHitTesting(false)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                }
                .buttonStyle(SpringPressButtonStyle())
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Style Selector

    private var stylePickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mix Style")
                    .font(.satoshi(size: 18.5, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)

                Spacer()

                Text(LocalizedStringKey(selectedStyle.description))
                    .font(.satoshi(size: 12.5, weight: .medium))
                    .foregroundStyle(AudiaTheme.textSecondary)
                    .lineLimit(1)
            }

            Picker("Mix Style", selection: $selectedStyle) {
                ForEach(RadioStyle.allCases) { style in
                    Text(LocalizedStringKey(style.displayName)).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: selectedStyle) { _, newValue in
                Haptics.selection()
                settings.lastRadioStyle = newValue
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Song Seed Stations

    private var songStationsSection: some View {
        HorizontalSection(title: "Start Radio From") {
            LazyHGrid(
                rows: Array(repeating: GridItem(.fixed(60), spacing: 0), count: 4),
                spacing: 12
            ) {
                ForEach(seedSongs, id: \.videoId) { song in
                    YouTubeListItemView(
                        item: .song(song),
                        onTap: {
                            Haptics.playTrack()
                            startRadio(for: song, style: selectedStyle)
                        },
                        onNavigate: { pendingRoute = $0 }
                    )
                    .frame(width: 310, alignment: .leading)
                }
            }
            .padding(.horizontal, -DesignTokens.screenHPadding)
        }
    }

    // MARK: - Artist Stations

    private var artistStationsSection: some View {
        HorizontalSection(title: "Your Artists") {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(topArtists, id: \.id) { artist in
                    Button {
                        router.podcastsPath.append(.artist(browseId: artist.id))
                    } label: {
                        VStack(spacing: 8) {
                            AsyncImageView(url: artist.thumbnailUrl)
                                .frame(width: 100, height: 100)
                                .clipShape(Circle())
                            Text(artist.name)
                                .font(.satoshi(size: 13.5, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textPrimary)
                                .lineLimit(1)
                                .frame(width: 100)
                        }
                    }
                    .buttonStyle(SpringPressButtonStyle())
                }
            }
        }
    }

    private var emptySeedView: some View {
        ContentUnavailableView(
            "No Radio Seeds Yet",
            systemImage: "dot.radiowaves.left.and.right",
            description: Text("Play or like a few songs to build personalized radio stations.")
        )
        .padding(.vertical, 24)
    }

    // MARK: - Actions & Data

    private func loadData() async {
        isLoading = true
        defer { isLoading = false }

        async let likedTask = try? DatabaseService.shared.fetchAllLikedSongs(sort: .mostPlayed)
        async let topTask = try? DatabaseService.shared.fetchTopSongs(limit: 20)
        async let recentTask = try? DatabaseService.shared.fetchRecentSongs(days: 30, limit: 16)
        async let artistsTask = try? DatabaseService.shared.fetchArtists(limit: 12)

        let liked = (await likedTask) ?? []
        let top = (await topTask) ?? []
        let recent = (await recentTask) ?? []
        topArtists = (await artistsTask) ?? []

        var seen = Set<String>()
        var combined: [SongItem] = []
        for entity in liked + top + recent {
            if seen.insert(entity.id).inserted {
                combined.append(SongItem(entity: entity))
            }
            if combined.count >= 20 { break }
        }
        seedSongs = combined

        let missing = stations.filter { stationThumbnails[$0.id] == nil }
        if !missing.isEmpty {
            var loaded: [String: String] = [:]
            await withTaskGroup(of: (String, String?).self) { group in
                for station in missing {
                    group.addTask {
                        let url = await SearchViewModel.fetchWikimediaThumbnail(for: station.imageQuery)
                        return (station.id, url)
                    }
                }
                for await (id, url) in group {
                    if let url { loaded[id] = url }
                }
            }
            if !loaded.isEmpty {
                SearchViewModel.saveThumbnailsToCache(loaded)
                stationThumbnails = SearchViewModel.sharedMoodThumbnails
            }
        }
    }

    private func startStation(_ station: StationCard) {
        if let seed = seedSongs.randomElement() {
            startRadio(for: seed, style: station.style)
            return
        }
        Task {
            let region = settings.contentCountry
            if let playlistId = try? await RegionalCharts.trendingPlaylistId(country: region, using: InnerTubeClient.audiaShared),
               let (_, rows) = try? await SyncBridge.playlistDetail.fetchPlaylistRows(playlistId: playlistId) {
                let songs = rows.compactMap { item -> SongItem? in
                    guard let renderer = item["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }
                    return SongItem.from(renderer)
                }
                if let pick = songs.randomElement() {
                    startRadio(for: pick, style: station.style)
                }
            }
        }
    }

    private func startRadio(for song: SongItem, style: RadioStyle) {
        let options = RadioOptions(
            style: style,
            limit: settings.lastRadioLimit,
            allowExplicit: !settings.hideExplicit && settings.lastRadioAllowExplicit
        )
        PlaybackQueue.startRadio(for: song, options: options)
    }
}
