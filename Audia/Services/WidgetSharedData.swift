//
//  WidgetSharedData.swift
//  Audia
//

import Foundation
import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Security)
import Security
#endif

// MARK: - Playback State Model

public struct WidgetPlaybackState: Codable, Sendable, Equatable {
    public var videoId: String
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval
    public var currentTime: TimeInterval
    public var isPlaying: Bool
    public var isExplicit: Bool
    public var artworkFileName: String?
    public var thumbnailUrl: String?
    public var updatedAt: Date

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    public var remainingTime: TimeInterval {
        max(0, duration - currentTime)
    }

    public func state(at date: Date) -> WidgetPlaybackState {
        guard isPlaying, duration > 0 else { return self }
        let elapsed = max(0, date.timeIntervalSince(updatedAt))
        var copy = self
        copy.currentTime = min(duration, currentTime + elapsed)
        copy.updatedAt = date
        return copy
    }

    public init(
        videoId: String = "",
        title: String = "",
        artist: String = "",
        album: String = "",
        duration: TimeInterval = 0,
        currentTime: TimeInterval = 0,
        isPlaying: Bool = false,
        isExplicit: Bool = false,
        artworkFileName: String? = nil,
        thumbnailUrl: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.currentTime = currentTime
        self.isPlaying = isPlaying
        self.isExplicit = isExplicit
        self.artworkFileName = artworkFileName
        self.thumbnailUrl = thumbnailUrl
        self.updatedAt = updatedAt
    }

    public static let placeholder = WidgetPlaybackState(
        videoId: "sample",
        title: "No Music Playing",
        artist: "Audia",
        album: "Open app to play",
        duration: 180,
        currentTime: 0,
        isPlaying: false,
        isExplicit: false,
        artworkFileName: nil,
        thumbnailUrl: nil,
        updatedAt: Date()
    )
}

// MARK: - Recent Item Model

public struct WidgetRecentItem: Codable, Identifiable, Sendable, Equatable {
    public var id: String { videoId }
    public var videoId: String
    public var title: String
    public var artist: String
    public var album: String?
    public var artworkFileName: String?
    public var thumbnailUrl: String?
    public var timestamp: Date

    public init(
        videoId: String,
        title: String,
        artist: String,
        album: String? = nil,
        artworkFileName: String? = nil,
        thumbnailUrl: String? = nil,
        timestamp: Date = Date()
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkFileName = artworkFileName
        self.thumbnailUrl = thumbnailUrl
        self.timestamp = timestamp
    }
}

// MARK: - Apple-Grade Monochrome Adaptive Theme

