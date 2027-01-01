//
//  ListeningRecapView.swift
//  Audia
//

import SwiftUI

struct ListeningRecapView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var period: RecapPeriod = .month
    @State private var stats: ListeningRecapStats?
    @State private var isLoading = true
    @State private var heroColors: [Color] = [Color(red: 0.16, green: 0.18, blue: 0.44), Color(red: 0.36, green: 0.14, blue: 0.38)]
    @State private var heroArtwork: UIImage?
    @State private var shareImage: UIImage?

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Color.clear.frame(height: 54)

                    Picker("Timeframe", selection: $period) {
                        ForEach(RecapPeriod.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)

                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 60)
                    } else if let stats, stats.totalPlays > 0 {
                        recapCard(stats: stats)
                            .shadow(color: .black.opacity(0.24), radius: 22, y: 10)

                        Button {
                            Haptics.light()
                            exportShareCard(stats: stats)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 15, weight: .bold))
                                Text("Share Recap Card")
                                    .font(.satoshi(size: 15, weight: .bold))
                            }
                            .foregroundStyle(AudiaTheme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(AudiaTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.97))

                        if !stats.topSongs.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Top Songs")
                                    .font(.satoshi(size: 18, weight: .bold))
                                    .foregroundStyle(AudiaTheme.textPrimary)

                                ForEach(Array(stats.topSongs.enumerated()), id: \.element.id) { idx, entry in
                                    Button {
                                        let all = stats.topSongs.map { SongItem(entity: $0.song) }
                                        NowPlaying.shared.setQueue(all, startIndex: idx)
                                        NowPlaying.shared.playCurrentSong(logContext: "recapPlay")
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text("\(idx + 1)")
                                                .font(.satoshi(size: 15, weight: .bold))
                                                .foregroundStyle(AudiaTheme.textSecondary)
                                                .frame(width: 22)

                                            AsyncImageView(url: entry.song.thumbnailUrl)
                                                .frame(width: 46, height: 46)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(entry.song.title)
                                                    .font(.satoshi(size: 15, weight: .semibold))
                                                    .foregroundStyle(AudiaTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text(entry.song.artistName ?? "")
                                                    .font(.satoshi(size: 13))
                                                    .foregroundStyle(AudiaTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text("\(entry.playCount)x")
                                                .font(.satoshi(size: 13, weight: .bold))
                                                .foregroundStyle(AudiaTheme.textSecondary)
                                        }
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !stats.topArtists.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Top Artists")
                                    .font(.satoshi(size: 18, weight: .bold))
                                    .foregroundStyle(AudiaTheme.textPrimary)

                                ForEach(Array(stats.topArtists.enumerated()), id: \.element.id) { idx, artist in
                                    HStack(spacing: 12) {
                                        Text("\(idx + 1)")
                                            .font(.satoshi(size: 15, weight: .bold))
                                            .foregroundStyle(AudiaTheme.textSecondary)
                                            .frame(width: 22)
                                        Text(artist.name)
                                            .font(.satoshi(size: 15, weight: .semibold))
                                            .foregroundStyle(AudiaTheme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(artist.minutes > 0 ? "\(artist.minutes) min" : "\(artist.playCount) plays")
                                            .font(.satoshi(size: 13, weight: .medium))
                                            .foregroundStyle(AudiaTheme.textSecondary)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    } else {
                        AudiaUnavailableView {
                            Label("No Listening Data Yet", systemImage: "chart.bar.fill")
                        } description: {
                            Text("Play a few songs and your listening recap will appear here.")
                        }
                        .padding(.top, 40)
                    }
                }
                .padding(.horizontal, PlatformCapabilities.usesDesktopLayout ? 24 : 18)
                .appBottomClearance()
            }
            .miniPlayerTracksScroll()

            topBar
        }
        .audiaScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task(id: period) {
            await loadStats()
        }
        .sheet(isPresented: Binding(
            get: { shareImage != nil },
            set: { if !$0 { shareImage = nil } }
        )) {
            if let shareImage {
                RecapShareSheet(image: shareImage)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.light()
                dismiss()
                AppRouter.shared.popActiveRoute()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 14 : 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 34 : 40, height: PlatformCapabilities.usesDesktopLayout ? 34 : 40)
                    .audiaGlassCircle()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))

            Text("Listening Recap")
                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 17 : 20, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: PlatformCapabilities.usesDesktopLayout ? 34 : 40)
                .audiaGlassCapsule(isInteractive: false)

            Spacer()
        }
        .padding(.horizontal, PlatformCapabilities.usesDesktopLayout ? 24 : 16)
        .padding(.vertical, 8)
        .background(alignment: .top) { AudiaTopFadeScrim() }
    }

    private func recapCard(stats: ListeningRecapStats) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    heroColors.first ?? Color(red: 0.14, green: 0.18, blue: 0.42),
                    heroColors.last ?? Color(red: 0.34, green: 0.12, blue: 0.36),
                    Color.black.opacity(0.88)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AUDIA RECAP")
                            .font(.satoshi(size: 11, weight: .bold))
                            .tracking(1.6)
                            .foregroundStyle(.white.opacity(0.75))
                        Text(stats.period.rawValue)
                            .font(.satoshi(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    if let heroArtwork {
                        Image(uiImage: heroArtwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.22), lineWidth: 1))
                    }
                }

                HStack(spacing: 22) {
                    statTile(value: "\(stats.totalMinutes)", label: "Minutes")
                    statTile(value: "\(stats.totalPlays)", label: "Plays")
                    statTile(value: "\(stats.uniqueSongs)", label: "Tracks")
                }

                if let topSong = stats.topSongs.first {
                    Divider().background(.white.opacity(0.22))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TOP TRACK")
                            .font(.satoshi(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(.white.opacity(0.68))
                        Text(topSong.song.title)
                            .font(.satoshi(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(topSong.song.artistName ?? "")
                            .font(.satoshi(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .bold))
                    Text("Audia")
                        .font(.satoshi(size: 12, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.75))
            }
            .padding(22)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.satoshi(size: 28, weight: .bold))
                .foregroundStyle(.white)
            Text(label)
                .font(.satoshi(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private func loadStats() async {
        isLoading = true
        let computed = await ListeningRecapService.compute(period: period)
        stats = computed
        if let thumb = computed.topSongs.first?.song.thumbnailUrl,
           let url = URL(string: thumb),
           let image = try? await ArtworkLoader.image(for: url) {
            heroArtwork = image.centerCroppedSquare()
            let extracted = image.extractDominantColors()
            if !extracted.isEmpty {
                heroColors = extracted
            }
        } else {
            heroArtwork = nil
        }
        isLoading = false
    }

    @MainActor
    private func exportShareCard(stats: ListeningRecapStats) {
        let card = recapCard(stats: stats)
            .frame(width: 360)
            .padding(32)
            .background(Color.black)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3.0
        if let img = renderer.uiImage {
            shareImage = img
        }
    }
}

private struct RecapShareSheet: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
