//
//  DetailImmersiveChrome.swift
//  Audia
//
//  Shared album-art-driven color palette, FullPlayerView-style ambient backdrop,
//  seamless edge-to-edge hero artwork, and top/bottom blurred scrim chrome used
//  by iPhone Album, Artist, and Playlist detail views.
//

import Nuke
import SwiftUI
import UIKit

/// Color palette extracted from a detail screen's artwork for immersive theming.
struct DetailArtworkPalette: Equatable {
    let primary: Color
    let secondary: Color
    let isLight: Bool

    var preferredColorScheme: ColorScheme {
        isLight ? .light : .dark
    }

    var primaryButtonFill: Color {
        isLight ? Color.black.opacity(0.86) : Color.white.opacity(0.96)
    }

    var primaryButtonForeground: Color {
        isLight ? .white : .black
    }

    /// Builds a rich Apple Music-style palette from a loaded artwork image.
    static func from(image: UIImage) -> DetailArtworkPalette {
        let extracted = image.extractDominantColors()
        let rawPrimary = UIColor(extracted.first ?? Color(red: 0.14, green: 0.18, blue: 0.28))
        let rawSecondary = UIColor(extracted.dropFirst().first ?? extracted.first ?? Color(red: 0.08, green: 0.10, blue: 0.18))
        return tune(primary: rawPrimary, secondary: rawSecondary)
    }

    /// Builds a palette from explicit seed colors (e.g., auto-playlists like Liked Songs).
    static func from(colors: [Color]) -> DetailArtworkPalette {
        let rawPrimary = UIColor(colors.first ?? Color(red: 0.14, green: 0.18, blue: 0.28))
        let rawSecondary = UIColor(colors.dropFirst().first ?? colors.first ?? Color(red: 0.08, green: 0.10, blue: 0.18))
        return tune(primary: rawPrimary, secondary: rawSecondary)
    }

    private static func tune(primary: UIColor, secondary: UIColor) -> DetailArtworkPalette {
        var h1: CGFloat = 0, s1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        primary.getHue(&h1, saturation: &s1, brightness: &b1, alpha: &a1)

        var r1: CGFloat = 0, g1: CGFloat = 0, bl1: CGFloat = 0
        primary.getRed(&r1, green: &g1, blue: &bl1, alpha: &a1)
        let rawLum = 0.299 * r1 + 0.587 * g1 + 0.114 * bl1

        // Only very bright warm covers (e.g., bright orange/yellow/peach) use dark text;
        // greens, blues, purples, reds, and portraits look lush with crisp white text.
        let useLightTheme = s1 > 0.18 && rawLum > 0.66

        let tunedPrimary: Color
        let tunedSecondary: Color

        if useLightTheme {
            let pSat = min(0.76, max(s1 * 1.08, 0.34))
            let pBri = min(0.84, max(b1, 0.72))
            tunedPrimary = Color(UIColor(hue: h1, saturation: pSat, brightness: pBri, alpha: 1))

            var h2: CGFloat = 0, s2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            secondary.getHue(&h2, saturation: &s2, brightness: &b2, alpha: &a2)
            let sSat = min(0.80, max(s2 * 1.12, pSat))
            let sBri = max(0.56, pBri * 0.82)
            tunedSecondary = Color(UIColor(hue: h2, saturation: sSat, brightness: sBri, alpha: 1))
        } else if s1 > 0.10 {
            let pSat = min(0.72, max(s1 * 1.10, 0.32))
            let pBri = min(0.38, max(b1 * 0.78, 0.22))
            tunedPrimary = Color(UIColor(hue: h1, saturation: pSat, brightness: pBri, alpha: 1))

            var h2: CGFloat = 0, s2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            secondary.getHue(&h2, saturation: &s2, brightness: &b2, alpha: &a2)
            let sSat = min(0.76, max(s2 * 1.10, pSat * 0.88))
            let sBri = min(0.20, max(b2 * 0.48, 0.09))
            tunedSecondary = Color(UIColor(hue: h2, saturation: sSat, brightness: sBri, alpha: 1))
        } else {
            tunedPrimary = Color(white: 0.14)
            tunedSecondary = Color(white: 0.06)
        }

        return DetailArtworkPalette(
            primary: tunedPrimary,
            secondary: tunedSecondary,
            isLight: useLightTheme
        )
    }

