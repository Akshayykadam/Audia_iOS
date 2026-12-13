//
//  DesignTokens.swift
//  Audia
//

import SwiftUI

/// Centralized layout constants. New shared components read from here
/// instead of re-typing literals; legacy screens adopt them opportunistically.
enum DesignTokens {
    // MARK: - Spacing

    static let rowSpacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 12
    static let cardInnerSpacing: CGFloat = 4
    static let menuRowSpacing: CGFloat = 14

    // MARK: - Padding

    static let screenHPadding: CGFloat = PlatformCapabilities.usesDesktopLayout ? 24 : 16
    static let rowVPadding: CGFloat = PlatformCapabilities.usesDesktopLayout ? 5 : 8

    // MARK: - Corner radii

    static let thumbRadius: CGFloat = PlatformCapabilities.usesDesktopLayout ? 10 : 12
    static let cardRadius: CGFloat = PlatformCapabilities.usesDesktopLayout ? 18 : 22
    static let tileRadius: CGFloat = PlatformCapabilities.usesDesktopLayout ? 18 : 22
    static let sheetRadius: CGFloat = 28

    // MARK: - Sizes

    static let thumbSmall: CGFloat = 48
    static let thumbMedium: CGFloat = 54
    static let heroArtwork: CGFloat = 240
}
