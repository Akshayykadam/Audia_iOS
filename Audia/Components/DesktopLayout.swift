import SwiftUI

/// Mac dimensions are independent of the touch layouts used on iPhone and iPad.
enum DesktopLayout {
    static let sidebarWidth: CGFloat = 184
    static let playerWidth: CGFloat = 304
    static let playerBreakpoint: CGFloat = 1_040
    static let pagePadding: CGFloat = 24

    static var moodColumns: [GridItem] {
        #if targetEnvironment(macCatalyst)
        [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 12)]
        #else
        [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        #endif
    }
}

extension View {
    @ViewBuilder
    func desktopContentBounds() -> some View {
        #if targetEnvironment(macCatalyst)
        self.clipped()
        #else
        self
        #endif
    }

    @ViewBuilder
    func mobileHeroSafeArea() -> some View {
        #if targetEnvironment(macCatalyst)
        self
        #else
        self.ignoresSafeArea(edges: .top)
        #endif
    }

    @ViewBuilder
    func desktopSettingsWidth() -> some View {
        #if targetEnvironment(macCatalyst)
        self.environment(\.defaultMinListRowHeight, 34)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }
}

struct DesktopGlassPanelModifier: ViewModifier {
    let enabled: Bool
    var cornerRadius: CGFloat = 22

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.audiaGlassCard(cornerRadius: cornerRadius)
        } else {
            content
        }
    }
}

struct DesktopControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DesktopControlLabel(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct DesktopControlLabel<Label: View>: View {
        let label: Label
        let isPressed: Bool
        @State private var isHovered = false

        var body: some View {
            label
                .scaleEffect(isPressed ? 0.90 : (isHovered ? 1.05 : 1.0))
                .background(Color.primary.opacity(isPressed ? 0.14 : isHovered ? 0.08 : 0), in: Capsule())
                .onHover { isHovered = $0 }
                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isPressed)
                .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isHovered)
        }
    }
}

struct DesktopCollectionHeader<Artwork: View>: View {
    let title: String
    let kind: String
    var topPadding: CGFloat = 66
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            artwork()
                .frame(width: 148, height: 148)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09),
                            lineWidth: 0.8
                        )
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.16), radius: 18, y: 8)

            VStack(alignment: .leading, spacing: 10) {
                Text(LocalizedStringKey(kind))
                    .font(.satoshi(size: 10, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(AudiaTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .audiaGlassCapsule(isInteractive: false)

                Text(title)
                    .font(.satoshi(size: 32, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .padding(.top, topPadding)
        .padding(.bottom, 24)
        .background(alignment: .top) {
            GeometryReader { geo in
                artwork()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: 280)
                    .clipped()
                    .blur(radius: 56)
                    .opacity(colorScheme == .dark ? 0.42 : 0.24)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white, location: 0.14),
                                .init(color: .white.opacity(0.65), location: 0.58),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
            .frame(height: 280)
            .allowsHitTesting(false)
        }
    }
}

/// A compact, full-width transport for windows without the player inspector.
struct DesktopMiniPlayer: View {
    let podcast: Bool
    let onExpand: () -> Void
    @ObservedObject private var music = NowPlaying.shared
    @ObservedObject private var episodes = PodcastPlayerController.shared

    var body: some View {
        HStack(spacing: 16) {
            Button(action: onExpand) {
                HStack(spacing: 10) {
                    if podcast {
                        Image(systemName: "mic.fill").frame(width: 38, height: 38)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    } else if let image = music.thumbnailUIImage {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 38, height: 38).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Image(systemName: "music.note").frame(width: 38, height: 38)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(podcast ? (episodes.currentEpisode?.title ?? "Podcast") : music.title)
                            .font(.satoshi(size: 13, weight: .semibold)).lineLimit(1)
                        Text(podcast ? "Podcast" : music.displayArtist)
                            .font(.satoshi(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show Now Playing")

            Button {
                if podcast { episodes.playPrevious() } else { music.playPrevious() }
            } label: { Image(systemName: "backward.fill").frame(width: 28, height: 32) }
                .buttonStyle(DesktopControlStyle()).accessibilityLabel("Previous")
            Button {
                if podcast { episodes.togglePlayPause() } else { PlayerController.shared.togglePlayPause() }
            } label: {
                let symbolName = (podcast ? episodes.isPlaying : music.isPlaying) ? "pause.fill" : "play.fill"
                if #available(iOS 17.0, *) {
                    Image(systemName: symbolName)
                        .font(.system(size: 17))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 32, height: 32)
                } else {
                    Image(systemName: symbolName)
                        .font(.system(size: 17))
                        .frame(width: 32, height: 32)
                }
            }
            .buttonStyle(DesktopControlStyle()).accessibilityLabel("Play or pause")
            Button {
                if podcast { episodes.playNext() } else { music.playNext() }
            } label: { Image(systemName: "forward.fill").frame(width: 28, height: 32) }
                .buttonStyle(DesktopControlStyle()).accessibilityLabel("Next")
            Button(action: onExpand) {
                Image(systemName: "sidebar.right").frame(width: 28, height: 32)
            }
            .buttonStyle(DesktopControlStyle()).help("Show Now Playing")
        }
        .foregroundStyle(AudiaTheme.textPrimary)
        .padding(.horizontal, 16)
        .frame(height: 60)
        .frame(maxWidth: 680)
        .audiaGlassCapsule(isInteractive: true)
        .shadow(color: .black.opacity(0.22), radius: 18, y: 6)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .animation(.easeInOut(duration: 0.22), value: music.videoId)
    }
}
