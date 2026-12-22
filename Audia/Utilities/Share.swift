//
//  Share.swift
//  Audia
//

import AVFoundation
import ffmpegkit
import LinkPresentation
import UIKit

/// Presents a `UIActivityViewController` from the key window. Consolidates
/// the copy-pasted window lookup in SongMenuSheet and PlaylistMoreSheet.
/// Pass `afterDismiss` when the sheet must close first (presentation is then
/// deferred slightly so the dismiss animation wins the window).
@MainActor
func presentShareSheet(items: [Any], afterDismiss dismiss: (() -> Void)? = nil) {
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
          let window = scene.windows.first(where: { $0.isKeyWindow }),
          let root = window.rootViewController else { return }
    let present = {
        let activityVC = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = window
            popover.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        var presenter = root
        while let next = presenter.presentedViewController, !next.isBeingDismissed {
            presenter = next
        }
        presenter.present(activityVC, animated: true)
    }
    if let dismiss {
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            present()
        }
    } else {
        present()
    }
}

final class SongShareActivityItemSource: NSObject, UIActivityItemSource {
    private let item: URL
    private let title: String
    private let thumbnail: UIImage?

    init(url: URL, title: String, thumbnail: UIImage?) {
        self.item = url
        self.title = title
        self.thumbnail = thumbnail
        super.init()
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        item
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        item
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        title
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        metadata.originalURL = item
        metadata.url = item
        if let thumbnail {
            metadata.imageProvider = NSItemProvider(object: thumbnail)
        }
        return metadata
    }
}

private func extractArtwork(from fileURL: URL) async -> UIImage? {
    let asset = AVURLAsset(url: fileURL)
    guard let metadata = try? await asset.load(.metadata) else { return nil }
    for item in metadata {
        if let data = try? await item.load(.dataValue),
           let image = UIImage(data: data) {
            return image
        }
    }
    return nil
}

private func resolveThumbnail(for song: SongItem, localURL: URL?) async -> UIImage? {
    let highResUrlStr = ArtworkURLs.highRes(song.thumbnailUrl) ?? song.thumbnailUrl
    if let highResUrlStr, let url = URL(string: highResUrlStr),
       let cached = ArtworkLoader.cachedImage(for: url) {
        return cached
    }
    if let thumbStr = song.thumbnailUrl, let url = URL(string: thumbStr),
       let cached = ArtworkLoader.cachedImage(for: url) {
        return cached
    }
    if let localURL, let localImage = await extractArtwork(from: localURL) {
        return localImage
    }
    if let highResUrlStr, let url = URL(string: highResUrlStr),
       let fetched = try? await ArtworkLoader.image(for: url) {
        return fetched
    }
    if let thumbStr = song.thumbnailUrl, let url = URL(string: thumbStr),
       let fetched = try? await ArtworkLoader.image(for: url) {
        return fetched
    }
    return nil
}

@MainActor
private func topMostPresenter() -> UIViewController? {
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
          let window = scene.windows.first(where: { $0.isKeyWindow }),
          var presenter = window.rootViewController else { return nil }
    while let next = presenter.presentedViewController, !next.isBeingDismissed {
        presenter = next
    }
    return presenter
}

@MainActor
private final class SharePreparingHUDController: UIViewController {
    private let songTitle: String
    private let onCancel: () -> Void
    private let statusLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(songTitle: String, onCancel: @escaping () -> Void) {
        self.songTitle = songTitle
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)

        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        card.layer.cornerRadius = 20
        card.layer.masksToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let titleLabel = UILabel()
        titleLabel.text = songTitle
        titleLabel.font = UIFont.satoshi(size: 15, weight: .semibold)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        statusLabel.text = "Preparing MP3…"
        statusLabel.font = UIFont.satoshi(size: 13, weight: .regular)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center

        spinner.startAnimating()

        progressView.isHidden = true
        progressView.progressTintColor = .label

        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.titleLabel?.font = UIFont.satoshi(size: 15, weight: .semibold)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [spinner, titleLabel, statusLabel, progressView, cancelButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.setCustomSpacing(14, after: progressView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 260),
            progressView.widthAnchor.constraint(equalToConstant: 200),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20)
        ])
    }

    func updateStatus(_ text: String, progress: Float? = nil) {
        statusLabel.text = text
        if let progress {
            spinner.stopAnimating()
            spinner.isHidden = true
            progressView.isHidden = false
            progressView.setProgress(max(0, min(1, progress)), animated: true)
        } else {
            progressView.isHidden = true
            spinner.isHidden = false
            spinner.startAnimating()
        }
    }

    @objc private func cancelTapped() {
        onCancel()
    }
}

