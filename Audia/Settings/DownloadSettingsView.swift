//
//  DownloadSettingsView.swift
//  Audia
//

import SwiftUI

struct DownloadSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var storageBytes: Int64 = 0
    @State private var smartCacheBytes: Int64 = 0
    @State private var trackCount = 0

    private var storageLabel: String {
        ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file)
    }

    private var smartCacheLabel: String {
        ByteCountFormatter.string(fromByteCount: smartCacheBytes, countStyle: .file)
    }

    var body: some View {
        List {
            Section {
                storageCard
                    .listRowInsets(.init(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            Section {
                SettingsPickerRow("Download Quality", icon: "waveform", selection: $settings.downloadQuality)
                SettingsToggleRow("Wi-Fi Only", icon: "wifi", isOn: $settings.wifiOnlyDownloads)
                SettingsToggleRow("Auto-Download on Like", icon: "heart.fill", isOn: $settings.autoDownloadOnLike)
                SettingsToggleRow("Auto-Download New Episodes", icon: "antenna.radiowaves.left.and.right", isOn: $settings.autoDownloadNewEpisodes)
            } header: {
                Text("Preferences")
            } footer: {
                Text("Auto-download saves liked songs for offline playback. Wi-Fi Only blocks downloads on cellular data.")
            }

            Section {
                SettingsToggleRow("Smart Auto-Cache", icon: "bolt.horizontal.circle", isOn: $settings.smartCacheEnabled)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Cache Limit")
                            .font(.satoshi(.subheadline, weight: .medium))
                        Spacer()
                        Text("\(settings.smartCacheLimitMB) MB")
                            .font(.satoshi(.subheadline, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.smartCacheLimitMB) },
                            set: { settings.smartCacheLimitMB = Int($0.rounded()) }
                        ),
                        in: 100...2000,
                        step: 100
                    )
                }
                .padding(.vertical, 4)

                HStack {
                    Text("Cached Recently Played")
                        .font(.satoshi(.subheadline))
                    Spacer()
                    Text(smartCacheLabel)
                        .font(.satoshi(.subheadline))
                        .foregroundStyle(.secondary)
                }

                Button("Clear Smart Cache", role: .destructive) {
                    downloadManager.clearSmartCache()
                    smartCacheBytes = 0
                }
                .disabled(smartCacheBytes == 0)
            } header: {
                Text("Smart Cache")
            } footer: {
                Text("Automatically caches recently played tracks for instant replay. Oldest cached songs are removed when the limit is reached. Manual downloads are never deleted.")
            }
        }
        .navigationTitle("Download Settings")
        .navigationBarTitleDisplayMode(.inline)
        .appListBottomClearance()
        .miniPlayerTracksScroll()
        .task { await refreshStats() }
        .onChange(of: downloadManager.persistedDownloadCount) { _ in
            Task { await refreshStats() }
        }
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(storageLabel)
                        .font(.satoshi(.title2, weight: .bold))
                    Text("\(trackCount) offline \(trackCount == 1 ? "track" : "tracks")")
                        .font(.satoshi(.subheadline))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func refreshStats() async {
        storageBytes = await downloadManager.totalStorageBytes()
        smartCacheBytes = downloadManager.smartCacheByteCount()
        trackCount = downloadManager.persistedDownloadCount
    }
}
