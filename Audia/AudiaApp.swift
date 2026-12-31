//
//  AudiaApp.swift
//  Audia
//

import Combine
import Nuke
import SwiftUI

#if canImport(UIKit)
import UIKit

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil
    ) -> Bool {
        PlayerController.registerRemoteControlSupport()
        #if targetEnvironment(macCatalyst)
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { notification in
            guard let scene = notification.object as? UIWindowScene else { return }
            scene.sizeRestrictions?.minimumSize = CGSize(width: 800, height: 560)
            scene.titlebar?.titleVisibility = .hidden
        }
        #endif
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        let idiom = window?.traitCollection.userInterfaceIdiom ?? UIDevice.current.userInterfaceIdiom
        return idiom == .pad ? .all : .portrait
    }
}
#endif

@main
struct AudiaApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @StateObject private var settings = SettingsStore.shared
    private static var playbackSettingsCancellable: AnyCancellable?
    private static var gaplessSessionCancellable: AnyCancellable?

    init() {
        SatoshiFontLoader.registerFonts()
        configureNuke()
        ensureDirectories()
        Log.wireSwiftyTube()
        PlayerController.registerRemoteControlSupport()
        WidgetBridge.shared.startListening()
        observePlaybackSettings()
        Task { await InnerTubeClient.audiaShared.syncAudiaLocale() }
        if CommandLine.arguments.contains("-testSong") {
            let song = SongItem(
                videoId: "kJQP7kiw5Fk",
                title: "Seven - Explicit Ver. (feat. Latto)",
                artists: [YTArtist(name: "Jung Kook", id: "artist1"), YTArtist(name: "Latto", id: "artist2")],
                album: "GOLDEN",
                duration: 184,
                thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                isExplicit: true
            )
            NowPlaying.shared.setQueue([song], startIndex: 0)
            NowPlaying.shared.update(with: song)
            Task {
                try? await PlaybackManager.shared.resolveAndPlay(videoId: song.videoId)
            }
        }
        if CommandLine.arguments.contains("-testQueue") {
            let songs = [
                SongItem(
                    videoId: "lY2yjAkatM8",
                    title: "Treat You Better",
                    artists: [YTArtist(name: "Shawn Mendes", id: "sm1")],
                    album: "Illuminate",
                    duration: 187,
                    thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                    isExplicit: false
                ),
                SongItem(
                    videoId: "yXQViqx6GMY",
                    title: "All I Want for Christmas Is You",
                    artists: [YTArtist(name: "Mariah Carey", id: "mc1")],
                    album: "Merry Christmas",
                    duration: 241,
                    thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                    isExplicit: false
                ),
                SongItem(
                    videoId: "oRdxUFDoQe0",
                    title: "Beat It",
                    artists: [YTArtist(name: "Michael Jackson", id: "mj1")],
                    album: "Thriller",
                    duration: 258,
                    thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                    isExplicit: false
                ),
                SongItem(
                    videoId: "mana12345",
                    title: "MAÑA",
                    artists: [YTArtist(name: "Clave Especial", id: "ce1")],
                    album: "Single",
                    duration: 195,
                    thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                    isExplicit: false
                ),
                SongItem(
                    videoId: "snowman123",
                    title: "Snowman",
                    artists: [YTArtist(name: "Sia", id: "sia1")],
                    album: "Everyday Is Christmas",
                    duration: 165,
                    thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                    isExplicit: false
                ),
                SongItem(
                    videoId: "marycross123",
                    title: "Mary On A Cross",
                    artists: [YTArtist(name: "Ghost", id: "ghost1")],
                    album: "Seven Inches of Satanic Panic",
                    duration: 244,
                    thumbnailUrl: "https://lh3.googleusercontent.com/s640",
                    isExplicit: false
                )
            ]
            NowPlaying.shared.setQueue(songs, startIndex: 0)
            NowPlaying.shared.update(with: songs[0])
        }
        if CommandLine.arguments.contains("-expandPlayer") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                AppRouter.shared.expandPlayer()
            }
        }
        if CommandLine.arguments.contains("-openSettings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                AppRouter.shared.open(.settings)
            }
        }
    }

    /// Re-applies mpv playback settings whenever the user changes the
    /// equalizer or the audio filters from any screen.
    private func observePlaybackSettings() {
        let settings = SettingsStore.shared
        Self.playbackSettingsCancellable = Publishers.MergeMany(
            settings.$equalizerEnabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$equalizerGains.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$equalizerPreampDb.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$spatialAudioMode.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$audioNormalization.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$gaplessPlayback.dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink {
            Task { @MainActor in
                PlayerController.shared.applyPlaybackSettings()
                PlayerController.shared.refreshGaplessNext()
            }
        }
        Self.gaplessSessionCancellable = SyncPlayManager.shared.repository.$currentSession
            .map { $0 != nil }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in
                Task { @MainActor in PlayerController.shared.refreshGaplessNext() }
            }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .font(.satoshi(.body))
                .preferredColorScheme(settings.preferredColorScheme)
                .tint(settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.effectiveAccentColor)
                .environmentObject(settings)
                .environment(\.downloadManager, DownloadManager.shared)
                .onOpenURL { url in
                    DeepLinkHandler.handle(url: url)
                }
                #if canImport(UIKit)
                .background(
                    WindowTintView(
                        themeMode: settings.themeMode,
                        isMonochrome: settings.accentName == AccentPreset.all.first?.name,
                        customTint: UIColor(settings.accentColor)
                    )
                )
                #endif
        }
    }

    private func configureNuke() {
        let dataCache = try? DataCache(name: "com.audia.nuke")
        dataCache?.sizeLimit = 2 * 1024 * 1024 * 1024

        var config = ImagePipeline.Configuration()
        config.dataCache = dataCache
        config.imageCache = ImageCache(costLimit: 100 * 1024 * 1024)

        ImagePipeline.shared = ImagePipeline(configuration: config)
    }

    private func ensureDirectories() {
        let docs = AudiaStorage.dataDirectory
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Player"), withIntermediateDirectories: true)
    }
}

#if canImport(UIKit)
private struct WindowTintView: UIViewRepresentable {
    let themeMode: ThemeMode
    let isMonochrome: Bool
    let customTint: UIColor
    @Environment(\.colorScheme) private var colorScheme

    private var uiStyle: UIUserInterfaceStyle {
        switch themeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return .unspecified
        }
    }

    private var resolvedTint: UIColor {
        if isMonochrome {
            return colorScheme == .dark
                ? UIColor.white
                : UIColor(red: 0.06, green: 0.06, blue: 0.06, alpha: 1.0)
        }
        return customTint
    }

    final class Coordinator {
        var lastStyle: UIUserInterfaceStyle?
        var lastTint: UIColor?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        applyAppearance(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        applyAppearance(to: uiView, coordinator: context.coordinator)
    }

    private func applyAppearance(to view: UIView, coordinator: Coordinator) {
        let style = uiStyle
        let tint = resolvedTint
        guard coordinator.lastStyle != style || coordinator.lastTint != tint else { return }
        coordinator.lastStyle = style
        coordinator.lastTint = tint
        DispatchQueue.main.async {
            view.window?.overrideUserInterfaceStyle = style
            view.window?.tintColor = tint
            UITabBar.appearance().tintColor = tint
        }
    }
}
#endif