private final class ShareCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false
    private var activeSession: FFmpegSession?
    private var activeTask: Task<Void, Never>?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    func setTask(_ task: Task<Void, Never>) {
        lock.lock()
        activeTask = task
        let cancelled = _isCancelled
        lock.unlock()
        if cancelled { task.cancel() }
    }

    func setSession(_ session: FFmpegSession?) {
        lock.lock()
        activeSession = session
        let cancelled = _isCancelled
        lock.unlock()
        if cancelled { session?.cancel() }
    }

    func cancel() {
        lock.lock()
        _isCancelled = true
        let task = activeTask
        let session = activeSession
        lock.unlock()
        task?.cancel()
        session?.cancel()
    }
}

@MainActor
func shareSong(
    _ song: SongItem,
    downloadManager: DownloadManager? = nil,
    afterDismiss dismiss: (() -> Void)? = nil
) {
    let downloadManager = downloadManager ?? DownloadManager.shared
    let cancelToken = ShareCancelToken()
    let displayTitle = song.artistNamesDisplay.isEmpty ? song.title : "\(song.title) – \(song.artistNamesDisplay)"

    var hud: SharePreparingHUDController?
    let showHUD = {
        guard !cancelToken.isCancelled, hud == nil, let presenter = topMostPresenter() else { return }
        let controller = SharePreparingHUDController(songTitle: song.title) {
            cancelToken.cancel()
            hud?.dismiss(animated: true)
        }
        hud = controller
        presenter.present(controller, animated: true)
    }

    if let dismiss {
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            showHUD()
        }
    } else {
        showHUD()
    }

    let task = Task { @MainActor in
        let isDownloading: Bool
        if case .downloading = downloadManager.state(for: song.videoId) {
            isDownloading = true
        } else {
            isDownloading = false
        }

        let existingLocalURL: URL? = isDownloading ? nil : await downloadManager.localURL(for: song.videoId)
        guard !cancelToken.isCancelled && !Task.isCancelled else {
            hud?.dismiss(animated: true)
            return
        }

        async let thumbnailTask = resolveThumbnail(for: song, localURL: existingLocalURL)

        let mp3URL = await prepareMP3ForSharing(
            song: song,
            existingLocalURL: existingLocalURL,
            cancelToken: cancelToken,
            onStatus: { text, progress in
                hud?.updateStatus(text, progress: progress)
            }
        )

        guard !cancelToken.isCancelled && !Task.isCancelled else {
            hud?.dismiss(animated: true)
            return
        }

        let thumbnail = await thumbnailTask
        guard !cancelToken.isCancelled && !Task.isCancelled else {
            hud?.dismiss(animated: true)
            return
        }

        let presentResult = {
            if let mp3URL {
                let itemSource = SongShareActivityItemSource(
                    url: mp3URL,
                    title: displayTitle,
                    thumbnail: thumbnail
                )
                presentShareSheet(items: [itemSource])
            } else if let shareURL = URL.songShareURL(videoId: song.videoId) {
                let itemSource = SongShareActivityItemSource(
                    url: shareURL,
                    title: displayTitle,
                    thumbnail: thumbnail
                )
                presentShareSheet(items: [itemSource])
            } else {
                presentShareSheet(items: [song.webUrl])
            }
        }

        if let hud, hud.presentingViewController != nil {
            hud.dismiss(animated: true) {
                presentResult()
            }
        } else {
            presentResult()
        }
    }
    cancelToken.setTask(task)
}

