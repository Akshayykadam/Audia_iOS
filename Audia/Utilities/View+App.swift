//
//  View+App.swift
//  Audia
//

import SwiftUI

extension View {
    /// Keeps the mini player's inline layout in sync with this scroll container:
    /// collapsing when scrolled down and restoring when back at the top.
    func miniPlayerTracksScroll() -> some View {
        modifier(MiniPlayerInlineOnScrollModifier())
    }

    /// Registers standard DetailRoute navigation
    func detailRouteDestinations() -> some View {
        self.navigationDestination(for: DetailRoute.self) { route in
            DetailRouteDestinationView(route: route)
        }
    }

    /// Presents a DetailRoute destination in a NavigationStack
    func detailRouteSheet(item: Binding<DetailRoute?>) -> some View {
        self.sheet(item: item) { route in
            NavigationStack {
                DetailRouteDestinationView(route: route)
            }
        }
    }

    /// Standard sheet presentation: detents plus a visible drag indicator.
    func appSheetChrome(_ detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        presentationDetents(detents)
            .presentationDragIndicator(.visible)
            .audiaSheetBackground()
            .font(.satoshi(.body))
    }

    /// Uses native iOS 26 Liquid Glass sheet background on iOS 26+, falling back to ultraThinMaterial on iOS 16.4+.
    @ViewBuilder
    func audiaSheetBackground() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else if #available(iOS 16.4, *) {
            self.presentationBackground(.ultraThinMaterial)
        } else {
            self
        }
    }

    @ViewBuilder
    func audiaScrollContentTopMargin(_ length: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            self.contentMargins(.top, length, for: .scrollContent)
        } else {
            self.safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: length)
            }
        }
    }

    @ViewBuilder
    func audiaNavigationClearBackground() -> some View {
        if #available(iOS 18.0, *) {
            self.containerBackground(.clear, for: .navigation)
        } else {
            self
        }
    }

    @ViewBuilder
    func audiaScrollClipDisabled() -> some View {
        if #available(iOS 17.0, *) {
            self.scrollClipDisabled()
        } else {
            self
        }
    }

    @ViewBuilder
    func audiaVerticalContainerRelativeFrame() -> some View {
        if #available(iOS 17.0, *) {
            self.containerRelativeFrame(.vertical)
        } else {
            self.frame(minHeight: 380)
        }
    }

    @ViewBuilder
    func audiaSymbolReplaceTransition() -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }

    @ViewBuilder
    func audiaSymbolBounce<V: Equatable>(value: V) -> some View {
        if #available(iOS 17.0, *) {
            self.symbolEffect(.bounce, value: value)
        } else {
            self
        }
    }

    /// Subtle iOS 17+ interactive horizontal carousel scale/opacity settle matching Apple Music.
    @ViewBuilder
    func audiaCarouselScrollTransition() -> some View {
        if #available(iOS 17.0, *) {
            self.scrollTransition(.interactive, axis: .horizontal) { content, phase in
                content
                    .scaleEffect(phase.isIdentity ? 1.0 : 0.95)
                    .opacity(phase.isIdentity ? 1.0 : 0.86)
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func audiaOnScrollFadeProgress(
        start: CGFloat,
        distance: CGFloat,
        steps: CGFloat = 40,
        onChange: @escaping (CGFloat) -> Void
    ) -> some View {
        if #available(iOS 18.0, *) {
            self.onScrollGeometryChange(
                for: CGFloat.self,
                of: {
                    let raw = min(max(($0.contentOffset.y - start) / distance, 0), 1)
                    return (raw * steps).rounded() / steps
                },
                action: { _, newProgress in
                    onChange(newProgress)
                }
            )
        } else {
            self
        }
    }

    /// Dynamic bottom clearance for scrollable views, ensuring content can be scrolled
    /// past floating bottom chrome (AudiaSolidTabBar and MiniPlayerBarView).
    func appBottomClearance(isRootTab: Bool = false) -> some View {
        modifier(AppBottomClearanceModifier(isRootTab: isRootTab))
    }

    /// Dynamic bottom clearance for `List` containers, inserting an invisible bottom safe area inset.
    func appListBottomClearance(isRootTab: Bool = false) -> some View {
        modifier(AppListBottomClearanceModifier(isRootTab: isRootTab))
    }

    /// Circular iOS 26 Liquid Glass treatment with an ultra-thin material fallback.
    func audiaGlassCircle(isActive: Bool = false, isInteractive: Bool = false, tint: Color? = nil) -> some View {
        modifier(AudiaGlassCircleModifier(isActive: isActive, isInteractive: isInteractive, tint: tint))
    }

    /// Capsule iOS 26 Liquid Glass treatment with an ultra-thin material fallback.
    func audiaGlassCapsule(isActive: Bool = false, isInteractive: Bool = false, tint: Color? = nil) -> some View {
        modifier(AudiaGlassCapsuleModifier(isActive: isActive, isInteractive: isInteractive, tint: tint))
    }

    /// Rounded-rectangle iOS 26 Liquid Glass card treatment with an ultra-thin material fallback.
    func audiaGlassCard(cornerRadius: CGFloat = 16, isInteractive: Bool = false) -> some View {
        modifier(AudiaGlassCardModifier(cornerRadius: cornerRadius, isInteractive: isInteractive))
    }
}

