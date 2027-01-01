//
//  LockScreenAnimatedArtwork.swift
//  Audia
//
//  Provides iOS 26+ `MPMediaItemAnimatedArtwork` (3:4 portrait + 1:1 square)
//  so supported Lock Screens display the full-bleed Apple Music-style Now Playing canvas.
//

import Foundation
import MediaPlayer
import SwiftUI
import UIKit

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import CoreImage

enum LockScreenAnimatedArtwork {
    private static var lastSquareKey: String?
    private static var lastSquareImage: UIImage?

    /// Applies iOS 26+ 3:4 full-bleed animated artwork to `info` for expanded Lock Screen canvases.
    /// Intentionally does NOT set `MPNowPlayingInfoProperty1x1AnimatedArtwork`: iOS displays a blank
    /// gray placeholder while a 1:1 animated MP4 is generated, whereas `MPMediaItemPropertyArtwork`
    /// renders the crisp square cover instantaneously at `0:00` with zero delay.
    static func apply(to info: inout [String: Any], trackID: String, thumbnailVersion: Int, image: UIImage) {
        guard #available(iOS 26.0, *) else { return }
        info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
        let supported = Set(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)
        let artworkID = "\(trackID)_v\(thumbnailVersion)_v9"

        if supported.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = LockScreenAnimatedArtworkBuilder.shared.makeAnimatedArtwork(
                artworkID: "\(artworkID)_3x4",
                image: image,
                aspect: .portrait3x4
            )
        }
    }

    /// Returns a clean, letterbox-trimmed 1:1 square image for `MPMediaItemPropertyArtwork`
    /// so Lock Screen cards, Control Center, Dynamic Island, and CarPlay never display black bars.
    /// Cached per `(trackID, thumbnailVersion)` so repeated metadata publishes stay instantaneous.
    static func squareArtwork(
        from source: UIImage,
        trackID: String? = nil,
        thumbnailVersion: Int? = nil,
        targetDimension: CGFloat = 1200
    ) -> UIImage {
        let cacheKey = trackID.map { "\($0)_v\(thumbnailVersion ?? 0)" }
        if let cacheKey, cacheKey == lastSquareKey, let cached = lastSquareImage {
            return cached
        }
        let trimmed = LockScreenImageHelper.trimLetterboxBars(from: source)
        let side = min(targetDimension, max(trimmed.size.width, trimmed.size.height, 600))
        let targetSize = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            ctx.cgContext.setFillColor(UIColor.black.cgColor)
            ctx.cgContext.fill(CGRect(origin: .zero, size: targetSize))
            let imgW = max(1, trimmed.size.width)
            let imgH = max(1, trimmed.size.height)
            let scale = max(targetSize.width / imgW, targetSize.height / imgH)
            let drawW = imgW * scale
            let drawH = imgH * scale
            let drawX = (targetSize.width - drawW) * 0.5
            let drawY = (targetSize.height - drawH) * 0.5
            trimmed.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }
        if let cacheKey {
            lastSquareKey = cacheKey
            lastSquareImage = rendered
        }
        return rendered
    }
}

