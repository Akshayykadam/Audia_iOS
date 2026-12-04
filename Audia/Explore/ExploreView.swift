//
// ExploreView.swift
// Audia
//

import SwiftUI

// MARK: - Shared section list

/// Renders mood category sections (song grids, card carousels, mood grids).
struct ExploreSectionsList: View {
    @Environment(SettingsStore.self) private var settings
    var sections: [ExploreSection]
    var pendingRoute: Binding<DetailRoute?>

    private var visibleSections: [ExploreSection] {
        var result = sections

        if settings.audioOnlyMode {
            result = result
                .filter { !$0.title.localizedCaseInsensitiveContains("video") }
                .map { section in
                    var copy = section
                    copy.items = section.items.filter { !$0.isMusicVideo }
                    return copy
                }
        }

        if settings.hideExplicit {
            result = result.map { section in
                var copy = section
                copy.items = section.items.filter { item in
                    switch item {
                    case .song(let s) where s.isExplicit: return false
                    case .album(let a) where a.isExplicit: return false
                    default: return true
                    }
                }
                return copy
            }
        }

        return result
            .filter { !$0.items.isEmpty || !$0.moods.isEmpty }
            .filter {
                let t = $0.title.lowercased()
                return !t.contains("song mix") && !t.contains("song mixes") && !t.contains("mixed for you")
            }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(visibleSections) { section in
                switch section.kind {
                case .rows:
                    songGrid(section)
                case .cards:
                    cardsCarousel(section)
                case .moods:
                    moodsGrid(section)
                }
            }
        }
    }

    // MARK: - Rows

    /// Song rows in a 4-row grid scrolling horizontally.
    private func songGrid(_ section: ExploreSection) -> some View {
        HorizontalSection(title: section.title) {
            LazyHGrid(
                rows: Array(repeating: GridItem(.fixed(60), spacing: 0), count: 4),
                spacing: 12
            ) {
                ForEach(section.items, id: \.id) { item in
                    YouTubeListItemView(item: item, onTap: {
                        openItem(item)
                    }, onNavigate: { pendingRoute.wrappedValue = $0 })
                    .frame(width: 320, alignment: .leading)
                }
            }
            .padding(.horizontal, -DesignTokens.screenHPadding)
        }
    }

    // MARK: - Cards carousel

    private func cardsCarousel(_ section: ExploreSection) -> some View {
        HorizontalSection(title: section.title) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(section.items, id: \.id) { item in
                    YouTubeGridItemView(item: item, onTap: {
                        openItem(item)
                    })
                }
            }
        }
    }

    // MARK: - Moods grid

    private func moodsGrid(_ section: ExploreSection) -> some View {
        HorizontalSection(title: section.title) {
            LazyHGrid(
                rows: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(section.moods) { mood in
                    Button {
                        AppRouter.shared.open(.mood(mood))
                    } label: {
                        MoodCardView(mood: mood)
                    }
                    .buttonStyle(SpringPressButtonStyle())
                }
            }
        }
    }

    // MARK: - Navigation & playback

    private func openItem(_ item: YTItem) {
        YTItemRouter.route(
            item,
            playSong: { PlaybackQueue.playSingleWithRadio($0, log: Log.explore) },
            appendRoute: { AppRouter.shared.open($0) }
        )
    }
}

// MARK: - Floating Liquid Glass Header

private struct MoodFloatingHeader: View {
    @Environment(\.dismiss) private var dismiss
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.light()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: 17, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .accessibilityLabel("Back")

            Text(LocalizedStringKey(title))
                .font(.satoshi(size: 18, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .audiaGlassCapsule(isInteractive: false)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: AudiaTheme.background, location: 0.0),
                    .init(color: AudiaTheme.background.opacity(0.92), location: 0.48),
                    .init(color: AudiaTheme.background.opacity(0.55), location: 0.78),
                    .init(color: AudiaTheme.background.opacity(0), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 135)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - All Moods & Genres

/// Full-screen searchable 2-column grid of all moods & genres.
struct AllMoodsView: View {
    let moods: [MoodItem]

    @State private var query = ""
    @State private var thumbnails: [String: String] = SearchViewModel.sharedMoodThumbnails

    private var filteredMoods: [MoodItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return moods }
        return moods.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(filteredMoods) { mood in
                        Button {
                            AppRouter.shared.open(.mood(mood))
                        } label: {
                            MoodCardView(mood: mood, thumbnailUrl: thumbnails[mood.id])
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SpringPressButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .appBottomClearance()
            }
            .contentMargins(.top, 62, for: .scrollContent)
            .scrollIndicators(.automatic)
            .miniPlayerTracksScroll()
            .task {
                let missing = moods.filter { thumbnails[$0.id] == nil }
                guard !missing.isEmpty else { return }
                var loaded: [String: String] = [:]
                await withTaskGroup(of: (String, String?).self) { group in
                    for mood in missing {
                        group.addTask {
                            let url = await SearchViewModel.fetchWikimediaThumbnail(for: mood.title)
                            return (mood.id, url)
                        }
                    }
                    for await (id, url) in group {
                        if let url {
                            loaded[id] = url
                        }
                        if loaded.count % 10 == 0 {
                            SearchViewModel.saveThumbnailsToCache(loaded)
                            thumbnails = SearchViewModel.sharedMoodThumbnails
                        }
                    }
                }
                if !loaded.isEmpty {
                    SearchViewModel.saveThumbnailsToCache(loaded)
                    thumbnails = SearchViewModel.sharedMoodThumbnails
                }
            }

            MoodFloatingHeader(title: "Moods & Genres")
        }
        .toolbar(.hidden, for: .navigationBar)
        .audiaScreenBackground()
    }
}

// MARK: - Mood detail

/// Full mood/genre category page: quick-play radio bar, songs grid, playlists, videos, albums.
struct MoodDetailView: View {
    let mood: MoodItem

