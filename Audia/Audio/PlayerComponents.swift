//
//  PlayerComponents.swift
//  Audia
//

import SwiftUI
import AVKit

enum NowPlayingPanelPresentation {
    case sidebar
    case card
}

struct NowPlayingPaneBackground: View {
    let image: UIImage?
    let colors: [Color]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        GeometryReader { geometry in
            ZStack {
                if isLight {
                    Color(white: 0.96)
                } else {
                    Color(white: 0.06)
                }

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 64, opaque: true)
                        .saturation(isLight ? 1.15 : 1.3)
                        .opacity(isLight ? (PlatformCapabilities.usesDesktopLayout ? 0.14 : 0.24) : (PlatformCapabilities.usesDesktopLayout ? 0.18 : 0.55))
                }

                if PlatformCapabilities.usesDesktopLayout, #available(iOS 18.0, *) {
                    DesktopAmbientMesh(colors: colors, isLight: isLight)
                        .opacity(isLight ? 0.42 : 0.56)
                }

                LinearGradient(
                    colors: isLight
                        ? [
                            (colors.first ?? .white).opacity(PlatformCapabilities.usesDesktopLayout ? 0.12 : 0.20),
                            (colors.dropFirst().first ?? colors.first ?? .white).opacity(PlatformCapabilities.usesDesktopLayout ? 0.08 : 0.14),
                            Color.white.opacity(0.68)
                        ]
                        : [
                            (colors.first ?? .black).opacity(PlatformCapabilities.usesDesktopLayout ? 0.16 : 0.45),
                            (colors.dropFirst().first ?? colors.first ?? .black).opacity(PlatformCapabilities.usesDesktopLayout ? 0.10 : 0.32),
                            .black.opacity(0.76)
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if PlatformCapabilities.usesDesktopLayout, #available(iOS 18.0, *) {
                    DesktopAmbientMesh(colors: colors, isLight: isLight)
                        .opacity(isLight ? 0.42 : 0.56)
                }

                LinearGradient(
                    colors: isLight
                        ? [.white.opacity(0.18), .white.opacity(0.28), .white.opacity(0.72)]
                        : [.black.opacity(0.12), .black.opacity(0.18), .black.opacity(0.66)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@available(iOS 18.0, *)
private struct DesktopAmbientMesh: View {
    let colors: [Color]
    let isLight: Bool

    private var palette: [Color] {
        let base = isLight ? Color(white: 0.94) : Color(white: 0.08)
        let c1 = colors.first ?? base
        let c2 = colors.dropFirst().first ?? c1.opacity(0.75)
        let c3 = colors.dropFirst(2).first ?? c2.opacity(0.65)
        return [
            c1, c2, base,
            c2, c3, c1.opacity(0.7),
            base, c3.opacity(0.6), base
        ]
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * 0.25
            let dx = Float(sin(t) * 0.08)
            let dy = Float(cos(t * 0.8) * 0.08)
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0.0, 0.0], [0.5, 0.0], [1.0, 0.0],
                    [0.0, 0.5], [0.5 + dx, 0.5 + dy], [1.0, 0.5],
                    [0.0, 1.0], [0.5, 1.0], [1.0, 1.0]
                ],
                colors: palette
            )
            .blur(radius: 28)
        }
    }
}

struct NowPlayingPaneHeader<Actions: View>: View {
    let onCollapse: () -> Void
    let presentation: NowPlayingPanelPresentation
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 2) {
            Text("Now Playing")
                .font(.satoshi(.headline, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 8)

            Spacer(minLength: 4)
            actions()

            NowPlayingPaneButton(
                title: presentation == .card ? "Close" : "Minimize Player",
                icon: presentation == .card ? "xmark" : "sidebar.right",
                action: onCollapse
            )
        }
        .padding(.horizontal, 12)
        .padding(.top, PlatformCapabilities.usesDesktopLayout ? 0 : 8)
        .frame(height: PlatformCapabilities.usesDesktopLayout ? 52 : nil)
    }
}

struct NowPlayingPaneButton: View {
    let title: LocalizedStringKey
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .semibold))
                .foregroundStyle(AudiaTheme.textSecondary)
                .frame(width: PlatformCapabilities.usesDesktopLayout ? 30 : 44, height: PlatformCapabilities.usesDesktopLayout ? 30 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
        .accessibilityLabel(title)
        .help(title)
    }
}