private enum LockScreenImageHelper {
    /// Detects and trims uniform black letterbox/pillarbox bars (common on YouTube `hqdefault.jpg` thumbnails).
    static func trimLetterboxBars(from image: UIImage) -> UIImage {
        guard let cg = normalizeToCGImage(image) else { return image }
        let width = cg.width
        let height = cg.height
        guard width >= 64, height >= 64 else { return image }

        // Only inspect non-square images or images likely to have black bars.
        let sampleW = 64
        let sampleH = 64
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        func rowIsBlack(_ y: Int) -> Bool {
            var brightCount = 0
            for x in 0..<sampleW {
                let idx = (y * sampleW + x) * 4
                let r = Int(pixels[idx])
                let g = Int(pixels[idx + 1])
                let b = Int(pixels[idx + 2])
                if r > 22 || g > 22 || b > 22 {
                    brightCount += 1
                    if brightCount > 2 { return false }
                }
            }
            return true
        }

        func colIsBlack(_ x: Int) -> Bool {
            var brightCount = 0
            for y in 0..<sampleH {
                let idx = (y * sampleW + x) * 4
                let r = Int(pixels[idx])
                let g = Int(pixels[idx + 1])
                let b = Int(pixels[idx + 2])
                if r > 22 || g > 22 || b > 22 {
                    brightCount += 1
                    if brightCount > 2 { return false }
                }
            }
            return true
        }

        var top = 0
        while top < sampleH / 4 && rowIsBlack(top) { top += 1 }
        var bottom = sampleH - 1
        while bottom > (sampleH * 3) / 4 && rowIsBlack(bottom) { bottom -= 1 }
        var left = 0
        while left < sampleW / 4 && colIsBlack(left) { left += 1 }
        var right = sampleW - 1
        while right > (sampleW * 3) / 4 && colIsBlack(right) { right -= 1 }

        // Require meaningful bars (> 4%) before cropping so genuinely dark album borders stay intact.
        let cropTop = top >= 3 ? CGFloat(top) / CGFloat(sampleH) : 0
        let cropBottom = (sampleH - 1 - bottom) >= 3 ? CGFloat(sampleH - 1 - bottom) / CGFloat(sampleH) : 0
        let cropLeft = left >= 3 ? CGFloat(left) / CGFloat(sampleW) : 0
        let cropRight = (sampleW - 1 - right) >= 3 ? CGFloat(sampleW - 1 - right) / CGFloat(sampleW) : 0

        guard cropTop > 0 || cropBottom > 0 || cropLeft > 0 || cropRight > 0 else {
            return image
        }

        let x = (cropLeft * CGFloat(width)).rounded()
        let y = (cropTop * CGFloat(height)).rounded()
        let w = max(1, CGFloat(width) - x - (cropRight * CGFloat(width)).rounded())
        let h = max(1, CGFloat(height) - y - (cropBottom * CGFloat(height)).rounded())

        guard w > CGFloat(width) * 0.45, h > CGFloat(height) * 0.45,
              let cropped = cg.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else {
            return image
        }
        return UIImage(cgImage: cropped, scale: 1.0, orientation: .up)
    }

    /// Estimates perceived luminance (0...1) from a downsampled 16x16 bitmap.
    static func averageLuminance(of cg: CGImage) -> CGFloat {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0.35 }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var sum: Double = 0
        let count = side * side
        for i in 0..<count {
            let idx = i * 4
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return CGFloat(sum / Double(count))
    }

