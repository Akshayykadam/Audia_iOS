import Foundation

/// Keep platform decisions explicit: Catalyst also imports UIKit.
enum PlatformCapabilities {
    #if targetEnvironment(macCatalyst)
    static let usesDesktopLayout = true
    static let supportsAccountSync = false
    #else
    static let usesDesktopLayout = false
    static let supportsAccountSync = true
    #endif
}
