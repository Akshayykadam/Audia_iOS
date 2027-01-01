//
//  PlaylistMoreSheet.swift
//  Audia
//

import SwiftUI
import GRDB

/// Actions menu content for Playlist popup Menu.
struct PlaylistMenuActionsView: View {
    let playlist: PlaylistDetailInfo
    let downloadID: DownloadManager.PlaylistDownloadID
    var onEdit: () -> Void
    var onChangeCover: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onAddSongs: (() -> Void)? = nil

    @ObservedObject private var downloadManager = DownloadManager.shared

    private var isPlaylistDownloading: Bool {
        downloadManager.isDownloadingPlaylist(downloadID, songs: playlist.songs)
    }

    private var isPlaylistDownloaded: Bool {
        guard !playlist.songs.isEmpty else { return false }
        return playlist.songs.allSatisfy { song in
            downloadManager.state(for: song.videoId) == .completed
        }
    }

    var body: some View {
        Group {
            if let onAddSongs {
                Button {
                    onAddSongs()
                } label: {
                    Label("Add Songs", systemImage: "plus")
                }
            }

            Button {
                onEdit()
            } label: {
                Label("Edit", systemImage: "pencil")
            }

            if let onChangeCover {
                Button {
                    onChangeCover()
                } label: {
                    Label("Change Cover", systemImage: "photo")
                }
            }

            Button {
                let np = NowPlaying.shared
                np.queueSongs.append(contentsOf: playlist.songs)
                np.persistQueueState()
            } label: {
                Label("Add to Queue", systemImage: "text.badge.plus")
            }

            if isPlaylistDownloading {
                Button {
                    downloadManager.cancelPlaylistDownload(downloadID, songs: playlist.songs)
                } label: {
                    Label("Stop downloading", systemImage: "stop.circle")
                }
            } else if isPlaylistDownloaded {
                Button {} label: {
                    Label("Downloaded", systemImage: "checkmark.circle.fill")
                }
                .disabled(true)
            } else {
                Button {
                    downloadManager.downloadPlaylist(downloadID, songs: playlist.songs)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }

            Divider()

            Menu {
                Button {
                    PlaylistShareService.presentLinkShare(
                        playlistId: playlist.playlistId,
                        title: playlist.title,
                        songs: playlist.songs
                    )
                } label: {
                    Label("Share Link", systemImage: "link")
                }

                Button {
                    PlaylistShareService.presentFileShare(
                        title: playlist.title,
                        songs: playlist.songs
                    )
                } label: {
                    Label("Export Playlist File", systemImage: "doc.badge.arrow.up")
                }
                .disabled(playlist.songs.isEmpty)
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }

            if let onDelete {
                Divider()

                Button {
                    onDelete()
                } label: {
                    Label("Delete Playlist", systemImage: "trash")
                }
            }
        }
    }
}

struct PlaylistMoreSheet: View {
    let playlist: PlaylistDetailInfo
    var onSync: (() -> Void)?
    var onDelete: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var showEditAlert = false
    @State private var editedName = ""

    private var downloadID: DownloadManager.PlaylistDownloadID { .playlist(playlist.playlistId) }

    private var isPlaylistDownloading: Bool {
        downloadManager.isDownloadingPlaylist(downloadID, songs: playlist.songs)
    }

    private var isPlaylistDownloaded: Bool {
        guard !playlist.songs.isEmpty else { return false }
        return playlist.songs.allSatisfy { song in
            downloadManager.state(for: song.videoId) == .completed
        }
    }

    var body: some View {
        SheetChrome {
            MenuCard {
                MenuRow(
                    icon: "pencil",
                    title: "Edit",
                    subtitle: "Edit playlist"
                ) {
                    editedName = playlist.title
                    showEditAlert = true
                }
                Divider()
                MenuRow(
                    icon: "list.bullet",
                    title: "Add to Queue",
                    subtitle: "Add to the end of the queue"
                ) {
                    addToQueue()
                    dismiss()
                }
                Divider()
                if isPlaylistDownloading {
                    MenuRow(
                        icon: "stop.circle",
                        title: "Stop downloading",
                        subtitle: "Keep completed songs"
                    ) {
                        downloadManager.cancelPlaylistDownload(downloadID, songs: playlist.songs)
                        dismiss()
                    }
                } else if isPlaylistDownloaded {
                    MenuRow(
                        icon: "checkmark.circle.fill",
                        title: "Downloaded",
                        subtitle: "All songs downloaded"
                    ) { }
                } else {
                    MenuRow(
                        icon: "square.and.arrow.down",
                        title: "Download",
                        subtitle: "Download all songs for offline playback"
                    ) {
                        downloadManager.downloadPlaylist(downloadID, songs: playlist.songs)
                        dismiss()
                    }
                }
                Divider()
                MenuRow(
                    icon: "link",
                    title: "Share Link",
                    subtitle: PlaylistShareService.shareLinkSubtitle(
                        playlistId: playlist.playlistId,
                        songs: playlist.songs
                    )
                ) {
                    PlaylistShareService.presentLinkShare(
                        playlistId: playlist.playlistId,
                        title: playlist.title,
                        songs: playlist.songs,
                        afterDismiss: { dismiss() }
                    )
                }
                if !playlist.songs.isEmpty {
                    Divider()
                    MenuRow(
                        icon: "doc.badge.arrow.up",
                        title: "Export Playlist File",
                        subtitle: "Shareable .json file (unlimited songs)"
                    ) {
                        PlaylistShareService.presentFileShare(
                            title: playlist.title,
                            songs: playlist.songs,
                            afterDismiss: { dismiss() }
                        )
                    }
                }
                if let onDelete {
                    Divider()
                    MenuRow(
                        icon: "trash",
                        title: "Delete Playlist",
                        subtitle: "Delete this playlist",
                        destructive: false
                    ) {
                        onDelete()
                        dismiss()
                    }
                }
            }
        }
        .textPrompt(
            "Rename Playlist",
            isPresented: $showEditAlert,
            placeholder: "Playlist name",
            text: $editedName,
            okTitle: "Rename",
            onOK: renamePlaylist
        )
    }

    // MARK: - Actions

    private func renamePlaylist() {
        let name = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != playlist.title else { return }
        Task {
            try? await DatabaseService.shared.write { db in
                try db.execute(sql: "UPDATE playlist SET name = ? WHERE id = ?", arguments: [name, playlist.playlistId])
            }
            try? await SyncBridge.mutations.renamePlaylist(
                playlistId: playlist.playlistId,
                newName: name
            )
            NotificationCenter.default.post(name: .libraryPlaylistsUpdated, object: nil)
        }
    }

    private func addToQueue() {
        let np = NowPlaying.shared
        np.queueSongs.append(contentsOf: playlist.songs)
        np.persistQueueState()
    }

    private func deleteAllDownloads() {
        let dm = DownloadManager.shared
        for song in playlist.songs {
            Task { await dm.delete(videoId: song.videoId) }
        }
    }
}