    private static let urlCache: NSCache<NSString, PaletteCacheBox> = {
        let c = NSCache<NSString, PaletteCacheBox>()
        c.countLimit = 200
        return c
    }()
    private static let entityPaletteCache: NSCache<NSString, PaletteCacheBox> = {
        let c = NSCache<NSString, PaletteCacheBox>()
        c.countLimit = 200
        return c
    }()
    private static let entityURLMap = LockedDictionary<String, String>()

    private final class PaletteCacheBox {
        let palette: DetailArtworkPalette
        let image: UIImage?
        init(palette: DetailArtworkPalette, image: UIImage?) {
            self.palette = palette
            self.image = image
        }
    }

    private static let rawImageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        return c
    }()

    /// Records an image decoded by `AsyncImageView` (under its original URL string)
    /// so detail transitions can reuse it synchronously on frame 0 with zero color flash.
    static func recordLoadedImage(urlString: String, image: UIImage) {
        guard !urlString.isEmpty else { return }
        rawImageCache.setObject(image, forKey: urlString as NSString)
    }

    /// Registers an entity's artwork URL (e.g. from a card/row before navigation) and
    /// eagerly caches its palette if the thumbnail is already in Nuke's cache or recent image cache.
    @discardableResult
    static func prime(entityKey: String, urlString: String?) -> DetailArtworkPalette? {
        guard let urlString, !urlString.isEmpty else { return nil }
        entityURLMap.set(urlString, forKey: entityKey)
        if let hit = cachedFromAnyRung(urlString: urlString), let pal = hit.palette {
            let box = PaletteCacheBox(palette: pal, image: hit.image)
            entityPaletteCache.setObject(box, forKey: entityKey as NSString)
            urlCache.setObject(box, forKey: urlString as NSString)
            return pal
        }
        return nil
    }

    /// Records a resolved palette & image for both the entity ID and its artwork URL.
    static func store(entityKey: String, urlString: String?, image: UIImage?, palette: DetailArtworkPalette) {
        let box = PaletteCacheBox(palette: palette, image: image)
        entityPaletteCache.setObject(box, forKey: entityKey as NSString)
        if let urlString, !urlString.isEmpty {
            entityURLMap.set(urlString, forKey: entityKey)
            urlCache.setObject(box, forKey: urlString as NSString)
            if let image {
                rawImageCache.setObject(image, forKey: urlString as NSString)
            }
        }
    }

    /// Synchronous frame-0 lookup by entity key (checks palette cache, then mapped URL across cached image rungs).
    static func cached(entityKey: String) -> (image: UIImage?, palette: DetailArtworkPalette?) {
        if let box = entityPaletteCache.object(forKey: entityKey as NSString) {
            return (box.image, box.palette)
        }
        if let url = entityURLMap.value(forKey: entityKey) {
            return cachedFromAnyRung(urlString: url) ?? (nil, nil)
        }
        return (nil, nil)
    }

    /// Finds a cached image/palette matching `AsyncImageView`'s exact Nuke processor keys
    /// (`Resize(160/360/720/1200)` + `rawImageCache` + raw URL) so frame 0 hits cache reliably.
    private static func cachedFromAnyRung(urlString: String) -> (image: UIImage?, palette: DetailArtworkPalette?)? {
        if let box = urlCache.object(forKey: urlString as NSString) {
            return (box.image, box.palette)
        }
        if let recent = rawImageCache.object(forKey: urlString as NSString) {
            let pal = DetailArtworkPalette.from(image: recent)
            urlCache.setObject(PaletteCacheBox(palette: pal, image: recent), forKey: urlString as NSString)
            return (recent, pal)
        }

        // Exact pairs used by `AsyncImageView.loadImage()`
        let cachePairs: [(rung: Int, side: CGFloat)] = [
            (1200, 1200),
            (720, 720),
            (720, 360),
            (360, 160)
        ]

        let resolveURL: (Int) -> URL? = { rung in
            if urlString.hasPrefix("localcover://") {
                let filename = String(urlString.dropFirst("localcover://".count))
                return PlaylistCoverStorage.url(for: filename)
            }
            let normalized = ArtworkURLs.sized(urlString, width: rung, height: rung) ?? urlString
            return URL(string: normalized)
        }

        for pair in cachePairs {
            guard let url = resolveURL(pair.rung) else { continue }
            let processedReq = ImageRequest(
                url: url,
                processors: [ImageProcessors.Resize(size: CGSize(width: pair.side, height: pair.side), contentMode: .aspectFill)]
            )
            if let img = ImagePipeline.shared.cache.cachedImage(for: processedReq, caches: .memory)?.image {
                let pal = DetailArtworkPalette.from(image: img)
                urlCache.setObject(PaletteCacheBox(palette: pal, image: img), forKey: urlString as NSString)
                return (img, pal)
            }
            if let img = ArtworkLoader.cachedImage(for: url) {
                let pal = DetailArtworkPalette.from(image: img)
                urlCache.setObject(PaletteCacheBox(palette: pal, image: img), forKey: urlString as NSString)
                return (img, pal)
            }
        }

        if let rawURL = URL(string: urlString), let img = ArtworkLoader.cachedImage(for: rawURL) {
            let pal = DetailArtworkPalette.from(image: img)
            urlCache.setObject(PaletteCacheBox(palette: pal, image: img), forKey: urlString as NSString)
            return (img, pal)
        }
        return nil
    }

    static func resolve(urlString: String?) async -> (image: UIImage?, palette: DetailArtworkPalette?) {
        guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else {
            return (nil, nil)
        }
        let image: UIImage?
        if let cached = ArtworkLoader.cachedImage(for: url) {
            image = cached
        } else {
            image = try? await ArtworkLoader.image(for: url)
        }
        guard let image else { return (nil, nil) }
        let palette = await Task.detached(priority: .userInitiated) {
            DetailArtworkPalette.from(image: image)
        }.value
        return (image, palette)
    }

    static func cached(urlString: String?) -> (image: UIImage?, palette: DetailArtworkPalette?) {
        guard let urlString, !urlString.isEmpty else { return (nil, nil) }
        return cachedFromAnyRung(urlString: urlString) ?? (nil, nil)
    }
}

