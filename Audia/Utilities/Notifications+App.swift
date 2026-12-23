//
//  Notifications+App.swift
//  Audia
//

import Foundation

extension Notification.Name {
    // durationDidUpdate comes from SwiftyTube's DurationCache.
    static let personalizationDataUpdated = Notification.Name("personalizationDataUpdated")
    static let nowPlayingDidChange = Notification.Name("nowPlayingDidChange")
    static let libraryPlaylistsUpdated = Notification.Name("libraryPlaylistsUpdated")
    static let podcastPlaybackUpdated = Notification.Name("podcastPlaybackUpdated")
    static let downloadStorageLimitReached = Notification.Name("downloadStorageLimitReached")
    static let macToggleLyrics = Notification.Name("macToggleLyrics")
    static let macToggleQueue = Notification.Name("macToggleQueue")
    static let macToggleShuffle = Notification.Name("macToggleShuffle")
    static let macCycleRepeat = Notification.Name("macCycleRepeat")
    static let macToggleFullScreenPlayer = Notification.Name("macToggleFullScreenPlayer")
}
