//
// AppRouter.swift
// Audia
//

import Combine
import SwiftUI

/// Owns each tab's NavigationPath so overlays (e.g. the Big Player menu) can
/// push detail pages onto the regular tab navigation. Appending to a path is
/// plain state mutation, so it works even while views are transitioning —
/// unlike pub/sub events, which tabs can miss during player teardown.
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var homePath: [DetailRoute] = []
    @Published var podcastsPath: [DetailRoute] = []
    @Published var libraryPath: [DetailRoute] = []
    @Published var searchPath: [DetailRoute] = []
    @Published var selectedTabIndex = 0
    @Published var settingsTargetSection: String? = nil
    /// Preferred color scheme published by the active immersive detail screen so floating chrome (e.g. mini player) matches.
    @Published var activeDetailColorScheme: ColorScheme? = nil

    /// Last route opened from an overlay; ContentView listens to collapse the player.
    @Published private(set) var activeRoute: DetailRoute?

    @Published private(set) var playerExpandToken = 0

    var isAtRootTab: Bool {
        activePathDepth == 0
    }

    /// True when the top pushed screen renders its own album-art-colored ambient backdrop and bottom blur scrim.
    var isImmersiveDetailActive: Bool {
        let currentPath: [DetailRoute]
        switch selectedTabIndex {
        case 1: currentPath = searchPath
        case 2: currentPath = podcastsPath
        case 3: currentPath = libraryPath
        default: currentPath = homePath
        }
        guard let last = currentPath.last else { return false }
        switch last {
        case .album, .artist, .playlist, .autoPlaylist:
            return true
        default:
            return false
        }
    }

    var isSettingsActive: Bool {
        let currentPath: [DetailRoute]
        switch selectedTabIndex {
        case 1: currentPath = searchPath
        case 2: currentPath = podcastsPath
        case 3: currentPath = libraryPath
        default: currentPath = homePath
        }
        return currentPath.contains { route in
            if case .settings = route { return true }
            return false
        }
    }

    var activePathDepth: Int {
        switch selectedTabIndex {
        case 1: searchPath.count
        case 2: podcastsPath.count
        case 3: libraryPath.count
        default: homePath.count
        }
    }

    func popActiveRoute() {
        guard activePathDepth > 0 else { return }
        switch selectedTabIndex {
        case 1: searchPath.removeLast()
        case 2: podcastsPath.removeLast()
        case 3: libraryPath.removeLast()
        default: homePath.removeLast()
        }
    }

    func expandPlayer() {
        playerExpandToken += 1
    }

    func open(_ route: DetailRoute) {
        switch selectedTabIndex {
        case 1: searchPath.append(route)
        case 2: podcastsPath.append(route)
        case 3: libraryPath.append(route)
        default: homePath.append(route)
        }
        activeRoute = route
    }
}
