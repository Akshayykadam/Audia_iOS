//
//  DownloadManager.swift
//  Audia
//

import AVFoundation
import Combine
import Foundation
import GRDB
import Libavcodec
import Libavformat
import Network
import Nuke
import SwiftUI
import UIKit
import ffmpegkit

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var downloads: [String: DownloadState] = [:]
    @Published private(set) var tracks: [DownloadedTrackEntity] = []
    @Published private(set) var persistedDownloadCount = 0
    @Published private(set) var isLoaded = false

    enum DownloadState: Equatable {
        case notStarted
        case downloading(Double)
        case completed
        case failed(String)
    }

    enum PlaylistDownloadID: Hashable {
        case playlist(String)
        case automatic(AutoPlaylistRoute)
    }

    private static let minimumAudioBytes = 8_192
    private static let audioFileExtensions: Set<String> = ["m4a", "mka", "webm", "opus", "mp3", "flac", "wav", "aac", "aiff"]

    private let fileManager = FileManager.default
    private let pathMonitor = NWPathMonitor()
    private var currentPath: NWPath?
    private var isReloading = false
    private var downloadFileRevision = 0
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    @Published private var playlistDownloads: [PlaylistDownloadID: (token: UUID, task: Task<Void, Never>)] = [:]
    private var lastReportedProgress: [String: Double] = [:]
    private var activeFFmpegSessions: [String: (token: UUID, session: FFmpegSession)] = [:]

    private var tracksById: [String: DownloadedTrackEntity] = [:]

    private var downloadsDir: URL {
        let base = AudiaStorage.dataDirectory
        return base.appendingPathComponent("Downloads", isDirectory: true)
    }

    private var smartCacheDir: URL {
        let base = AudiaStorage.dataDirectory
        return base.appendingPathComponent("SmartCache", isDirectory: true)
    }

    private var smartCacheInflight: Set<String> = []

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                self?.currentPath = path
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.audia.network"))

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reload()
            }
        }

        Task { await reload() }
    }

    private var isOnWiFi: Bool {
        // Until the first path update arrives, don't block downloads.
        guard let currentPath else { return true }
        return currentPath.usesInterfaceType(.wifi) == true
            || currentPath.usesInterfaceType(.wiredEthernet) == true
    }

    // MARK: - Paths

    func fileURL(for song: SongItem, fileExtension: String = "m4a") async -> URL {
        await displayDestinationURL(
            title: song.title,
            artist: song.artists.map(\.name).joined(separator: ", "),
            videoId: song.videoId,
            fileExtension: fileExtension
        )
    }

    func displayDestinationURL(
        title: String,
        artist: String,
        videoId: String,
        fileExtension: String = "m4a"
    ) async -> URL {
        ensureDirectories()
        let rawStem = title.isEmpty ? videoId : (artist.isEmpty ? title : "\(artist) - \(title)")
        let stem = Self.sanitizeFileName(rawStem)
        return downloadsDir.appendingPathComponent("\(stem) [\(videoId)].\(fileExtension)")
    }

    /// Strips characters illegal on filesystems, trims whitespace/dots and
    /// caps length for APFS's 255-byte limit.
    nonisolated static func sanitizeFileName(_ name: String) -> String {
        var stem = name.replacingOccurrences(of: "/", with: "-")
        let illegal = CharacterSet(charactersIn: ":\\?%*|\"<>").union(.controlCharacters)
        stem = stem.components(separatedBy: illegal).joined(separator: "-")
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.utf8.count > 150 { stem = String(stem.dropLast()) }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return stem.isEmpty ? "Untitled" : stem
    }

    /// AAC transcode bitrate for the download quality preference.
    nonisolated static func transcodeBitrate(for quality: DownloadQuality) -> Int {
        switch quality {
        case .auto, .high: return 256_000
        case .standard: return 128_000
        }
    }

    @discardableResult
    func ensureDirectories() -> Bool {
        try? fileManager.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        return true
    }

    private func resolvedURL(for track: DownloadedTrackEntity) -> URL? {
        let stored = track.localPath
        let url: URL
        if stored.hasPrefix("/") {
            url = URL(fileURLWithPath: stored)
        } else {
            url = downloadsDir.appendingPathComponent(stored)
        }
        if fileManager.fileExists(atPath: url.path) { return url }

        let fileName = (stored as NSString).lastPathComponent
        if !fileName.isEmpty {
            let byName = downloadsDir.appendingPathComponent(fileName)
            if fileManager.fileExists(atPath: byName.path) { return byName }
        }

        return nil
    }

    private func storedPath(for url: URL) -> String {
        url.lastPathComponent
    }

    // MARK: - Reload / reconciliation

    /// Rebuilds the library from the database and the Downloads directory.
    /// Orphaned files are adopted, rows whose files vanished are dropped and
    /// stale absolute paths are rewritten relative to the current container.
    func reload() async {
        guard !isReloading else { return }
        isReloading = true
        let revision = downloadFileRevision
        defer {
            isReloading = false
            if revision != downloadFileRevision {
                Task { await reload() }
            }
        }

        ensureDirectories()
        let scanned = scanDownloadedFiles()

        var rebuilt: [String: DownloadedTrackEntity] = [:]
        let databaseTracks = await fetchAllFromDatabase()

        for track in databaseTracks {
            guard let url = resolvedURL(for: track) ?? scanned[track.id] else {
                _ = try? await DatabaseService.shared.delete(track)
                continue
            }
            var fixed = track
            fixed.localPath = storedPath(for: url)
            if fixed.localPath != track.localPath {
                try? await DatabaseService.shared.save(fixed)
            }
            rebuilt[fixed.id] = fixed
        }

        for (videoId, url) in scanned where rebuilt[videoId] == nil {
            let metadata = await songMetadata(for: videoId)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            let entity = DownloadedTrackEntity(
                id: videoId,
                title: metadata?.title ?? Self.displayTitle(from: url),
                artist: metadata?.artistName ?? "",
                duration: metadata?.duration ?? 0,
                thumbnailUrl: metadata?.thumbnailUrl,
                localPath: storedPath(for: url),
                downloadedAt: (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? Date()
            )
            _ = try? await DatabaseService.shared.insertOrReplace(entity)
            rebuilt[videoId] = entity
            Log.downloadManager.notice("Recovered orphaned download \(videoId) from \(url.lastPathComponent)")
        }

        guard revision == downloadFileRevision else { return }
        apply(rebuilt)
        isLoaded = true
    }

    func reconcileDownloadedFiles() async {
        await reload()
    }

    private func apply(_ newTracks: [String: DownloadedTrackEntity]) {
        tracksById = newTracks
        let sorted = newTracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
        if tracks != sorted { tracks = sorted }
        if persistedDownloadCount != newTracks.count { persistedDownloadCount = newTracks.count }
    }

    private func scanDownloadedFiles() -> [String: URL] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: downloadsDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [:] }

        var found: [String: URL] = [:]
        var dates: [String: Date] = [:]

        for url in urls where Self.audioFileExtensions.contains(url.pathExtension.lowercased()) {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard (values?.fileSize ?? 0) >= Self.minimumAudioBytes else { continue }
            guard let videoId = Self.videoId(from: url.lastPathComponent) else { continue }
            let modified = values?.contentModificationDate ?? .distantPast
            if let existingDate = dates[videoId], existingDate >= modified { continue }
            found[videoId] = url
            dates[videoId] = modified
        }
        return found
    }

    /// Extracts the video id from `Artist - Title [<id>].m4a`.
    nonisolated static func videoId(from fileName: String) -> String? {
        let base = (fileName as NSString).deletingPathExtension
        guard let range = base.range(of: #"\[([A-Za-z0-9_-]{6,})\]$"#, options: .regularExpression) else {
            return nil
        }
        let bracketed = base[range]
        return bracketed.dropFirst().dropLast().description
    }

    nonisolated private static func displayTitle(from url: URL) -> String {
        var base = (url.lastPathComponent as NSString).deletingPathExtension
        if let range = base.range(of: #"\s*\[[A-Za-z0-9_-]{6,}\]$"#, options: .regularExpression) {
            base.removeSubrange(range)
        }
        return base.isEmpty ? url.lastPathComponent : base
    }

    private func songMetadata(for videoId: String) async -> SongEntity? {
        try? await DatabaseService.shared.fetchOne(SongEntity.self, key: videoId)
    }
}

