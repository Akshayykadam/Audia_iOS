//
//  HomeHeroSectionView.swift
//  Audia
//
//  Minimal top ambient glow synced softly to the active track's artwork.
//

import SwiftUI

struct HomeAmbientBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    private let np = NowPlaying.shared

    private var primaryGlow: Color {
        if np.videoId != nil,
           let c = np.dominantColors.first,
           c != Color.black {
            return c
        }
        return .clear
    }

    var body: some View {
        let opacity = colorScheme == .dark ? 0.16 : 0.08

        LinearGradient(
            stops: [
                .init(color: primaryGlow.opacity(opacity), location: 0.0),
                .init(color: primaryGlow.opacity(opacity * 0.3), location: 0.55),
                .init(color: AudiaTheme.background, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 220)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.9), value: np.videoId)
        .animation(.easeInOut(duration: 0.9), value: np.thumbnailVersion)
    }
}
