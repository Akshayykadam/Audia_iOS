//
//  SearchView.swift
//  Audia
//

import SwiftUI

struct SearchView: View {
    var isPushed: Bool = false

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var viewModel = SearchViewModel()
    @ObservedObject private var router = AppRouter.shared
    @FocusState private var fieldFocused: Bool

    @State private var pendingRoute: DetailRoute?
    @State private var showImportDialog = false
    @State private var importLink = ""
    @State private var showAllRecentSearches = false

    var body: some View {
        if isPushed {
            searchBody
        } else {
            NavigationStack(path: $router.searchPath) {
                searchBody
                    .detailRouteDestinations()
            }
        }
    }

    private var searchBody: some View {
        ZStack(alignment: .top) {
            content
                .audiaScrollContentTopMargin(PlaylistLinkParser.parse(viewModel.fieldText) != nil ? 124 : 62)

            VStack(spacing: 0) {
                searchTopBar

                if let linkType = PlaylistLinkParser.parse(viewModel.fieldText) {
                    importBanner(for: linkType)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .toolbar(.hidden, for: .navigationBar)
        .overlay {
            if showImportDialog {
                CreatePlaylistDialog(
                    isPresented: $showImportDialog,
                    prefilledLink: importLink,
                    initialTab: .importLink,
                    onCreated: { }
                )
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showImportDialog)
        .audiaScreenBackground()
        .onChange(of: pendingRoute) { route in
            if let route {
                if isPushed {
                    router.open(route)
                } else {
                    router.searchPath.append(route)
                }
                pendingRoute = nil
            }
        }
        .onAppear {
            viewModel.loadSearchHistory()
            viewModel.loadIdleContent()
            if isPushed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    fieldFocused = true
                }
            }
        }
        .onChange(of: router.selectedTabIndex) { _ in
            if !isPushed {
                focusIfSearchTab()
            }
        }
        .task(id: viewModel.results.count) {
            let urls = viewModel.results
                .flatMap(\.items)
                .compactMap(\.thumbnailUrl)
                .compactMap(URL.init)
            await ImagePreloader.shared.preload(urls)
        }
    }

    // MARK: - Top bar

    /// Search field + sort menu pinned above the filter chips.
    private var searchTopBar: some View {
        HStack(spacing: 10) {
            if !PlatformCapabilities.usesDesktopLayout || isPushed {
            Button {
                Haptics.light()
                fieldFocused = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                if isPushed {
                    dismiss()
                } else if !router.searchPath.isEmpty {
                    router.searchPath.removeLast()
                } else if !viewModel.fieldText.isEmpty {
                    viewModel.fieldText = ""
                } else {
                    router.selectedTabIndex = 0
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 30 : 40, height: PlatformCapabilities.usesDesktopLayout ? 30 : 40)
                    .contentShape(Circle())
                    .audiaGlassCircle()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .accessibilityLabel("Back")
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(AudiaTheme.textPrimary)
                TextField(
                    "",
                    text: $viewModel.fieldText,
                    prompt: Text("Search Music").foregroundColor(AudiaTheme.textPrimary)
                )
                    .focused($fieldFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .onSubmit { submit(nil) }
                if !viewModel.fieldText.isEmpty {
                    Button {
                        viewModel.fieldText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: PlatformCapabilities.usesDesktopLayout ? 15 : 17, weight: .medium))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: PlatformCapabilities.usesDesktopLayout ? 36 : 40)
            .audiaGlassCapsule(isInteractive: false)
        }
        .padding(.horizontal, DesignTokens.screenHPadding)
        .padding(.vertical, 8)
        .background(alignment: .top) {
            AudiaTopFadeScrim()
        }
    }

    // MARK: - Import Link Banner

    private func importBanner(for linkType: PlaylistLinkType) -> some View {
        Button {
            importLink = viewModel.fieldText
            fieldFocused = false
            showImportDialog = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: linkType.systemIcon)
                    .font(.satoshi(size: 18, weight: .semibold))
                    .foregroundColor(linkType.serviceName == "Spotify" ? .green : .red)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Import \(linkType.serviceName) Playlist")
                        .font(.satoshi(.subheadline, weight: .bold))
                        .foregroundColor(AudiaTheme.textPrimary)
                    Text("Tap to preview and add to your library")
                        .font(.satoshi(.caption))
                        .foregroundColor(AudiaTheme.textSecondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.satoshi(size: 14, weight: .semibold))
                    .foregroundColor(AudiaTheme.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AudiaTheme.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(settings.accentColor.opacity(0.6), lineWidth: 1)
            )
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
    }

    /// Dismisses keyboard focus when leaving the Search tab.
    private func focusIfSearchTab() {
        if AppRouter.shared.selectedTabIndex != 1 && fieldFocused {
            fieldFocused = false
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .idle:
            idleBrowseView
        case .suggestions:
            suggestionsView
        case .loading:
            loadingView
        case .results:
            searchResultsList
        case .noResults:
            noResultsView
        case .failed:
            errorView(viewModel.error)
        }
    }

    private var loadingView: some View {
        VStack {
            Spacer()
            ShimmerLoadingView()
            Spacer()
        }
    }

    // MARK: - Submission

    private func submit(_ text: String? = nil) {
        if let text {
            viewModel.fieldText = text
        }
        fieldFocused = false
        viewModel.submit()
    }

    // MARK: - Suggestions View

    private var suggestionsView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // 1. Direct Entity Suggestions (e.g. Artist avatar or Top Song match)
                if !viewModel.entitySuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(viewModel.entitySuggestions.prefix(3), id: \.id) { item in
                            YouTubeListItemView(item: item, onTap: {
                                fieldFocused = false
                                viewModel.recordHistory(item.title)
                                handleItemTap(item)
                            }, onNavigate: { route in
                                fieldFocused = false
                                viewModel.recordHistory(item.title)
                                pendingRoute = route
                            })
                        }
                    }
                    .padding(.top, 4)

                    Divider()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }

                // 2. Matching Local Search History
                ForEach(viewModel.matchingHistory, id: \.query) { entry in
                    suggestionRow(
                        icon: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                        iconColor: settings.accentColor,
                        text: entry.query,
                        onSelect: {
                            submit(entry.query)
                        },
                        onFill: {
                            viewModel.fieldText = entry.query
                        }
                    )
                }

                // 3. Remote Query Suggestions
                ForEach(viewModel.querySuggestions, id: \.self) { suggestion in
                    suggestionRow(
                        icon: "magnifyingglass",
                        iconColor: AudiaTheme.textSecondary,
                        text: suggestion,
                        onSelect: {
                            submit(suggestion)
                        },
                        onFill: {
                            viewModel.fieldText = suggestion
                        }
                    )
                }

                // Subtle loading spinner when awaiting first suggestions
                if viewModel.isLoadingSuggestions && viewModel.entitySuggestions.isEmpty && viewModel.querySuggestions.isEmpty && viewModel.matchingHistory.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(AudiaTheme.textSecondary)
                            .padding(.top, 40)
                        Spacer()
                    }
                }
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollIndicators(.automatic)
        .scrollDismissesKeyboard(.immediately)
        .miniPlayerTracksScroll()
    }

    private func suggestionRow(
        icon: String,
        iconColor: Color,
        text: String,
        onSelect: @escaping () -> Void,
        onFill: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.satoshi(size: 15))
                    .foregroundStyle(iconColor)
                    .frame(width: 24, height: 24)

                Button(action: onSelect) {
                    Text(text)
                        .font(.satoshi(.body))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Button(action: onFill) {
                    Image(systemName: "arrow.up.backward")
                        .font(.satoshi(size: 14, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Insert query")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())

            Divider()
                .padding(.leading, 52)
        }
    }

    private var idleBrowseView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if !viewModel.searchHistory.isEmpty {
                    recentSearchChipsSection
                }

                if !viewModel.moods.isEmpty {
                    moodsBrowseSection
                } else if viewModel.isLoadingIdleBrowse {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(AudiaTheme.textSecondary)
                            .padding(.vertical, 24)
                        Spacer()
                    }
                }
            }
            .padding(.top, 4)
            .appBottomClearance(isRootTab: !isPushed)
        }
        .scrollIndicators(.automatic)
        .scrollDismissesKeyboard(.immediately)
        .miniPlayerTracksScroll()
    }

    private var recentSearchChipsSection: some View {
        let visibleHistory = showAllRecentSearches
            ? viewModel.searchHistory
            : Array(viewModel.searchHistory.prefix(3))

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text("Recently searched")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 14 : 18, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)

                Spacer()

                if viewModel.searchHistory.count > 3 {
                    Button(showAllRecentSearches ? "Show Less" : "See All") {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            showAllRecentSearches.toggle()
                        }
                    }
                    .font(.satoshi(size: 14, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textSecondary)
                }

                Button("Clear") {
                    viewModel.clearSearchHistory()
                }
                .font(.satoshi(size: 14, weight: .semibold))
                .foregroundStyle(settings.accentColor)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)

            VStack(spacing: 0) {
                ForEach(visibleHistory, id: \.query) { entry in
                    Button {
                        Haptics.selection()
                        submit(entry.query)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(settings.accentColor)
                            Text(entry.query)
                                .font(.satoshi(.body))
                                .foregroundStyle(AudiaTheme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "arrow.up.backward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textSecondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            viewModel.deleteSearchHistoryEntry(entry)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }

                    if entry.query != visibleHistory.last?.query {
                        Divider()
                            .padding(.leading, 44)
                    }
                }
            }
        }
    }

    private var moodsBrowseSection: some View {
        let columns = DesktopLayout.moodColumns
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text("Browse Moods & Genres")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 16 : 18.5, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)

                Spacer()

                if viewModel.moods.count > 12 {
                    Button {
                        Haptics.light()
                        AppRouter.shared.open(.allMoods(viewModel.moods))
                    } label: {
                        Text("See All")
                            .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 12 : 13.5, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(AudiaTheme.surfaceVariant, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))
                }
            }
            .padding(.horizontal, 16)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(viewModel.moods.prefix(12)) { mood in
                    Button {
                        AppRouter.shared.open(.mood(mood))
                    } label: {
                        MoodCardView(mood: mood, thumbnailUrl: viewModel.moodThumbnails[mood.id])
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SpringPressButtonStyle())
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var searchResultsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(viewModel.filteredResults) { section in
                    sectionHeader(section.title)

                    switch section.title {
                    case "Artists":
                        artistCarousel(items: section.items)
                    case "Albums":
                        albumCarousel(items: section.items)
                    default:
                        ForEach(section.items, id: \.id) { item in
                            YouTubeListItemView(item: item, onTap: {
                                handleItemTap(item)
                            }, onNavigate: { pendingRoute = $0 })
                        }
                    }
                }
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollIndicators(.automatic)
        .scrollDismissesKeyboard(.immediately)
        .miniPlayerTracksScroll()
    }

    /// Section title with chevron — taps drill into (or clear) the filter.
    private func sectionHeader(_ title: String) -> some View {
        Button {
            if viewModel.selectedSectionFilter == title {
                viewModel.selectedSectionFilter = nil
            } else {
                viewModel.selectedSectionFilter = title
                viewModel.isShowingLibrary = false
            }
        } label: {
            HStack(spacing: 4) {
                Text(LocalizedStringKey(title))
                    .font(.satoshi(.headline))
                    .fontWeight(.bold)
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.satoshi(.subheadline))
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    /// Artist-first hero: big circular artwork + name, then top songs.
    private func artistHeroCard(_ artist: ArtistItem, songs: [SongItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                router.searchPath.append(DetailRoute.artist(browseId: artist.browseId))
            } label: {
                HStack(spacing: 12) {
                    AsyncImageView(url: artist.thumbnailUrl)
                        .frame(width: 56, height: 56)
                        .clipShape(Circle())
                    Text(artist.name)
                        .font(.satoshi(.title3))
                        .fontWeight(.bold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text("•••")
                        .font(.satoshi(.body, weight: .black))
                        .foregroundStyle(settings.accentColor)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            ForEach(songs, id: \.videoId) { song in
                let item = YTItem.song(song)
                YouTubeListItemView(item: item, onTap: {
                    handleItemTap(item)
                }, onNavigate: { pendingRoute = $0 })
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(AudiaTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(AudiaTheme.surfaceBorder, lineWidth: 1)
        )
    }

    private func artistCarousel(items: [YTItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(items, id: \.id) { item in
                    if case .artist(let artist) = item {
                        Button {
                            router.searchPath.append(DetailRoute.artist(browseId: artist.browseId))
                        } label: {
                            VStack(spacing: 8) {
                                AsyncImageView(url: artist.thumbnailUrl)
                                    .frame(width: 110, height: 110)
                                    .clipShape(Circle())
                                Text(artist.name)
                                    .font(.satoshi(.subheadline))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 110)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private func albumCarousel(items: [YTItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items, id: \.id) { item in
                    if case .album(let album) = item {
                        Button {
                            router.searchPath.append(DetailRoute.album(browseId: album.browseId))
                        } label: {
                            MediaGridCell(
                                thumbnailUrl: album.thumbnailUrl,
                                title: album.title,
                                subtitle: album.artists.map(\.name).joined(separator: ", "),
                                size: 140
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private var noResultsView: some View {
        AudiaUnavailableView(
            "No Results",
            systemImage: "magnifyingglass",
            description: Text("No results found for \"\(viewModel.submittedQuery)\"")
        )
    }

    private var noRecentSearchesView: some View {
        AudiaUnavailableView(
            "No Recent Searches",
            systemImage: "magnifyingglass",
            description: Text("Your recent searches will appear here.")
        )
    }

    private func errorView(_ error: Error?) -> some View {
        AudiaUnavailableView(
            "Search failed",
            systemImage: "exclamationmark.triangle",
            description: Text(error?.localizedDescription ?? "Something went wrong.")
        )
    }

    private func handleItemTap(_ item: YTItem) {
        YTItemRouter.route(
            item,
            playSong: { PlaybackQueue.playSingleWithRadio($0, log: Log.searchView) },
            appendRoute: { router.searchPath.append($0) }
        )
    }
}