// MARK: - Download

extension DownloadManager {

    func isDownloadingPlaylist(_ id: PlaylistDownloadID, songs: [SongItem]) -> Bool {
        playlistDownloads[id] != nil || songs.contains {
            downloadTasks[$0.videoId]?.isCancelled == false && state(for: $0.videoId) != .completed
        }
    }

    func downloadPlaylist(_ id: PlaylistDownloadID, songs: [SongItem]) {
        guard !songs.isEmpty, playlistDownloads[id] == nil else { return }
        let token = UUID()
        let task = Task {
            defer {
                if playlistDownloads[id]?.token == token {
                    playlistDownloads.removeValue(forKey: id)
                }
            }
            for song in songs {
                guard !Task.isCancelled else { break }
                if !isDownloaded(videoId: song.videoId) {
                    await download(song: song)
                }
            }
        }
        playlistDownloads[id] = (token, task)
    }

    func cancelPlaylistDownload(_ id: PlaylistDownloadID, songs: [SongItem]) {
        playlistDownloads.removeValue(forKey: id)?.task.cancel()
        for song in songs { cancel(videoId: song.videoId) }
    }

    func download(song: SongItem, isAutomatic: Bool = false) async {
        let videoId = song.videoId
        while let active = downloadTasks[videoId] {
            guard active.isCancelled, !Task.isCancelled else { return }
            await active.value
        }
        guard !Task.isCancelled else { return }
        let task = Task {
            defer { downloadTasks.removeValue(forKey: videoId) }
            await performDownload(song: song, isAutomatic: isAutomatic)
        }
        downloadTasks[videoId] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor in
                guard self.downloadTasks[videoId]?.isCancelled == true else { return }
                self.cancel(videoId: videoId)
            }
        }
    }

    private func performDownload(song: SongItem, isAutomatic: Bool) async {
        let videoId = song.videoId
        guard !Task.isCancelled else { return }
        if let existing = await localURL(for: videoId),
           let size = try? existing.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size >= Self.minimumAudioBytes {
            downloads[videoId] = .completed
            if tracksById[videoId] == nil {
                await adoptExistingFile(at: existing, song: song)
            }
            return
        }
        guard !Task.isCancelled else { return }

        #if !targetEnvironment(macCatalyst)
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "audia-download-\(videoId)") {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        defer {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        }

        #endif
        lastReportedProgress.removeValue(forKey: videoId)
        let artist = song.artists.map(\.name).joined(separator: ", ")
        let downloadStart = CFAbsoluteTimeGetCurrent()
        Log.downloadManager.debug("Starting download: \(artist) - \(song.title) (\(videoId))")

        if SettingsStore.shared.wifiOnlyDownloads, !isOnWiFi {
            downloads[videoId] = .failed("Wi-Fi Only is enabled and you are not on Wi-Fi.")
            return
        }

        setProgress(0.02, for: videoId)

        var destinationURL: URL?
        do {
            try checkStorageLimit(adding: 1)
            async let artworkData = prefetchArtwork(from: song.thumbnailUrl)

            setProgress(0.05, for: videoId)
            let resolveStart = CFAbsoluteTimeGetCurrent()
            let result = try await PlaybackManager.shared.resolve(
                videoId: videoId,
                forDownload: true
            )
            try Task.checkCancellation()
            let resolveElapsed = CFAbsoluteTimeGetCurrent() - resolveStart
            let streamURL = result.streamUrl
            let mimeLower = result.mimeType.lowercased()
            let isAACStream = mimeLower.contains("mp4a") || mimeLower.contains("aac")
            let isOpusStream = mimeLower.contains("opus") || mimeLower.contains("webm")
            let targetExt = isAACStream ? "m4a" : (isOpusStream ? "mka" : "m4a")
            let destination = await fileURL(for: song, fileExtension: targetExt)
            try Task.checkCancellation()
            let fileURL = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(targetExt)")
            defer { try? fileManager.removeItem(at: fileURL) }
            Log.downloadManager.debug("RESOLVE \(String(format: "%.1f", resolveElapsed))s codec=\(result.mimeType) isAAC=\(isAACStream) isOpus=\(isOpusStream)")

            guard let url = URL(string: streamURL) else {
                throw DownloadError.invalidStreamURL
            }

            let tempDownload = fileManager.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(isAACStream ? "m4a" : "webm")")
            defer { try? fileManager.removeItem(at: tempDownload) }
            let dlStart = CFAbsoluteTimeGetCurrent()
            try await downloadToFile(
                from: url,
                to: tempDownload,
                videoId: videoId
            )
            let dlElapsed = CFAbsoluteTimeGetCurrent() - dlStart
            let dlSize = (try? tempDownload.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            Log.downloadManager.debug("DOWNLOAD \(String(format: "%.1f", dlElapsed))s \(dlSize / 1024)KB")

            let artwork = await artworkData
            try Task.checkCancellation()

            ensureDirectories()
            setProgress(0.88, for: videoId)
            let ffmpegStart = CFAbsoluteTimeGetCurrent()
            if isAACStream {
                // AVFoundation can open AAC/MP4; validate before remux.
                let validateStart = CFAbsoluteTimeGetCurrent()
                try await validateDownloadedFile(at: tempDownload)
                Log.downloadManager.debug("VALIDATE \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - validateStart))s")

                Log.downloadManager.debug("FFMPEG remux (AAC passthrough)...")
                try await attachMetadata(
                    to: tempDownload,
                    title: song.title,
                    artist: artist,
                    artworkData: artwork,
                    videoId: videoId
                )
                try fileManager.moveItem(at: tempDownload, to: fileURL)
            } else if isOpusStream {
                // Keep Opus bit-exact (-c:a copy) in a Matroska (.mka) container — zero re-encoding.
                Log.downloadManager.debug("FFMPEG remux (Opus bit-exact passthrough)...")
                try await remuxOpusBitExact(
                    inputURL: tempDownload,
                    outputURL: fileURL,
                    title: song.title,
                    artist: artist,
                    videoId: videoId
                )
                let validateStart = CFAbsoluteTimeGetCurrent()
                do {
                    try await validateDownloadedFile(at: fileURL)
                } catch {
                    try? fileManager.removeItem(at: fileURL)
                    throw error
                }
                Log.downloadManager.debug("VALIDATE \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - validateStart))s")
            } else {
                // Exotic non-AAC/non-Opus stream: transcode to high-bitrate AAC, then validate.
                Log.downloadManager.debug("FFMPEG transcode -> AAC...")
                try await processAudio(
                    TranscodeRequest(
                        inputURL: tempDownload,
                        outputURL: fileURL,
                        title: song.title,
                        artist: artist,
                        artworkData: artwork
                    ),
                    videoId: videoId
                )
                let validateStart = CFAbsoluteTimeGetCurrent()
                do {
                    try await validateDownloadedFile(at: fileURL)
                } catch {
                    try? fileManager.removeItem(at: fileURL)
                    throw error
                }
                Log.downloadManager.debug("VALIDATE \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - validateStart))s")
            }
            Log.downloadManager.debug("FFMPEG \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - ffmpegStart))s")

            try Task.checkCancellation()

            let fileSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try checkStorageLimit(adding: Int64(fileSize))
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: fileURL, to: destination)
            destinationURL = destination
            let entity = DownloadedTrackEntity(
                id: videoId,
                title: song.title,
                artist: artist,
                duration: song.duration,
                thumbnailUrl: song.thumbnailUrl,
                localPath: storedPath(for: destination),
                downloadedAt: Date()
            )
            downloads[videoId] = .completed
            await register(entity)
            // Cache lyrics alongside offline tracks so lyrics work without internet.
            let lyricTitle = song.title
            let lyricArtist = artist
            let lyricDuration = TimeInterval(song.duration)
            Task.detached(priority: .utility) {
                await LyricsService.shared.prefetchForOffline(
                    videoId: videoId,
                    title: lyricTitle,
                    artist: lyricArtist,
                    duration: lyricDuration
                )
            }
            lastReportedProgress.removeValue(forKey: videoId)
            let totalElapsed = CFAbsoluteTimeGetCurrent() - downloadStart
            Log.downloadManager.debug("DONE \(String(format: "%.1f", totalElapsed))s total: \(artist) - \(song.title)")
        } catch is CancellationError {
            lastReportedProgress.removeValue(forKey: videoId)
            if let destinationURL { try? fileManager.removeItem(at: destinationURL) }
            downloads[videoId] = .notStarted
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                lastReportedProgress.removeValue(forKey: videoId)
                if let destinationURL { try? fileManager.removeItem(at: destinationURL) }
                downloads[videoId] = .notStarted
                return
            }
            if downloads[videoId] != .completed, let destinationURL {
                try? fileManager.removeItem(at: destinationURL)
            }
            downloads[videoId] = .failed(userFacingDownloadError(error))
            if case DownloadError.storageLimitReached = error, !isAutomatic {
                NotificationCenter.default.post(name: .downloadStorageLimitReached, object: nil)
            }
            lastReportedProgress.removeValue(forKey: videoId)
            Log.downloadManager.error("Failed download \(videoId): \(error.localizedDescription)")
        }
    }

    private func adoptExistingFile(at url: URL, song: SongItem) async {
        let entity = DownloadedTrackEntity(
            id: song.videoId,
            title: song.title,
            artist: song.artists.map(\.name).joined(separator: ", "),
            duration: song.duration,
            thumbnailUrl: song.thumbnailUrl,
            localPath: storedPath(for: url),
            downloadedAt: (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? Date()
        )
        await register(entity)
    }

    func registerImportedTrack(_ entity: DownloadedTrackEntity) async {
        downloads[entity.id] = .completed
        await register(entity)
    }

    private func register(_ entity: DownloadedTrackEntity) async {
        downloadFileRevision &+= 1
        tracksById[entity.id] = entity
        apply(tracksById)
        do {
            try await DatabaseService.shared.insertOrReplace(entity)
        } catch {
            Log.downloadManager.error("Failed to persist download \(entity.id): \(error)")
        }
    }

    // MARK: - Validation & Errors

    private func validateDownloadedFile(at url: URL) async throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        let size = values.fileSize ?? 0
        // Real audio streams are well above this; error/HTML bodies are not.
        guard size >= Self.minimumAudioBytes else {
            Log.downloadManager.error("Downloaded file too small (\(size) bytes) — likely a dead stream URL")
            throw DownloadError.invalidStreamURL
        }

        let ext = url.pathExtension.lowercased()
        if ext == "m4a" || ext == "mp4" {
            let asset = AVURLAsset(url: url)
            let audioTracks: [AVAssetTrack]
            do {
                audioTracks = try await asset.loadTracks(withMediaType: .audio)
            } catch {
                Log.downloadManager.error("Cannot open downloaded file as audio: \(error.localizedDescription)")
                throw DownloadError.invalidStreamURL
            }
            guard !audioTracks.isEmpty else {
                Log.downloadManager.error("Downloaded file has no audio track — rejecting as invalid stream")
                throw DownloadError.invalidStreamURL
            }
        } else {
            let valid = await Task.detached(priority: .utility) {
                Self.validateWithFFmpeg(path: url.path)
            }.value
            guard valid else {
                Log.downloadManager.error("FFmpeg rejected downloaded audio file: \(url.lastPathComponent)")
                throw DownloadError.invalidStreamURL
            }
        }
    }

    nonisolated private static func validateWithFFmpeg(path: String) -> Bool {
        var fmtCtx: UnsafeMutablePointer<AVFormatContext>?
        guard avformat_open_input(&fmtCtx, path, nil, nil) >= 0, let fmt = fmtCtx else {
            if fmtCtx != nil { avformat_close_input(&fmtCtx) }
            return false
        }
        defer { avformat_close_input(&fmtCtx) }
        guard avformat_find_stream_info(fmt, nil) >= 0 else { return false }
        let streamIdx = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
        guard streamIdx >= 0 else { return false }
        var pkt = av_packet_alloc()
        defer { av_packet_free(&pkt) }
        guard let pkt else { return false }
        while av_read_frame(fmt, pkt) >= 0 {
            defer { av_packet_unref(pkt) }
            if pkt.pointee.stream_index == streamIdx && pkt.pointee.size > 0 {
                return true
            }
        }
        return false
    }

    private func userFacingDownloadError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "No internet connection."
            case .timedOut:
                return "The download timed out."
            default:
                break
            }
        }
        if let downloadError = error as? DownloadError {
            return downloadError.errorDescription ?? "Download failed. Try again."
        }
        let nsError = error as NSError
        if nsError.domain == AVFoundationErrorDomain {
            return "Could not process this track for offline playback. Try again."
        }
        return "Download failed. Try again."
    }

    // MARK: - State

    static func shouldRefreshPersistedLibrary(
        old: [String: DownloadState],
        new: [String: DownloadState]
    ) -> Bool {
        for (videoId, newState) in new {
            let oldState = old[videoId] ?? .notStarted
            if oldState == newState { continue }
            switch (oldState, newState) {
            case (.downloading, .completed), (.downloading, .failed),
                 (.completed, .notStarted), (.failed, .notStarted),
                 (.notStarted, .completed):
                return true
            default:
                continue
            }
        }
        for (videoId, oldState) in old where new[videoId] == nil {
            if case .completed = oldState { return true }
        }
        return false
    }

    func cancel(videoId: String) {
        guard downloads[videoId] != .completed, let task = downloadTasks[videoId] else { return }
        task.cancel()
        activeFFmpegSessions[videoId]?.session.cancel()
        if case .downloading = downloads[videoId] {
            downloads[videoId] = .notStarted
        }
        lastReportedProgress.removeValue(forKey: videoId)
    }

    private func cancelAllActiveDownloads() {
        let batches = playlistDownloads.values
        playlistDownloads.removeAll()
        for batch in batches { batch.task.cancel() }
        for videoId in downloadTasks.keys { cancel(videoId: videoId) }
    }

    private func setProgress(_ fraction: Double, for videoId: String) {
        let clamped = min(0.99, max(0, fraction))
        let last = lastReportedProgress[videoId] ?? -1
        guard clamped >= 0.99 || last < 0 || clamped - last >= 0.02 else { return }
        lastReportedProgress[videoId] = clamped
        downloads[videoId] = .downloading(clamped)
    }

    private func prefetchArtwork(from thumbnailUrl: String?) async -> Data? {
        let candidates = [
            ArtworkURLs.highRes(thumbnailUrl).flatMap { ArtworkURLs.maxResVariant($0) },
            ArtworkURLs.highRes(thumbnailUrl),
            thumbnailUrl
        ].compactMap { $0 }.compactMap(URL.init(string:))

        for url in candidates {
            guard !Task.isCancelled else { return nil }
            if let image = try? await ArtworkLoader.image(for: url) {
                return image.jpegData(compressionQuality: 0.92)
            }
        }
        return nil
    }

    // MARK: - File Transfer (Chunked HTTP Range)

    private static let downloadChunkSize: Int64 = 1_048_576 // 1 MiB — avoids YouTube's ~32 KB/s open-ended throttle
    private static let downloadUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
        "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private func downloadToFile(
        from url: URL,
        to destination: URL,
        videoId: String
    ) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        fileManager.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var offset: Int64 = 0
        var totalBytes: Int64?

        while true {
            try Task.checkCancellation()
            let chunkEnd: Int64
            if let totalBytes {
                if offset >= totalBytes { break }
                chunkEnd = min(offset + Self.downloadChunkSize - 1, totalBytes - 1)
            } else {
                chunkEnd = offset + Self.downloadChunkSize - 1
            }

            let requestedCount = chunkEnd - offset + 1
            let (data, response) = try await fetchChunk(
                url: url,
                start: offset,
                end: chunkEnd,
                using: session
            )

            guard !data.isEmpty else {
                if totalBytes == nil {
                    throw DownloadError.invalidStreamURL
                }
                break
            }

            try handle.write(contentsOf: data)
            offset += Int64(data.count)

            if response.statusCode == 200 {
                // Server ignored Range header and sent the full payload in one response.
                setProgress(0.85, for: videoId)
                break
            }

            if totalBytes == nil {
                totalBytes = AudiaStreamResolver.parseTotalSize(
                    from: response.value(forHTTPHeaderField: "Content-Range")
                )
            }

            if let totalBytes, totalBytes > 0 {
                let fraction = 0.05 + 0.80 * min(1.0, Double(offset) / Double(totalBytes))
                setProgress(fraction, for: videoId)
                if offset >= totalBytes { break }
            } else {
                let fraction = 0.05 + 0.80 * (1 - exp(-Double(offset) / 5_000_000))
                setProgress(fraction, for: videoId)
                if Int64(data.count) < requestedCount {
                    break
                }
            }
        }

        if let totalBytes, offset < totalBytes {
            Log.downloadManager.error("Incomplete download for \(videoId): got \(offset)/\(totalBytes) bytes")
            throw DownloadError.invalidStreamURL
        }
    }

    private func fetchChunk(
        url: URL,
        start: Int64,
        end: Int64,
        using session: URLSession
    ) async throws -> (Data, HTTPURLResponse) {
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue(Self.downloadUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw DownloadError.invalidStreamURL
                }
                if (200...299).contains(http.statusCode) {
                    return (data, http)
                }
                Log.downloadManager.error("Chunk HTTP \(http.statusCode) for bytes=\(start)-\(end)")
                if http.statusCode == 403 || http.statusCode == 416 {
                    throw DownloadError.httpRejected(http.statusCode)
                }
                lastError = DownloadError.httpRejected(http.statusCode)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as DownloadError {
                if case .httpRejected(let code) = error, code == 403 || code == 416 {
                    throw error
                }
                lastError = error
            } catch {
                lastError = error
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        throw lastError ?? DownloadError.invalidStreamURL
    }

    /// Runs FFmpeg off the main actor via the async API; optionally reports size stats.
    private func runFFmpeg(
        arguments: [String],
        videoId: String,
        onSize: (@MainActor (Int64) -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()
        let token = UUID()
        defer { activeFFmpegSessions.removeValue(forKey: videoId) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let lock = NSLock()
            var finished = false
            let finish: (Result<Void, Error>) -> Void = { result in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }

            let session = FFmpegKit.execute(
                withArgumentsAsync: arguments,
                withCompleteCallback: { session in
                    let rc = session?.getReturnCode()
                    if ReturnCode.isSuccess(rc) {
                        finish(.success(()))
                    } else if ReturnCode.isCancel(rc) {
                        finish(.failure(CancellationError()))
                    } else {
                        let output = session?.getOutput() ?? "unknown"
                        Log.downloadManager.debug("FFmpeg output: \(output)")
                        finish(.failure(NSError(
                            domain: "DownloadManager",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "FFmpeg processing failed"]
                        )))
                    }
                },
                withLogCallback: nil,
                withStatisticsCallback: { [weak self] statistics in
                    guard let statistics, let onSize else { return }
                    let size = Int64(statistics.getSize())
                    Task { @MainActor [weak self] in
                        guard let self, self.activeFFmpegSessions[videoId]?.token == token,
                              self.downloadTasks[videoId]?.isCancelled == false else { return }
                        onSize(size)
                    }
                }
            )

            if let session {
                activeFFmpegSessions[videoId] = (token, session)
                if Task.isCancelled { session.cancel() }
            } else {
                finish(.failure(DownloadError.transcodeFailed))
            }
        }
        try Task.checkCancellation()
    }

}

