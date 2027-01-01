//
//  AudiaStreamResolver.swift
//  Audia
//
//  Custom stream resolver over SwiftyTube's InnerTube transport that decodes
//  YouTube's `isDrc` flag, filters out dynamically compressed (DRC) tracks
//  whenever clean masters exist, prefers native stereo, and avoids forcing
//  AAC-only selection for bit-exact downloads.
//

import Foundation
import SwiftyTube

// MARK: - Extended Player Response Models

struct AudiaPlayerResponse: Decodable, Sendable {
    let playabilityStatus: PlayabilityStatus?
    let streamingData: AudiaStreamingData?
    let videoDetails: VideoDetails?
    let playbackTracking: PlaybackTracking?
}

struct AudiaStreamingData: Decodable, Sendable {
    let formats: [AudiaFormat]?
    let adaptiveFormats: [AudiaFormat]?
    let expiresInSeconds: String?
    let hlsManifestUrl: String?
}

struct AudiaAudioTrack: Decodable, Sendable {
    let id: String?
    let displayName: String?
    let audioIsDefault: Bool?
}

struct AudiaFormat: Decodable, Sendable {
    let itag: Int?
    let url: String?
    let mimeType: String?
    let bitrate: Int?
    let averageBitrate: Int?
    let width: Int?
    let height: Int?
    let contentLength: String?
    let quality: String?
    let audioQuality: String?
    let audioChannels: Int?
    let audioSampleRate: String?
    let approxDurationMs: String?
    let loudnessDb: Double?
    let isDrc: Bool?
    let audioTrack: AudiaAudioTrack?
    let signatureCipher: String?
    let cipher: String?

    var isAudioOnly: Bool {
        width == nil
    }

    var effectiveBitrate: Int {
        averageBitrate ?? bitrate ?? 0
    }

    var codec: String {
        guard let mimeType else { return "" }
        if let codecsRange = mimeType.range(of: "codecs=\"") {
            let afterPrefix = mimeType[codecsRange.upperBound...]
            if let endQuote = afterPrefix.firstIndex(of: "\"") {
                return String(afterPrefix[..<endQuote])
            }
        }
        return mimeType
    }

    var isAAC: Bool {
        let lower = codec.lowercased()
        let mime = (mimeType ?? "").lowercased()
        return lower.contains("mp4a") || lower.contains("aac") || mime.contains("mp4a")
    }

    var isOpus: Bool {
        codec.lowercased().contains("opus")
    }

    var asSwiftyTubeFormat: Format {
        // Minimal bridge via JSON only when needed; normally not required.
        let payload: [String: Any?] = [
            "itag": itag,
            "url": url,
            "mimeType": mimeType,
            "bitrate": bitrate,
            "width": width,
            "height": height,
            "contentLength": contentLength,
            "quality": quality,
            "averageBitrate": averageBitrate,
            "audioQuality": audioQuality,
            "audioChannels": audioChannels,
            "approxDurationMs": approxDurationMs,
            "loudnessDb": loudnessDb,
            "signatureCipher": signatureCipher,
            "cipher": cipher
        ]
        let compact = payload.compactMapValues { $0 }
        if let data = try? JSONSerialization.data(withJSONObject: compact),
           let decoded = try? JSONDecoder().decode(Format.self, from: data) {
            return decoded
        }
        return try! JSONDecoder().decode(Format.self, from: Data("{}".utf8))
    }
}

// MARK: - Audia Stream Resolver

