//
//  AudiaWidgetsBundle.swift
//  AudiaWidgets
//

import SwiftUI
import WidgetKit

@main
struct AudiaWidgetsEntry {
    static func main() {
        if #available(iOS 17.0, *) {
            AudiaWidgetsBundle17.main()
        } else {
            AudiaWidgetsBundle16.main()
        }
    }
}

@available(iOS 17.0, *)
struct AudiaWidgetsBundle17: WidgetBundle {
    var body: some Widget {
        AudiaNowPlayingWidget()
        AudiaRecentlyPlayedWidget()
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        AudiaNowPlayingLiveActivity()
        #endif
    }
}

struct AudiaWidgetsBundle16: WidgetBundle {
    var body: some Widget {
        AudiaNowPlayingWidgetLegacy()
        AudiaRecentlyPlayedWidgetLegacy()
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        if #available(iOS 16.1, *) {
            AudiaNowPlayingLiveActivity()
        }
        #endif
    }
}

extension View {
    @ViewBuilder
    func audiaWidgetBackground<Background: View>(@ViewBuilder _ background: () -> Background) -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(for: .widget, content: background)
        } else {
            self.background(background())
        }
    }
}

extension Image {
    @ViewBuilder
    func audiaFullColorWidgetArtwork() -> some View {
        if #available(iOS 18.0, *) {
            self.widgetAccentedRenderingMode(.fullColor)
        } else {
            self
        }
    }
}