// MARK: - Delete & queries

extension DownloadManager {
    func delete(videoId: String) async {
        cancel(videoId: videoId)
        lastReportedProgress.removeValue(forKey: videoId)
        downloads[videoId] = .notStarted
        tracksById.removeValue(forKey: videoId)

        if let entity = try? await DatabaseService.shared.fetchOne(DownloadedTrackEntity.self, key: videoId) {
            if let url = resolvedURL(for: entity) {
                try? fileManager.removeItem(at: url)
            }
            _ = try? await DatabaseService.shared.delete(entity)
        }
        // Also remove any orphaned file matching this id.
        if let scanned = scanDownloadedFiles()[videoId] {
            try? fileManager.removeItem(at: scanned)
        }

        downloadFileRevision &+= 1
        apply(tracksById)
    }

    func deleteAll() async {
        cancelAllActiveDownloads()

        // Remove files directly so orphaned downloads are cleaned too.
        for url in scanDownloadedFiles().values {
            try? fileManager.removeItem(at: url)
        }
        let tracks = await fetchAllFromDatabase()
        for track in tracks {
            _ = try? await DatabaseService.shared.delete(track)
        }

        tracksById.removeAll()
        downloads.removeAll()
        lastReportedProgress.removeAll()
        downloadFileRevision &+= 1
        apply([:])
    }

