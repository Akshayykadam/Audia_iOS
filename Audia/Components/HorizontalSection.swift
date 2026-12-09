//
//  HorizontalSection.swift
//  Audia
//

import SwiftUI

/// Titled horizontal-scroll section shared by the Home and Explore tabs:
/// a `NavigationTitleView` header over horizontally scrolling content with
/// standard edge padding.
struct HorizontalSection<Content: View, Trailing: View>: View {
    let title: String
    var vSpacing: CGFloat = 0
    var contentVerticalPadding: CGFloat = 4
    var snapScroll: Bool = false
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        vSpacing: CGFloat = 0,
        contentVerticalPadding: CGFloat = 4,
        snapScroll: Bool = false,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.vSpacing = vSpacing
        self.contentVerticalPadding = contentVerticalPadding
        self.snapScroll = snapScroll
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: vSpacing) {
            HStack(alignment: .center, spacing: 8) {
                NavigationTitleView(title: title)
                trailing()
                    .padding(.trailing, DesignTokens.screenHPadding)
            }
            if #available(iOS 17.0, *), snapScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    content()
                        .scrollTargetLayout()
                        .padding(.horizontal, DesignTokens.screenHPadding)
                        .padding(.vertical, contentVerticalPadding)
                }
                .scrollTargetBehavior(.viewAligned)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    content()
                        .padding(.horizontal, DesignTokens.screenHPadding)
                        .padding(.vertical, contentVerticalPadding)
                }
            }
        }
    }
}
