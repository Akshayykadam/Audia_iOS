//
//  AudiaAppIntents.swift
//  Audia
//

import AppIntents
import Foundation

@available(iOS 16.0, macCatalyst 16.0, *)
struct PlayLikedSongsIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Liked Songs"
    static var description = IntentDescription("Shuffle and play your liked songs in Audia.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let entities = (try? await DatabaseService.shared.fetchAllLikedSongs(sort: .recentlyAdded)) ?? []
        guard !entities.isEmpty else {
            return .result(dialog: "You don't have any liked songs in Audia yet.")
        }
        let songs = entities.map { SongItem(entity: $0) }.shuffled()
        NowPlaying.shared.setQueue(songs, startIndex: 0)
        NowPlaying.shared.playCurrentSong(logContext: "siriLikedSongs")
        return .result(dialog: "Playing \(songs.count) liked songs in Audia.")
    }
}

@available(iOS 16.0, macCatalyst 16.0, *)
struct PlayTopSongsIntent: AppIntent {
    static var title: LocalizedStringResource = "Play My Top 50"
    static var description = IntentDescription("Play your most played tracks in Audia.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let entities = (try? await DatabaseService.shared.fetchTopSongs(limit: 50)) ?? []
        guard !entities.isEmpty else {
            return .result(dialog: "Listen to a few songs first to build your Top 50.")
        }
        let songs = entities.map { SongItem(entity: $0) }
        NowPlaying.shared.setQueue(songs, startIndex: 0)
        NowPlaying.shared.playCurrentSong(logContext: "siriTopSongs")
        return .result(dialog: "Playing your Top \(songs.count) on Audia.")
    }
}

@available(iOS 16.0, macCatalyst 16.0, *)
struct ToggleAudiaPlaybackIntent: AppIntent {
    static var title: LocalizedStringResource = "Play or Pause Music"
    static var description = IntentDescription("Toggle music playback in Audia.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PlayerController.shared.togglePlayPause()
        return .result()
    }
}

@available(iOS 16.0, macCatalyst 16.0, *)
struct NextTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Track"
    static var description = IntentDescription("Skip to the next track in Audia.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        NowPlaying.shared.playNext()
        return .result()
    }
}

@available(iOS 16.0, macCatalyst 16.0, *)
struct PreviousTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Previous Track"
    static var description = IntentDescription("Return to the previous track in Audia.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        NowPlaying.shared.playPrevious()
        return .result()
    }
}

@available(iOS 16.0, macCatalyst 16.0, *)
struct AudiaAppShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayLikedSongsIntent(),
            phrases: [
                "Play my liked songs in \(.applicationName)",
                "Play liked songs on \(.applicationName)"
            ],
            shortTitle: "Play Liked Songs",
            systemImageName: "heart.fill"
        )
        AppShortcut(
            intent: PlayTopSongsIntent(),
            phrases: [
                "Play my top 50 in \(.applicationName)",
                "Play my top songs on \(.applicationName)"
            ],
            shortTitle: "Play Top 50",
            systemImageName: "chart.line.uptrend.xyaxis"
        )
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: [
                "Next song on \(.applicationName)",
                "Skip track in \(.applicationName)"
            ],
            shortTitle: "Next Track",
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: [
                "Previous song on \(.applicationName)"
            ],
            shortTitle: "Previous Track",
            systemImageName: "backward.fill"
        )
    }
}