struct AudiaGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 16
    var isInteractive: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            if colorScheme == .dark {
                content
                    .glassEffect(
                        .regular.tint(Color.black.opacity(PlatformCapabilities.usesDesktopLayout ? 0.28 : 0.28)).interactive(isInteractive),
                        in: shape
                    )
                    .overlay {
                        if PlatformCapabilities.usesDesktopLayout {
                            shape.strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                content
                    .glassEffect(
                        .regular.tint(Color.white.opacity(0.62)).interactive(isInteractive),
                        in: shape
                    )
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.85), Color.black.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                    }
            }
        } else {
            content
                .background(
                    shape.fill(colorScheme == .dark ? Color.clear : Color.white.opacity(0.68))
                        .background(.ultraThinMaterial, in: shape)
                )
                .overlay(
                    shape.stroke(
                        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                        lineWidth: 0.8
                    )
                )
        }
    }
}

struct AudiaGlassCapsuleModifier: ViewModifier {
    var isActive: Bool = false
    var isInteractive: Bool = true
    var tint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                content
                    .glassEffect(
                        .regular.tint(tint).interactive(isInteractive),
                        in: .capsule
                    )
            } else if colorScheme == .dark {
                let darkTint = isActive
                    ? (PlatformCapabilities.usesDesktopLayout ? Color.white.opacity(0.14) : Color.black.opacity(0.20))
                    : Color.black.opacity(0.28)
                content
                    .glassEffect(
                        .regular.tint(darkTint).interactive(isInteractive),
                        in: .capsule
                    )
                    .overlay {
                        if PlatformCapabilities.usesDesktopLayout {
                            Capsule().strokeBorder(Color.white.opacity(isActive ? 0.22 : 0.12), lineWidth: 0.75)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                let lightTint = isActive
                    ? Color.black.opacity(0.09)
                    : Color.white.opacity(0.66)
                content
                    .glassEffect(
                        .regular.tint(lightTint).interactive(isInteractive),
                        in: .capsule
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: isActive
                                        ? [Color.black.opacity(0.10), Color.black.opacity(0.04)]
                                        : [Color.white.opacity(0.90), Color.black.opacity(0.07)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                            .allowsHitTesting(false)
                    }
            }
        } else {
            let fill = colorScheme == .dark
                ? Color.white.opacity(isActive ? 0.24 : 0.10)
                : (isActive ? Color.black.opacity(0.10) : Color.white.opacity(0.76))
            let stroke = colorScheme == .dark
                ? Color.white.opacity(isActive ? 0.36 : 0.14)
                : (isActive ? Color.black.opacity(0.14) : Color.black.opacity(0.08))
            content
                .background(
                    Capsule()
                        .fill(fill)
                        .background(.ultraThinMaterial, in: Capsule())
                )
                .overlay(
                    Capsule()
                        .stroke(stroke, lineWidth: 0.8)
                )
        }
    }
}

