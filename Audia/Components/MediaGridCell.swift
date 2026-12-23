//
//  MediaGridCell.swift
//  Audia
//

import SwiftUI

/// Square artwork card with two-line title + optional subtitle, shared by the
/// artist albums carousel and search album carousel. `size` fixes the width
/// for carousels; nil sizes flexibly for grids.
struct MediaGridCell: View {
    @Environment(\.colorScheme) private var colorScheme
    var thumbnailUrl: String?
    var title: String
    var subtitle: String?
    var size: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.cardInnerSpacing) {
            AsyncImageView(url: thumbnailUrl)
                .aspectRatio(1, contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.cardRadius)
                        .strokeBorder(AudiaTheme.textPrimary.opacity(0.08), lineWidth: 0.5)
                )
                .shadow(
                    color: colorScheme == .light ? Color.black.opacity(0.08) : .clear,
                    radius: 8,
                    y: 3
                )

            Text(title)
                .font(.satoshi(.subheadline, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(2)
                .frame(width: size, alignment: .leading)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.satoshi(.footnote))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(width: size, alignment: .leading)
            }
        }
        .frame(width: size)
    }
}

/// Large centered artwork for detail headers (album/playlist/podcast),
/// replacing the copy-pasted 200pt framed/clipped/shadowed blocks.
struct HeroArtworkView: View {
    var url: String?
    var size: CGFloat = DesignTokens.heroArtwork

    var body: some View {
        AsyncImageView(url: url)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.tileRadius))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.tileRadius)
                    .strokeBorder(AudiaTheme.textPrimary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
    }
}