    func removePlayedEpisodeDownload(videoId: String) async {
        guard SettingsStore.shared.removePlayedEpisodeDownloads,
              isDownloaded(videoId: videoId) || downloadTasks[videoId] != nil else { return }
        await delete(videoId: videoId)
    }

    // MARK: - Local URL Resolution

    func localURL(for videoId: String) async -> URL? {
        if let track = tracksById[videoId], let url = resolvedURL(for: track) {
            repairStoredPathIfNeeded(track, url: url)
            return url
        }

        guard let entity = try? await DatabaseService.shared.fetchOne(
            DownloadedTrackEntity.self,
            key: videoId
        ) else {
            if let cached = smartCacheURL(for: videoId) {
                try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
                return cached
            }
            Log.downloadManager.debug("localURL: no DB entity for \(videoId)")
            return nil
        }

        guard let url = resolvedURL(for: entity) else {
            Log.downloadManager.debug("localURL: \(videoId) file not found (stored=\(entity.localPath))")
            return nil
        }

        var fixed = entity
        fixed.localPath = storedPath(for: url)
        tracksById[fixed.id] = fixed
        if fixed.localPath != entity.localPath {
            try? await DatabaseService.shared.save(fixed)
        }
        apply(tracksById)
        return url
    }

    private func repairStoredPathIfNeeded(_ track: DownloadedTrackEntity, url: URL) {
        let current = storedPath(for: url)
        guard track.localPath != current else { return }
        var fixed = track
        fixed.localPath = current
        tracksById[fixed.id] = fixed
        apply(tracksById)
        Task { try? await DatabaseService.shared.save(fixed) }
    }