public enum AudiaWidgetTheme {
    /// Dark charcoal grey (#1C1C1E) in Dark Mode (like Apple Music widgets), Pure White (#FFFFFF) in Light Mode
    public static func backgroundColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 28/255, green: 28/255, blue: 30/255) : Color.white
    }

    /// Background for cards/tiles within the widget
    public static func surfaceColor(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 20/255, green: 20/255, blue: 22/255)
            : Color(red: 242/255, green: 242/255, blue: 247/255)
    }

    /// High-contrast primary text (bold white on dark, bold black on light)
    public static func primaryTextColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white : Color(red: 18/255, green: 18/255, blue: 20/255)
    }

    /// Secondary muted text for subtitles/artists
    public static func secondaryTextColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.62) : Color(white: 0.42)
    }

    /// Tertiary text for kicker labels ("NOW PLAYING", "RECENTLY PLAYED")
    public static func tertiaryTextColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.45) : Color(white: 0.58)
    }

    /// Playback circular button fill
    public static func controlFillColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white : Color(red: 18/255, green: 18/255, blue: 20/255)
    }

    /// Playback circular button icon
    public static func controlIconColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black : Color.white
    }

    /// Artwork hairline border for crisp edge separation against pure black/white
    public static func artworkBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }

    /// Progress bar track background
    public static func progressTrackColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }

    /// Subtle placeholder gradient for album art
    public static func placeholderGradient(for scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(white: 0.16), Color(white: 0.10)]
                : [Color(red: 236/255, green: 236/255, blue: 240/255), Color(red: 228/255, green: 228/255, blue: 234/255)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Bulletproof Shared Keychain Store for Physical Hardware

public enum WidgetKeychainStore {
    public static let accessGroup = "A3XSATPZS9.com.akshayysk.Audia"
    public static let service = "com.akshayysk.Audia.widget"

    public static func save(key: String, data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        // 1. Delete any existing item without accessibility attribute
        let delQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup
        ]
        SecItemDelete(delQuery as CFDictionary)

        // 2. Add with explicit access group
        var addQuery = query
        addQuery[kSecValueData as String] = data
        let status = SecItemAdd(addQuery as CFDictionary, nil)

        // 3. Fallback: if adding with explicit access group failed (e.g. simulator), add without access group
        if status != errSecSuccess {
            let fallbackDelQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: key,
                kSecAttrService as String: service
            ]
            SecItemDelete(fallbackDelQuery as CFDictionary)

            var fallbackAddQuery = fallbackDelQuery
            fallbackAddQuery[kSecValueData as String] = data
            fallbackAddQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            _ = SecItemAdd(fallbackAddQuery as CFDictionary, nil)
        }
    }

    public static func load(key: String) -> Data? {
        // 1. Try with explicit access group
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &item)

        // 2. Fallback: try without explicit access group (e.g. simulator)
        if status != errSecSuccess {
            let fallbackQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: key,
                kSecAttrService as String: service,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            status = SecItemCopyMatching(fallbackQuery as CFDictionary, &item)
        }

        if status == errSecSuccess, let data = item as? Data {
            return data
        }
        return nil
    }

    public static func delete(key: String) {
        let delQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup
        ]
        SecItemDelete(delQuery as CFDictionary)

        let fallbackDelQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: service
        ]
        SecItemDelete(fallbackDelQuery as CFDictionary)
    }
}

// MARK: - Shared Data Store

public final class WidgetDataStore {
    public static let shared = WidgetDataStore()

    public static let appGroupId = "group.com.akshayysk.Audia"
    public static let playbackKey = "audia_widget_playback_state"
    public static let recentsKey = "audia_widget_recent_items"

    // Darwin Notification Names for real-time widget controls
    public static let notifyTogglePlayPause = "com.akshayysk.Audia.togglePlayPause"
    public static let notifySkipNext = "com.akshayysk.Audia.skipNext"
    public static let notifySkipPrevious = "com.akshayysk.Audia.skipPrevious"
    public static let notifyPlaySong = "com.akshayysk.Audia.playSong"

    public var defaults: UserDefaults {
        UserDefaults(suiteName: Self.appGroupId) ?? .standard
    }

