//
//  SettingsView.swift
//  Audia
//

import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var downloadManager = DownloadManager.shared
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var macUpdater = MacAppUpdater.shared
    #endif
    @State private var storageBytes: Int64 = 0
    @State private var trackCount = 0
    @State private var showCleanupConfirmation = false
    @State private var isCleaningUp = false

    private var storageLabel: String {
        ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file)
    }

    private var customTopBar: some View {
        HStack(spacing: 10) {
            Button(action: {
                Haptics.light()
                dismiss()
                AppRouter.shared.popActiveRoute()
            }) {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 14 : 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: PlatformCapabilities.usesDesktopLayout ? 34 : 40, height: PlatformCapabilities.usesDesktopLayout ? 34 : 40)
                    .contentShape(Circle())
                    .audiaGlassCircle()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .accessibilityLabel("Back")

            Text("Settings")
                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 17 : 20, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, PlatformCapabilities.usesDesktopLayout ? 14 : 16)
                .frame(height: PlatformCapabilities.usesDesktopLayout ? 34 : 40)
                .audiaGlassCapsule(isInteractive: false)

            Spacer()
        }
        .padding(.horizontal, PlatformCapabilities.usesDesktopLayout ? 24 : 16)
        .padding(.vertical, 8)
        .background(alignment: .top) {
            AudiaTopFadeScrim()
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 12 : 15, weight: .bold))
            .foregroundStyle(AudiaTheme.textPrimary)
            .textCase(nil)
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 12 : 13, weight: .regular))
            .foregroundStyle(AudiaTheme.textSecondary)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollViewReader { proxy in
                List {
                    Group {
                Section {
                    if !PlatformCapabilities.usesDesktopLayout {
                        SettingsToggleRow(
                            "Dark Mode",
                            icon: "moon.fill",
                            isOn: Binding(
                                get: {
                                    if settings.themeMode == .system {
                                        return colorScheme == .dark
                                    }
                                    return settings.themeMode == .dark
                                },
                                set: { isDark in
                                    settings.themeMode = isDark ? .dark : .light
                                }
                            )
                        )
                    }
                    SettingsToggleRow(
                        "Match System",
                        icon: "circle.lefthalf.filled",
                        isOn: Binding(
                            get: { settings.themeMode == .system },
                            set: { isSystem in
                                if PlatformCapabilities.usesDesktopLayout {
                                    settings.themeMode = isSystem ? .system : .dark
                                } else if isSystem {
                                    settings.themeMode = .system
                                } else {
                                    settings.themeMode = colorScheme == .dark ? .dark : .light
                                }
                            }
                        )
                    )
                } header: {
                    sectionHeader("Appearance")
                } footer: {
                    sectionFooter(
                        PlatformCapabilities.usesDesktopLayout
                            ? "Follow your device appearance, or turn off to always use dark mode."
                            : "Switch between light and dark mode, or follow your device settings."
                    )
                }

                Section {
                    SettingsNavigationRow("Equalizer", icon: "slider.vertical.3") {
                        EqualizerView()
                    }
                } header: {
                    sectionHeader("Equalizer")
                } footer: {
                    sectionFooter("Adjust the sound with presets or a custom curve.")
                }

                Section {
                    Button {
                        Haptics.light()
                        SyncPlayManager.shared.isModalPresented = true
                    } label: {
                        HStack {
                            SettingsIconLabel(title: "Listen Together", icon: "person.2.wave.2.fill")
                            Spacer()
                            if let session = SyncPlayManager.shared.session {
                                Text("Active (\(session.participants.count))")
                                    .font(.satoshi(size: 14, weight: .semibold))
                                    .foregroundStyle(.green)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.textMuted)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: {
                    sectionHeader("Listen Together")
                } footer: {
                    sectionFooter("Host or join a synchronized listening session over Cloud or Local Wi-Fi.")
                }

                Section {
                    SettingsPickerRow("Audio Quality", icon: "waveform", selection: $settings.audioQuality)
                    SettingsToggleRow("Audio Normalization", icon: "speaker.wave.2", isOn: $settings.audioNormalization)
                    SettingsToggleRow("Gapless Playback", icon: "arrow.right.arrow.left", isOn: $settings.gaplessPlayback)
                } header: {
                    sectionHeader("Audio")
                }

                Section {
                    SettingsToggleRow("Autoplay Similar", icon: "infinity", isOn: $settings.autoplaySimilar)
                    SettingsToggleRow("Persist Queue", icon: "clock.arrow.circlepath", isOn: $settings.persistQueue)
                } header: {
                    sectionHeader("Queue")
                } footer: {
                    sectionFooter("Persist Queue restores your queue, shuffle, and repeat state when the app relaunches.")
                }

                Section {
                    HStack {
                        SettingsIconLabel(title: "Offline Storage", icon: "internaldrive")
                        Spacer()
                        Text(trackCount > 0 ? "\(storageLabel) (\(trackCount))" : storageLabel)
                            .font(.satoshi(size: 15, weight: .regular))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }
                    SettingsPickerRow("Download Quality", icon: "waveform", selection: $settings.downloadQuality)
                    Picker(selection: $settings.downloadLimitMB) {
                        Text("Unlimited").tag(0)
                        Text("500 MB").tag(500)
                        Text("1 GB").tag(1_000)
                        Text("2 GB").tag(2_000)
                        Text("5 GB").tag(5_000)
                        Text("10 GB").tag(10_000)
                    } label: {
                        SettingsIconLabel(title: "Storage Limit", icon: "internaldrive")
                    }
                    if settings.downloadLimitMB > 0, storageBytes >= Int64(settings.downloadLimitMB) * 1_000_000 {
                        Text("Storage limit reached. Free up space or raise the limit to download more.")
                            .font(.satoshi(.footnote))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }
                    SettingsToggleRow("Wi-Fi Only", icon: "wifi", isOn: $settings.wifiOnlyDownloads)
                    SettingsToggleRow("Auto-Download on Like", icon: "heart.fill", isOn: $settings.autoDownloadOnLike)
                    SettingsToggleRow("Auto-Download New Episodes", icon: "antenna.radiowaves.left.and.right", isOn: $settings.autoDownloadNewEpisodes)
                    SettingsToggleRow("Remove Played Episode Downloads", icon: "trash", isOn: $settings.removePlayedEpisodeDownloads)

                    Button(action: {
                        showCleanupConfirmation = true
                    }) {
                        HStack {
                            let hasDownloads = trackCount > 0 || storageBytes > 0
                            SettingsIconLabel(
                                title: "Cleanup Downloads",
                                icon: "trash",
                                iconColor: hasDownloads ? AudiaTheme.primary : AudiaTheme.textMuted,
                                textColor: hasDownloads ? AudiaTheme.textPrimary : AudiaTheme.textMuted
                            )
                            Spacer()
                            if isCleaningUp {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isCleaningUp || (trackCount == 0 && storageBytes == 0))
                } header: {
                    sectionHeader("Downloads")
                } footer: {
                    sectionFooter("The storage limit applies to new downloads. Played episode cleanup runs when an episode finishes.")
                }
                .id("downloads")

                Section {
                    SettingsToggleRow("Share Audia Links", icon: "square.and.arrow.up", isOn: $settings.shareAudiaLink)
                    SettingsNavigationRow("Link Opening & Extensions", icon: "arrow.up.forward.app.fill") {
                        SafariExtensionGuideView()
                    }
                } header: {
                    sectionHeader("Sharing & Links")
                } footer: {
                    sectionFooter("When Share Audia Links is enabled, sharing sends Audia links that open in Audia on iOS and Android instead of YouTube Music links. Downloaded songs still share as audio files.")
                }

                Section {
                    if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
                        HStack {
                            Label {
                                Text("App Version")
                                    .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .medium))
                            } icon: {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(AudiaTheme.textSecondary)
                            }
                            Spacer()
                            Text(build.map { "\(version) (\($0))" } ?? version)
                                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 15, weight: .medium))
                                .foregroundStyle(AudiaTheme.textSecondary)
                        }
                    }

                    HStack {
                        Label {
                            Text("Developer")
                                .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 16, weight: .medium))
                        } icon: {
                            Image(systemName: "person.fill")
                                .foregroundStyle(AudiaTheme.textSecondary)
                        }
                        Spacer()
                        Text("Akshay Kadam")
                            .font(.satoshi(size: PlatformCapabilities.usesDesktopLayout ? 13 : 15, weight: .medium))
                            .foregroundStyle(AudiaTheme.textSecondary)
                    }

                    #if targetEnvironment(macCatalyst)
                    Button {
                        Task { await macUpdater.checkForUpdates(userInitiated: true) }
                    } label: {
                        HStack {
                            SettingsIconLabel(title: "Check for Updates", icon: "arrow.down.circle.fill")
                            Spacer()
                            switch macUpdater.state {
                            case .checking:
                                ProgressView().controlSize(.small)
                            case .available(let v, _, _, _):
                                Text("v\(v) available")
                                    .font(.satoshi(size: 12, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.primary)
                            case .downloading(_, let progress):
                                Text("\(Int(progress * 100))%")
                                    .font(.satoshi(size: 12, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.primary)
                            case .readyToInstall:
                                Text("Restart to Update")
                                    .font(.satoshi(size: 12, weight: .semibold))
                                    .foregroundStyle(AudiaTheme.primary)
                            default:
                                EmptyView()
                            }
                        }
                    }

                    SettingsToggleRow(
                        "Automatically Check for Updates",
                        icon: "arrow.triangle.2.circlepath",
                        isOn: $macUpdater.autoCheckEnabled
                    )
                    #endif
                } header: {
                    sectionHeader("About")
                }
                    }
                    .listRowBackground(
                        PlatformCapabilities.usesDesktopLayout
                            ? AnyView(Rectangle().fill(.ultraThinMaterial))
                            : nil
                    )
                    .listRowSeparatorTint(PlatformCapabilities.usesDesktopLayout ? Color.primary.opacity(0.08) : nil)
            }
            .scrollContentBackground(.hidden)
            .desktopSettingsWidth()
            .audiaScrollContentTopMargin(56)
            .appListBottomClearance()
            .onAppear {
                if AppRouter.shared.settingsTargetSection == "downloads" {
                    proxy.scrollTo("downloads", anchor: .top)
                    AppRouter.shared.settingsTargetSection = nil
                }
            }
        }

        customTopBar
        }
        .audiaScreenBackground()
        .tint(AudiaTheme.primary)
        .toolbar(.hidden, for: .navigationBar)
        .destructiveConfirm(
            "Cleanup Downloads?",
            isPresented: $showCleanupConfirmation,
            message: Text("This will permanently remove \(trackCount > 0 ? "\(trackCount) downloaded songs" : "offline tracks") and free up \(storageLabel) on this device."),
            confirmTitle: "Cleanup",
            onConfirm: {
                Task {
                    isCleaningUp = true
                    await downloadManager.deleteAll()
                    await refreshStats()
                    isCleaningUp = false
                }
            }
        )
        .task { await refreshStats() }
        .onChange(of: downloadManager.persistedDownloadCount) { _ in
            Task { await refreshStats() }
        }
    }

    private func refreshStats() async {
        storageBytes = await downloadManager.totalStorageBytes()
        trackCount = downloadManager.persistedDownloadCount
    }
}
