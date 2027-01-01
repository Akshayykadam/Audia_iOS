//
//  DetailRoute.swift
//  Audia
//

import Foundation
import SwiftUI

/// Route destinations for detail view navigation.
/// Used with NavigationStack + NavigationPath to push detail screens.
enum DetailRoute: Hashable, Identifiable, Codable {
    var id: String {
        switch self {
        case .album(let browseId): return "album_\(browseId)"
        case .artist(let browseId): return "artist_\(browseId)"
        case .playlist(let playlistId): return "playlist_\(playlistId)"
        case .podcast(let browseId): return "podcast_\(browseId)"
        case .podcastLibrary: return "podcast_library"
        case .autoPlaylist(let route): return "autoPlaylist_\(String(describing: route))"
        case .history: return "history"
        case .recap: return "recap"
        case .settings: return "settings"
        case .equalizer: return "equalizer"
        case .downloads: return "downloads"
        case .search: return "search"
        case .mood(let mood): return "mood_\(mood.id)"
        case .allMoods: return "all_moods"
        }
    }

    case album(browseId: String)
    case artist(browseId: String)
    case playlist(playlistId: String)
    case podcast(browseId: String)
    case podcastLibrary
    case autoPlaylist(AutoPlaylistRoute)
    case history
    case recap
    case settings
    case equalizer
    case downloads
    case search
    case mood(MoodItem)
    case allMoods([MoodItem])
}

/// Shared view resolving a `DetailRoute` to its target destination view.
struct DetailRouteDestinationView: View {
    let route: DetailRoute

    var body: some View {
        switch route {
        case .album(let browseId):
            AlbumDetailView(browseId: browseId)
        case .artist(let browseId):
            ArtistDetailView(browseId: browseId)
        case .playlist(let playlistId):
            PlaylistDetailView(playlistId: playlistId)
        case .podcast(let browseId):
            PodcastDetailView(browseId: browseId)
        case .podcastLibrary:
            PodcastLibraryView()
        case .autoPlaylist(let autoRoute):
            PlaylistDetailView(autoPlaylistRoute: autoRoute)
        case .history:
            HistoryScreenView()
        case .recap:
            ListeningRecapView()
        case .settings:
            SettingsView()
        case .equalizer:
            EqualizerView()
        case .downloads:
            DownloadsView()
        case .search:
            SearchView(isPushed: true)
        case .mood(let mood):
            MoodDetailView(mood: mood)
        case .allMoods(let moods):
            AllMoodsView(moods: moods)
        }
    }
}

enum AutoPlaylistRoute: Hashable, Codable {
    case likedSongs
    case topSongs(limit: Int)
}

/// Dispatches a tapped `YTItem` to playback or a pushed detail route.
/// Collapses the per-tab `handleItemTap`/`openItem` switches (Home/Search/Explore).
enum YTItemRouter {
    static func route(
        _ item: YTItem,
        playSong: (SongItem) -> Void,
        appendRoute: (DetailRoute) -> Void
    ) {
        switch item {
        case .song(let s):
            playSong(s)
        case .episode(let e):
            playSong(e.toSongItem())
        case .album(let a):
            if let pal = DetailArtworkPalette.prime(entityKey: "album_\(a.browseId)", urlString: a.thumbnailUrl) {
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
            }
            appendRoute(.album(browseId: a.browseId))
        case .artist(let a):
            if let pal = DetailArtworkPalette.prime(entityKey: "artist_\(a.browseId)", urlString: a.thumbnailUrl) {
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
            }
            appendRoute(.artist(browseId: a.browseId))
        case .playlist(let p):
            if let pal = DetailArtworkPalette.prime(entityKey: "playlist_\(p.id)", urlString: p.thumbnailUrl) {
                AppRouter.shared.activeDetailColorScheme = pal.preferredColorScheme
            }
            appendRoute(.playlist(playlistId: p.id))
        case .podcast(let p):
            appendRoute(.podcast(browseId: p.browseId))
        }
    }
}

enum TopPeriod: String, CaseIterable, Hashable, Identifiable {
    case allTime = "All Time"
    case year = "Past Year"
    case month = "Past Month"
    case day = "Past 24 Hours"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var dateFrom: Date {
        let now = Date()
        switch self {
        case .allTime: return Date.distantPast
        case .year: return Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
        case .month: return Calendar.current.date(byAdding: .month, value: -1, to: now) ?? now
        case .day: return Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
        }
    }
}