enum AudiaStreamResolver: Sendable {
    static func resolveFirstValid(
        videoId: String,
        chain: [FallbackClient],
        audioQuality: AudioQuality,
        downloadQuality: DownloadQuality,
        preferredFormat: Format? = nil,
        forDownload: Bool,
        useCache: Bool,
        rejectedURL: String? = nil,
        using innerTube: InnerTubeClient,
        cache: StreamCache = .shared,
        providers: StreamResolveProviders
    ) async throws -> PlaybackResult {
        try Task.checkCancellation()
        if useCache, let cached = await cache.get(videoId: videoId) {
            return cached
        }

        var poTokenTask: Task<PoTokenResult?, Never>?
        if providers.poTokenProvider != nil,
           chain.contains(where: { $0.client.useWebPoTokens }) {
            poTokenTask = Task { await providers.poTokenProvider?(videoId) }
        }
        defer { poTokenTask?.cancel() }

        func poTokenOptions() async -> (poToken: String?, streamingDataPoToken: String?) {
            guard let poTokenTask else { return (nil, nil) }
            let resolved = await withTaskCancellationHandler {
                await poTokenTask.value
            } onCancel: {
                poTokenTask.cancel()
            }
            return (resolved?.playerRequestPoToken, resolved?.streamingDataPoToken)
        }

        var lastError: Error?

        for entry in chain {
            try Task.checkCancellation()
            var options = StreamResolveOptions(
                preferredFormat: preferredFormat,
                forDownload: forDownload,
                audioQuality: audioQuality,
                downloadQuality: downloadQuality
            )
            if entry.client.useWebPoTokens, poTokenTask != nil {
                let minted = await poTokenOptions()
                options.poToken = minted.poToken ?? options.poToken
                options.streamingDataPoToken = minted.streamingDataPoToken ?? options.streamingDataPoToken
            }

            do {
                try Task.checkCancellation()
                let result = try await resolveSingleClient(
                    videoId: videoId,
                    client: entry.client,
                    using: innerTube,
                    options: options,
                    providers: providers
                )

                guard result.streamUrl != rejectedURL else {
                    lastError = StreamError.validationFailed(result.clientName)
                    continue
                }

                if forDownload || !entry.skipValidation || rejectedURL != nil {
                    let valid = await Self.validateStreamRanges(
                        url: result.streamUrl,
                        onStreamRejection: providers.onStreamRejection
                    )
                    try Task.checkCancellation()
                    guard valid else {
                        lastError = StreamError.validationFailed(result.clientName)
                        Log.player.debug("\(result.clientName) Range validation failed, trying next")
                        continue
                    }
                }

                if !forDownload {
                    await cache.set(videoId: videoId, result: result)
                }
                return result
            } catch {
                try Task.checkCancellation()
                lastError = error
                Log.player.debug("\(entry.client.clientName) stream resolve failed: \(error.localizedDescription)")
            }
        }

        try Task.checkCancellation()
        if useCache, !forDownload, let expired = await cache.getExpired(videoId: videoId) {
            Log.player.notice("All clients failed for \(videoId), falling back to expired cache")
            return expired
        }
        throw lastError ?? StreamError.allClientsFailed
    }