private final class LockedDictionary<Key: Hashable, Value> {
    private let lock = NSLock()
    private var storage: [Key: Value] = [:]

    func set(_ value: Value, forKey key: Key) {
        lock.lock()
        storage[key] = value
        lock.unlock()
    }

    func value(forKey key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }
}

/// Full-screen player-style ambient backdrop (gradient + heavily blurred artwork + soft vignette).
/// Covers the entire screen including status bar and home indicator with zero seams.
struct DetailAmbientBackgroundView: View {
    let palette: DetailArtworkPalette
    let artworkImage: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: palette.primary, location: 0.0),
                        .init(color: palette.primary, location: 0.34),
                        .init(color: palette.secondary, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                if let artworkImage {
                    Image(uiImage: artworkImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .saturation(palette.isLight ? 1.18 : 1.42)
                        .blur(radius: 86)
                        .scaleEffect(1.32)
                        .opacity(palette.isLight ? 0.22 : 0.40)
                }

                // Soft dimensional color bloom in the upper-mid region matching Apple Music depth.
                RadialGradient(
                    colors: [
                        palette.primary.opacity(palette.isLight ? 0.30 : 0.34),
                        .clear
                    ],
                    center: UnitPoint(x: 0.5, y: 0.28),
                    startRadius: 20,
                    endRadius: max(geo.size.width, geo.size.height) * 0.65
                )

                LinearGradient(
                    stops: palette.isLight
                        ? [
                            .init(color: palette.primary.opacity(0.12), location: 0.0),
                            .init(color: palette.primary.opacity(0.24), location: 0.48),
                            .init(color: palette.secondary.opacity(0.46), location: 1.0)
                        ]
                        : [
                            .init(color: Color.black.opacity(0.12), location: 0.0),
                            .init(color: Color.black.opacity(0.24), location: 0.50),
                            .init(color: Color.black.opacity(0.46), location: 1.0)
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .drawingGroup()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.42), value: palette)
    }
}

/// Edge-to-edge hero artwork pinned to the very top of the screen (behind the status bar & Dynamic Island),
/// dissolving smoothly into `DetailAmbientBackgroundView` with ZERO hard horizontal seam — matching `FullPlayerView`.
struct DetailFullBleedHeroView: View {
    let artworkImage: UIImage?
    let artworkURL: String?
    let palette: DetailArtworkPalette?
    let safeAreaTop: CGFloat
    let width: CGFloat
    let scrollProgress: CGFloat
    var customContent: AnyView? = nil

