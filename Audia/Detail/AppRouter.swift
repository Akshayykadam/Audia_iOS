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

    private enum Keys {
        static let selectedTab = "router.selectedTabIndex"
        static let homePath = "router.homePath"
        static let podcastsPath = "router.podcastsPath"
        static let libraryPath = "router.libraryPath"
        static let searchPath = "router.searchPath"
    }

    private let defaults = UserDefaults.standard

    @Published var homePath: [DetailRoute] = [] {
        didSet { savePath(homePath, forKey: Keys.homePath) }
    }
    @Published var podcastsPath: [DetailRoute] = [] {
        didSet { savePath(podcastsPath, forKey: Keys.podcastsPath) }
    }
    @Published var libraryPath: [DetailRoute] = [] {
        didSet { savePath(libraryPath, forKey: Keys.libraryPath) }
    }
    @Published var searchPath: [DetailRoute] = [] {
        didSet { savePath(searchPath, forKey: Keys.searchPath) }
    }
    @Published var selectedTabIndex = 0 {
        didSet { defaults.set(selectedTabIndex, forKey: Keys.selectedTab) }
    }
    @Published var settingsTargetSection: String? = nil
    /// Preferred color scheme published by the active immersive detail screen so floating chrome (e.g. mini player) matches.
    @Published var activeDetailColorScheme: ColorScheme? = nil

    /// Last route opened from an overlay; ContentView listens to collapse the player.
    @Published private(set) var activeRoute: DetailRoute?

    @Published private(set) var playerExpandToken = 0

    private init() {
        guard !CommandLine.arguments.contains("-openSettings") else { return }
        let savedTab = defaults.integer(forKey: Keys.selectedTab)
        selectedTabIndex = (0...3).contains(savedTab) ? savedTab : 0
        homePath = loadPath(forKey: Keys.homePath)
        podcastsPath = loadPath(forKey: Keys.podcastsPath)
        libraryPath = loadPath(forKey: Keys.libraryPath)
        searchPath = loadPath(forKey: Keys.searchPath)
    }

    private func savePath(_ path: [DetailRoute], forKey key: String) {
        guard let data = try? JSONEncoder().encode(path) else { return }
        defaults.set(data, forKey: key)
    }

    private func loadPath(forKey key: String) -> [DetailRoute] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([DetailRoute].self, from: data) else {
            return []
        }
        return decoded
    }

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