    static func resolveSingleClient(
        videoId: String,
        client: YouTubeClient,
        using innerTube: InnerTubeClient,
        options: StreamResolveOptions,
        providers: StreamResolveProviders
    ) async throws -> PlaybackResult {
        let signatureTimestamp: Int? = client.useSignatureTimestamp
            ? await providers.signatureTimestamp?()
            : nil

        let response: AudiaPlayerResponse = try await innerTube.playerResponse(
            videoId: videoId,
            client: client,
            options: PlayerRequestOptions(
                signatureTimestamp: signatureTimestamp,
                poToken: options.poToken
            ),
            as: AudiaPlayerResponse.self
        )

        guard let playabilityStatus = response.playabilityStatus else {
            throw StreamError.unplayable(reason: "No playability status in response")
        }
        if playabilityStatus.status != "OK" {
            let reason = playabilityStatus.reason ?? "Unknown"
            guard client.skipPlayerResponseValidation else {
                throw StreamError.unplayable(reason: reason)
            }
        }

        guard let streamingData = response.streamingData else {
            throw StreamError.noStreams
        }

        let adaptiveFormats = streamingData.adaptiveFormats ?? []
        let allFormats = (streamingData.formats ?? []) + adaptiveFormats
        let maxVideoHeight = allFormats.compactMap(\.height).max() ?? 0
        let hasVideoContent = maxVideoHeight >= 480

        let selectedFormat: AudiaFormat
        if let preferred = options.preferredFormat,
           let fresh = adaptiveFormats.first(where: { $0.itag == preferred.itag }) {
            selectedFormat = fresh
        } else if options.forDownload,
                  let downloadFormat = selectBestDownloadFormat(
                    from: allFormats,
                    downloadQuality: options.downloadQuality
                  ) {
            selectedFormat = downloadFormat
        } else if let best = selectBestAudioFormat(
            from: allFormats,
            preference: options.audioQuality
        ) {
            selectedFormat = best
        } else {
            throw StreamError.noSuitableFormat
        }

        var finalStreamUrl = try await resolveFormatURL(selectedFormat, providers: providers)
        if let pot = options.streamingDataPoToken, client.useWebPoTokens {
            finalStreamUrl = appendingPoToken(to: finalStreamUrl, pot: pot)
        }

        let videoDetails = response.videoDetails
        let duration = videoDetails?.lengthSeconds.flatMap(Int.init)
        let musicVideoType = videoDetails?.musicVideoType

        let muxedFormat = selectBestMuxedVideoFormat(from: allFormats, preference: options.videoQuality)
        let muxedStreamUrl: String? = {
            guard let videoFormat = muxedFormat, let url = videoFormat.url, !url.isEmpty else {
                return nil
            }
            guard let pot = options.streamingDataPoToken, client.useWebPoTokens else {
                return url
            }
            return appendingPoToken(to: url, pot: pot)
        }()

        let result = PlaybackResult(
            streamUrl: finalStreamUrl,
            itag: selectedFormat.itag ?? 0,
            mimeType: selectedFormat.mimeType ?? "",
            bitrate: selectedFormat.effectiveBitrate,
            audioQuality: selectedFormat.audioQuality ?? "",
            videoId: videoDetails?.videoId ?? videoId,
            title: videoDetails?.title,
            author: videoDetails?.author,
            duration: duration,
            expiresInSeconds: streamingData.expiresInSeconds.flatMap(Int.init) ?? 0,
            clientName: client.clientName,
            musicVideoType: musicVideoType,
            hasVideoContent: hasVideoContent,
            muxedStreamUrl: muxedStreamUrl,
            muxedWidth: muxedFormat?.width,
            muxedHeight: muxedFormat?.height,
            loudnessDb: selectedFormat.loudnessDb
        )

        if let duration, let resolvedVideoId = videoDetails?.videoId {
            DurationCache.set(resolvedVideoId, duration)
        }

        await providers.resolvedFormatHandler?(ResolvedFormatInfo(
            videoId: result.videoId,
            itag: result.itag,
            mimeType: result.mimeType,
            codecs: selectedFormat.codec,
            bitrate: result.bitrate,
            contentLength: (selectedFormat.contentLength as NSString?)?.longLongValue ?? 0,
            loudnessDb: result.loudnessDb,
            playbackUrl: response.playbackTracking?.videostatsPlaybackUrl?.baseUrl
        ))

        Log.player.debug(
            "Resolved \(result.videoId) via \(client.clientName): itag=\(result.itag) codec=\(selectedFormat.codec) " +
            "bitrate=\(result.bitrate) isDrc=\(selectedFormat.isDrc == true) loudness=\(result.loudnessDb.map { String(format: "%.2f", $0) } ?? "nil")"
        )

        return result
    }

    static func resolveVideo(
        videoId: String,
        chain: [FallbackClient],
        audioQuality: AudioQuality,
        using innerTube: InnerTubeClient,
        providers: StreamResolveProviders
    ) async throws -> VideoStream {
        var lastError: Error?

        for entry in chain {
            do {
                let signatureTimestamp = entry.client.useSignatureTimestamp
                    ? await providers.signatureTimestamp?()
                    : nil

                let response: AudiaPlayerResponse = try await innerTube.playerResponse(
                    videoId: videoId,
                    client: entry.client,
                    options: PlayerRequestOptions(signatureTimestamp: signatureTimestamp),
                    as: AudiaPlayerResponse.self
                )

                guard let streamingData = response.streamingData else {
                    lastError = StreamError.noStreams
                    continue
                }
                if let status = response.playabilityStatus?.status, status != "OK" {
                    lastError = StreamError.unplayable(reason: response.playabilityStatus?.reason ?? status)
                    continue
                }

                let hlsURL = streamingData.hlsManifestUrl
                let allFormats = (streamingData.formats ?? []) + (streamingData.adaptiveFormats ?? [])

                if let muxed = selectBestMuxedVideoFormat(from: allFormats),
                   let url = muxed.url, !url.isEmpty {
                    return .muxed(url)
                }

                if let video = selectBestVideoOnlyFormat(from: allFormats),
                   let videoURL = video.url, !videoURL.isEmpty,
                   let audio = selectBestAudioFormat(from: allFormats, preference: audioQuality) {
                    let audioURL = try await resolveFormatURL(audio, providers: providers)
                    let duration = response.videoDetails?.lengthSeconds.flatMap(Int.init)
                    return .split(video: videoURL, audio: audioURL, duration: duration)
                }

                if let hlsURL, !hlsURL.isEmpty {
                    return .hls(hlsURL)
                }
            } catch {
                lastError = error
            }
        }

        throw lastError ?? StreamError.noSuitableFormat
    }

    // MARK: - Format Selection (Non-DRC & Bit-Exact)

