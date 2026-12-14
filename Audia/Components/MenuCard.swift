//
//  MenuCard.swift
//  Audia
//

import SwiftUI

/// Standard chrome for menu sheets: NavigationStack + padded card column on
/// the grouped background with medium/large detents and a drag indicator.
/// Content needing `navigationDestination` should wrap itself in a `Group`
/// carrying that modifier (it must live inside the NavigationStack).
struct SheetChrome<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var detents: Set<PresentationDetent> = [.medium, .large]
    let content: Content

    init(detents: Set<PresentationDetent> = [.medium, .large], @ViewBuilder content: () -> Content) {
        self.detents = detents
        self.content = content()
    }

    var body: some View {
        if PlatformCapabilities.usesDesktopLayout {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AudiaTheme.textSecondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                            .audiaGlassCircle(isInteractive: true)
                    }
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.90))
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)

                VStack(spacing: 12) {
                    content
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
            }
            .frame(width: 320)
            .audiaGlassCard(cornerRadius: 20, isInteractive: false)
        } else {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        content
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 8)
                }
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents(detents)
            .presentationDragIndicator(.hidden)
            .audiaSheetBackground()
        }
    }
}

private struct DesktopFittedGlassSheetModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .presentationBackground(.clear)
                .presentationSizing(.fitted)
        } else if #available(iOS 16.4, *) {
            content
                .presentationBackground(.clear)
        } else {
            content
        }
    }
}

private struct DesktopSheetSizeBridge: UIViewControllerRepresentable {
    let size: CGSize

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        vc.view.backgroundColor = .clear
        vc.view.isUserInteractionEnabled = false
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard size.width > 0, size.height > 0 else { return }
        DispatchQueue.main.async {
            var root: UIViewController = uiViewController
            while let parent = root.parent {
                root = parent
            }
            if root.preferredContentSize != size {
                root.preferredContentSize = size
            }
        }
    }
}

/// Rounded grouped-background card stacking menu rows with no spacing.
struct MenuCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
    }
}

/// Tappable menu row: accent icon + title + optional subtitle.
struct MenuRow: View {
    let icon: String
    let title: String
    var subtitle: String?
    var destructive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MenuRowLabel(icon: icon, title: title, subtitle: subtitle, destructive: destructive)
        }
        .buttonStyle(.plain)
    }
}

/// The label half of `MenuRow`, for rows embedded in a `NavigationLink`.
struct MenuRowLabel: View {
    @ObservedObject private var settings = SettingsStore.shared

    let icon: String
    let title: String
    var subtitle: String?
    var destructive: Bool = false

    var body: some View {
        HStack(spacing: DesignTokens.menuRowSpacing) {
            Image(systemName: icon)
                .font(.satoshi(size: 18))
                .foregroundStyle(destructive ? Color.red : AudiaTheme.primary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(.satoshi(.body))
                    .foregroundStyle(destructive ? Color.red : AudiaTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(LocalizedStringKey(subtitle))
                        .font(.satoshi(.footnote))
                        .foregroundStyle(AudiaTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if !destructive {
                Image(systemName: "chevron.right")
                    .font(.satoshi(size: 14, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textSecondary.opacity(0.4))
            }
        }
        .padding(.horizontal, DesignTokens.screenHPadding)
        .frame(height: 58)
        .contentShape(Rectangle())
    }
}