    public var containerDirectory: URL {
        #if targetEnvironment(macCatalyst)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Audia", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
        #else
        if let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupId) {
            return shared
        }
        #if targetEnvironment(simulator)
        var cur = URL(fileURLWithPath: NSHomeDirectory())
        while cur.pathComponents.count > 1 {
            let candidate = cur.appendingPathComponent("Shared/AppGroup")
            if FileManager.default.fileExists(atPath: candidate.path),
               let subdirs = try? FileManager.default.contentsOfDirectory(at: candidate, includingPropertiesForKeys: nil) {
                for dir in subdirs {
                    let meta = dir.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                    if let data = try? Data(contentsOf: meta),
                       data.range(of: Data(Self.appGroupId.utf8)) != nil {
                        return dir
                    }
                }
            }
            if cur.lastPathComponent == "Containers" || cur.lastPathComponent == "data" {
                break
            }
            cur = cur.deletingLastPathComponent()
        }
        // Universal simulator fallback shared across all simulator processes
        let tempShared = URL(fileURLWithPath: "/tmp/audia_shared_widget", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempShared, withIntermediateDirectories: true)
        return tempShared
        #else
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        #endif
        #endif
    }

    public var artworkDirectory: URL {
        let dir = containerDirectory.appendingPathComponent("WidgetArtworkCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var playbackStateFileURL: URL {
        containerDirectory.appendingPathComponent("widget_playback_state.json")
    }

    private var recentItemsFileURL: URL {
        containerDirectory.appendingPathComponent("widget_recent_items.json")
    }

    private init() {}

    // MARK: - Playback State Persistence

    public func readPlaybackState() -> WidgetPlaybackState {
        // 1. Check primary shared container JSON
        if let data = try? Data(contentsOf: playbackStateFileURL),
           let state = try? JSONDecoder().decode(WidgetPlaybackState.self, from: data),
           !state.videoId.isEmpty && state.videoId != "sample" {
            return state
        }
        #if targetEnvironment(simulator)
        // 2. Check universal simulator fallback
        let tempFile = URL(fileURLWithPath: "/tmp/audia_shared_widget/widget_playback_state.json")
        if let data = try? Data(contentsOf: tempFile),
           let state = try? JSONDecoder().decode(WidgetPlaybackState.self, from: data),
           !state.videoId.isEmpty && state.videoId != "sample" {
            return state
        }
        #endif
        // 3. Check shared Keychain (vital for physical devices signed without App Groups)
        if let data = WidgetKeychainStore.load(key: Self.playbackKey),
           let state = try? JSONDecoder().decode(WidgetPlaybackState.self, from: data),
           !state.videoId.isEmpty && state.videoId != "sample" {
            return state
        }
        // 4. Fall back to UserDefaults
        if let data = defaults.data(forKey: Self.playbackKey),
           let state = try? JSONDecoder().decode(WidgetPlaybackState.self, from: data),
           !state.videoId.isEmpty && state.videoId != "sample" {
            return state
        }
        // 5. If everything returned empty/placeholder, check if Keychain has anything stored
        if let data = WidgetKeychainStore.load(key: Self.playbackKey),
           let state = try? JSONDecoder().decode(WidgetPlaybackState.self, from: data) {
            return state
        }
        if let data = try? Data(contentsOf: playbackStateFileURL),
           let state = try? JSONDecoder().decode(WidgetPlaybackState.self, from: data) {
            return state
        }
        return .placeholder
    }

    public func writePlaybackState(_ state: WidgetPlaybackState) {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.playbackKey)
            defaults.synchronize()
            try? data.write(to: playbackStateFileURL, options: .atomic)
            #if targetEnvironment(simulator)
            let tempFile = URL(fileURLWithPath: "/tmp/audia_shared_widget/widget_playback_state.json")
            try? data.write(to: tempFile, options: .atomic)
            #endif
            // Write to shared Keychain for physical hardware
            WidgetKeychainStore.save(key: Self.playbackKey, data: data)
        }
    }

    // MARK: - Recent Items Persistence

    public func readRecentItems() -> [WidgetRecentItem] {
        // 1. Check primary shared container JSON
        if let data = try? Data(contentsOf: recentItemsFileURL),
           let items = try? JSONDecoder().decode([WidgetRecentItem].self, from: data),
           !items.isEmpty {
            return items
        }
        #if targetEnvironment(simulator)
        // 2. Check universal simulator fallback
        let tempFile = URL(fileURLWithPath: "/tmp/audia_shared_widget/widget_recent_items.json")
        if let data = try? Data(contentsOf: tempFile),
           let items = try? JSONDecoder().decode([WidgetRecentItem].self, from: data),
           !items.isEmpty {
            return items
        }
        #endif
        // 3. Check shared Keychain (vital for physical devices)
        if let data = WidgetKeychainStore.load(key: Self.recentsKey),
           let items = try? JSONDecoder().decode([WidgetRecentItem].self, from: data),
           !items.isEmpty {
            return items
        }
        // 4. Fall back to UserDefaults
        if let data = defaults.data(forKey: Self.recentsKey),
           let items = try? JSONDecoder().decode([WidgetRecentItem].self, from: data),
           !items.isEmpty {
            return items
        }
        return []
    }

    public func writeRecentItems(_ items: [WidgetRecentItem]) {
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: Self.recentsKey)
            defaults.synchronize()
            try? data.write(to: recentItemsFileURL, options: .atomic)
            #if targetEnvironment(simulator)
            let tempFile = URL(fileURLWithPath: "/tmp/audia_shared_widget/widget_recent_items.json")
            try? data.write(to: tempFile, options: .atomic)
            #endif
            // Write to shared Keychain for physical hardware
            WidgetKeychainStore.save(key: Self.recentsKey, data: data)
        }
    }

    // MARK: - Artwork Helpers

    #if canImport(UIKit)
    @discardableResult
    public func saveArtwork(image: UIImage, for videoId: String) -> String? {
        guard !videoId.isEmpty else { return nil }
        let fileName = "\(videoId).jpg"
        let fileURL = artworkDirectory.appendingPathComponent(fileName)

        // Strict 240x240 pt at 2x scale (480x480 pixels) to stay safely under WidgetArchiver imageTooLarge limit
        let targetSize = CGSize(width: 240, height: 240)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        if let jpegData = resized.jpegData(compressionQuality: 0.85) {
            try? jpegData.write(to: fileURL, options: .atomic)
            #if targetEnvironment(simulator)
            let tempDir = URL(fileURLWithPath: "/tmp/audia_shared_widget/WidgetArtworkCache", isDirectory: true)
            try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try? jpegData.write(to: tempDir.appendingPathComponent(fileName), options: .atomic)
            #endif
            // Write to shared Keychain for physical hardware
            let cleanId = videoId.replacingOccurrences(of: ".jpg", with: "")
            WidgetKeychainStore.save(key: "audia_art_\(cleanId)", data: jpegData)
            WidgetKeychainStore.save(key: "audia_art_current", data: jpegData)
            return fileName
        }
        return nil
    }

    public func loadArtwork(fileName: String?, fallbackToCurrent: Bool = false) -> UIImage? {
        // 1. Check primary fileURL
        if let fileName, !fileName.isEmpty {
            let fileURL = artworkDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: fileURL.path),
               let img = UIImage(contentsOfFile: fileURL.path) {
                return img
            }
        }

        #if targetEnvironment(simulator)
        // 2. Check simulator fallback
        if let fileName, !fileName.isEmpty {
            let tempFile = URL(fileURLWithPath: "/tmp/audia_shared_widget/WidgetArtworkCache").appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: tempFile.path),
               let img = UIImage(contentsOfFile: tempFile.path) {
                return img
            }
        }
        #endif

        // 3. Check shared Keychain (vital for physical devices)
        if let fileName, !fileName.isEmpty {
            let cleanId = fileName.replacingOccurrences(of: ".jpg", with: "")
            if let data = WidgetKeychainStore.load(key: "audia_art_\(cleanId)"),
               let img = UIImage(data: data) {
                return img
            }
        }

        // 4. Optional fallback to current artwork key from Keychain (NowPlaying only)
        if fallbackToCurrent,
           let data = WidgetKeychainStore.load(key: "audia_art_current"),
           let img = UIImage(data: data) {
            return img
        }

        return nil
    }
    #endif

    // MARK: - Darwin Notification Dispatch

    public static func postDarwinNotification(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }
}