struct NowPlayingPaneArtwork<Details: View>: View {
    let image: UIImage?
    let placeholderIcon: String
    @ViewBuilder var details: () -> Details

    var body: some View {
        GeometryReader { geometry in
            let maxSide: CGFloat = geometry.size.width >= 440 ? 320 : 260
            let side = max(1, min(maxSide, geometry.size.width - 64, max(136, geometry.size.height * 0.60)))
            let size = image?.size ?? CGSize(width: 1, height: 1)
            let scale = side / max(1, size.width, size.height)

            ScrollView {
                VStack(spacing: 22) {
                    ZStack {
                        AudiaTheme.surfaceVariant
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                        } else {
                            Image(systemName: placeholderIcon)
                                .font(.system(size: 48, weight: .light))
                                .foregroundStyle(AudiaTheme.textMuted)
                        }
                    }
                    .frame(width: max(1, size.width * scale), height: max(1, size.height * scale))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(AudiaTheme.textPrimary.opacity(0.08))
                    }
                    .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
                    .accessibilityHidden(true)

                    details()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, minHeight: PlatformCapabilities.usesDesktopLayout ? 0 : geometry.size.height, alignment: .top)
            }
            .scrollIndicators(.hidden)
        }
    }
}

struct NowPlayingPaneFooter<Controls: View>: View {
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        VStack(spacing: 12) {
            Divider()
            VStack(spacing: 12, content: controls)
                .frame(maxWidth: 420)
                .padding(.horizontal, 22)
                .padding(.bottom, 20)
        }
    }
}

// MARK: - ProgressBar
struct ProgressBar: View {
    @Binding var progress: Float
    let accentColor: Color
    let isPlaying: Bool
    let onEditingChanged: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false
    @State private var isHovered = false
    @State private var lastHapticStep = -1

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let elapsedWidth = max(0, min(width, width * CGFloat(progress)))
            let trackHeight: CGFloat = PlatformCapabilities.usesDesktopLayout
                ? ((isDragging || isHovered) ? 9 : 5)
                : (isDragging ? 11 : 7)

            ZStack(alignment: .leading) {
                // Remaining track (unwatched)
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14))
                    .frame(height: trackHeight)

                // Elapsed track (watched, marked)
                Capsule()
                    .fill(AudiaTheme.primary)
                    .frame(width: elapsedWidth, height: trackHeight)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isDragging)
            .animation(.easeOut(duration: 0.16), value: isHovered)
            .onHover { hovering in
                if PlatformCapabilities.usesDesktopLayout {
                    isHovered = hovering
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let loc = value.location.x
                        let percent = max(0, min(1, loc / max(width, 1)))
                        let step = Int(percent * 25)
                        if !isDragging {
                            isDragging = true
                            lastHapticStep = step
                            Haptics.selection()
                        } else if step != lastHapticStep {
                            lastHapticStep = step
                            if percent == 0 || percent == 1 {
                                Haptics.soft()
                            } else {
                                Haptics.selection()
                            }
                        }
                        onEditingChanged(true)
                        progress = Float(percent)
                    }
                    .onEnded { _ in
                        isDragging = false
                        lastHapticStep = -1
                        Haptics.soft()
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 20)
    }
}

// MARK: - PlaybackControlsRow
struct PlayerPlayPauseButton: View {
    let isPlaying: Bool
    let action: () -> Void
    var inSidebar = false

    var body: some View {
        Button(action: {
            Haptics.medium()
            action()
        }) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: inSidebar ? (PlatformCapabilities.usesDesktopLayout ? 20 : 23) : 38, weight: .bold))
                .foregroundStyle(inSidebar ? AudiaTheme.background : AudiaTheme.textPrimary)
                .audiaSymbolReplaceTransition()
                .frame(width: inSidebar ? (PlatformCapabilities.usesDesktopLayout ? 44 : 54) : 64, height: inSidebar ? (PlatformCapabilities.usesDesktopLayout ? 44 : 54) : 64)
                .background {
                    if inSidebar { Circle().fill(AudiaTheme.textPrimary) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.88))
        .frame(width: 56, height: inSidebar ? 54 : 48)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