    static func selectBestAudioFormat(
        from formats: [AudiaFormat],
        preference: AudioQuality = .auto
    ) -> AudiaFormat? {
        guard var pool = cleanAudioPool(from: formats) else { return nil }

        if preference != .auto {
            let tier = qualityTier(for: preference)
            let tierFormats = pool.filter { qualityRank($0.audioQuality) == tier }
            if !tierFormats.isEmpty {
                pool = tierFormats
            }
        }

        return pool.max { formatScore($0) < formatScore($1) }
    }

    static func selectBestDownloadFormat(
        from formats: [AudiaFormat],
        downloadQuality: DownloadQuality
    ) -> AudiaFormat? {
        guard var pool = cleanAudioPool(from: formats) else { return nil }

        // Keep bit-exact Opus or AAC without forcing lower-bitrate AAC.
        // For `.standard`, target ~128 kbps streams rather than ultra-low 48-70 kbps tiers.
        if downloadQuality == .standard {
            let mediumTier = pool.filter {
                let br = $0.effectiveBitrate
                return br >= 96_000 && br <= 165_000
            }
            if !mediumTier.isEmpty {
                pool = mediumTier
            } else {
                let capped = pool.filter { $0.effectiveBitrate <= 165_000 }
                if !capped.isEmpty {
                    pool = capped
                }
            }
            return pool.max { formatScore($0) < formatScore($1) }
        }

        return pool.max { formatScore($0) < formatScore($1) }
    }

    private static func cleanAudioPool(from formats: [AudiaFormat]) -> [AudiaFormat]? {
        var audioFormats = formats.filter { $0.isAudioOnly }
        if audioFormats.isEmpty {
            audioFormats = formats.filter { $0.audioChannels != nil }
        }
        guard !audioFormats.isEmpty else { return nil }

        let fetchable = audioFormats.filter {
            ($0.url?.isEmpty == false) || $0.signatureCipher != nil || $0.cipher != nil
        }
        var pool = fetchable.isEmpty ? audioFormats : fetchable

        // Prefer non-DRC streams whenever available so dynamic range isn't squashed.
        let nonDrc = pool.filter { $0.isDrc != true }
        if !nonDrc.isEmpty {
            pool = nonDrc
        }

        // Prefer default/original audio track when dubbed tracks exist.
        let defaultTracks = pool.filter { $0.audioTrack?.audioIsDefault == true }
        if !defaultTracks.isEmpty {
            pool = defaultTracks
        }

        // Prefer true 2-channel stereo when present (avoid forced multichannel downmixes or mono).
        let stereo = pool.filter { ($0.audioChannels ?? 2) == 2 }
        if !stereo.isEmpty {
            pool = stereo
        }

        return pool
    }

    private static func formatScore(_ format: AudiaFormat) -> Int {
        let qualityScore = qualityRank(format.audioQuality) * 10_000
        let channels = format.audioChannels ?? 2
        let channelScore = (channels == 2 ? 2 : 1) * 1_000
        // Modest +12 kbps-equivalent tiebreaker for Opus so a low-bitrate Opus (e.g. 111 kbps)
        // never beats a significantly higher-bitrate AAC (e.g. 129 kbps).
        let codecScore = format.isOpus ? 12 : (format.isAAC ? 0 : -10)
        let bitrateScore = format.effectiveBitrate / 1000
        return qualityScore + channelScore + codecScore + bitrateScore
    }

    private static func qualityTier(for preference: AudioQuality) -> Int {
        switch preference {
        case .high: return 3
        case .medium: return 2
        case .low: return 1
        case .auto: return 0
        }
    }

    private static func qualityRank(_ quality: String?) -> Int {
        switch quality {
        case "AUDIO_QUALITY_HIGH": return 3
        case "AUDIO_QUALITY_MEDIUM": return 2
        case "AUDIO_QUALITY_LOW": return 1
        default: return 0
        }
    }

    // MARK: - Video Helpers

    private static func selectBestMuxedVideoFormat(
        from formats: [AudiaFormat],
        preference: VideoQuality = .auto
    ) -> AudiaFormat? {
        let muxed = formats.filter {
            !$0.isAudioOnly
                && $0.width != nil && $0.height != nil
                && $0.audioChannels != nil
                && ($0.url?.isEmpty == false)
        }
        guard !muxed.isEmpty else { return nil }
        let h264 = muxed.filter {
            $0.codec.lowercased().contains("avc") || $0.mimeType?.lowercased().contains("mp4") == true
        }
        let pool = h264.isEmpty ? muxed : h264
        guard let target = preference.height else {
            return pool.max { videoScore($0) < videoScore($1) }
        }
        let atOrBelow = pool.filter { ($0.height ?? 0) <= target }
        if atOrBelow.isEmpty {
            return pool.min { ($0.height ?? Int.max) < ($1.height ?? Int.max) }
        }
        return atOrBelow.max { videoScore($0) < videoScore($1) }
    }

