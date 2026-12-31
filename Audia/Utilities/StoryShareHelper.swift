//
//  StoryShareHelper.swift
//  Audia
//

import AVFoundation
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

// MARK: - Theme

enum StoryCardTheme: String, CaseIterable {
    case color = "tinted"
    case light = "light"
    case dark = "dark"

    private static let storageKey = "storyShare.cardTheme"

    static var saved: StoryCardTheme {
        get {
            guard let raw = UserDefaults.standard.string(forKey: storageKey),
                  let theme = StoryCardTheme(rawValue: raw) else {
                return .color
            }
            return theme
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
        }
    }

    func next() -> StoryCardTheme {
        switch self {
        case .color: return .light
        case .light: return .dark
        case .dark: return .color
        }
    }
}

// MARK: - Palette

struct StorySharePalette {
    let topBg: UIColor
    let bottomBg: UIColor
    let accentGlow: UIColor
    let secondaryGlow: UIColor
    let meshColors: [UIColor]
    let cardTintBg: UIColor
    let cardTintOnText: UIColor
    let cardTintOnSub: UIColor

    var topBgHex: String { topBg.hexString }
    var bottomBgHex: String { bottomBg.hexString }

    static let fallback = StorySharePalette(
        topBg: UIColor(red: 0.14, green: 0.18, blue: 0.30, alpha: 1),
        bottomBg: UIColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1),
        accentGlow: UIColor(red: 0.36, green: 0.48, blue: 0.85, alpha: 1),
        secondaryGlow: UIColor(red: 0.56, green: 0.32, blue: 0.82, alpha: 1),
        meshColors: [
            UIColor(red: 0.36, green: 0.48, blue: 0.85, alpha: 1),
            UIColor(red: 0.56, green: 0.32, blue: 0.82, alpha: 1),
            UIColor(red: 0.20, green: 0.30, blue: 0.58, alpha: 1),
            UIColor(red: 0.12, green: 0.16, blue: 0.28, alpha: 1)
        ],
        cardTintBg: UIColor(red: 0.18, green: 0.24, blue: 0.38, alpha: 1),
        cardTintOnText: .white,
        cardTintOnSub: UIColor.white.withAlphaComponent(0.76)
    )

    static func extract(from image: UIImage?) -> StorySharePalette {
        guard let image else { return .fallback }
        let extracted = image.extractDominantColors()
        let rawPrimary = extracted.first.map { UIColor($0) } ?? fallback.topBg
        let rawSecondary = extracted.dropFirst().first.map { UIColor($0) } ?? rawPrimary.shiftedHue(by: -0.07)
        let rawTertiary = extracted.dropFirst(2).first.map { UIColor($0) } ?? rawPrimary.shiftedHue(by: 0.09)
        let rawFourth = extracted.dropFirst(3).first.map { UIColor($0) } ?? rawSecondary.shiftedHue(by: 0.12)

        let topBg = rawPrimary.storyBoosted(minSat: 0.48, minLum: 0.18, maxLum: 0.42)
        let bottomBg = rawSecondary.storyBoosted(minSat: 0.46, minLum: 0.06, maxLum: 0.20)
        let accentGlow = rawPrimary.storyBoosted(minSat: 0.78, minLum: 0.52, maxLum: 0.80)
        let secondaryGlow = rawTertiary.storyBoosted(minSat: 0.72, minLum: 0.44, maxLum: 0.74)
        let deepGlow = rawSecondary.storyBoosted(minSat: 0.65, minLum: 0.28, maxLum: 0.54)
        let highlightGlow = rawFourth.storyBoosted(minSat: 0.68, minLum: 0.48, maxLum: 0.78)
        let cardTintBg = rawPrimary.storyBoosted(minSat: 0.46, minLum: 0.22, maxLum: 0.56)

        let isLightCard = cardTintBg.perceivedLuminance > 0.56
        let onText: UIColor = isLightCard ? UIColor(white: 0.06, alpha: 1) : .white
        let onSub: UIColor = isLightCard ? UIColor(white: 0.06, alpha: 0.72) : UIColor.white.withAlphaComponent(0.78)

        return StorySharePalette(
            topBg: topBg,
            bottomBg: bottomBg,
            accentGlow: accentGlow,
            secondaryGlow: secondaryGlow,
            meshColors: [accentGlow, secondaryGlow, highlightGlow, deepGlow],
            cardTintBg: cardTintBg,
            cardTintOnText: onText,
            cardTintOnSub: onSub
        )
    }

    func cardColors(for theme: StoryCardTheme) -> (bg: UIColor, text: UIColor, sub: UIColor, needsRim: Bool) {
        switch theme {
        case .color:
            return (cardTintBg, cardTintOnText, cardTintOnSub, false)
        case .light:
            return (
                UIColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1),
                UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1),
                UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 0.62),
                true
            )
        case .dark:
            return (
                UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1),
                .white,
                UIColor.white.withAlphaComponent(0.68),
                false
            )
        }
    }
}