// MARK: - Accented Full Color Image Extension

public extension Image {
    @ViewBuilder
    func preserveAccentedFullColor() -> some View {
        if #available(iOS 18.0, *) {
            self.widgetAccentedRenderingMode(.fullColor)
        } else {
            self
        }
    }
}

// MARK: - ActivityKit Live Activity Attributes

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit

@available(iOS 16.1, *)
public struct AudiaNowPlayingAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var title: String
        public var artist: String
        public var duration: TimeInterval
        public var currentTime: TimeInterval
        public var isPlaying: Bool
        public var videoId: String
        public var artworkData: Data?
        public var artworkFileName: String?
        public var updatedAt: Date

        public init(
            title: String = "",
            artist: String = "",
            duration: TimeInterval = 0,
            currentTime: TimeInterval = 0,
            isPlaying: Bool = false,
            videoId: String = "",
            artworkData: Data? = nil,
            artworkFileName: String? = nil,
            updatedAt: Date = Date()
        ) {
            self.title = title
            self.artist = artist
            self.duration = duration
            self.currentTime = currentTime
            self.isPlaying = isPlaying
            self.videoId = videoId
            self.artworkData = artworkData
            self.artworkFileName = artworkFileName
            self.updatedAt = updatedAt
        }
    }

    public var videoId: String

    public init(videoId: String = "") {
        self.videoId = videoId
    }
}
#endif