    private static func selectBestVideoOnlyFormat(from formats: [AudiaFormat]) -> AudiaFormat? {
        let videoOnly = formats.filter {
            !$0.isAudioOnly
                && $0.width != nil && $0.height != nil
                && $0.audioChannels == nil
                && ($0.url?.isEmpty == false)
        }
        guard !videoOnly.isEmpty else { return nil }
        let h264 = videoOnly.filter {
            $0.codec.lowercased().contains("avc") || $0.mimeType?.lowercased().contains("mp4") == true
        }
        let pool = h264.isEmpty ? videoOnly : h264
        return pool.max { videoScore($0) < videoScore($1) }
    }

    private static func videoScore(_ format: AudiaFormat) -> Int {
        (format.width ?? 0) * 10 + (format.height ?? 0) * 10 + format.effectiveBitrate / 1000
    }

    // MARK: - URL / Cipher Helpers

    private static func resolveFormatURL(
        _ format: AudiaFormat,
        providers: StreamResolveProviders
    ) async throws -> String {
        if let url = format.url, !url.isEmpty {
            return url
        }
        if let cipherText = format.signatureCipher ?? format.cipher,
           let cipherURL = providers.cipherURL,
           let playerJs = providers.playerJs {
            return try await cipherURL(cipherText, await playerJs())
        }
        throw StreamError.noStreamUrl
    }

    private static func appendingPoToken(to url: String, pot: String) -> String {
        let encoded = pot.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pot
        return url.contains("?") ? "\(url)&pot=\(encoded)" : "\(url)?pot=\(encoded)"
    }

    // MARK: - Range Validation (Start + Mid + End)

    /// Validates that a stream serves not only the initial 1 KiB (`bytes=0-1023`),
    /// but also mid-track and tail byte ranges. Certain clients (e.g. ANDROID_VR 1.65.10)
    /// return HTTP 206 for the first 512 KiB and HTTP 403 for subsequent ranges.
    static func validateStreamRanges(
        url urlString: String,
        onStreamRejection: (@Sendable () async -> Void)? = nil
    ) async -> Bool {
        guard let url = URL(string: urlString) else { return false }

        guard let firstStatus = await probeByteRange(url: url, start: 0, end: 1023) else {
            return false
        }
        if firstStatus.statusCode == 403 {
            await onStreamRejection?()
            return false
        }
        guard (200...299).contains(firstStatus.statusCode) else {
            return false
        }

        // Only multi-chunk media hosts need mid/end verification.
        guard let totalSize = firstStatus.totalSize, totalSize > 600_000 else {
            return true
        }

        let midStart = totalSize / 2
        let tailStart = max(0, totalSize - 1024)
        let probes: [(Int64, Int64)] = [
            (midStart, min(totalSize - 1, midStart + 1023)),
            (tailStart, totalSize - 1)
        ]

        for (start, end) in probes {
            guard let probe = await probeByteRange(url: url, start: start, end: end) else {
                return false
            }
            if probe.statusCode == 403 {
                await onStreamRejection?()
                return false
            }
            guard (200...299).contains(probe.statusCode) else {
                return false
            }
        }
        return true
    }

    private struct RangeProbeResult {
        let statusCode: Int
        let totalSize: Int64?
    }

    private static func probeByteRange(url: URL, start: Int64, end: Int64) async -> RangeProbeResult? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
                "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            let totalSize = parseTotalSize(from: http.value(forHTTPHeaderField: "Content-Range"))
            return RangeProbeResult(statusCode: http.statusCode, totalSize: totalSize)
        } catch {
            return nil
        }
    }

    static func parseTotalSize(from contentRange: String?) -> Int64? {
        guard let contentRange,
              let slashIndex = contentRange.lastIndex(of: "/") else { return nil }
        let totalPart = contentRange[contentRange.index(after: slashIndex)...]
            .trimmingCharacters(in: .whitespaces)
        guard totalPart != "*" else { return nil }
        return Int64(totalPart)
    }
}