private func prepareMP3ForSharing(
    song: SongItem,
    existingLocalURL: URL?,
    cancelToken: ShareCancelToken,
    onStatus: @escaping @MainActor (String, Float?) -> Void
) async -> URL? {
    let fm = FileManager.default
    let shareDir = fm.temporaryDirectory.appendingPathComponent("AudiaShare", isDirectory: true)
    try? fm.createDirectory(at: shareDir, withIntermediateDirectories: true)

    let artistText = song.artistNamesDisplay
    let rawStem = song.title.isEmpty
        ? song.videoId
        : (artistText.isEmpty ? song.title : "\(artistText) - \(song.title)")
    let safeStem = DownloadManager.sanitizeFileName(rawStem)
    let outputMP3 = shareDir.appendingPathComponent("\(safeStem).mp3")

    if let existingLocalURL, existingLocalURL.pathExtension.lowercased() == "mp3",
       fm.fileExists(atPath: existingLocalURL.path) {
        try? fm.removeItem(at: outputMP3)
        try? fm.copyItem(at: existingLocalURL, to: outputMP3)
        if fm.fileExists(atPath: outputMP3.path) {
            return outputMP3
        }
    }

    var inputArgs: [String]
    if let existingLocalURL, fm.fileExists(atPath: existingLocalURL.path) {
        await onStatus("Converting to MP3…", 0)
        inputArgs = ["-y", "-i", existingLocalURL.path]
    } else {
        await onStatus("Resolving audio…", nil)
        guard !cancelToken.isCancelled,
              let resolved = try? await PlaybackManager.shared.resolve(videoId: song.videoId, forDownload: true),
              let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem") else {
            return nil
        }
        guard !cancelToken.isCancelled else { return nil }
        await onStatus("Downloading & converting…", 0)
        inputArgs = [
            "-y",
            "-rw_timeout", "30000000",
            "-cafile", caPath,
            "-headers", "User-Agent: Mozilla/5.0\r\n",
            "-i", resolved.streamUrl
        ]
    }

    guard !cancelToken.isCancelled else { return nil }

    try? fm.removeItem(at: outputMP3)
    var args = inputArgs + [
        "-vn",
        "-c:a", "libmp3lame",
        "-b:a", "256k",
        "-id3v2_version", "3"
    ]
    if !song.title.isEmpty {
        args += ["-metadata", "title=\(song.title)"]
    }
    if !artistText.isEmpty {
        args += ["-metadata", "artist=\(artistText)"]
    }
    if let album = song.album, !album.isEmpty {
        args += ["-metadata", "album=\(album)"]
    }
    args.append(outputMP3.path)

    let durationSec = Double(song.duration)
    let succeeded = await runShareFFmpeg(
        arguments: args,
        cancelToken: cancelToken,
        onStatistics: { timeMs, sizeBytes in
            if durationSec > 0, timeMs > 0 {
                let fraction = Float(min(0.99, max(0.0, (timeMs / 1000.0) / durationSec)))
                let pct = Int(fraction * 100)
                await onStatus("Preparing MP3… \(pct)%", fraction)
            } else if sizeBytes > 0 {
                let mb = Double(sizeBytes) / 1_048_576.0
                await onStatus(String(format: "Preparing MP3… %.1f MB", mb), nil)
            }
        }
    )
    guard succeeded, !cancelToken.isCancelled,
          let attrs = try? fm.attributesOfItem(atPath: outputMP3.path),
          let size = attrs[.size] as? Int64, size > 0 else {
        try? fm.removeItem(at: outputMP3)
        return nil
    }
    return outputMP3
}

private func runShareFFmpeg(
    arguments: [String],
    cancelToken: ShareCancelToken,
    onStatistics: (@MainActor (Double, Int64) async -> Void)? = nil
) async -> Bool {
    await withCheckedContinuation { continuation in
        let lock = NSLock()
        var resumed = false
        let session = FFmpegKit.execute(
            withArgumentsAsync: arguments,
            withCompleteCallback: { session in
                cancelToken.setSession(nil)
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                let ok = ReturnCode.isSuccess(session?.getReturnCode())
                if !ok {
                    Log.player.error("Share MP3 conversion failed: \(session?.getOutput() ?? "unknown")")
                }
                continuation.resume(returning: ok)
            },
            withLogCallback: nil,
            withStatisticsCallback: { statistics in
                guard let statistics, let onStatistics, !cancelToken.isCancelled else { return }
                let timeMs = statistics.getTime()
                let sizeBytes = Int64(statistics.getSize())
                Task { @MainActor in
                    guard !cancelToken.isCancelled else { return }
                    await onStatistics(timeMs, sizeBytes)
                }
            }
        )
        cancelToken.setSession(session)
    }
}

extension URL {
    private static let audiaWebBase = "https://audia-music.vercel.app"

    @MainActor
    static func songShareURL(videoId: String) -> URL? {
        if SettingsStore.shared.shareAudiaLink {
            return URL(string: "\(audiaWebBase)/song/\(videoId)")
        }
        return URL(string: "https://music.youtube.com/watch?v=\(videoId)")
    }

    @MainActor
    static func playlistShareURL(id: String) -> URL? {
        if SettingsStore.shared.shareAudiaLink {
            return URL(string: "\(audiaWebBase)/playlist/\(id)")
        }
        return URL(string: "https://music.youtube.com/playlist?list=\(id)")
    }

    @MainActor
    static func albumShareURL(id: String) -> URL? {
        if SettingsStore.shared.shareAudiaLink {
            return URL(string: "\(audiaWebBase)/album/\(id)")
        }
        return URL(string: "https://music.youtube.com/browse/\(id)")
    }

    @MainActor
    static func artistShareURL(id: String) -> URL? {
        if SettingsStore.shared.shareAudiaLink {
            return URL(string: "\(audiaWebBase)/artist/\(id)")
        }
        return URL(string: "https://music.youtube.com/channel/\(id)")
    }
}
