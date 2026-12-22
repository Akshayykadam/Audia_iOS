//
//  StoryShareHelper.swift
//  Audia
//

import Combine
import CoreImage
import Combine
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
    let cardTintBg: UIColor
    let cardTintOnText: UIColor
    let cardTintOnSub: UIColor

    var topBgHex: String { topBg.hexString }
    var bottomBgHex: String { bottomBg.hexString }

    static let fallback = StorySharePalette(
        topBg: UIColor(red: 0.14, green: 0.18, blue: 0.30, alpha: 1),
        bottomBg: UIColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1),
        accentGlow: UIColor(red: 0.36, green: 0.48, blue: 0.85, alpha: 1),
        cardTintBg: UIColor(red: 0.18, green: 0.24, blue: 0.38, alpha: 1),
        cardTintOnText: .white,
        cardTintOnSub: UIColor.white.withAlphaComponent(0.76)
    )

    static func extract(from image: UIImage?) -> StorySharePalette {
        guard let image else { return .fallback }
        let extracted = image.extractDominantColors()
        let rawPrimary = extracted.first.map { UIColor($0) } ?? fallback.topBg
        let rawSecondary = extracted.dropFirst().first.map { UIColor($0) } ?? rawPrimary

        let topBg = rawPrimary.storyBoosted(minSat: 0.38, minLum: 0.14, maxLum: 0.42)
        let bottomBg = rawSecondary.storyBoosted(minSat: 0.34, minLum: 0.06, maxLum: 0.22)
        let accentGlow = rawPrimary.storyBoosted(minSat: 0.62, minLum: 0.38, maxLum: 0.68)
        let cardTintBg = rawPrimary.storyBoosted(minSat: 0.46, minLum: 0.22, maxLum: 0.56)

        let isLightCard = cardTintBg.perceivedLuminance > 0.56
        let onText: UIColor = isLightCard ? UIColor(white: 0.06, alpha: 1) : .white
        let onSub: UIColor = isLightCard ? UIColor(white: 0.06, alpha: 0.72) : UIColor.white.withAlphaComponent(0.78)

        return StorySharePalette(
            topBg: topBg,
            bottomBg: bottomBg,
            accentGlow: accentGlow,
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

    // MARK: 9:16 Blurred Mesh Background (1080x1920)

    static func renderBlurredBackground(palette: StorySharePalette, artwork: UIImage) -> UIImage {
        let size = canvasSize
        let renderer = UIGraphicsImageRenderer(size: size)
        let blurredArt = makeBlurredArtwork(artwork, targetSize: CGSize(width: 270, height: 480), radius: 28)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let space = CGColorSpaceCreateDeviceRGB()

            // 1. Diagonal base gradient
            if let baseGrad = CGGradient(
                colorsSpace: space,
                colors: [palette.topBg.cgColor, palette.bottomBg.cgColor] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    baseGrad,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }

            // 2. Heavily blurred artwork layer
            if let blurredArt {
                cg.saveGState()
                cg.setAlpha(0.62)
                blurredArt.draw(in: rect)
                cg.restoreGState()
            }

            // 3. Soft radial glow orbs
            drawRadialOrb(center: CGPoint(x: size.width * 0.22, y: size.height * 0.24), radius: 640, color: palette.accentGlow.withAlphaComponent(0.50), in: cg, space: space)
            drawRadialOrb(center: CGPoint(x: size.width * 0.84, y: size.height * 0.44), radius: 560, color: palette.topBg.withAlphaComponent(0.45), in: cg, space: space)
            drawRadialOrb(center: CGPoint(x: size.width * 0.36, y: size.height * 0.82), radius: 660, color: palette.bottomBg.withAlphaComponent(0.55), in: cg, space: space)

            // 4. Subtle dark edge vignette
            if let vignette = CGGradient(
                colorsSpace: space,
                colors: [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.38).cgColor] as CFArray,
                locations: [0.35, 1.0]
            ) {
                cg.drawRadialGradient(
                    vignette,
                    startCenter: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                    startRadius: 120,
                    endCenter: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                    endRadius: size.height * 0.62,
                    options: [.drawsAfterEndLocation]
                )
            }

            // 5. Micro-grain noise overlay to prevent gradient banding
            if let noiseTile = makeNoiseTile(size: 128) {
                cg.saveGState()
                cg.setAlpha(0.032)
                cg.setBlendMode(.overlay)
                cg.draw(noiseTile, in: rect, byTiling: true)
                cg.restoreGState()
            }
        }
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
        sticker: UIImage,
        composite: UIImage,
        palette: StorySharePalette,
        contentURL: String,
        fallbackText: String
    ) async {
        guard canOpenInstagramStories,
              let bgData = background.pngData(),
              let stickerData = sticker.pngData(),
              let appId = Bundle.main.bundleIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "instagram-stories://share?source_application=\(appId)") else {
            presentShareSheet(items: [composite, fallbackText])
            return
        }

        let pasteboardItems: [String: Any] = [
            "com.instagram.sharedSticker.backgroundImage": bgData,
            "com.instagram.sharedSticker.stickerImage": stickerData,
            "com.instagram.sharedSticker.backgroundTopColor": palette.topBgHex,
            "com.instagram.sharedSticker.backgroundBottomColor": palette.bottomBgHex,
            "com.instagram.sharedSticker.contentURL": contentURL
        ]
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
