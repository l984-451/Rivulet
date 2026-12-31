// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// An album or playlist page's Download: its progress while saving, Remove Download once every track is on the Mac.
struct MacMusicDownloadButton: View {
    /// The tracks on the page, for the state.
    let tracks: [MusicTrack]
    var playlist: MusicPlaylist?
    /// Every track: more than `tracks` while a playlist's pages are still to come.
    let source: MusicActions.TrackSource
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let state = downloads.musicDownloadState(for: tracks.map(\.ref))
        Button {
            switch state {
            case .downloaded, .downloading: downloads.removeMusicDownloads(tracks.map(\.ref), playlist: playlist?.ref)
            case .none, .failed:
                Task {
                    do { downloads.downloadMusic(try await source(), playlist: playlist) } catch { MusicActions.onFailure(error) }
                }
            }
        } label: {
            switch state {
            case .downloading(let fraction):
                Label { Text("Downloading") } icon: { ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small) }
            case .downloaded: Label("Remove Download", systemImage: "arrow.down.circle.fill")
            case .failed: Label("Retry Download", systemImage: "exclamationmark.arrow.circlepath")
            case .none: Label("Download", systemImage: "arrow.down.circle")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(tracks.isEmpty)
    }
}

/// Download or Remove Download in an album, artist, playlist or song's context menu.
struct MacMusicDownloadMenuItem: View {
    let entry: MusicLibraryEntry
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let saved = savedRefs
        if saved.isEmpty {
            Button("Download", systemImage: "arrow.down.circle") {
                let entry = entry
                Task {
                    do {
                        var playlist: MusicPlaylist?
                        if case .playlist(let listed) = entry { playlist = listed }
                        downloads.downloadMusic(try await entry.fetchTracks(), playlist: playlist)
                    } catch {
                        MusicActions.onFailure(error)
                    }
                }
            }
        } else {
            Button("Remove Download", systemImage: "trash") {
                var playlist: MediaItemRef?
                if case .playlist(let listed) = entry { playlist = listed.ref }
                downloads.removeMusicDownloads(saved, playlist: playlist)
            }
        }
    }

    private var savedRefs: [MediaItemRef] {
        switch entry {
        case .track(let track): downloads.musicRecord(for: track.ref) == nil ? [] : [track.ref]
        case .playlist(let playlist): downloads.downloadedTracks(inPlaylist: playlist.ref).map(\.ref)
        case .album(let album): downloads.downloadedMusic.tracks.filter { $0.albumRef == album.ref }.map(\.ref)
        case .artist(let artist): downloads.downloadedMusic.tracks.filter { $0.artistRef == artist.ref }.map(\.ref)
        }
    }
}
