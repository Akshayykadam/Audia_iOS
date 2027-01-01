import SwiftUI
import UniformTypeIdentifiers

/// Mac dimensions are independent of the touch layouts used on iPhone and iPad.
enum DesktopLayout {
    static let sidebarWidth: CGFloat = 184
    static let playerWidth: CGFloat = 304
    static let minPlayerWidth: CGFloat = 280
    static let maxPlayerWidth: CGFloat = 560
    static let minContentWidth: CGFloat = 360
    static let playerBreakpoint: CGFloat = 1_040
    static let pagePadding: CGFloat = 24

    static func clampedPlayerWidth(_ proposed: CGFloat, windowWidth: CGFloat, sidebarWidth: CGFloat) -> CGFloat {
        let maxAvailable = max(minPlayerWidth, windowWidth - sidebarWidth - minContentWidth - 32)
        let upperBound = min(maxPlayerWidth, maxAvailable)
        return min(upperBound, max(minPlayerWidth, proposed))
    }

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

#if targetEnvironment(macCatalyst)
/// Native macOS-style draggable divider for resizing the right-hand Now Playing pane.
struct MacPaneResizeHandle: View {
    @Binding var width: Double
    @Binding var isDragging: Bool
    let windowWidth: CGFloat
    let sidebarWidth: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var dragStartWidth: CGFloat?

    var body: some View {
        ZStack {
            Color.clear
            Capsule(style: .continuous)
                .fill(handleColor)
                .frame(width: isDragging ? 4 : 3, height: isDragging ? 52 : 36)
                .opacity((isHovered || isDragging) ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: isHovered)
                .animation(.easeOut(duration: 0.14), value: isDragging)
        }
        .frame(width: 10)
        .frame(maxHeight: .infinity)
        .padding(.vertical, 36)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            MacResizeCursor.setActive(hovering || isDragging)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = DesktopLayout.clampedPlayerWidth(
                            CGFloat(width),
                            windowWidth: windowWidth,
                            sidebarWidth: sidebarWidth
                        )
                        isDragging = true
                        MacResizeCursor.setActive(true)
                    }
                    guard let start = dragStartWidth else { return }
                    let proposed = start - value.translation.width
                    let clamped = DesktopLayout.clampedPlayerWidth(
                        proposed,
                        windowWidth: windowWidth,
                        sidebarWidth: sidebarWidth
                    )
                    width = Double(clamped)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    isDragging = false
                    MacResizeCursor.setActive(isHovered)
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                width = Double(DesktopLayout.clampedPlayerWidth(
                    DesktopLayout.playerWidth,
                    windowWidth: windowWidth,
                    sidebarWidth: sidebarWidth
                ))
            }
        }
        .onDisappear {
            dragStartWidth = nil
            isDragging = false
            MacResizeCursor.setActive(false)
        }
        .help("Drag to resize Now Playing (double-click to reset)")
        .accessibilityLabel("Resize Now Playing pane")
    }

    private var handleColor: Color {
        if isDragging {
            return colorScheme == .dark ? Color.white.opacity(0.60) : Color.black.opacity(0.45)
        }
        return colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.24)
    }
}

private enum MacResizeCursor {
    private static var isPushed = false

    static func setActive(_ active: Bool) {
        guard active != isPushed else { return }
        guard let cursorClass = NSClassFromString("NSCursor") as? NSObject.Type else { return }
        let getter = NSSelectorFromString("resizeLeftRightCursor")
        guard cursorClass.responds(to: getter),
              let cursor = cursorClass.perform(getter)?.takeUnretainedValue() as? NSObject else { return }
        if active {
            let pushSel = NSSelectorFromString("push")
            if cursor.responds(to: pushSel) {
                _ = cursor.perform(pushSel)
                isPushed = true
            }
        } else {
            let popSel = NSSelectorFromString("pop")
            if cursorClass.responds(to: popSel) {
                _ = cursorClass.perform(popSel)
            }
            isPushed = false
        }
    }
}
#endif

// MARK: - Drag-and-Drop Payloads (Songs → Playlists / Queue)

enum AudiaSongDrag {
    static let songPrefix = "audia-song:"
    static let queueIndexPrefix = "audia-queue-idx:"

    static func provider(for song: SongItem) -> NSItemProvider {
        guard let data = try? JSONEncoder().encode(song),
              let json = String(data: data, encoding: .utf8) else {
            return NSItemProvider(object: song.title as NSString)
        }
        return NSItemProvider(object: (songPrefix + json) as NSString)
    }

    static func provider(forQueueIndex index: Int) -> NSItemProvider {
        NSItemProvider(object: "\(queueIndexPrefix)\(index)" as NSString)
    }

    static func loadString(from providers: [NSItemProvider], completion: @escaping @Sendable (String) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            return false
        }
        provider.loadObject(ofClass: NSString.self) { obj, _ in
            if let str = obj as? String {
                completion(str)
            }
        }
        return true
    }

    static func decodeSong(from payload: String) -> SongItem? {
        guard payload.hasPrefix(songPrefix) else { return nil }
        let json = String(payload.dropFirst(songPrefix.count))
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SongItem.self, from: data)
    }

    static func decodeQueueIndex(from payload: String) -> Int? {
        guard payload.hasPrefix(queueIndexPrefix) else { return nil }
        return Int(payload.dropFirst(queueIndexPrefix.count))
    }

    static func addSong(_ song: SongItem, toPlaylistId playlistId: String) async {
        do {
            try await DatabaseService.shared.addSongToPlaylist(song, playlistId: playlistId)
            await MainActor.run {
                NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
            }
        } catch {
            Log.db.error("Drag-drop addSong failed: \(error.localizedDescription)")
        }
    }
}

extension View {
    @ViewBuilder
    func macSongDraggable(_ song: SongItem) -> some View {
        #if targetEnvironment(macCatalyst)
        self.onDrag { AudiaSongDrag.provider(for: song) }
        #else
        self
        #endif
    }
}