    // MARK: - Query Helpers

    func isDownloaded(videoId: String) -> Bool {
        tracksById[videoId] != nil
    }

    func fetchAll() async -> [DownloadedTrackEntity] {
        Array(tracksById.values)
    }

    func fetchAllSorted() async -> [DownloadedTrackEntity] {
        tracks
    }

    private func fetchAllFromDatabase() async -> [DownloadedTrackEntity] {
        (try? await DatabaseService.shared.fetchAll(DownloadedTrackEntity.self)) ?? []
    }

    var activeDownloads: [(videoId: String, progress: Double)] {
        downloads.compactMap { videoId, state in
            if case .downloading(let progress) = state {
                return (videoId, progress)
            }
            return nil
        }
        .sorted { $0.progress > $1.progress }
    }

    func totalStorageBytes() async -> Int64 {
        storageBytesOnDisk()
    }

    private func checkStorageLimit(adding bytes: Int64) throws {
        let limitMB = SettingsStore.shared.downloadLimitMB
        guard limitMB > 0 else { return }
        let limit = Int64(limitMB) * 1_000_000
        guard bytes <= limit - storageBytesOnDisk() else { throw DownloadError.storageLimitReached }
    }

    private func storageBytesOnDisk() -> Int64 {
        let files = (try? fileManager.contentsOfDirectory(
            at: downloadsDir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]
        )) ?? []
        var urls = Set(files.filter { Self.audioFileExtensions.contains($0.pathExtension.lowercased()) })
        urls.formUnion(tracksById.values.compactMap { resolvedURL(for: $0) })
        return urls.reduce(0) { total, url in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { return total }
            return total + Int64(values.fileSize ?? 0)
        }
    }

    func state(for videoId: String) -> DownloadState {
        if let state = downloads[videoId], state != .notStarted {
            return state
        }
        return tracksById[videoId] != nil ? .completed : .notStarted
    }

    private func ffmpegMetadataArgs(title: String, artist: String) -> [String] {
        ["-metadata", "title=\(title)", "-metadata", "artist=\(artist)"]
    }

    private func writeTempArtwork(_ data: Data?) throws -> URL? {
        guard let data else { return nil }
        let url = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        try data.write(to: url)
        return url
    }

    /// Uses ffmpeg to remux an existing AAC file with metadata (title/artist/artwork).
    /// `-c copy` avoids re-encoding — just copies the audio stream and injects metadata atoms.
    private func attachMetadata(
        to fileURL: URL,
        title: String,
        artist: String,
        artworkData: Data?,
        videoId: String
    ) async throws {
        let tempOutput = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let artworkURL = try writeTempArtwork(artworkData)
        defer {
            try? fileManager.removeItem(at: tempOutput)
            if let artworkURL {
                try? fileManager.removeItem(at: artworkURL)
            }
        }

        var args = ["-y", "-i", fileURL.path]
        if let artworkURL {
            args += [
                "-i", artworkURL.path,
                "-map", "0:a",
                "-map", "1",
                "-c:a", "copy",
                "-c:v", "mjpeg",
                "-disposition:v", "attached_pic"
            ]
        } else {
            args += ["-c", "copy"]
        }
        args += ffmpegMetadataArgs(title: title, artist: artist)
        args.append(tempOutput.path)

        try await runFFmpeg(arguments: args, videoId: videoId)
        try? fileManager.removeItem(at: fileURL)
        try fileManager.moveItem(at: tempOutput, to: fileURL)
    }

    /// Remuxes an Opus/WebM download bit-exact (`-c:a copy`) into Matroska audio (.mka)
    /// with title/artist metadata and zero lossy re-encoding.
    private func remuxOpusBitExact(
        inputURL: URL,
        outputURL: URL,
        title: String,
        artist: String,
        videoId: String
    ) async throws {
        let tempOutput = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mka")
        defer { try? fileManager.removeItem(at: tempOutput) }

        var args = [
            "-y",
            "-i", inputURL.path,
            "-map", "0:a",
            "-c:a", "copy"
        ]
        args += ffmpegMetadataArgs(title: title, artist: artist)
        args.append(tempOutput.path)

        try await runFFmpeg(arguments: args, videoId: videoId)
        try? fileManager.removeItem(at: outputURL)
        try fileManager.moveItem(at: tempOutput, to: outputURL)
    }

    /// Transcodes a non-AAC stream (Opus, etc.) to AAC with metadata using ffmpeg.
    private func processAudio(_ request: TranscodeRequest, videoId: String) async throws {
        let bitrate = Self.transcodeBitrate(for: SettingsStore.shared.downloadQuality)
        let tempOutput = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let artworkURL = try writeTempArtwork(request.artworkData)
        defer {
            try? fileManager.removeItem(at: tempOutput)
            if let artworkURL {
                try? fileManager.removeItem(at: artworkURL)
            }
        }

        var args = ["-y", "-i", request.inputURL.path]
        if let artworkURL {
            args += [
                "-i", artworkURL.path,
                "-map", "0:a",
                "-map", "1",
                "-c:a", "aac",
                "-b:a", "\(bitrate)",
                "-c:v", "mjpeg",
                "-disposition:v", "attached_pic"
            ]
        } else {
            args += ["-c:a", "aac", "-b:a", "\(bitrate)"]
        }
        args += ffmpegMetadataArgs(title: request.title, artist: request.artist)
        args.append(tempOutput.path)

        try await runFFmpeg(arguments: args, videoId: videoId)
        try? fileManager.removeItem(at: request.outputURL)
        try fileManager.moveItem(at: tempOutput, to: request.outputURL)
    }

    private struct TranscodeRequest {
        let inputURL: URL
        let outputURL: URL
        let title: String
        let artist: String
        let artworkData: Data?
    }
}