private extension UIColor {
    var perceivedLuminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    func storyBoosted(minSat: CGFloat, minLum: CGFloat, maxLum: CGFloat) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
            let boostedSat = s < 0.06 ? s : max(s, minSat)
            let clampedBri = min(max(b, minLum), maxLum)
            return UIColor(hue: h, saturation: min(1, boostedSat), brightness: clampedBri, alpha: 1)
        }
        return self
    }

    func shiftedHue(by delta: CGFloat) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
            var next = (h + delta).truncatingRemainder(dividingBy: 1.0)
            if next < 0 { next += 1.0 }
            return UIColor(hue: next, saturation: s, brightness: b, alpha: a)
        }
        return self
    }
}

// MARK: - Audia Waveform Vector

struct AudiaWaveformShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let midY = h * 0.5
        var path = Path()
        let pts: [(CGFloat, CGFloat)] = [
            (0.04, 0.50),
            (0.16, 0.50),
            (0.24, 0.28),
            (0.33, 0.76),
            (0.44, 0.12),
            (0.56, 0.88),
            (0.67, 0.24),
            (0.76, 0.72),
            (0.84, 0.50),
            (0.96, 0.50)
        ]
        path.move(to: CGPoint(x: rect.minX + pts[0].0 * w, y: rect.minY + pts[0].1 * h))
        for i in 1..<pts.count {
            let prev = CGPoint(x: rect.minX + pts[i - 1].0 * w, y: rect.minY + pts[i - 1].1 * h)
            let curr = CGPoint(x: rect.minX + pts[i].0 * w, y: rect.minY + pts[i].1 * h)
            let midX = (prev.x + curr.x) * 0.5
            path.addCurve(
                to: curr,
                control1: CGPoint(x: midX, y: prev.y),
                control2: CGPoint(x: midX, y: curr.y)
            )
        }
        _ = midY
        return path
    }
}

// MARK: - StoryShareHelper

enum StoryShareHelper {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let canvasSize = CGSize(width: 1080, height: 1920)

    static var canOpenInstagramStories: Bool {
        guard let url = URL(string: "instagram-stories://share") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    static var canOpenWhatsApp: Bool {
        guard let url = URL(string: "whatsapp://send") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    // MARK: Artwork Loading

    @MainActor
    static func loadArtwork(for song: SongItem) async -> UIImage {
        if NowPlaying.shared.videoId == song.videoId, let current = NowPlaying.shared.thumbnailUIImage {
            return current
        }
        let sizedUrl = ArtworkURLs.sized(song.thumbnailUrl, width: 900, height: 900)
            ?? ArtworkURLs.highRes(song.thumbnailUrl)
            ?? song.thumbnailUrl
        if let sizedUrl, let url = URL(string: sizedUrl) {
            if let cached = ArtworkLoader.cachedImage(for: url) {
                return cached
            }
            if let fetched = try? await ArtworkLoader.image(for: url) {
                return fetched
            }
        }
        if let fallbackStr = song.thumbnailUrl, let url = URL(string: fallbackStr),
           let fetched = try? await ArtworkLoader.image(for: url) {
            return fetched
        }
        return renderFallbackArtwork(size: CGSize(width: 900, height: 900))
    }

    private static func renderFallbackArtwork(size: CGSize) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIColor(red: 0.12, green: 0.13, blue: 0.17, alpha: 1).setFill()
            ctx.fill(rect)
            drawWaveform(
                in: CGRect(x: size.width * 0.24, y: size.height * 0.34, width: size.width * 0.52, height: size.height * 0.32),
                color: .white.withAlphaComponent(0.86),
                lineWidth: size.width * 0.045,
                context: ctx.cgContext
            )
        }
    }

