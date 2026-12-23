//
//  LockScreenAnimatedArtwork.swift
//  Audia
//
//  Provides iOS 26+ `MPMediaItemAnimatedArtwork` (3:4 portrait + 1:1 square)
//  so supported Lock Screens display the full-bleed Apple Music-style Now Playing canvas.
//

import Foundation
import MediaPlayer
import UIKit

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import CoreImage

enum LockScreenAnimatedArtwork {
    /// Applies iOS 26+ animated artwork entries (3:4 full-bleed + 1:1 square) to `info`.
    /// No-ops cleanly on iOS versions earlier than iOS 26 or when the platform does not support the keys.
    static func apply(to info: inout [String: Any], trackID: String, thumbnailVersion: Int, image: UIImage) {
        guard #available(iOS 26.0, *) else { return }
        let supported = Set(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)
        let artworkID = "\(trackID)_v\(thumbnailVersion)_v2"

        if supported.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = LockScreenAnimatedArtworkBuilder.shared.makeAnimatedArtwork(
                artworkID: "\(artworkID)_3x4",
                image: image,
                aspect: .portrait3x4
            )
        }
        if supported.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork) {
            info[MPNowPlayingInfoProperty1x1AnimatedArtwork] = LockScreenAnimatedArtworkBuilder.shared.makeAnimatedArtwork(
                artworkID: "\(artworkID)_1x1",
                image: image,
                aspect: .square1x1
            )
        }
    }
}

@available(iOS 26.0, *)
private final class LockScreenAnimatedArtworkBuilder {
    static let shared = LockScreenAnimatedArtworkBuilder()

    enum Aspect: String {
        case portrait3x4 = "3x4"
        case square1x1 = "1x1"

        var outputSize: CGSize {
            switch self {
            case .portrait3x4: return CGSize(width: 1080, height: 1440)
            case .square1x1: return CGSize(width: 1080, height: 1080)
            }
        }
    }

    private let workQueue = DispatchQueue(label: "com.akshayysk.Audia.lockScreenArt", qos: .utility)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let previewCache = NSCache<NSString, UIImage>()
    private let cacheDirectory: URL
    private let maxCachedVideos = 28