    @Environment(SettingsStore.self) private var settings
    @State private var sections: [ExploreSection]?
    @State private var pendingRoute: DetailRoute?

    private var moodSongs: [SongItem] {
        guard let sections else { return [] }
        return sections.flatMap { ExploreViewModel.extractSongs(from: $0.items) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if let sections {
                    if sections.isEmpty {
                        ContentUnavailableView(
                            "Nothing here",
                            systemImage: "square.grid.2x2",
                            description: Text("Nothing found for \(mood.title).")
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                if !moodSongs.isEmpty {
                                    moodPlayBar
                                }

                                ExploreSectionsList(
                                    sections: sections,
                                    pendingRoute: $pendingRoute
                                )
                            }
                            .appBottomClearance()
                        }
                        .contentMargins(.top, 62, for: .scrollContent)
                        .scrollIndicators(.automatic)
                        .miniPlayerTracksScroll()
                        .task(id: sections.count) {
                            let urls = sections
                                .flatMap(\.items)
                                .compactMap(\.thumbnailUrl)
                                .compactMap(URL.init)
                            await ImagePreloader.shared.preload(urls)
                        }
                    }
                } else {
                    MoodDetailSkeletonView()
                }
            }

            MoodFloatingHeader(title: mood.title)
        }
        .toolbar(.hidden, for: .navigationBar)
        .audiaScreenBackground()
        .onChange(of: pendingRoute) { _, route in
            if let route {
                AppRouter.shared.open(route)
                pendingRoute = nil
            }
        }
        .task {
            sections = await ExploreViewModel.loadMoodDetail(mood)
        }
    }

    private var moodPlayBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.light()
                if let first = moodSongs.randomElement() {
                    PlaybackQueue.startRadio(for: first)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 14, weight: .bold))
                    Text("Play \(mood.title) Radio")
                        .font(.satoshi(size: 14.5, weight: .bold))
                }
                .foregroundStyle(AudiaTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(AudiaTheme.surfaceVariant, in: Capsule())
            }
            .buttonStyle(SpringPressButtonStyle())

            Button {
                Haptics.light()
                PlaybackQueue.playShuffled(moodSongs, log: Log.explore, context: "Shuffle \(mood.title)")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 14, weight: .bold))
                    Text("Shuffle")
                        .font(.satoshi(size: 14.5, weight: .semibold))
                }
                .foregroundStyle(AudiaTheme.textPrimary)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(AudiaTheme.surfaceVariant, in: Capsule())
            }
            .buttonStyle(SpringPressButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }
}

// MARK: - Mood detail skeleton

/// Loading placeholder mirroring the mood page layout: a vertical song
/// list followed by large playlist cards.
private struct MoodDetailSkeletonView: View {
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                Color.clear.frame(height: 62)
                VStack(alignment: .leading, spacing: 0) {
                    ShimmerSectionTitle(width: 80)
                    VStack(spacing: 0) {
                        ForEach(0..<5, id: \.self) { _ in
                            HStack(spacing: 12) {
                                ShimmerRow(titleWidth: 190, subtitleWidth: 130)
                                ShimmerBlock(width: 90, height: 20, radius: 4)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                        }
                    }
                }
                skeletonCardsSection(titleWidth: 200)
                skeletonCardsSection(titleWidth: 220)
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func skeletonCardsSection(titleWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ShimmerSectionTitle(width: titleWidth)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<4, id: \.self) { _ in
                        ShimmerCard(showsSubtitle: false)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
        }
    }
}
