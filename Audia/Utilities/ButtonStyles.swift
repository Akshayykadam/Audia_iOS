//
//  ButtonStyles.swift
//  Audia
//

import SwiftUI

/// Fluid spring press scale effect for interactive buttons (play/pause, tabs, controls, chips).
struct BouncyScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.92
    var pressedOpacity: CGFloat = 0.88

    func makeBody(configuration: Configuration) -> some View {
        BouncyScaleLabel(
            label: configuration.label,
            isPressed: configuration.isPressed,
            scale: scale,
            pressedOpacity: pressedOpacity
        )
    }

    private struct BouncyScaleLabel<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let scale: CGFloat
        let pressedOpacity: CGFloat
        @State private var isHovered = false

        var body: some View {
            let desktopHoverScale: CGFloat = (PlatformCapabilities.usesDesktopLayout && isHovered) ? 1.04 : 1.0
            label
                .scaleEffect(isPressed ? scale : desktopHoverScale)
                .opacity(isPressed ? pressedOpacity : 1.0)
                .onHover { hovering in
                    if PlatformCapabilities.usesDesktopLayout {
                        isHovered = hovering
                    }
                }
                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isPressed)
                .animation(.spring(response: 0.26, dampingFraction: 0.78), value: isHovered)
        }
    }
}

/// Subtle press and hover feedback for list rows and song cells.
struct SongRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SongRowLabel(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct SongRowLabel<Label: View>: View {
        let label: Label
        let isPressed: Bool
        @State private var isHovered = false

        var body: some View {
            label
                .scaleEffect(isPressed ? 0.985 : 1.0)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(isPressed ? 0.09 : (isHovered ? 0.045 : 0.0)))
                )
                .onHover { hovering in
                    if PlatformCapabilities.usesDesktopLayout {
                        isHovered = hovering
                    }
                }
                .animation(.spring(response: 0.24, dampingFraction: 0.76), value: isPressed)
                .animation(.easeOut(duration: 0.14), value: isHovered)
        }
    }
}
