//
// ExploreViewModel.swift
// Audia
//

import Foundation

/// Shared loader and helpers for Moods & Genres detail pages.
@MainActor
enum ExploreViewModel {

    static func extractSongs(from items: [YTItem]) -> [SongItem] {
        items.compactMap { item in
            switch item {
            case .song(let s): return s
            case .episode(let e): return e.toSongItem()
            default: return nil
            }
        }
    }

    /// Full category page (songs, playlists, videos, albums shelves).
    static func loadMoodDetail(_ mood: MoodItem) async -> [ExploreSection] {
        Log.explore.debug("Explore mood '\(mood.title)' fetch params=\(mood.params ?? "none")")
        do {
            let json = try await InnerTubeClient.audiaShared.browse(
                browseId: HomePageParser.moodsCategoryBrowseId,
                params: mood.params
            )
            let sections = HomePageParser.parseExploreSections(from: json)
            Log.explore.debug(
                "Explore mood '\(mood.title)': " +
                sections.map { "\($0.title)(\($0.kind)):\($0.items.count)" }.joined(separator: ", ")
            )
            return sections
        } catch {
            Log.explore.error("Explore mood '\(mood.title)' failed: \(error)")
            return []
        }
    }
}