    static func normalizeToCGImage(_ image: UIImage) -> CGImage? {
        if let cg = image.cgImage, image.imageOrientation == .up {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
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

    // Seamless 3-second ambient breathing loop @ 20 fps (fast encode, smooth loop)
    private let fps: Int32 = 20
    private let durationSeconds: Int = 3

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = caches.appendingPathComponent("LockScreenAnimatedArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        previewCache.countLimit = 12
        // Purge older v1-v8 videos so upgraded v9 zoomed 3:4 optical-blur canvases render fresh.
        if let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for file in files where !file.lastPathComponent.contains("_v9_") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private var activeAnimatedArtworks: [String: MPMediaItemAnimatedArtwork] = [:]

    func makeAnimatedArtwork(artworkID: String, image: UIImage, aspect: Aspect) -> MPMediaItemAnimatedArtwork {
        let safeID = artworkID.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        if let existing = activeAnimatedArtworks[safeID] {
            return existing
        }
        let targetSize = aspect.outputSize
        let cacheKey = "\(safeID)" as NSString

        // Pre-render t=0 preview synchronously only on demand (and cache it so repeat fetches are instant).
        let fileURL = cacheDirectory.appendingPathComponent("\(safeID).mp4")

        let artwork = MPMediaItemAnimatedArtwork(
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
        if activeAnimatedArtworks.count > 12 {
            activeAnimatedArtworks.removeAll()
        }
        activeAnimatedArtworks[safeID] = artwork
        return artwork
    }

    // MARK: - Frame Composition

    /// Renders a clean, vibrant 3:4 (`1080×1440`) canvas with zero horizontal cropping and zero dark seams:
    /// - The artwork fits edge-to-edge horizontally (square covers stay complete — no side cutoff).
    /// - Top & bottom extensions use `CIImage.clampedToExtent()` + soft Gaussian blur at true source brightness
    ///   (no black vignettes, no darkened tint bars), so iOS 26 samples pure matching colors behind the clock
    ///   and media player card.
    /// - The sharp cover feathers smoothly over ~10% at its top & bottom edges directly into the blurred bleed.
    private func renderBaseFrame(from rawSource: UIImage, size: CGSize, aspect: Aspect) -> UIImage? {
        let source = LockScreenImageHelper.trimLetterboxBars(from: rawSource)
        guard LockScreenImageHelper.normalizeToCGImage(source) != nil else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        guard aspect == .portrait3x4 else {
            return renderer.image { ctx in
                ctx.cgContext.setFillColor(UIColor.black.cgColor)
                ctx.cgContext.fill(CGRect(origin: .zero, size: size))
                drawAspectFill(source, in: CGRect(origin: .zero, size: size))
            }
        }

        // Gently zoom (~1.16×) so 1:1 covers fill taller toward 3:4 portrait while keeping
        // soft 2-stage blurred bleed at top & bottom (minimal ~8% crop per side).
        let zoomFactor: CGFloat = 1.16
        let srcW = max(1, source.size.width)
        let srcH = max(1, source.size.height)
        let imgAspect = srcH / srcW
        let drawWidth = size.width * zoomFactor
        let fitHeight = min(size.height, drawWidth * imgAspect)
        let fitRect = CGRect(
            x: (size.width - drawWidth) * 0.5,
            y: (size.height - fitHeight) * 0.5,
            width: drawWidth,
            height: fitHeight
        )
        let needsVerticalBleed = fitHeight < size.height - 2

        let blurredBleed = makeTwoStageOpticalBleed(from: source, fitRect: fitRect, canvasSize: size)
        let heroImage = needsVerticalBleed
            ? makeCosineFeatheredHero(from: source, targetSize: fitRect.size, featherFraction: 0.22)
            : nil

        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.interpolationQuality = .high

            // 1. 2-stage optical blur bleed extending the artwork's exact edge colors at true brightness.
            if let blurredBleed {
                UIImage(cgImage: blurredBleed).draw(in: CGRect(origin: .zero, size: size))
            } else {
                drawAspectFill(source, in: CGRect(origin: .zero, size: size))
            }

            // 2. Crisp hero artwork centered horizontally, dissolving via cosine S-curve into the bleed.
            if let heroImage {
                heroImage.draw(in: fitRect)
            } else {
                drawAspectFill(source, in: fitRect)
            }

            // 3. Minimal dithering grain to prevent 8-bit H.264 banding without altering colors.
            drawSubtleGrain(in: cg, size: size)
        }
    }

    /// 2-stage optical blur bleed:
    /// - Far creamy layer (`radius: 92`, `saturation: 1.16`) fills the outer clock & media card zones.
    /// - Near mid-blur layer (`radius: 26`, `saturation: 1.10`) hugs the cover edges and dissolves smoothly
    ///   into the wide blur via a cosine S-curve — giving smooth Apple Music–style optical depth.
    private func makeTwoStageOpticalBleed(from source: UIImage, fitRect: CGRect, canvasSize: CGSize) -> CGImage? {
        let fitFormat = UIGraphicsImageRendererFormat()
        fitFormat.scale = 1.0
        fitFormat.opaque = true
        let fitImage = UIGraphicsImageRenderer(size: fitRect.size, format: fitFormat).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            drawAspectFill(source, in: CGRect(origin: .zero, size: fitRect.size))
        }
        guard let fitCG = fitImage.cgImage else { return nil }

        let offsetX = fitRect.minX
        let offsetY = (canvasSize.height - fitRect.height) * 0.5
        let clampedPlaced = CIImage(cgImage: fitCG)
            .clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        let canvasRect = CGRect(origin: .zero, size: canvasSize)
        let wideBlurCI = clampedPlaced
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.16,
                kCIInputBrightnessKey: 0.0
            ])
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 92])
            .cropped(to: canvasRect)

        let midBlurCI = clampedPlaced
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.10,
                kCIInputBrightnessKey: 0.0
            ])
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 26])
            .cropped(to: canvasRect)

        guard let wideCG = ciContext.createCGImage(wideBlurCI, from: canvasRect),
              let midCG = ciContext.createCGImage(midBlurCI, from: canvasRect) else {
            return ciContext.createCGImage(wideBlurCI, from: canvasRect)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let composite = UIGraphicsImageRenderer(size: canvasSize, format: format).image { ctx in
            let cg = ctx.cgContext
            UIImage(cgImage: wideCG).draw(in: canvasRect)

            // Mask mid-blur so it wraps softly around the hero zone and melts away toward top/bottom edges.
            let midMasked = UIGraphicsImageRenderer(size: canvasSize, format: {
                let f = UIGraphicsImageRendererFormat()
                f.scale = 1.0
                f.opaque = false
                return f
            }()).image { mCtx in
                UIImage(cgImage: midCG).draw(in: canvasRect)
                let mcg = mCtx.cgContext
                let fadeStart = max(0.05, min(0.45, (fitRect.minY + fitRect.height * 0.14) / max(1, canvasSize.height)))
                if let grad = makeCosineMaskGradient(
                    topEnd: fadeStart,
                    bottomStart: 1.0 - fadeStart,
                    sampleCount: 16
                ) {
                    mcg.saveGState()
                    mcg.setBlendMode(.destinationIn)
                    mcg.drawLinearGradient(
                        grad,
                        start: .zero,
                        end: CGPoint(x: 0, y: canvasSize.height),
                        options: []
                    )
                    mcg.restoreGState()
                }
            }
            midMasked.draw(in: canvasRect)
            _ = cg
        }
        return composite.cgImage
    }

    /// Feathers the top & bottom edges of the crisp hero artwork using a multi-stop cosine S-curve
    /// (zero derivative at both ends — no visible linear "crease" line).
    private func makeCosineFeatheredHero(
        from source: UIImage,
        targetSize: CGSize,
        featherFraction: CGFloat
    ) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let f = max(0.05, min(0.32, featherFraction))

        return UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            drawAspectFill(source, in: CGRect(origin: .zero, size: targetSize))

            let cg = ctx.cgContext
            guard let grad = makeCosineMaskGradient(
                topEnd: f,
                bottomStart: 1.0 - f,
                sampleCount: 16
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

    /// Builds a smooth cosine ease-in/out vertical alpha mask gradient:
    /// `0.0 → topEnd` rises smoothly `0 → 1`, stays `1` across the middle,
    /// `bottomStart → 1.0` falls smoothly `1 → 0`.
    private func makeCosineMaskGradient(
        topEnd: CGFloat,
        bottomStart: CGFloat,
        sampleCount: Int
    ) -> CGGradient? {
        var colors: [CGColor] = []
        var locations: [CGFloat] = []
        let n = max(4, sampleCount)
        let clampedTop = max(0.01, min(0.49, topEnd))
        let clampedBot = max(clampedTop + 0.02, min(0.99, bottomStart))

        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let alpha = 0.5 - 0.5 * cos(t * .pi)
            colors.append(UIColor.white.withAlphaComponent(alpha).cgColor)
            locations.append(t * clampedTop)
        }
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let alpha = 0.5 + 0.5 * cos(t * .pi)
            colors.append(UIColor.white.withAlphaComponent(alpha).cgColor)
            locations.append(clampedBot + t * (1.0 - clampedBot))
        }
        return CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: locations
        )
    }

    /// Draws subtle deterministic monochrome film grain (~1.8% opacity) to break up OLED gradient banding.
    private func drawSubtleGrain(in cg: CGContext, size: CGSize) {
        let tileSize = 128
        var bytes = [UInt8](repeating: 0, count: tileSize * tileSize)
        var seed: UInt64 = 0xA511_E9B3_5D2C_1793
        for i in 0..<bytes.count {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            bytes[i] = UInt8((seed >> 33) & 0xFF)
        }
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let tile = CGImage(
                  width: tileSize,
                  height: tileSize,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: tileSize,
                  space: graySpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else { return }

        cg.saveGState()
        cg.setAlpha(0.010)
        cg.setBlendMode(.overlay)
        cg.draw(tile, in: CGRect(origin: .zero, size: size), byTiling: true)
        cg.restoreGState()
    }

    private func drawVerticalColorGradient(
        in cg: CGContext,
        size: CGSize,
        stops: [(CGFloat, UIColor)]
    ) {
        drawVerticalColorGradient(in: cg, rect: CGRect(origin: .zero, size: size), stops: stops)
    }

    private func drawVerticalColorGradient(
        in cg: CGContext,
        rect: CGRect,
        stops: [(CGFloat, UIColor)]
    ) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = stops.map { $0.1.cgColor } as CFArray
        let locations = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
        cg.saveGState()
        cg.clip(to: rect)
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.minX, y: rect.maxY),
            options: []
        )
        cg.restoreGState()
    }

    private func drawVerticalVignette(in cg: CGContext, size: CGSize, stops: [(CGFloat, CGFloat)]) {
        drawVerticalVignette(in: cg, rect: CGRect(origin: .zero, size: size), stops: stops)
    }

    private func drawVerticalVignette(in cg: CGContext, rect: CGRect, stops: [(CGFloat, CGFloat)]) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = stops.map { UIColor.black.withAlphaComponent($0.1).cgColor } as CFArray
        let locations = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
        cg.saveGState()
        cg.clip(to: rect)
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.minX, y: rect.maxY),
            options: []
        )
        cg.restoreGState()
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
                AVVideoAverageBitRateKey: 4_500_000,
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
                // Subtle Apple Music-style ambient breathing (starts and ends at exact 1.0x).
                let phase = (Double(frameIdx) / Double(totalFrames)) * (.pi * 2.0)
                let wave = 0.5 - 0.5 * cos(phase)
                let zoom = CGFloat(1.0 + wave * 0.018)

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