struct AudiaGlassCircleModifier: ViewModifier {
    var isActive: Bool = false
    var isInteractive: Bool = false
    var tint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                content
                    .glassEffect(
                        .regular.tint(tint).interactive(isInteractive),
                        in: .circle
                    )
            } else if colorScheme == .dark {
                let darkTint = isActive
                    ? (PlatformCapabilities.usesDesktopLayout ? Color.white.opacity(0.14) : Color.black.opacity(0.20))
                    : Color.black.opacity(0.28)
                content
                    .glassEffect(
                        .regular.tint(darkTint).interactive(isInteractive),
                        in: .circle
                    )
                    .overlay {
                        if PlatformCapabilities.usesDesktopLayout {
                            Circle().strokeBorder(Color.white.opacity(isActive ? 0.22 : 0.12), lineWidth: 0.75)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                let lightTint = isActive
                    ? Color.black.opacity(0.09)
                    : Color.white.opacity(0.66)
                content
                    .glassEffect(
                        .regular.tint(lightTint).interactive(isInteractive),
                        in: .circle
                    )
                    .overlay {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: isActive
                                        ? [Color.black.opacity(0.10), Color.black.opacity(0.04)]
                                        : [Color.white.opacity(0.90), Color.black.opacity(0.07)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                            .allowsHitTesting(false)
                    }
            }
        } else {
            let fill = colorScheme == .dark
                ? Color.white.opacity(isActive ? 0.24 : 0.10)
                : (isActive ? Color.black.opacity(0.10) : Color.white.opacity(0.76))
            let stroke = colorScheme == .dark
                ? Color.white.opacity(isActive ? 0.36 : 0.14)
                : (isActive ? Color.black.opacity(0.14) : Color.black.opacity(0.08))
            content
                .background(
                    Circle()
                        .fill(fill)
                        .background(.ultraThinMaterial, in: Circle())
                )
                .overlay(
                    Circle()
                        .stroke(stroke, lineWidth: 0.8)
                )
        }
    }
}

/// Dynamic bottom clearance for scrollable views (ScrollView / LazyVStack), ensuring content
/// can always be scrolled comfortably past the floating MiniPlayer and TabBar.
private struct AppBottomClearanceOverrideKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var appBottomClearanceOverride: CGFloat? {
        get { self[AppBottomClearanceOverrideKey.self] }
        set { self[AppBottomClearanceOverrideKey.self] = newValue }
    }
}

struct AppBottomClearanceModifier: ViewModifier {
    var isRootTab: Bool = false
    @Environment(\.appBottomClearanceOverride) private var clearanceOverride
    @ObservedObject private var router = AppRouter.shared

    func body(content: Content) -> some View {
        let isRoot = isRootTab && router.isAtRootTab
        let hasMiniPlayer = NowPlaying.shared.isBarPresented
        let clearance = clearanceOverride ?? (isRoot
            ? (hasMiniPlayer ? 190 : 110)
            : (hasMiniPlayer ? 140 : 44))

        content
            .padding(.bottom, clearance)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: clearance)
    }
}

/// Dynamic bottom clearance for `List` containers, inserting an invisible bottom safe area inset.
struct AppListBottomClearanceModifier: ViewModifier {
    var isRootTab: Bool = false
    @Environment(\.appBottomClearanceOverride) private var clearanceOverride
    @ObservedObject private var router = AppRouter.shared

