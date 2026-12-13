import Foundation

enum AudiaStorage {
    /// Directly distributed Catalyst builds have no App Group entitlement.
    static var dataDirectory: URL {
        #if targetEnvironment(macCatalyst)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Audia", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
        #else
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
    }
}