    // Seamless 4-second ambient breathing loop @ 24 fps
    private let fps: Int32 = 24
    private let durationSeconds: Int = 4

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = caches.appendingPathComponent("LockScreenAnimatedArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        previewCache.countLimit = 12
        // Purge older v1 videos that had the inverted CGImage mask bug.
        if let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for file in files where !file.lastPathComponent.contains("_v2_") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func makeAnimatedArtwork(artworkID: String, image: UIImage, aspect: Aspect) -> MPMediaItemAnimatedArtwork {
        let safeID = artworkID.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let targetSize = aspect.outputSize
        let cacheKey = "\(safeID)" as NSString

        // Pre-render t=0 preview synchronously only on demand (and cache it so repeat fetches are instant).
        let fileURL = cacheDirectory.appendingPathComponent("\(safeID).mp4")

        return MPMediaItemAnimatedArtwork(
            artworkID: safeID,
            previewImageRequestHandler: { [weak self] _, completion in
                guard let self else {
                    completion(nil)
                    return
                }
                if let cached = self.previewCache.object(forKey: cacheKey) {
                    completion(cached)
                    return
                }
                self.workQueue.async {
                    let preview = self.renderBaseFrame(from: image, size: targetSize, aspect: aspect)
                    if let preview {
                        self.previewCache.setObject(preview, forKey: cacheKey)
                    }
                    completion(preview)
                }
            },
            videoAssetFileURLRequestHandler: { [weak self] _, completion in
                guard let self else {
                    completion(nil)
                    return
                }
                self.workQueue.async {
                    if FileManager.default.fileExists(atPath: fileURL.path) {
                        // Touch modification date for LRU-style pruning.
                        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
                        completion(fileURL)
                        return
                    }

                    guard let baseFrame = self.previewCache.object(forKey: cacheKey)
                        ?? self.renderBaseFrame(from: image, size: targetSize, aspect: aspect) else {
                        completion(nil)
                        return
                    }
                    self.previewCache.setObject(baseFrame, forKey: cacheKey)

                    let ok = self.writeLoopingMP4(baseFrame: baseFrame, to: fileURL, size: targetSize)
                    if ok {
                        self.pruneCacheIfNeeded()
                        completion(fileURL)
                    } else {
                        try? FileManager.default.removeItem(at: fileURL)
                        completion(nil)
                    }
                }
            }
        )
    }

    // MARK: - Frame Composition

    /// Renders a seamless portrait (3:4) or square (1:1) frame with blurred ambient fill
    /// and feathered sharp album art so subjects stay framed nicely behind the Lock Screen clock & card.
    private func renderBaseFrame(from source: UIImage, size: CGSize, aspect: Aspect) -> UIImage? {
        guard let cgSource = normalizeToCGImage(source) else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let blurredBG = makeBlurredBackground(cgSource: cgSource, size: size)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            // 1. Ambient blurred full-bleed background
            if let blurredBG {
                UIImage(cgImage: blurredBG).draw(in: CGRect(origin: .zero, size: size))
            } else {
                drawAspectFill(source, in: CGRect(origin: .zero, size: size))
            }

            // 2. Sharp hero cover layer
            switch aspect {
            case .portrait3x4:
                // Full-width uncropped hero cover centered slightly above mid-screen
                // so the shrunk top clock and bottom frosted player card dissolve seamlessly into the art.
                let heroWidth = size.width
                let imgAspect = max(0.35, source.size.height / max(1, source.size.width))
                let heroHeight = min(size.height * 0.82, heroWidth * imgAspect)
                let heroY = max(0, (size.height * 0.44) - (heroHeight * 0.5))
                let heroRect = CGRect(x: 0, y: heroY, width: heroWidth, height: heroHeight)

                if let feathered = makeFeatheredImage(from: source, targetSize: heroRect.size) {
                    feathered.draw(in: heroRect)
                } else {
                    drawAspectFill(source, in: heroRect)
                }

                // Subtle top & bottom readability vignette matching Apple Music's Lock Screen polish.
                drawVerticalVignette(
                    in: cg,
                    size: size,
                    stops: [
                        (0.0, 0.30),
                        (0.18, 0.08),
                        (0.62, 0.02),
                        (0.84, 0.24),
                        (1.0, 0.46)
                    ]
                )

            case .square1x1:
                drawAspectFill(source, in: CGRect(origin: .zero, size: size))
            }
        }
    }

