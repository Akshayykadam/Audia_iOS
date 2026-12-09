//
//  ShimmerLoadingView.swift
//  Audia
//

import SwiftUI

// MARK: - Shimmer fill

struct ShimmerFill: View {
    var radius: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let baseColor = colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.06)
        let highlightColor = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.white.opacity(0.65)

        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            let sweep = (shimmerPhase(at: timeline.date) * 2 - 1)
            baseColor
                .overlay(
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        let h = max(geo.size.height, 1)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: highlightColor, location: 0.5),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: w * 1.5, height: h)
                        .offset(x: sweep * w)
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: radius))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private func shimmerPhase(at date: Date) -> CGFloat {
    let period: TimeInterval = 1.6
    return CGFloat(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period)
}

// MARK: - Placeholder primitive

struct ShimmerBlock: View {
    var width: CGFloat
    var height: CGFloat
    var radius: CGFloat = 8

    var body: some View {
        ShimmerFill(radius: radius)
            .frame(width: width, height: height)
    }
}

// MARK: - Shared skeleton primitives

/// Section title placeholder with standard section padding.
struct ShimmerSectionTitle: View {
    var width: CGFloat = 160

    var body: some View {
        ShimmerBlock(width: width, height: 22, radius: 6)
            .padding(.horizontal, DesignTokens.screenHPadding)
            .padding(.vertical, 8)
    }
}

/// Media card placeholder: square artwork + title + optional subtitle line.
struct ShimmerCard: View {
    var size: CGFloat = 160
    var titleWidth: CGFloat = 130
    var subtitleWidth: CGFloat = 90
    var showsSubtitle = true
    var radius: CGFloat = DesignTokens.cardRadius
    var innerSpacing: CGFloat = DesignTokens.cardInnerSpacing

    var body: some View {
        VStack(alignment: .leading, spacing: innerSpacing) {
            ShimmerBlock(width: size, height: size, radius: radius)
            VStack(alignment: .leading, spacing: 4) {
                ShimmerBlock(width: titleWidth, height: 14, radius: 4)
                if showsSubtitle {
                    ShimmerBlock(width: subtitleWidth, height: 12, radius: 4)
                }
            }
        }
    }
}

/// Song row placeholder: artwork + two text lines.
struct ShimmerRow: View {
    var titleWidth: CGFloat = 180
    var subtitleWidth: CGFloat = 120
    var thumbSize: CGFloat = DesignTokens.thumbMedium

    var body: some View {
        HStack(spacing: 14) {
            ShimmerBlock(width: thumbSize, height: thumbSize, radius: DesignTokens.thumbRadius)
            VStack(alignment: .leading, spacing: 6) {
                ShimmerBlock(width: titleWidth, height: 15, radius: 4)
                ShimmerBlock(width: subtitleWidth, height: 12, radius: 4)
            }
            Spacer()
        }
    }
}

/// Filter chip placeholders in a horizontal scroll row.
struct ShimmerChips: View {
    var count = 6
    var width: CGFloat = 80

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(0..<count, id: \.self) { _ in
                    ShimmerBlock(width: width, height: 34, radius: 17)
                }
            }
            .padding(.horizontal, DesignTokens.screenHPadding)
            .padding(.vertical, 8)
        }
    }
}

// MARK: - ShimmerLoadingView

struct ShimmerLoadingView: View {
    private let chipWidths: [CGFloat] = [74, 92, 68, 90, 82]
    private let rowTitleWidths: [CGFloat] = [152, 136, 118, 144, 128]
    private let rowSubtitleWidths: [CGFloat] = [104, 118, 96, 110, 92]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Color.clear.frame(height: 54)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chipWidths.indices, id: \.self) { idx in
                            ShimmerBlock(width: chipWidths[idx], height: 34, radius: 17)
                        }
                    }
                    .padding(.horizontal, DesignTokens.screenHPadding)
                    .padding(.vertical, 8)
                }
                .padding(.bottom, -10)

                quickPicksSkeleton

                squaresSection(titleWidth: 148)
                squaresSection(titleWidth: 132)
            }
            .appBottomClearance(isRootTab: true)
        }
        .scrollIndicators(.hidden)
    }

    private var quickPicksSkeleton: some View {
        VStack(alignment: .leading, spacing: 4) {
            ShimmerSectionTitle(width: 118)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(0..<7, id: \.self) { colIdx in
                        VStack(spacing: 2) {
                            ForEach(0..<4, id: \.self) { rowIdx in
                                let widthIndex = (rowIdx + colIdx) % rowTitleWidths.count
                                ShimmerRow(
                                    titleWidth: rowTitleWidths[widthIndex],
                                    subtitleWidth: rowSubtitleWidths[widthIndex],
                                    thumbSize: DesignTokens.thumbSmall
                                )
                                .padding(.horizontal, DesignTokens.screenHPadding)
                                .padding(.vertical, 8)
                            }
                        }
                        .frame(width: 288, alignment: .topLeading)
                    }
                }
                .padding(.horizontal, DesignTokens.screenHPadding)
            }
        }
    }

    private func squaresSection(titleWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ShimmerSectionTitle(width: titleWidth)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        ShimmerCard(
                            size: 166,
                            titleWidth: 124,
                            subtitleWidth: 96,
                            showsSubtitle: true,
                            radius: 16,
                            innerSpacing: 8
                        )
                    }
                }
                .padding(.horizontal, DesignTokens.screenHPadding)
                .padding(.vertical, 2)
            }
        }
    }
}
