//
//  HistoryViewModel.swift
//  Audia
//

import Combine
import Foundation

enum HistorySource: String, CaseIterable, Sendable {
    case local = "Local"
    case remote = "Remote"
}

@MainActor
final class HistoryView: ObservableObject {
    @Published var groupedEntries: [(title: String, entries: [DatabaseService.HistoryEntry])] = []
    @Published var remoteSections: [(title: String, songs: [SongItem])] = []
    @Published var source: HistorySource = .local
    @Published var isLoading = true
    @Published var isRemoteLoading = false
    @Published var remoteError: Error?

    private let db = DatabaseService.shared

    func load() async {
        isLoading = true
        await loadLocal()
        isLoading = false
    }

    func loadLocal() async {
        do {
            let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date())
            let raw = try await db.fetchHistory(limit: 200, since: cutoff)
            groupedEntries = Self.groupByDate(raw)
            WidgetBridge.shared.syncHistoryEntries(raw)
        } catch {
            Log.historyView.error("Failed to load local history: \(error)")
        }
    }

    func loadRemote() async {
        guard source == .remote else { return }
        isRemoteLoading = true
        remoteError = nil
        do {
            let json = try await InnerTubeClient.audiaShared.browse(browseId: "FEmusic_history")
            let rawSections = Self.parseRemoteHistory(from: json)
            let filter = await db.fetchPodcastFilterSnapshot()
            remoteSections = rawSections.compactMap { section in
                let songsOnly = section.songs.filter { !filter.isPodcastSong($0) }
                return songsOnly.isEmpty ? nil : (section.title, songsOnly)
            }
        } catch {
            Log.historyView.error("Failed to load remote history: \(error)")
            remoteError = error
        }
        isRemoteLoading = false
    }

    // MARK: - Local group by date

    private static func groupByDate(_ entries: [DatabaseService.HistoryEntry]) -> [(String, [DatabaseService.HistoryEntry])] {
        guard !entries.isEmpty else { return [] }

        let calendar = Calendar.current
        let grouped = Dictionary(grouping: entries) { entry in
            calendar.startOfDay(for: entry.event.timestamp)
        }

        return grouped.keys
            .sorted(by: >)
            .compactMap { day -> (String, [DatabaseService.HistoryEntry])? in
                guard let dayEntries = grouped[day], !dayEntries.isEmpty else { return nil }
                let sorted = dayEntries.sorted { $0.event.timestamp > $1.event.timestamp }
                var seenSongIds = Set<String>()
                let deduped = sorted.filter { seenSongIds.insert($0.event.songId).inserted }
                return (title(for: day), deduped)
            }
    }

    private static func title(for day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return dayFormatter.string(from: day)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    func deleteEvents(_ events: [Event]) async {
        for event in events {
            _ = try? await db.delete(event)
        }
        await loadLocal()
    }

    // MARK: - Remote history parse

    private static func parseRemoteHistory(from json: [String: Any]) -> [(title: String, songs: [SongItem])] {
        guard let contents = json["contents"] as? [String: Any] else {
            Log.historyView.debug("No 'contents' in response, keys: \(json.keys.sorted())")
            return []
        }
        guard contents["singleColumnBrowseResultsRenderer"] is [String: Any],
              let shelfList = BrowseLens.browseSections(json) else {
            Log.historyView.debug("Couldn't navigate to sectionListRenderer.contents")
            return []
        }

        var sections: [(title: String, songs: [SongItem])] = []

        for shelfDict in shelfList {
            guard let shelf = shelfDict["musicShelfRenderer"] as? [String: Any] else {
                Log.historyView.debug("Skipping non-musicShelfRenderer: \(shelfDict.keys.sorted())")
                continue
            }

            let title = extractShelfTitle(shelf) ?? "Unknown"
            guard let items = shelf["contents"] as? [[String: Any]] else { continue }

            var songs: [SongItem] = []
            for itemDict in items {
                guard let renderer = itemDict["musicResponsiveListItemRenderer"] as? [String: Any] else { continue }
                if YTItem.isPodcastEpisodeRenderer(renderer) { continue }
                if let song = SongItem.from(renderer), !song.isPodcastEpisode {
                    songs.append(song)
                }
            }

            if !songs.isEmpty {
                sections.append((title, songs))
            }
        }

        return sections
    }

    private static func extractShelfTitle(_ shelf: [String: Any]) -> String? {
        guard let titleDict = shelf["title"] as? [String: Any],
              let runs = titleDict["runs"] as? [[String: Any]],
              let first = runs.first,
              let text = first["text"] as? String else {
            return nil
        }
        return text
    }
}
