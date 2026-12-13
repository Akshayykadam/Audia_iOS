//
//  TabHeaderView.swift
//  Audia
//

import SwiftUI

/// Shared large-title header with history and account buttons,
/// used by the Home and Library tabs.
struct TabHeaderView: View {
    let title: String
    var scrimHeight: CGFloat = 175
    var onHistory: (() -> Void)? = nil
    var onAdd: (() -> Void)? = nil
    var showListenTogether: Bool = false
    var useTranslucentScrim: Bool = false
    var onAccount: () -> Void

    private var displayTitle: String {
        if title == "Home" {
            let hour = Calendar.current.component(.hour, from: Date())
            switch hour {
            case 5..<12: return "Good morning"
            case 12..<17: return "Good afternoon"
            default: return "Good evening"
            }
        }
        return title
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(displayTitle)
                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 22 : 28, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .lineLimit(1)

            Spacer()

            actionButtons
        }
        .padding(.horizontal, DesignTokens.screenHPadding)
        .padding(.vertical, 8)
        .background(alignment: .top) {
            AudiaTopFadeScrim(height: scrimHeight, translucent: useTranslucentScrim)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                actionButtonsRow
            }
        } else {
            actionButtonsRow
        }
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 8) {
            if let onHistory {
                glassCircleButton(systemName: "clock.arrow.circlepath", size: 17, label: "History", action: onHistory)
            }

            if let onAdd {
                glassCircleButton(systemName: "plus", size: 18, label: "Add playlist", action: onAdd)
            }

            if showListenTogether && !PlatformCapabilities.usesDesktopLayout {
                listenTogetherButton
            }

            if !PlatformCapabilities.usesDesktopLayout {
                glassCircleButton(systemName: "gearshape.fill", size: 17, label: "Settings", action: onAccount)
            }
        }
    }

    private var listenTogetherButton: some View {
        let isActive = SyncPlayManager.shared.session != nil
        return Button {
            Haptics.light()
            SyncPlayManager.shared.isModalPresented = true
        } label: {
            Image(systemName: "person.2.wave.2.fill")
                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 12 : 15, weight: .semibold))
                .foregroundStyle(isActive ? Color.green : AudiaTheme.textPrimary)
                .frame(width: PlatformCapabilities.usesDesktopLayout ? 34 : 40, height: PlatformCapabilities.usesDesktopLayout ? 34 : 40)
                .contentShape(Circle())
                .audiaGlassCircle(isActive: false)
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
        .accessibilityLabel("Listen Together")
    }

    private func glassCircleButton(
        systemName: String,
        size: CGFloat,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : size, weight: .semibold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .frame(width: PlatformCapabilities.usesDesktopLayout ? 34 : 40, height: PlatformCapabilities.usesDesktopLayout ? 34 : 40)
                .contentShape(Circle())
                .audiaGlassCircle()
        }
        .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
        .accessibilityLabel(label)
    }
}
