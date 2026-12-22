//
//  LyricsView.swift
//  Audia
//

import SwiftUI

struct LyricsScrollSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var np = NowPlaying.shared
    private let player = PlayerController.shared

    @State private var result: LyricsResult?
    @State private var isLoading = false
    @State private var userScrolledAt: Date?
    @State private var isUserScrolling = false
    @State private var selectedRange: ClosedRange<Int>?
    @State private var shareLyricsPayload: ShareLyricsPayload?

    private struct ShareLyricsPayload: Identifiable {
        let id = UUID()
        let song: SongItem
        let lines: [String]
    }

    private var activeLineIndex: Int? {
        guard let result, result.isSynced else { return nil }
        let t = np.currentTime + 0.15
        var lastMatch: Int?
        for (idx, line) in result.lines.enumerated() {
            if let lineTime = line.time, lineTime <= t {
                lastMatch = idx
            } else {
                break
            }
        }
        return lastMatch
    }

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 14) {
                    ProgressView()
                        .tint(AudiaTheme.textPrimary.opacity(0.85))
                        .scaleEffect(1.1)
                    Text("Loading Lyrics")
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result, !result.lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            Spacer().frame(height: 18)

                            ForEach(Array(result.lines.enumerated()), id: \.element.id) { index, line in
                                lyricRow(line: line, index: index, isSynced: result.isSynced)
                                    .id(line.id)
                            }

                            Spacer().frame(height: 110)
                        }
                        .padding(.horizontal, 24)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { _ in
                                userScrolledAt = Date()
                                if !isUserScrolling {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        isUserScrolling = true
                                    }
                                }
                            }
                            .onEnded { _ in
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 2_800_000_000)
                                    guard selectedRange == nil else { return }
                                    if let scrolled = userScrolledAt, Date().timeIntervalSince(scrolled) >= 2.7 {
                                        withAnimation(.easeInOut(duration: 0.35)) {
                                            isUserScrolling = false
                                        }
                                        if let idx = activeLineIndex, result.lines.indices.contains(idx) {
                                            withAnimation(.spring(response: 0.6, dampingFraction: 0.88)) {
                                                proxy.scrollTo(result.lines[idx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                                            }
                                        }
                                    }
                                }
                            }
                    )
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white, location: 0.06),
                                .init(color: .white, location: 0.84),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onChange(of: activeLineIndex) { newIdx in
                        guard selectedRange == nil,
                              let newIdx, result.lines.indices.contains(newIdx), !isUserScrolling else { return }
                        withAnimation(.spring(response: 0.58, dampingFraction: 0.86)) {
                            proxy.scrollTo(result.lines[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                        }
                    }
                    .onAppear {
                        if let idx = activeLineIndex, result.lines.indices.contains(idx) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) {
                                    proxy.scrollTo(result.lines[idx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                                }
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let range = selectedRange {
                            selectionActionBar(count: range.count)
                                .padding(.bottom, 12)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.32, dampingFraction: 0.86), value: selectedRange)
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(AudiaTheme.textMuted)

                    Text("Lyrics Not Available")
                        .font(.satoshi(size: 17, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textSecondary)

                    Button {
                        Haptics.light()
                        Task { await loadLyricsForCurrentSong() }
                    } label: {
                        Text("Try Again")
                            .font(.satoshi(size: 14, weight: .semibold))
                            .foregroundStyle(AudiaTheme.textPrimary)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(AudiaTheme.textPrimary.opacity(0.12)))
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.92))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: np.videoId) {
            selectedRange = nil
            await loadLyricsForCurrentSong()
        }
        .sheet(item: $shareLyricsPayload) { payload in
            ShareLyricsSheet(song: payload.song, lines: payload.lines)
        }
    }

    private func isSelectableLine(_ line: LyricLine) -> Bool {
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        let lower = trimmed.lowercased()
        if lower == "♪" || lower == "♫" || lower == "[instrumental]" || lower == "instrumental" {
            return false
        }
        return true
    }

    private func handleSelectionTap(at index: Int, line: LyricLine) {
        guard isSelectableLine(line), let range = selectedRange else { return }
        Haptics.selection()
        if index == range.lowerBound - 1, range.count < 6 {
            selectedRange = index...range.upperBound
        } else if index == range.upperBound + 1, range.count < 6 {
            selectedRange = range.lowerBound...index
        } else if index == range.lowerBound || index == range.upperBound {
            if range.count == 1 {
                selectedRange = nil
            } else if index == range.lowerBound {
                selectedRange = (range.lowerBound + 1)...range.upperBound
            } else {
                selectedRange = range.lowerBound...(range.upperBound - 1)
            }
        } else {
            selectedRange = index...index
        }
    }

    private func selectionActionBar(count: Int) -> some View {
        HStack(spacing: 12) {
            Button {
                Haptics.light()
                selectedRange = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 42, height: 42)
                    .audiaGlassCircle(isInteractive: true)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
            .accessibilityLabel("Cancel lyrics selection")

            Button {
                Haptics.light()
                guard let range = selectedRange,
                      let lines = result?.lines,
                      let vid = np.videoId, !vid.isEmpty else { return }
                let clampedLower = max(0, range.lowerBound)
                let clampedUpper = min(lines.count - 1, range.upperBound)
                guard clampedLower <= clampedUpper else { return }
                let picked = Array(lines[clampedLower...clampedUpper].map(\.text))
                let song = SongItem(
                    videoId: vid,
                    title: np.title,
                    artists: np.artists.isEmpty ? [YTArtist(name: np.displayArtist, id: nil)] : np.artists,
                    album: np.albumTitle.isEmpty ? nil : np.albumTitle,
                    albumId: nil,
                    duration: Int(np.duration),
                    thumbnailUrl: ArtworkURLs.fallback(for: vid),
                    isExplicit: false,
                    playlistId: nil,
                    likeStatus: nil
                )
                shareLyricsPayload = ShareLyricsPayload(song: song, lines: picked)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Share (\(count)/6)")
                        .font(.satoshi(size: 14, weight: .bold))
                }
                .foregroundStyle(AudiaTheme.textPrimary)
                .padding(.horizontal, 18)
                .frame(height: 42)
                .audiaGlassCapsule(isInteractive: true)
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func lyricRow(line: LyricLine, index: Int, isSynced: Bool) -> some View {
        let isSelecting = selectedRange != nil
        let isSelected = selectedRange?.contains(index) ?? false
        let isActive = !isSynced || activeLineIndex == index
        let distance = activeLineIndex.map { abs($0 - index) } ?? 0
        let blurRadius: CGFloat = {
            if isSelecting { return 0 }
            guard isSynced, !isUserScrolling, !isActive else { return 0 }
            return distance == 1 ? 0.55 : 1.4
        }()
        let textOpacity: Double = {
            if isSelecting { return isSelected ? 1.0 : 0.28 }
            if !isSynced { return 0.95 }
            if isUserScrolling { return isActive ? 1.0 : 0.65 }
            return isActive ? 1.0 : (distance == 1 ? 0.40 : 0.28)
        }()

        VStack(alignment: .leading, spacing: 7) {
            Text(line.text)
                .font(.satoshi(size: 33, weight: .bold))
                .lineSpacing(3)
                .foregroundStyle(AudiaTheme.textPrimary.opacity(textOpacity))
                .multilineTextAlignment(.leading)

            if let romanized = line.romanizedText, !romanized.isEmpty {
                Text(romanized)
                    .font(.satoshi(size: 18, weight: .medium))
                    .lineSpacing(2)
                    .foregroundStyle(AudiaTheme.textPrimary.opacity(isSelecting ? (isSelected ? 0.78 : 0.22) : (isActive ? 0.78 : (isUserScrolling ? 0.5 : 0.3))))
                    .multilineTextAlignment(.leading)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, isSelecting ? 12 : 0)
        .padding(.vertical, isSelecting ? 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AudiaTheme.textPrimary.opacity(0.14))
            }
        }
        .blur(radius: isUserScrolling ? 0 : blurRadius)
        .scaleEffect(isSelecting ? 1.0 : (isSynced ? (isActive ? 1.0 : 0.95) : 1.0), anchor: .leading)
        .animation(.spring(response: 0.55, dampingFraction: 0.84), value: activeLineIndex)
        .animation(.easeInOut(duration: 0.22), value: selectedRange)
        .animation(.easeInOut(duration: 0.25), value: isUserScrolling)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                handleSelectionTap(at: index, line: line)
                return
            }
            guard isSynced, let time = line.time else { return }
            Haptics.selection()
            userScrolledAt = nil
            isUserScrolling = false
            player.seek(to: time)
            np.currentTime = time
            player.updateNowPlayingProgress()
        }
        .onLongPressGesture(minimumDuration: 0.35) {
            guard isSelectableLine(line) else { return }
            Haptics.medium()
            isUserScrolling = true
            userScrolledAt = Date()
            selectedRange = index...index
        }
    }

    private func loadLyricsForCurrentSong() async {
        guard let vid = np.videoId, !vid.isEmpty else {
            result = nil
            return
        }
        isLoading = true
        let fetched = await LyricsService.shared.fetchLyrics(
            videoId: vid,
            title: np.title,
            artist: np.displayArtist,
            duration: np.duration
        )
        result = fetched
        isLoading = false

        if let fetched, !fetched.lines.isEmpty {
            await performRomanization(videoId: vid, lines: fetched.lines)
        }
    }

    private func performRomanization(videoId: String, lines: [LyricLine]) async {
        let romanized = await LyricsService.shared.romanizeLines(videoId: videoId, lines: lines)
        if np.videoId == videoId, var current = result {
            current.lines = romanized
            result = current
        }
    }
}
