//
//  MiniPlayerScrollState.swift
//  Audia
//

import Combine
import SwiftUI

/// Shared state driving the mini player's inline (minimized) layout.
/// The system's `tabViewBottomAccessoryPlacement` environment can lag behind
/// the actual tab bar state on scroll-back, so the scroll containers set this
/// directly to keep the mini player's content in sync with its position.
@MainActor
final class MiniPlayerScrollState: ObservableObject {
    @Published var isInline = false
}

/// Flips `MiniPlayerScrollState.isInline` based on a scroll container's vertical
/// offset, matching the system's tab bar minimize behavior: collapsing when the
/// user scrolls down and restoring the moment they scroll back up.
struct MiniPlayerInlineOnScrollModifier: ViewModifier {
    @EnvironmentObject private var scrollState: MiniPlayerScrollState

    private let compactThreshold: CGFloat = 1

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(
                    for: CGFloat.self,
                    of: { $0.contentOffset.y },
                    action: { oldOffset, newOffset in
                        let delta = newOffset - oldOffset
                        if delta > 3, newOffset > compactThreshold {
                            guard !scrollState.isInline else { return }
                            scrollState.isInline = true
                        } else if delta < -3 {
                            guard scrollState.isInline else { return }
                            scrollState.isInline = false
                        }
                    }
                )
        } else {
            content
        }
    }
}
