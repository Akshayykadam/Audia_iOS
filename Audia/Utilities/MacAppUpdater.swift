#if targetEnvironment(macCatalyst)
import Combine
import Darwin
import Foundation
import SwiftUI

/// Lightweight GitHub Releases auto-updater for the ad-hoc signed Mac Catalyst app.
/// Downloads `Audia-macOS-arm64.zip`, extracts and verifies `Audia.app`, and swaps
/// the running bundle via a detached shell helper before relaunching.
@MainActor
final class MacAppUpdater: ObservableObject {
    static let shared = MacAppUpdater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(version: String)
        case available(version: String, notes: String?, downloadURL: URL, isZip: Bool)
        case downloading(version: String, progress: Double)
        case readyToInstall(version: String, extractedAppURL: URL)
        case savedToDownloads(version: String, fileURL: URL)
        case failed(message: String)
    }

    @Published private(set) var state: State = .idle
    @Published var isPromptPresented = false
    @Published var autoCheckEnabled: Bool {
        didSet { UserDefaults.standard.set(autoCheckEnabled, forKey: Keys.autoCheck) }
    }

    private enum Keys {
        static let autoCheck = "macUpdater.autoCheckEnabled"
        static let lastCheckAt = "macUpdater.lastCheckAt"
        static let skippedVersion = "macUpdater.skippedVersion"
    }

    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/Akshayykadam/Audia_iOS/releases/latest")!
    private static let expectedBundleID = "com.akshayysk.Audia"
    private static let autoCheckInterval: TimeInterval = 12 * 60 * 60

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    private init() {
        if UserDefaults.standard.object(forKey: Keys.autoCheck) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = UserDefaults.standard.bool(forKey: Keys.autoCheck)
        }
    }

    // MARK: - Public API

    func checkOnLaunchIfNeeded() {
        guard autoCheckEnabled else { return }
        let last = UserDefaults.standard.double(forKey: Keys.lastCheckAt)
        if last > 0, Date().timeIntervalSince1970 - last < Self.autoCheckInterval {
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await checkForUpdates(userInitiated: false)
        }
    }

    func checkForUpdates(userInitiated: Bool) async {
        if case .checking = state { return }
        if case .downloading = state { return }

        state = .checking
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Keys.lastCheckAt)

        do {
            var request = URLRequest(url: Self.latestReleaseURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Audia-Mac/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw UpdaterError.httpError((response as? HTTPURLResponse)?.statusCode ?? -1)
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let remoteVersion = Self.normalizeVersion(release.tagName)

            guard Self.isVersion(remoteVersion, newerThan: currentVersion) else {
                state = .upToDate(version: currentVersion)
                if userInitiated {
                    isPromptPresented = true
                }
                return
            }

            let zipAsset = release.assets.first {
                $0.name.lowercased().hasSuffix(".zip") && $0.name.lowercased().contains("macos")
            } ?? release.assets.first { $0.name.lowercased().hasSuffix(".zip") }

            let dmgAsset = release.assets.first { $0.name.lowercased().hasSuffix(".dmg") }

            guard let chosenAsset = zipAsset ?? dmgAsset,
                  let assetURL = URL(string: chosenAsset.browserDownloadUrl) else {
                throw UpdaterError.noAssetFound
            }

            let isZip = chosenAsset.name.lowercased().hasSuffix(".zip")
            state = .available(
                version: remoteVersion,
                notes: release.body?.trimmingCharacters(in: .whitespacesAndNewlines),
                downloadURL: assetURL,
                isZip: isZip
            )

            let skipped = UserDefaults.standard.string(forKey: Keys.skippedVersion)
            if userInitiated || skipped != remoteVersion {
                isPromptPresented = true
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            state = .failed(message: message)
            if userInitiated {
                isPromptPresented = true
            }
        }
    }

    func skipVersion(_ version: String) {
        UserDefaults.standard.set(version, forKey: Keys.skippedVersion)
        isPromptPresented = false
    }

    func startDownload() {
        guard case .available(let version, _, let url, let isZip) = state else { return }
        state = .downloading(version: version, progress: 0)

        Task {
            do {
                let downloadedURL = try await downloadFile(from: url, version: version)
                if isZip {
                    let appURL = try await extractAndVerifyZip(at: downloadedURL, version: version)
                    try? FileManager.default.removeItem(at: downloadedURL)
                    state = .readyToInstall(version: version, extractedAppURL: appURL)
                } else {
                    let dest = try moveToDownloads(fileURL: downloadedURL, fileName: "Audia-\(version).dmg")
                    state = .savedToDownloads(version: version, fileURL: dest)
                    _ = Self.spawnProcess("/usr/bin/open", arguments: [dest.path], waitForExit: false)
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                state = .failed(message: message)
            }
        }
    }

    func installAndRelaunch() {
        guard case .readyToInstall(let version, let extractedAppURL) = state else { return }
        let targetAppURL = Bundle.main.bundleURL

        guard Self.canReplaceBundle(at: targetAppURL) else {
            do {
                let dest = try moveToDownloads(fileURL: extractedAppURL, fileName: "Audia-\(version).app")
                state = .savedToDownloads(version: version, fileURL: dest)
                _ = Self.spawnProcess("/usr/bin/open", arguments: ["-R", dest.path], waitForExit: false)
            } catch {
                state = .failed(message: error.localizedDescription)
            }
            return
        }

        let pid = getpid()
        let src = Self.shellQuoted(extractedAppURL.path)
        let dst = Self.shellQuoted(targetAppURL.path)
        let parentDir = Self.shellQuoted(extractedAppURL.deletingLastPathComponent().path)
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf \(dst) && mv \(src) \(dst) && rm -rf \(parentDir) && open -n \(dst)
        """
        if Self.spawnProcess("/bin/sh", arguments: ["-c", script], waitForExit: false) {
            exit(0)
        } else {
            state = .failed(message: "Could not launch the update installer.")
        }
    }

    // MARK: - Download & Extraction

    private func downloadFile(from url: URL, version: String) async throws -> URL {
        let delegate = DownloadProgressDelegate { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .downloading(let v, _) = self.state, v == version {
                    self.state = .downloading(version: version, progress: progress)
                }
            }
        }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (tempURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdaterError.httpError((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudiaUpdate-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: tempURL, to: staged)
        return staged
    }

    private func extractAndVerifyZip(at zipURL: URL, version: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("AudiaExtract-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            guard Self.spawnProcess("/usr/bin/ditto", arguments: ["-xk", zipURL.path, stagingDir.path], waitForExit: true) else {
                try? FileManager.default.removeItem(at: stagingDir)
                throw UpdaterError.extractionFailed
            }

            let appURL = stagingDir.appendingPathComponent("Audia.app", isDirectory: true)
            let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
            guard FileManager.default.fileExists(atPath: appURL.path),
                  let plistData = try? Data(contentsOf: plistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                  let bundleID = plist["CFBundleIdentifier"] as? String,
                  bundleID == Self.expectedBundleID else {
                try? FileManager.default.removeItem(at: stagingDir)
                throw UpdaterError.invalidBundle
            }

            guard Self.spawnProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path], waitForExit: true) else {
                try? FileManager.default.removeItem(at: stagingDir)
                throw UpdaterError.signatureVerificationFailed
            }

            return appURL
        }.value
    }

    private func moveToDownloads(fileURL: URL, fileName: String) throws -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dest = downloads.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: fileURL, to: dest)
        return dest
    }

    // MARK: - Helpers

    nonisolated private static func canReplaceBundle(at bundleURL: URL) -> Bool {
        let path = bundleURL.path
        if path.hasPrefix("/Volumes/") || path.contains("AppTranslocation") {
            return false
        }
        let parent = bundleURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parent)
            && FileManager.default.isWritableFile(atPath: path)
    }

    nonisolated private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    @discardableResult
    nonisolated private static func spawnProcess(_ executable: String, arguments: [String], waitForExit: Bool) -> Bool {
        let argvStrings = [executable] + arguments
        var cArgs = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer { cArgs.forEach { if let p = $0 { free(p) } } }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable, nil, nil, &cArgs, nil)
        guard status == 0 else { return false }
        if waitForExit {
            var exitStatus: Int32 = 0
            guard waitpid(pid, &exitStatus, 0) != -1 else { return false }
            let exited = (exitStatus & 0x7f) == 0
            let code = (exitStatus >> 8) & 0xff
            return exited && code == 0
        }
        return true
    }

    nonisolated static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("v") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    nonisolated static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
        let rParts = rhs.split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
        let count = max(lParts.count, rParts.count)
        for i in 0..<count {
            let l = i < lParts.count ? lParts[i] : 0
            let r = i < rParts.count ? rParts[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: - Models & Errors

    private struct GitHubRelease: Decodable {
        let tagName: String
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case assets
        }

        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadUrl = "browser_download_url"
            }
        }
    }

    private enum UpdaterError: LocalizedError {
        case httpError(Int)
        case noAssetFound
        case extractionFailed
        case invalidBundle
        case signatureVerificationFailed

        var errorDescription: String? {
            switch self {
            case .httpError(let code):
                return "Could not check GitHub Releases (HTTP \(code))."
            case .noAssetFound:
                return "No macOS update package was found in the latest release."
            case .extractionFailed:
                return "Failed to unpack the downloaded update archive."
            case .invalidBundle:
                return "The downloaded update did not contain a valid Audia app."
            case .signatureVerificationFailed:
                return "Update code signature verification failed."
            }
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

struct MacUpdateSheet: View {
    @ObservedObject private var updater = MacAppUpdater.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(AudiaTheme.primary)

                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle)
                        .font(.satoshi(size: 18, weight: .bold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                    Text("Current version: \(updater.currentVersion)")
                        .font(.satoshi(size: 12))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }
                Spacer()
            }

            switch updater.state {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Checking GitHub Releases…")
                        .font(.satoshi(size: 13))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }
                .padding(.vertical, 8)

            case .upToDate(let version):
                Text("Audia \(version) is the latest version available.")
                    .font(.satoshi(size: 13))
                    .foregroundStyle(AudiaTheme.textSecondary)

            case .available(let version, let notes, _, _):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Audia \(version) is ready to download.")
                        .font(.satoshi(size: 14, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                    if let notes, !notes.isEmpty {
                        ScrollView {
                            Text(notes)
                                .font(.satoshi(size: 12.5))
                                .foregroundStyle(AudiaTheme.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        .padding(10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

            case .downloading(let version, let progress):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Downloading Audia \(version)… \(Int(progress * 100))%")
                        .font(.satoshi(size: 13, weight: .medium))
                        .foregroundStyle(AudiaTheme.textPrimary)
                    ProgressView(value: progress)
                        .tint(AudiaTheme.primary)
                }
                .padding(.vertical, 6)

            case .readyToInstall(let version, _):
                Text("Audia \(version) is downloaded and verified. Restart to finish updating.")
                    .font(.satoshi(size: 13))
                    .foregroundStyle(AudiaTheme.textSecondary)

            case .savedToDownloads(let version, let fileURL):
                Text("Audia \(version) was saved to \(fileURL.lastPathComponent) in your Downloads folder.")
                    .font(.satoshi(size: 13))
                    .foregroundStyle(AudiaTheme.textSecondary)

            case .failed(let message):
                Text(message)
                    .font(.satoshi(size: 13))
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Spacer()
                switch updater.state {
                case .available(let version, _, _, _):
                    Button("Skip This Version") {
                        updater.skipVersion(version)
                        dismiss()
                    }
                    .buttonStyle(DesktopControlStyle())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)

                    Button("Download & Update") {
                        updater.startDownload()
                    }
                    .font(.satoshi(size: 13, weight: .semibold))
                    .foregroundStyle(AudiaTheme.onPrimary)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(AudiaTheme.primary, in: Capsule())
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))

                case .readyToInstall:
                    Button("Later") { dismiss() }
                        .buttonStyle(DesktopControlStyle())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)

                    Button("Restart & Update") {
                        updater.installAndRelaunch()
                    }
                    .font(.satoshi(size: 13, weight: .semibold))
                    .foregroundStyle(AudiaTheme.onPrimary)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(AudiaTheme.primary, in: Capsule())
                    .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))

                default:
                    Button("Close") { dismiss() }
                        .font(.satoshi(size: 13, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .audiaGlassCapsule(isInteractive: true)
                        .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))
                }
            }
        }
        .padding(24)
        .frame(width: 420)
        .audiaScreenBackground()
    }

    private var headerTitle: String {
        switch updater.state {
        case .available(let v, _, _, _): return "Update Available (v\(v))"
        case .downloading(let v, _): return "Downloading v\(v)"
        case .readyToInstall(let v, _): return "Ready to Install v\(v)"
        case .upToDate: return "You're Up to Date"
        case .failed: return "Update Failed"
        default: return "Software Update"
        }
    }
}
#endif
