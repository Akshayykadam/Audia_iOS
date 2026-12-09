//
//  PodcastChannelArtworkStore.swift
//  Audia
//

import Combine
import Foundation
import SwiftUI

/// Stores and lazily resolves square podcast/channel thumbnails keyed by show browseId (`MPSP...`)
/// and normalized show title. Episode cards and the podcast player always use this store instead
/// of 16:9 episode video thumbnails.
@MainActor
final class PodcastChannelArtworkStore: ObservableObject {
    static let shared = PodcastChannelArtworkStore()

    private static let byIdKey = "podcasts.channelArtworkById.v1"
    private static let byTitleKey = "podcasts.channelArtworkByTitle.v1"

    @Published private var byBrowseId: [String: String]
    @Published private var byTitle: [String: String]
    private var inflightBrowseIds: Set<String> = []
    private var failedBrowseIds: Set<String> = []
    private var persistTask: Task<Void, Never>?

    private init() {
        byBrowseId = UserDefaults.standard.dictionary(forKey: Self.byIdKey) as? [String: String] ?? [:]
        byTitle = UserDefaults.standard.dictionary(forKey: Self.byTitleKey) as? [String: String] ?? [:]
    }

    func thumbnailURL(forBrowseId browseId: String?, showTitle: String? = nil) -> String? {
        if let browseId, !browseId.isEmpty, let url = byBrowseId[browseId], !url.isEmpty {
            return url
        }
        if let titleKey = Self.normalizedTitle(showTitle), let url = byTitle[titleKey], !url.isEmpty {
            return url
        }
        return nil
    }

    func register(browseId: String?, title: String? = nil, thumbnailUrl: String?) {
        guard let url = thumbnailUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !url.isEmpty else { return }

        var changed = false
        if let browseId, !browseId.isEmpty, byBrowseId[browseId] != url {
            byBrowseId[browseId] = url
            changed = true
        }
        if let titleKey = Self.normalizedTitle(title), byTitle[titleKey] != url {
            byTitle[titleKey] = url
            changed = true
        }
        if changed {
            persist()
        }
    }

    func resolveIfNeeded(browseId: String?, showTitle: String? = nil) async {
        guard let browseId, !browseId.isEmpty else { return }
        if thumbnailURL(forBrowseId: browseId, showTitle: showTitle) != nil { return }
        guard !inflightBrowseIds.contains(browseId), !failedBrowseIds.contains(browseId) else { return }

        inflightBrowseIds.insert(browseId)
        defer { inflightBrowseIds.remove(browseId) }

        do {
            let json = try await InnerTubeClient.audiaShared.browse(browseId: browseId)
            let parsed = PodcastDetailViewModel.parsePodcastDetail(from: json, browseId: browseId)
            if let url = parsed.thumbnailUrl, !url.isEmpty {
                register(browseId: browseId, title: showTitle ?? parsed.title, thumbnailUrl: url)
            } else {
                failedBrowseIds.insert(browseId)
            }
        } catch {
            failedBrowseIds.insert(browseId)
        }
    }

    private func persist() {
        if byBrowseId.count > 400 {
            byBrowseId = Dictionary(uniqueKeysWithValues: byBrowseId.prefix(300).map { ($0.key, $0.value) })
        }
        if byTitle.count > 400 {
            byTitle = Dictionary(uniqueKeysWithValues: byTitle.prefix(300).map { ($0.key, $0.value) })
        }
        persistTask?.cancel()
        let idSnapshot = byBrowseId
        let titleSnapshot = byTitle
        persistTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            UserDefaults.standard.set(idSnapshot, forKey: Self.byIdKey)
            UserDefaults.standard.set(titleSnapshot, forKey: Self.byTitleKey)
        }
    }

    private static func normalizedTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Square podcast artwork that strictly renders the channel/show thumbnail (never an episode 16:9 frame).
/// Uses fixed `targetSize` in `AsyncImageView` to avoid per-cell `GeometryReader` layout passes while scrolling.
struct PodcastArtworkView: View {
    var explicitChannelURL: String? = nil
    var showBrowseId: String? = nil
    var showTitle: String? = nil
    var size: CGFloat
    var cornerRadius: CGFloat = 12

    @State private var resolvedURL: String?

    init(
        explicitChannelURL: String? = nil,
        showBrowseId: String? = nil,
        showTitle: String? = nil,
        size: CGFloat,
        cornerRadius: CGFloat = 12
    ) {
        self.explicitChannelURL = explicitChannelURL
        self.showBrowseId = showBrowseId
        self.showTitle = showTitle
        self.size = size
        self.cornerRadius = cornerRadius
        if let explicitChannelURL, !explicitChannelURL.isEmpty {
            _resolvedURL = State(initialValue: explicitChannelURL)
        } else {
            _resolvedURL = State(initialValue: PodcastChannelArtworkStore.shared.thumbnailURL(
                forBrowseId: showBrowseId,
                showTitle: showTitle
            ))
        }
    }

    var body: some View {
        Group {
            if let url = resolvedURL {
                AsyncImageView(
                    url: url,
                    contentMode: .fill,
                    targetSize: CGSize(width: size, height: size)
                )
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(white: 0.18),
                            Color(white: 0.11)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "mic.fill")
                        .font(.system(size: max(16, size * 0.36), weight: .semibold))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: "\(showBrowseId ?? "")|\(showTitle ?? "")|\(explicitChannelURL ?? "")") {
            let store = PodcastChannelArtworkStore.shared
            if let explicitChannelURL, !explicitChannelURL.isEmpty {
                if resolvedURL != explicitChannelURL {
                    resolvedURL = explicitChannelURL
                }
                store.register(browseId: showBrowseId, title: showTitle, thumbnailUrl: explicitChannelURL)
                return
            }
            if let existing = store.thumbnailURL(forBrowseId: showBrowseId, showTitle: showTitle) {
                if resolvedURL != existing {
                    resolvedURL = existing
                }
                return
            }
            await store.resolveIfNeeded(browseId: showBrowseId, showTitle: showTitle)
            if let fetched = store.thumbnailURL(forBrowseId: showBrowseId, showTitle: showTitle),
               resolvedURL != fetched {
                resolvedURL = fetched
            }
        }
    }
}