    private func makeBlurredBackground(cgSource: CGImage, size: CGSize) -> CGImage? {
        let ciImage = CIImage(cgImage: cgSource)
        let srcExtent = ciImage.extent
        let scaleX = size.width / max(1, srcExtent.width)
        let scaleY = size.height / max(1, srcExtent.height)
        let scale = max(scaleX, scaleY) * 1.18

        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let offsetX = (size.width - scaled.extent.width) * 0.5 - scaled.extent.origin.x
        let offsetY = (size.height - scaled.extent.height) * 0.5 - scaled.extent.origin.y
        let centered = scaled.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        let saturated = centered
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.32,
                kCIInputBrightnessKey: -0.05
            ])
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 64])
            .cropped(to: CGRect(origin: .zero, size: size))

        return ciContext.createCGImage(saturated, from: CGRect(origin: .zero, size: size))
    }

    /// Renders `source` filling `targetSize` with TRUE feathered top & bottom alpha edges
    /// using `destinationIn` blending (middle ~68% 100% razor-sharp opaque, edges fade smoothly to transparent).
    private func makeFeatheredImage(from source: UIImage, targetSize: CGSize) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)

        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: targetSize)
            drawAspectFill(source, in: rect)

            // Apply vertical alpha feather using destinationIn so white alpha=1 keeps the center
            // completely sharp & opaque while alpha=0 fades the top/bottom smoothly into the blur.
            let cg = ctx.cgContext
            let colors = [
                UIColor.white.withAlphaComponent(0.0).cgColor,
                UIColor.white.withAlphaComponent(0.65).cgColor,
                UIColor.white.withAlphaComponent(1.0).cgColor,
                UIColor.white.withAlphaComponent(1.0).cgColor,
                UIColor.white.withAlphaComponent(0.65).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor
            ] as CFArray
            let locations: [CGFloat] = [0.0, 0.09, 0.19, 0.79, 0.90, 1.0]
            guard let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: locations
            ) else { return }

            cg.saveGState()
            cg.setBlendMode(.destinationIn)
            cg.drawLinearGradient(
                grad,
                start: .zero,
                end: CGPoint(x: 0, y: targetSize.height),
                options: []
            )
            cg.restoreGState()
        }
    }

    private func drawVerticalVignette(in cg: CGContext, size: CGSize, stops: [(CGFloat, CGFloat)]) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = stops.map { UIColor.black.withAlphaComponent($0.1).cgColor } as CFArray
        let locations = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
        cg.drawLinearGradient(
            gradient,
            start: .zero,
            end: CGPoint(x: 0, y: size.height),
            options: []
        )
    }

    private func drawAspectFill(_ image: UIImage, in rect: CGRect) {
        let imgW = max(1, image.size.width)
        let imgH = max(1, image.size.height)
        let scale = max(rect.width / imgW, rect.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawX = rect.origin.x + (rect.width - drawW) * 0.5
        let drawY = rect.origin.y + (rect.height - drawH) * 0.5
        image.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
    }

    private func normalizeToCGImage(_ image: UIImage) -> CGImage? {
        if let cg = image.cgImage, image.imageOrientation == .up {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }

    // MARK: - Looping H.264 MP4 Encoding

    private func writeLoopingMP4(baseFrame: UIImage, to url: URL, size: CGSize) -> Bool {
        guard let cgBase = baseFrame.cgImage else { return false }

        let tempURL = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else {
            return false
        }

        let width = Int(size.width)
        let height = Int(size.height)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 3_600_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: Int(fps)
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: bufferAttributes
        )

        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = Int(fps) * durationSeconds
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        for frameIdx in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
            }

            guard let pool = adaptor.pixelBufferPool else {
                writer.cancelWriting()
                return false
            }
            var pixelBufferOut: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut) == kCVReturnSuccess,
                  let pixelBuffer = pixelBufferOut else {
                writer.cancelWriting()
                return false
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer),
               let cg = CGContext(
                   data: baseAddr,
                   width: width,
                   height: height,
                   bitsPerComponent: 8,
                   bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                   space: colorSpace,
                   bitmapInfo: bitmapInfo
               ) {
                // Smooth, subtle Apple Music-style breathing zoom (starts and ends at exact 1.0x).
                let phase = (Double(frameIdx) / Double(totalFrames)) * (.pi * 2.0)
                let wave = 0.5 - 0.5 * cos(phase)
                let zoom = CGFloat(1.0 + wave * 0.032)

                let drawW = size.width * zoom
                let drawH = size.height * zoom
                let drawX = (size.width - drawW) * 0.5
                let drawY = (size.height - drawH) * 0.5

                cg.interpolationQuality = .high
                cg.draw(cgBase, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let pts = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
            if !adaptor.append(pixelBuffer, withPresentationTime: pts) {
                writer.cancelWriting()
                return false
            }
        }

        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            semaphore.signal()
        }
        semaphore.wait()

        guard writer.status == .completed else { return false }

        try? FileManager.default.removeItem(at: url)
        do {
            try FileManager.default.moveItem(at: tempURL, to: url)
            return true
        } catch {
            return false
        }
    }

    private func pruneCacheIfNeeded() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > maxCachedVideos else { return }

        let sorted = urls.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        let excess = sorted.prefix(urls.count - maxCachedVideos)
        for file in excess {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
#endif
