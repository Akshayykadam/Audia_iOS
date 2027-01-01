//
//  LocalAudioImporter.swift
//  Audia
//

import AVFoundation
import CryptoKit
import Foundation
import GRDB
import UniformTypeIdentifiers

enum LocalAudioImporter {
    static let supportedTypes: [UTType] = [
        .audio, .mp3, .mpeg4Audio, .wav, .aiff
    ]

    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aac", "opus", "aiff", "mka"
    ]

    struct ImportResult: Sendable {
        let importedCount: Int
        let failedCount: Int
    }

    static func importFiles(from urls: [URL]) async -> ImportResult {
        var imported = 0
        var failed = 0
        for url in urls {
            do {
                let ok = try await importSingleFile(from: url)
                if ok { imported += 1 } else { failed += 1 }
            } catch {
                Log.downloadManager.error("Local import failed for \(url.lastPathComponent): \(error.localizedDescription)")
                failed += 1
            }
        }
        return ImportResult(importedCount: imported, failedCount: failed)
    }

    private static func importSingleFile(from sourceURL: URL) async throws -> Bool {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return false }

        let fileSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let digest = SHA256.hash(data: Data("\(sourceURL.lastPathComponent)_\(fileSize)".utf8))
        let shortHash = digest.compactMap { String(format: "%02x", $0) }.joined().prefix(12)
        let localId = "local_\(shortHash)"

        let asset = AVURLAsset(url: sourceURL)
        let durationTime = (try? await asset.load(.duration)) ?? .zero
        let durationSec = max(0, Int(round(CMTimeGetSeconds(durationTime).isFinite ? CMTimeGetSeconds(durationTime) : 0)))
        let metadataItems = (try? await asset.load(.commonMetadata)) ?? []

        var title = sourceURL.deletingPathExtension().lastPathComponent
        var artist = "Local File"
        var album: String?
        var artworkData: Data?

        for item in metadataItems {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle:
                if let value = try? await item.load(.stringValue), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    title = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case .commonKeyArtist:
                if let value = try? await item.load(.stringValue), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    artist = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case .commonKeyAlbumName:
                if let value = try? await item.load(.stringValue), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    album = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case .commonKeyArtwork:
                if let data = try? await item.load(.dataValue), !data.isEmpty {
                    artworkData = data
                }
            default:
                break
            }
        }

        let destination = await DownloadManager.shared.displayDestinationURL(
            title: title,
            artist: artist,
            videoId: localId,
            fileExtension: ext
        )
        await DownloadManager.shared.ensureDirectories()
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: sourceURL, to: destination)

        var thumbnailUrl: String?
        if let artworkData {
            let artDir = AudiaStorage.dataDirectory.appendingPathComponent("LocalArtwork", isDirectory: true)
            try? fm.createDirectory(at: artDir, withIntermediateDirectories: true)
            let artURL = artDir.appendingPathComponent("\(localId).jpg")
            try? artworkData.write(to: artURL, options: .atomic)
            thumbnailUrl = artURL.absoluteString
        }

        let approxBitrate: Int = (durationSec > 0 && fileSize > 0)
            ? Int((Double(fileSize) * 8.0) / Double(durationSec))
            : 0

        let songEntity = SongEntity(
            id: localId,
            title: title,
            artistName: artist,
            albumName: album,
            duration: durationSec,
            thumbnailUrl: thumbnailUrl,
            liked: false,
            totalPlayTime: 0,
            inLibrary: nil,
            libraryAddToken: "",
            libraryRemoveToken: "",
            isEpisode: false,
            isUploaded: true,
            isVideo: false,
            createDate: Date(),
            modifyDate: Date()
        )
        try await DatabaseService.shared.insertOrReplace(songEntity)

        let formatEntity = FormatEntity(
            id: localId,
            itag: 0,
            mimeType: "audio/\(ext)",
            codecs: ext,
            bitrate: approxBitrate,
            sampleRate: 44_100,
            contentLength: Int64(fileSize),
            loudnessDb: nil,
            perceptualLoudnessDb: nil,
            playbackUrl: nil
        )
        try await DatabaseService.shared.insertOrReplace(formatEntity)

        let downloadEntity = DownloadedTrackEntity(
            id: localId,
            title: title,
            artist: artist,
            duration: durationSec,
            thumbnailUrl: thumbnailUrl,
            localPath: destination.lastPathComponent,
            downloadedAt: Date()
        )
        await DownloadManager.shared.registerImportedTrack(downloadEntity)
        return true
    }
}