    func body(content: Content) -> some View {
        let isRoot = isRootTab && router.isAtRootTab
        let hasMiniPlayer = NowPlaying.shared.isBarPresented
        let clearance = clearanceOverride ?? (isRoot
            ? (hasMiniPlayer ? 190 : 110)
            : (hasMiniPlayer ? 140 : 44))

        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: clearance)
                    .allowsHitTesting(false)
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: clearance)
    }
}

/// Smooth top-edge fade scrim behind floating headers, extending past the status bar
/// and softly fading out scrolled content below the header controls.
struct AudiaTopFadeScrim: View {
    var height: CGFloat = 175
    var translucent: Bool = false
    var opacity: Double = 1.0

    @ViewBuilder
    var body: some View {
        if PlatformCapabilities.usesDesktopLayout {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white.opacity(0.65), location: 0.48),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: min(height, 76))
                .opacity(opacity)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        } else {
            LinearGradient(
                stops: translucent
                    ? [
                        .init(color: AudiaTheme.background.opacity(0.90), location: 0.0),
                        .init(color: AudiaTheme.background.opacity(0.72), location: 0.48),
                        .init(color: AudiaTheme.background.opacity(0.35), location: 0.78),
                        .init(color: AudiaTheme.background.opacity(0), location: 1.0)
                    ]
                    : [
                        .init(color: AudiaTheme.background, location: 0.0),
                        .init(color: AudiaTheme.background.opacity(0.95), location: 0.50),
                        .init(color: AudiaTheme.background.opacity(0.62), location: 0.76),
                        .init(color: AudiaTheme.background.opacity(0.22), location: 0.90),
                        .init(color: AudiaTheme.background.opacity(0), location: 1.0)
                    ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: height)
            .opacity(opacity)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
}

/// Subtle bottom-edge fade scrim behind the floating tab bar and mini player.
struct AudiaBottomFadeScrim: View {
    var height: CGFloat = 120

    @ViewBuilder
    var body: some View {
        if PlatformCapabilities.usesDesktopLayout {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .white.opacity(0.65), location: 0.52),
                            .init(color: .white, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: min(height, 88))
                .allowsHitTesting(false)
        } else {
            LinearGradient(
                stops: [
                    .init(color: AudiaTheme.background.opacity(0), location: 0.0),
                    .init(color: AudiaTheme.background.opacity(0.20), location: 0.45),
                    .init(color: AudiaTheme.background.opacity(0.48), location: 0.78),
                    .init(color: AudiaTheme.background.opacity(0.72), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: height)
            .allowsHitTesting(false)
        }
    }
}

/// Cross-version wrapper around `ContentUnavailableView` (iOS 17+) with an iOS 16 fallback.
struct AudiaUnavailableView<LabelContent: View, DescriptionContent: View>: View {
    private let labelBuilder: () -> LabelContent
    private let descriptionBuilder: () -> DescriptionContent

    init(
        @ViewBuilder label: @escaping () -> LabelContent,
        @ViewBuilder description: @escaping () -> DescriptionContent
    ) {
        self.labelBuilder = label
        self.descriptionBuilder = description
    }

    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                labelBuilder()
            } description: {
                descriptionBuilder()
            }
        } else {
            VStack(spacing: 12) {
                labelBuilder()
                    .labelStyle(AudiaUnavailableLabelStyle())
                descriptionBuilder()
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension AudiaUnavailableView where LabelContent == Label<Text, Image>, DescriptionContent == Text {
    init(_ titleKey: LocalizedStringKey, systemImage: String, description: Text) {
        self.labelBuilder = { Label(titleKey, systemImage: systemImage) }
        self.descriptionBuilder = { description }
    }

    init(_ title: String, systemImage: String, description: Text) {
        self.labelBuilder = { Label(title, systemImage: systemImage) }
        self.descriptionBuilder = { description }
    }
}

private struct AudiaUnavailableLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 10) {
            configuration.icon
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            configuration.title
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
        }
    }
}