enum DownloadError: Error, LocalizedError {
    case invalidStreamURL
    case httpRejected(Int)
    case transcodeFailed
    case storageLimitReached

    var errorDescription: String? {
        switch self {
        case .invalidStreamURL:
            return "The stream URL returned by the server was invalid"
        case .httpRejected(let status):
            return "The media server rejected this download (HTTP \(status))."
        case .transcodeFailed:
            return "Could not convert this track for offline playback."
        case .storageLimitReached:
            return "Download storage limit reached. Free up space or raise the limit in Download Settings."
        }
    }
}

// MARK: - Smart Auto-Cache (Recently Played)

extension DownloadManager {
    func smartCacheURL(for videoId: String) -> URL? {
        guard fileManager.fileExists(atPath: smartCacheDir.path) else { return nil }
        let safe = Self.sanitizeFileName(videoId)
        let prefix = "\(safe)."
        guard let files = try? fileManager.contentsOfDirectory(
            at: smartCacheDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return files.first { url in
            url.lastPathComponent.hasPrefix(prefix)
                && Self.audioFileExtensions.contains(url.pathExtension.lowercased())
                && ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) >= Self.minimumAudioBytes
        }
    }

    func smartCacheByteCount() -> Int64 {
        guard let files = try? fileManager.contentsOfDirectory(
            at: smartCacheDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        return files.reduce(0) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    func clearSmartCache() {
        try? fileManager.removeItem(at: smartCacheDir)
    }

    func autoCacheIfNeeded(song: SongItem, streamUrl: String, mimeType: String) async {
        let settings = SettingsStore.shared
        guard settings.smartCacheEnabled, settings.smartCacheLimitMB > 0 else { return }
        if settings.wifiOnlyDownloads && !isOnWiFi { return }
        let videoId = song.videoId
        guard !videoId.isEmpty, !videoId.hasPrefix("local_") else { return }
        guard !isDownloaded(videoId: videoId),
              smartCacheURL(for: videoId) == nil,
              !smartCacheInflight.contains(videoId),
              let url = URL(string: streamUrl) else { return }

        smartCacheInflight.insert(videoId)
        defer { smartCacheInflight.remove(videoId) }

        try? fileManager.createDirectory(at: smartCacheDir, withIntermediateDirectories: true)
        let ext = (mimeType.lowercased().contains("mp4a") || mimeType.lowercased().contains("aac")) ? "m4a" : "webm"
        let safe = Self.sanitizeFileName(videoId)
        let dest = smartCacheDir.appendingPathComponent("\(safe).\(ext)")
        let temp = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        defer { try? fileManager.removeItem(at: temp) }

        do {
            try await downloadToFile(from: url, to: temp, videoId: videoId)
            let size = (try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size >= Self.minimumAudioBytes else { return }
            if fileManager.fileExists(atPath: dest.path) {
                try? fileManager.removeItem(at: dest)
            }
            try fileManager.moveItem(at: temp, to: dest)
            pruneSmartCacheIfNeeded()
        } catch {
            try? fileManager.removeItem(at: dest)
        }
    }

    func pruneSmartCacheIfNeeded() {
        let limitBytes = Int64(max(0, SettingsStore.shared.smartCacheLimitMB)) * 1_000_000
        guard limitBytes > 0 else { return }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: smartCacheDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries = urls.compactMap { url -> (url: URL, size: Int64, date: Date)? in
            guard let vals = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(vals.fileSize ?? 0), vals.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > limitBytes else { return }

        entries.sort { $0.date < $1.date }
        for entry in entries {
            guard total > limitBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

// MARK: - Environment

private struct DownloadManagerEnvironmentKey: EnvironmentKey {
    @MainActor static var defaultValue: DownloadManager { .shared }
}

extension EnvironmentValues {
    var downloadManager: DownloadManager {
        get { self[DownloadManagerEnvironmentKey.self] }
        set { self[DownloadManagerEnvironmentKey.self] = newValue }
    }
}
