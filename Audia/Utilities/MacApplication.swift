#if targetEnvironment(macCatalyst)
import UIKit

/// Native Catalyst menus keep shortcuts in the responder chain, including text fields.
extension AppDelegate {
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let preferences = UIKeyCommand(title: "Settings…", action: #selector(openMacSettings), input: ",", modifierFlags: .command)
        let checkUpdates = UICommand(title: "Check for Updates…", action: #selector(checkForMacUpdates))
        builder.insertChild(UIMenu(title: "", options: .displayInline, children: [preferences, checkUpdates]), atEndOfMenu: .application)
        let playback = UIMenu(title: "Playback", children: [
            UIKeyCommand(title: "Play / Pause", action: #selector(toggleMacPlayback), input: "p", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Next", action: #selector(nextMacTrack), input: UIKeyCommand.inputRightArrow, modifierFlags: .command),
            UIKeyCommand(title: "Previous", action: #selector(previousMacTrack), input: UIKeyCommand.inputLeftArrow, modifierFlags: .command),
            UIKeyCommand(title: "Show Player", action: #selector(showMacPlayer), input: "l", modifierFlags: [.command, .shift])
        ])
        builder.insertSibling(playback, afterMenu: .view)
        builder.insertChild(UIMenu(title: "", options: .displayInline, children: [
            UIKeyCommand(title: "Search", action: #selector(openMacSearch), input: "f", modifierFlags: .command),
            UICommand(title: "Open Music Link…", action: #selector(openMacLink))
        ]), atEndOfMenu: .file)
    }

    @objc private func openMacSettings() { AppRouter.shared.open(.settings) }
    @objc private func checkForMacUpdates() {
        Task { @MainActor in
            await MacAppUpdater.shared.checkForUpdates(userInitiated: true)
        }
    }
    @objc private func openMacSearch() { AppRouter.shared.selectedTabIndex = 1 }
    @objc private func showMacPlayer() { AppRouter.shared.expandPlayer() }
    @objc private func toggleMacPlayback() {
        if PodcastPlayerController.shared.isActiveAudioSession {
            PodcastPlayerController.shared.togglePlayPause()
        } else {
            PlayerController.shared.togglePlayPause()
        }
    }
    @objc private func nextMacTrack() {
        if PodcastPlayerController.shared.isActiveAudioSession {
            PodcastPlayerController.shared.playNext()
        } else {
            NowPlaying.shared.playNext()
        }
    }
    @objc private func previousMacTrack() {
        if PodcastPlayerController.shared.isActiveAudioSession {
            PodcastPlayerController.shared.playPrevious()
        } else {
            NowPlaying.shared.playPrevious()
        }
    }
    @objc private func openMacLink() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        let alert = UIAlertController(title: "Open Music Link", message: "Paste a YouTube or Audia link.", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "https://music.youtube.com/…" }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { _ in
            guard let raw = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw), ["https", "http", "audia", "youtubemusic"].contains(url.scheme?.lowercased() ?? "") else { return }
            DeepLinkHandler.handle(url: url)
        })
        controller.present(alert, animated: true)
    }
}
#endif
