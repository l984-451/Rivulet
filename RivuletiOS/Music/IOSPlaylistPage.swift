// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// A playlist: cover, round Shuffle, Play and Download, then its tracks, paged in as the last rows appear.
struct IOSPlaylistPage: View {
    let playlist: MusicPlaylist
    @State private var tracks: [MusicTrack] = []
    @State private var total: Int?
    @State private var next: Page?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(tracks.indices, id: \.self) { index in
                IOSMusicTrackRow(track: tracks[index], showsArt: true) { play(startingAt: index) }
                    .listRowBackground(Color.clear)
                    .onAppear { if index >= tracks.count - 12 { Task { await load() } } }
            }
        }
        .listStyle(.plain)
        .musicArtworkBackground(playlist.artworkURL)
        .overlay {
            if tracks.isEmpty { IOSMusicStatus(isLoading: !failed, failed: failed, isEmpty: total == 0) { Task { await load() } } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !tracks.isEmpty {
                Menu {
                    let all: MusicActions.TrackSource = { [tracks, playlist, more = next != nil] in
                        more ? try await MusicActions.playlistTracks(playlist) : tracks
                    }
                    ControlGroup { IOSMusicDownloadAction(source: all, playlist: playlist) }
                    IOSMusicQueueActions(tracks: all, providerID: playlist.ref.providerID)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .task { if tracks.isEmpty { await load() } }
        .onDisappear { MusicActions.cancelPendingPlay() }
    }

    private var header: some View {
        VStack(spacing: 6) {
            IOSMusicArt(url: playlist.artworkURL, pixels: 900, symbol: "music.note.list")
                .frame(maxWidth: 280)
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                .padding(.bottom, 10)
            Text(playlist.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text("\(total ?? playlist.trackCount) songs").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .opacity(total == nil && playlist.trackCount == 0 ? 0 : 1)  // a mix has no count until its songs load
            IOSMusicPageControls(play: { play(shuffled: false) }, shuffle: { play(shuffled: true) }, isEmpty: tracks.isEmpty) {
                IOSMusicDownloadButton(tracks: tracks, playlist: playlist, source: { [tracks, playlist, more = next != nil] in
                    more ? try await MusicActions.playlistTracks(playlist) : tracks
                })
            }
                .padding(.top, 20)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
    }

    private func play(shuffled: Bool = false, startingAt index: Int = 0) {
        MusicActions.play(playlist: playlist, loaded: tracks, total: total, hasMorePages: next != nil,
                          shuffled: shuffled, startingAt: index)
    }

    /// The first page, then each one the last rows ask for. Offline, the downloaded copy.
    private func load() async {
        guard !loading, tracks.isEmpty || next != nil, let provider = MusicProviderRegistry.shared.provider(for: playlist.ref) else {
            return
        }
        loading = true
        defer { loading = false }
        do {
            let result = try await provider.tracks(inPlaylist: playlist.ref, page: next ?? Page(offset: 0, limit: 200))
            failed = false
            tracks += result.items
            total = result.total
            next = result.nextPage
        } catch {
            let saved = tracks.isEmpty ? DownloadCenter.shared.downloadedTracks(inPlaylist: playlist.ref) : []
            if saved.isEmpty {
                failed = tracks.isEmpty
            } else {
                (tracks, total, next) = (saved, saved.count, nil)
            }
        }
    }
}