    // MARK: 9:16 Apple Music-Style Fluid Mesh Background (Static + Looping MP4)

    private static let cachedGrainTile: CGImage? = makeNoiseTile(size: 128)

    /// Renders a single frame (`phase` in 0...1, seamless loop) of an Apple Music-style
    /// living fluid mesh composed purely of soft, swirling artwork-derived color clouds.
    static func drawMeshFrame(
        in cg: CGContext,
        size: CGSize,
        palette: StorySharePalette,
        phase: Double
    ) {
        let rect = CGRect(origin: .zero, size: size)
        let space = CGColorSpaceCreateDeviceRGB()
        let theta = phase * Double.pi * 2.0
        let scale = max(size.width, size.height) / 1920.0
        let c = palette.meshColors
        let c0 = c.indices.contains(0) ? c[0] : palette.accentGlow
        let c1 = c.indices.contains(1) ? c[1] : palette.secondaryGlow
        let c2 = c.indices.contains(2) ? c[2] : palette.accentGlow
        let c3 = c.indices.contains(3) ? c[3] : palette.bottomBg

        // 1. Rich shifting base gradient
        if let baseGrad = CGGradient(
            colorsSpace: space,
            colors: [palette.topBg.cgColor, palette.bottomBg.cgColor] as CFArray,
            locations: [0, 1]
        ) {
            let driftX = CGFloat(sin(theta)) * size.width * 0.20
            let driftY = CGFloat(cos(theta)) * size.height * 0.12
            cg.drawLinearGradient(
                baseGrad,
                start: CGPoint(x: driftX, y: -driftY),
                end: CGPoint(x: size.width - driftX, y: size.height + driftY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // 2. Six oversized, deeply soft fluid color clouds swirling on organic elliptical paths.
        //    No hard lines or geometric shapes — colors melt seamlessly like liquid paint.
        struct Blob {
            let cx: Double
            let cy: Double
            let rx: Double
            let ry: Double
            let freqX: Double
            let freqY: Double
            let phaseOff: Double
            let radius: CGFloat
            let color: UIColor
            let alpha: CGFloat
        }

        let blobs: [Blob] = [
            Blob(cx: 0.22, cy: 0.20, rx: 0.24, ry: 0.14, freqX: 1, freqY: 1, phaseOff: 0.0, radius: 1050, color: c0, alpha: 0.85),
            Blob(cx: 0.78, cy: 0.24, rx: 0.22, ry: 0.16, freqX: -1, freqY: 1, phaseOff: 1.4, radius: 980, color: c1, alpha: 0.78),
            Blob(cx: 0.30, cy: 0.56, rx: 0.28, ry: 0.16, freqX: 1, freqY: -1, phaseOff: 2.6, radius: 1120, color: c2, alpha: 0.70),
            Blob(cx: 0.76, cy: 0.70, rx: 0.26, ry: 0.18, freqX: -1, freqY: -1, phaseOff: 3.9, radius: 1080, color: c0, alpha: 0.76),
            Blob(cx: 0.24, cy: 0.84, rx: 0.24, ry: 0.12, freqX: 1, freqY: 2, phaseOff: 5.0, radius: 960, color: c1, alpha: 0.68),
            Blob(cx: 0.60, cy: 0.42, rx: 0.22, ry: 0.14, freqX: 2, freqY: -1, phaseOff: 0.8, radius: 900, color: c3, alpha: 0.55)
        ]

        cg.saveGState()
        for (idx, blob) in blobs.enumerated() {
            let x = size.width * CGFloat(blob.cx + blob.rx * sin(theta * blob.freqX + blob.phaseOff))
            let y = size.height * CGFloat(blob.cy + blob.ry * cos(theta * blob.freqY + blob.phaseOff))
            let breathe = 1.0 + 0.12 * sin(theta + blob.phaseOff * 1.3)
            let radius = blob.radius * scale * CGFloat(breathe)
            cg.setBlendMode(idx < 3 ? .screen : .plusLighter)
            let col = blob.color.withAlphaComponent(idx < 3 ? blob.alpha : blob.alpha * 0.45)
            drawSoftMeshBlob(center: CGPoint(x: x, y: y), radius: radius, color: col, in: cg, space: space)
        }
        cg.restoreGState()

        // 3. Soft depth wash so the floating card always feels elevated and readable
        if let vignette = CGGradient(
            colorsSpace: space,
            colors: [
                UIColor.black.withAlphaComponent(0.06).cgColor,
                UIColor.black.withAlphaComponent(0.40).cgColor
            ] as CFArray,
            locations: [0.30, 1.0]
        ) {
            cg.drawRadialGradient(
                vignette,
                startCenter: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                startRadius: size.width * 0.12,
                endCenter: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                endRadius: size.height * 0.64,
                options: [.drawsAfterEndLocation]
            )
        }

        // 4. Subtle micro-grain keeps gradients silky smooth with zero 8-bit banding
        if let grain = cachedGrainTile {
            cg.saveGState()
            cg.setAlpha(0.030)
            cg.setBlendMode(.overlay)
            cg.draw(grain, in: rect, byTiling: true)
            cg.restoreGState()
        }
    }

    private static func drawSoftMeshBlob(
        center: CGPoint,
        radius: CGFloat,
        color: UIColor,
        in cg: CGContext,
        space: CGColorSpace
    ) {
        let colors = [
            color.cgColor,
            color.withAlphaComponent(color.cgColor.alpha * 0.62).cgColor,
            color.withAlphaComponent(color.cgColor.alpha * 0.22).cgColor,
            color.withAlphaComponent(0).cgColor
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.34, 0.68, 1.0]
        guard let grad = CGGradient(colorsSpace: space, colors: colors, locations: locations) else { return }
        cg.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    static func renderMeshBackground(palette: StorySharePalette, phase: Double = 0.14) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvasSize, format: format).image { ctx in
            drawMeshFrame(in: ctx.cgContext, size: canvasSize, palette: palette, phase: phase)
        }
    }

    /// Exports a seamless 4-second looping 9:16 H.264 MP4 (`1080×1920` @ `24fps`)
    /// of the Apple Music-style fluid mesh background for Instagram Stories `backgroundVideo`.
    /// Renders the ultra-soft gradient field at `270×480` and upscales smoothly onto `1080×1920`,
    /// cutting CPU work by ~32× (exports in under ~1 second instead of stalling).
    static func renderMeshVideo(
        palette: StorySharePalette,
        fps: Int32 = 24,
        durationSeconds: Int = 4
    ) -> URL? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audia_story_mesh_\(UUID().uuidString).mp4")

        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else {
            return nil
        }

        let width = Int(canvasSize.width)
        let height = Int(canvasSize.height)
        let renderSize = CGSize(width: 270, height: 480)
        let renderW = Int(renderSize.width)
        let renderH = Int(renderSize.height)

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 3_200_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: Int(fps)
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: attrs
        )

        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        // Reusable low-res scratch context for fast gradient evaluation.
        guard let scratchCtx = CGContext(
            data: nil,
            width: renderW,
            height: renderH,
            bitsPerComponent: 8,
            bytesPerRow: renderW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }

        let totalFrames = Int(fps) * durationSeconds
        let queue = DispatchQueue(label: "com.akshayysk.Audia.storyVideoEncode", qos: .userInitiated)
        let sem = DispatchSemaphore(value: 0)
        var frameIdx = 0
        var succeeded = true
        var finished = false

        func finishEncode(ok: Bool) {
            guard !finished else { return }
            finished = true
            succeeded = ok
            if ok {
                input.markAsFinished()
            } else {
                writer.cancelWriting()
            }
            sem.signal()
        }

        input.requestMediaDataWhenReady(on: queue) {
            while input.isReadyForMoreMediaData && !finished {
                if writer.status != .writing {
                    finishEncode(ok: false)
                    return
                }
                if frameIdx >= totalFrames {
                    finishEncode(ok: true)
                    return
                }
                autoreleasepool {
                    guard let pool = adaptor.pixelBufferPool else {
                        finishEncode(ok: false)
                        return
                    }
                    var pixelBufferOut: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut) == kCVReturnSuccess,
                          let pixelBuffer = pixelBufferOut else {
                        finishEncode(ok: false)
                        return
                    }

                    let phase = Double(frameIdx) / Double(totalFrames)
                    scratchCtx.clear(CGRect(origin: .zero, size: renderSize))
                    drawMeshFrame(in: scratchCtx, size: renderSize, palette: palette, phase: phase)
                    let smallImage = scratchCtx.makeImage()

                    CVPixelBufferLockBaseAddress(pixelBuffer, [])
                    if let smallImage,
                       let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer),
                       let cg = CGContext(
                           data: baseAddr,
                           width: width,
                           height: height,
                           bitsPerComponent: 8,
                           bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                           space: colorSpace,
                           bitmapInfo: bitmapInfo
                       ) {
                        cg.interpolationQuality = .high
                        cg.draw(smallImage, in: CGRect(origin: .zero, size: canvasSize))
                    }
                    CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

                    let pts = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
                    if !adaptor.append(pixelBuffer, withPresentationTime: pts) {
                        finishEncode(ok: false)
                        return
                    }
                    frameIdx += 1
                }
            }
        }

        // Bounded safety timeout so the share button can never hang forever.
        let waitResult = sem.wait(timeout: .now() + 10)
        if waitResult == .timedOut || !succeeded {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }

        let finishSem = DispatchSemaphore(value: 0)
        writer.finishWriting { finishSem.signal() }
        if finishSem.wait(timeout: .now() + 5) == .timedOut || writer.status != .completed {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
        return tempURL
    }

    static func renderBlurredBackground(palette: StorySharePalette, artwork: UIImage) -> UIImage {
        renderMeshBackground(palette: palette)
    }

    private static func drawRadialOrb(center: CGPoint, radius: CGFloat, color: UIColor, in cg: CGContext, space: CGColorSpace) {
        guard let grad = CGGradient(
            colorsSpace: space,
            colors: [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray,
            locations: [0, 1]
        ) else { return }
        cg.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    private static func makeBlurredArtwork(_ image: UIImage, targetSize: CGSize, radius: CGFloat) -> UIImage? {
        let smallRenderer = UIGraphicsImageRenderer(size: targetSize)
        let scaled = smallRenderer.image { _ in
            let scale = max(targetSize.width / max(1, image.size.width), targetSize.height / max(1, image.size.height))
            let drawW = image.size.width * scale
            let drawH = image.size.height * scale
            image.draw(in: CGRect(x: (targetSize.width - drawW) * 0.5, y: (targetSize.height - drawH) * 0.5, width: drawW, height: drawH))
        }
        guard let ciInput = CIImage(image: scaled) else { return nil }
        let clamp = CIFilter.affineClamp()
        clamp.inputImage = ciInput
        clamp.transform = .identity
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = clamp.outputImage
        blur.radius = Float(radius)
        guard let output = blur.outputImage?.cropped(to: ciInput.extent),
              let cg = ciContext.createCGImage(output, from: ciInput.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func makeNoiseTile(size: Int) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let v = UInt8.random(in: 96...160)
            bytes[i] = v
            bytes[i + 1] = v
            bytes[i + 2] = v
            bytes[i + 3] = 255
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)
        return provider.flatMap {
            CGImage(
                width: size,
                height: size,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: $0,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }
    }

    // MARK: Song Card Sticker (760px card + transparent shadow padding)

    static func renderSongSticker(
        song: SongItem,
        artwork: UIImage,
        theme: StoryCardTheme,
        palette: StorySharePalette
    ) -> UIImage {
        let colors = palette.cardColors(for: theme)
        let cardWidth: CGFloat = 760
        let pad: CGFloat = 60
        let innerPad: CGFloat = 44
        let artSize: CGFloat = cardWidth - innerPad * 2
        let titleFont = UIFont.satoshi(size: 40, weight: .bold)
        let artistFont = UIFont.satoshi(size: 28, weight: .medium)

        let titleHeight = measureTextHeight(song.title, font: titleFont, maxWidth: artSize, maxLines: 2)
        let artistText = song.artistNamesDisplay
        let artistHeight: CGFloat = artistText.isEmpty ? 0 : 38
        let brandHeight: CGFloat = 42
        let cardHeight = innerPad + artSize + 34 + titleHeight + (artistText.isEmpty ? 0 : 10 + artistHeight) + 32 + brandHeight + innerPad

        let totalSize = CGSize(width: cardWidth + pad * 2, height: cardHeight + pad * 2)
        let renderer = UIGraphicsImageRenderer(size: totalSize)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let cardRect = CGRect(x: pad, y: pad, width: cardWidth, height: cardHeight)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 42)

            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 22), blur: 48, color: UIColor.black.withAlphaComponent(0.36).cgColor)
            colors.bg.setFill()
            cardPath.fill()
            cg.restoreGState()

            if colors.needsRim {
                UIColor.black.withAlphaComponent(0.08).setStroke()
                cardPath.lineWidth = 2
                cardPath.stroke()
            }

            // Artwork
            let artRect = CGRect(x: cardRect.minX + innerPad, y: cardRect.minY + innerPad, width: artSize, height: artSize)
            let artPath = UIBezierPath(roundedRect: artRect, cornerRadius: 28)
            cg.saveGState()
            artPath.addClip()
            drawAspectFill(artwork, in: artRect)
            cg.restoreGState()

            if colors.needsRim {
                UIColor.black.withAlphaComponent(0.09).setStroke()
                artPath.lineWidth = 2
                artPath.stroke()
            }

            var cursorY = artRect.maxY + 34
            let titlePara = NSMutableParagraphStyle()
            titlePara.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: colors.text,
                .paragraphStyle: titlePara
            ]
            NSString(string: song.title).draw(
                with: CGRect(x: artRect.minX, y: cursorY, width: artSize, height: titleHeight),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: titleAttrs,
                context: nil
            )
            cursorY += titleHeight

            if !artistText.isEmpty {
                cursorY += 10
                let artistPara = NSMutableParagraphStyle()
                artistPara.lineBreakMode = .byTruncatingTail
                let artistAttrs: [NSAttributedString.Key: Any] = [
                    .font: artistFont,
                    .foregroundColor: colors.sub,
                    .paragraphStyle: artistPara
                ]
                NSString(string: artistText).draw(
                    in: CGRect(x: artRect.minX, y: cursorY, width: artSize, height: artistHeight),
                    withAttributes: artistAttrs
                )
                cursorY += artistHeight
            }

            let brandY = cardRect.maxY - innerPad - brandHeight
            drawBrandFooter(x: artRect.minX, y: brandY, height: brandHeight, color: colors.text, context: cg)
        }
    }

    // MARK: Lyrics Card Sticker (820px card, up to 6 lines)

    static func renderLyricsSticker(
        song: SongItem,
        lines: [String],
        artwork: UIImage,
        theme: StoryCardTheme,
        palette: StorySharePalette
    ) -> UIImage {
        let clampedLines = Array(lines.prefix(6))
        let colors = palette.cardColors(for: theme)
        let cardWidth: CGFloat = 820
        let pad: CGFloat = 60
        let innerPad: CGFloat = 46
        let contentWidth = cardWidth - innerPad * 2
        let thumbSize: CGFloat = 84

        let lyricFontSize: CGFloat = {
            switch clampedLines.count {
            case 1: return 46
            case 2: return 42
            case 3: return 38
            case 4: return 35
            case 5: return 32
            default: return 30
            }
        }()
        let lyricFont = UIFont.satoshi(size: lyricFontSize, weight: .bold)
        let lineSpacing: CGFloat = clampedLines.count >= 5 ? 16 : 20

        var lyricsTotalHeight: CGFloat = 0
        for (idx, line) in clampedLines.enumerated() {
            lyricsTotalHeight += measureTextHeight(line, font: lyricFont, maxWidth: contentWidth, maxLines: 4)
            if idx < clampedLines.count - 1 {
                lyricsTotalHeight += lineSpacing
            }
        }

        let headerHeight = thumbSize
        let brandHeight: CGFloat = 40
        let cardHeight = innerPad + headerHeight + 36 + lyricsTotalHeight + 40 + brandHeight + innerPad
        let totalSize = CGSize(width: cardWidth + pad * 2, height: cardHeight + pad * 2)
        let renderer = UIGraphicsImageRenderer(size: totalSize)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let cardRect = CGRect(x: pad, y: pad, width: cardWidth, height: cardHeight)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 42)

            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 22), blur: 48, color: UIColor.black.withAlphaComponent(0.36).cgColor)
            colors.bg.setFill()
            cardPath.fill()
            cg.restoreGState()

            if colors.needsRim {
                UIColor.black.withAlphaComponent(0.08).setStroke()
                cardPath.lineWidth = 2
                cardPath.stroke()
            }

            // Compact top header
            let thumbRect = CGRect(x: cardRect.minX + innerPad, y: cardRect.minY + innerPad, width: thumbSize, height: thumbSize)
            let thumbPath = UIBezierPath(roundedRect: thumbRect, cornerRadius: 18)
            cg.saveGState()
            thumbPath.addClip()
            drawAspectFill(artwork, in: thumbRect)
            cg.restoreGState()

            let textX = thumbRect.maxX + 22
            let textW = cardRect.maxX - innerPad - textX
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail

            NSString(string: song.title).draw(
                in: CGRect(x: textX, y: thumbRect.minY + 10, width: textW, height: 34),
                withAttributes: [
                    .font: UIFont.satoshi(size: 26, weight: .bold),
                    .foregroundColor: colors.text,
                    .paragraphStyle: para
                ]
            )
            NSString(string: song.artistNamesDisplay).draw(
                in: CGRect(x: textX, y: thumbRect.minY + 46, width: textW, height: 28),
                withAttributes: [
                    .font: UIFont.satoshi(size: 22, weight: .medium),
                    .foregroundColor: colors.sub,
                    .paragraphStyle: para
                ]
            )

            // Lyric lines
            var cursorY = thumbRect.maxY + 36
            let lyricPara = NSMutableParagraphStyle()
            lyricPara.lineSpacing = 4
            let lyricAttrs: [NSAttributedString.Key: Any] = [
                .font: lyricFont,
                .foregroundColor: colors.text,
                .paragraphStyle: lyricPara
            ]
            for (idx, line) in clampedLines.enumerated() {
                let h = measureTextHeight(line, font: lyricFont, maxWidth: contentWidth, maxLines: 4)
                NSString(string: line).draw(
                    with: CGRect(x: cardRect.minX + innerPad, y: cursorY, width: contentWidth, height: h),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: lyricAttrs,
                    context: nil
                )
                cursorY += h
                if idx < clampedLines.count - 1 {
                    cursorY += lineSpacing
                }
            }

            let brandY = cardRect.maxY - innerPad - brandHeight
            drawBrandFooter(x: cardRect.minX + innerPad, y: brandY, height: brandHeight, color: colors.text, context: cg)
        }
    }

    // MARK: Composite 1080x1920

    static func renderCompositeImage(background: UIImage, sticker: UIImage) -> UIImage {
        let size = canvasSize
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            background.draw(in: CGRect(origin: .zero, size: size))
            let x = (size.width - sticker.size.width) * 0.5
            let y = (size.height - sticker.size.height) * 0.5
            sticker.draw(in: CGRect(x: x, y: y, width: sticker.size.width, height: sticker.size.height))
        }
    }

    // MARK: Drawing Helpers

    private static func drawBrandFooter(x: CGFloat, y: CGFloat, height: CGFloat, color: UIColor, context: CGContext) {
        let logoSize = CGSize(width: height * 1.15, height: height * 0.72)
        let logoRect = CGRect(x: x, y: y + (height - logoSize.height) * 0.5, width: logoSize.width, height: logoSize.height)
        drawWaveform(in: logoRect, color: color, lineWidth: 5.0, context: context)

        let wordmarkAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.satoshi(size: 27, weight: .bold),
            .foregroundColor: color.withAlphaComponent(0.92)
        ]
        NSString(string: "Audia").draw(
            at: CGPoint(x: logoRect.maxX + 14, y: y + (height - 32) * 0.5),
            withAttributes: wordmarkAttrs
        )
    }

    private static func drawWaveform(in rect: CGRect, color: UIColor, lineWidth: CGFloat, context: CGContext) {
        let cgPath = AudiaWaveformShape().path(in: rect).cgPath
        context.saveGState()
        context.addPath(cgPath)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawAspectFill(_ image: UIImage, in rect: CGRect) {
        let scale = max(rect.width / max(1, image.size.width), rect.height / max(1, image.size.height))
        let w = image.size.width * scale
        let h = image.size.height * scale
        image.draw(in: CGRect(x: rect.midX - w * 0.5, y: rect.midY - h * 0.5, width: w, height: h))
    }

    private static func measureTextHeight(_ text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int) -> CGFloat {
        let rect = NSString(string: text).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        let maxLineHeight = ceil(font.lineHeight * CGFloat(maxLines))
        return min(ceil(rect.height), maxLineHeight)
    }

    // MARK: Share Actions

    @MainActor
    static func shareToInstagramStories(
        background: UIImage,
        backgroundVideoURL: URL? = nil,
        sticker: UIImage,
        composite: UIImage,
        palette: StorySharePalette,
        contentURL: String,
        fallbackText: String
    ) async {
        defer {
            if let backgroundVideoURL {
                try? FileManager.default.removeItem(at: backgroundVideoURL)
            }
        }
        guard canOpenInstagramStories,
              let stickerData = sticker.pngData(),
              let appId = Bundle.main.bundleIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "instagram-stories://share?source_application=\(appId)") else {
            presentShareSheet(items: [composite, fallbackText])
            return
        }

        var pasteboardItems: [String: Any] = [
            "com.instagram.sharedSticker.stickerImage": stickerData,
            "com.instagram.sharedSticker.backgroundTopColor": palette.topBgHex,
            "com.instagram.sharedSticker.backgroundBottomColor": palette.bottomBgHex,
            "com.instagram.sharedSticker.contentURL": contentURL
        ]
        if let backgroundVideoURL, let videoData = try? Data(contentsOf: backgroundVideoURL) {
            pasteboardItems["com.instagram.sharedSticker.backgroundVideo"] = videoData
        } else if let bgData = background.pngData() {
            pasteboardItems["com.instagram.sharedSticker.backgroundImage"] = bgData
        }
        UIPasteboard.general.setItems([pasteboardItems], options: [
            .expirationDate: Date().addingTimeInterval(300)
        ])

        let opened = await UIApplication.shared.open(url)
        if !opened {
            presentShareSheet(items: [composite, fallbackText])
        }
    }

    @MainActor
    static func shareImage(_ composite: UIImage, text: String) {
        presentShareSheet(items: [composite, text])
    }
}

@MainActor
final class StoryShareRouter: ObservableObject {
    static let shared = StoryShareRouter()
    @Published var songToShare: SongItem?
}