    var body: some View {
        let heroHeight = width * 1.16 + safeAreaTop * 0.55
        let clamped = min(max(scrollProgress, 0), 1)
        let coverTint = palette?.primary ?? Color.black
        let topFadeHeight = safeAreaTop + 92

        ZStack(alignment: .top) {
            Group {
                if let customContent {
                    customContent
                } else if let artworkImage {
                    Image(uiImage: artworkImage)
                        .resizable()
                        .scaledToFill()
                } else if let artworkURL {
                    AsyncImageView(url: artworkURL, contentMode: .fill)
                } else {
                    Color.clear
                }
            }
            .frame(width: width, height: heroHeight)
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: 0.42),
                        .init(color: .black.opacity(0.82), location: 0.56),
                        .init(color: .black.opacity(0.46), location: 0.72),
                        .init(color: .black.opacity(0.14), location: 0.88),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(alignment: .top) {
                // Exact FullPlayerView top blur view extending behind the status bar & buttons
                ZStack(alignment: .top) {
                    if let artworkImage {
                        Image(uiImage: artworkImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: width, height: heroHeight)
                            .clipped()
                            .saturation(1.20)
                            .blur(radius: 28)
                            .frame(height: topFadeHeight, alignment: .top)
                            .clipped()
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .black, location: 0.0),
                                        .init(color: .black.opacity(0.76), location: 0.48),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }

                    LinearGradient(
                        stops: [
                            .init(color: coverTint.opacity(0.56), location: 0.0),
                            .init(color: coverTint.opacity(0.24), location: 0.52),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: topFadeHeight)

                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.26), location: 0.0),
                            .init(color: Color.black.opacity(0.10), location: 0.55),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: safeAreaTop + 42)
                }
                .frame(height: topFadeHeight, alignment: .top)
                .allowsHitTesting(false)
            }
            .offset(y: -clamped * 34)
            .scaleEffect(1.0 + clamped * 0.07, anchor: .top)
            .blur(radius: clamped * 22)
            .opacity(1.0 - clamped * 0.80)
        }
        .frame(width: width, height: heroHeight, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Top blurred & tinted music-player-style scrim pinned directly to `y = 0` (behind status bar + top buttons).
/// Strengthens smoothly as content scrolls underneath.
struct DetailTopBlurScrim: View {
    let palette: DetailArtworkPalette?
    let artworkImage: UIImage?
    let scrollProgress: CGFloat
    var height: CGFloat = 140

    var body: some View {
        let baseColor = palette?.primary ?? AudiaTheme.background
        let clamped = min(max(scrollProgress, 0), 1)

        ZStack(alignment: .top) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white.opacity(0.84), location: 0.52),
                            .init(color: .white.opacity(0.24), location: 0.80),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .opacity(Double(clamped) * 0.92)

            if let artworkImage, palette != nil {
                Image(uiImage: artworkImage)
                    .resizable()
                    .scaledToFill()
                    .frame(height: height)
                    .clipped()
                    .saturation(1.25)
                    .blur(radius: 30)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0.0),
                                .init(color: .white.opacity(0.65), location: 0.50),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .opacity(Double(clamped) * 0.45)
            }

            LinearGradient(
                stops: [
                    .init(color: baseColor.opacity(0.78), location: 0.0),
                    .init(color: baseColor.opacity(0.46), location: 0.52),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .opacity(0.16 + Double(clamped) * 0.84)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Whisper-thin hairline divider tuned for colored album-art-driven detail lists.
struct DetailAdaptiveDivider: View {
    let palette: DetailArtworkPalette?
    var leadingPadding: CGFloat = 84

    var body: some View {
        let isLight = palette?.isLight ?? false
        Rectangle()
            .fill((isLight ? Color.black : Color.white).opacity(isLight ? 0.08 : 0.09))
            .frame(height: 0.5)
            .padding(.leading, leadingPadding)
    }
}

/// Bottom blurred & color-tinted music-player-style scrim behind the floating mini-player.
struct DetailBottomBlurScrim: View {
    let palette: DetailArtworkPalette?
    var height: CGFloat = 152

    var body: some View {
        let baseColor = palette?.secondary ?? Color.black

        ZStack(alignment: .bottom) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .white.opacity(0.28), location: 0.34),
                            .init(color: .white.opacity(0.76), location: 0.68),
                            .init(color: .white, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            LinearGradient(
                stops: [
                    .init(color: baseColor.opacity(0.0), location: 0.0),
                    .init(color: baseColor.opacity(0.36), location: 0.46),
                    .init(color: baseColor.opacity(0.72), location: 0.80),
                    .init(color: baseColor.opacity(0.88), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