struct PlaybackControlsRow: View {
    let isPlaying: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    var playbackMode: PlaybackMode = .off

    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void
    var onCyclePlaybackMode: (() -> Void)? = nil
    var onQueue: (() -> Void)? = nil
    var inSidebar = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: {
                Haptics.toggle()
                onCyclePlaybackMode?()
            }) {
                Image(systemName: playbackMode.iconName)
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 15 : 19, weight: .semibold))
                    .foregroundStyle(playbackMode.isActive ? AudiaTheme.primary : Color.primary.opacity(0.76))
                    .audiaSymbolReplaceTransition()
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 30 : 44, height: PlatformCapabilities.usesDesktopLayout ? 30 : 44)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .frame(maxWidth: .infinity)
            .accessibilityLabel(playbackMode.accessibilityLabel)

            Button(action: {
                Haptics.trackChanged()
                onPrevious()
            }) {
                Image(systemName: "backward.fill")
                    .font(.system(size: PlatformCapabilities.usesDesktopLayout ? 19 : 26, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 36 : 48, height: PlatformCapabilities.usesDesktopLayout ? 36 : 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .disabled(!hasPrevious)
            .opacity(hasPrevious ? 1 : 0.35)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Previous")

            PlayerPlayPauseButton(isPlaying: isPlaying, action: onPlayPause, inSidebar: inSidebar)
                .frame(maxWidth: .infinity)

            Button(action: {
                Haptics.trackChanged()
                onNext()
            }) {
                Image(systemName: "forward.fill")
                    .font(.system(size: PlatformCapabilities.usesDesktopLayout ? 19 : 26, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 36 : 48, height: PlatformCapabilities.usesDesktopLayout ? 36 : 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .disabled(!hasNext)
            .opacity(hasNext ? 1 : 0.35)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Next")

            Button(action: {
                Haptics.light()
                onQueue?()
            }) {
                Image(systemName: "list.bullet")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 15 : 20, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.76))
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 30 : 44, height: PlatformCapabilities.usesDesktopLayout ? 30 : 44)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.85))
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Queue")
        }
        .padding(.horizontal, inSidebar ? 0 : 16)
    }
}

struct PlayerTransportAirPlayFooter: View {
    let isPlaying: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PlaybackControlsRow(
                isPlaying: isPlaying,
                hasPrevious: hasPrevious,
                hasNext: hasNext,
                onPrevious: onPrevious,
                onPlayPause: onPlayPause,
                onNext: onNext
            )
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isPlaying)

            HStack {
                Spacer()
                PlayerAirPlayControl()
                Spacer()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 16)
    }
}

// MARK: - SecondaryActionsRow
struct SecondaryActionsRow: View {
    @Binding var showQueue: Bool
    @Binding var isRepeatOn: Bool

    var body: some View {
        HStack(spacing: 0) {
            PlayerAirPlayControl()
                .frame(maxWidth: .infinity)

            // Queue + Repeat stacked like Apple Music
            ZStack(alignment: .topTrailing) {
                Button {
                    showQueue.toggle()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.satoshi(.title3))
                        .foregroundStyle(showQueue ? AudiaTheme.textPrimary : AudiaTheme.textSecondary)
                        .padding(10)
                        .background(showQueue ? Circle().fill(AudiaTheme.surfaceVariant) : Circle().fill(.clear))
                        .overlay(showQueue ? Circle().stroke(AudiaTheme.surfaceBorder, lineWidth: 1) : nil)
                }
                .accessibilityLabel("Queue")

                if !showQueue {
                    Button {
                        isRepeatOn.toggle()
                    } label: {
                        Image(systemName: isRepeatOn ? "repeat.1" : "repeat")
                            .font(.satoshi(size: 15, weight: .semibold))
                            .foregroundStyle(isRepeatOn ? AudiaTheme.textPrimary : AudiaTheme.textSecondary)
                            .padding(4)
                    }
                    .offset(x: 2, y: -2)
                    .accessibilityLabel(isRepeatOn ? "Repeat one" : "Repeat all")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 16)
    }
}

struct PlayerAirPlayControl: View {
    var body: some View {
        Button {} label: {
            Image(systemName: "airplayaudio")
                .font(.satoshi(.title3))
                .foregroundStyle(AudiaTheme.textSecondary)
                .padding(10)
        }
        .overlay(AirPlayButton())
        .accessibilityLabel("AirPlay")
    }
}

// MARK: - AirPlayButton
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: UIViewRepresentableContext<Self>) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor.clear
        picker.activeTintColor = UIColor.clear
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: UIViewRepresentableContext<Self>) {}
}
