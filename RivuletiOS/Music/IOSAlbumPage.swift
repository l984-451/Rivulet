// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// An album, as Apple Music draws it: on a background tinted from the cover, the cover, title, artist,
/// round Shuffle, Play and Download, then numbered tracks (by disc when it has several) and the release footer.
struct IOSAlbumPage: View {
    let album: MusicAlbum
    @State private var detail: MusicAlbumDetail?
    @State private var failed = false

    private var tracks: [MusicTrack] { detail?.tracks ?? [] }
    /// The loaded album where it says more than the tile this page opened from.
    private var loaded: MusicAlbum { detail?.album ?? album }

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            if let detail {
                trackRows
                footer(detail)
                    .listRowSeparator(.hidden, edges: .bottom)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .musicArtworkBackground(album.artwork.poster)
        .overlay {
            if detail == nil { IOSMusicStatus(isLoading: !failed, failed: failed, isEmpty: false) { Task { await load() } } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !tracks.isEmpty {
                Menu {
                    ControlGroup {
                        IOSMusicDownloadAction(source: { [tracks] in tracks }, under: album.ref)
                        IOSMusicFavoriteAction(ref: album.ref, stored: loaded.userState.isFavorite)
                    }
                    IOSMusicQueueActions(tracks: { [tracks] in tracks }, providerID: album.ref.providerID)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .task { await load() }
        .onDisappear { MusicActions.cancelPendingPlay() }
    }

    private var header: some View {
        VStack(spacing: 2) {
            IOSMusicArt(url: album.artwork.poster, pixels: 900)
                .frame(maxWidth: 280)
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                .padding(.bottom, 22)
            Text(album.title).font(.title2.weight(.bold))
            if let name = loaded.artistName {
                if let ref = loaded.artistRef {
                    NavigationLink(value: IOSMusicRoute.artist(MusicArtist(
                        ref: ref, name: name, sortName: nil, artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil), genres: [], yearRange: nil,
                        userState: .empty))) {
                        Text(name).font(.title2).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .navigationLinkIndicatorVisibility(.hidden)
                } else {
                    Text(name).font(.title2)
                }
            }
            if let line = caption {
                Text(line).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
            }
            IOSMusicPageControls(play: { play(shuffled: false) }, shuffle: { play(shuffled: true) }, isEmpty: tracks.isEmpty) {
                IOSMusicDownloadButton(tracks: tracks, source: { [tracks] in tracks })
            }
                .padding(.top, 20)
                .padding(.bottom, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var caption: String? {
        let genre = (detail?.genres ?? album.genres).first
        return [genre, loaded.year.map(String.init)].compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    /// One section per disc once there is more than one.
    @ViewBuilder
    private var trackRows: some View {
        let discs = Dictionary(grouping: tracks) { $0.discNumber ?? 1 }
        if discs.count > 1 {
            ForEach(discs.keys.sorted(), id: \.self) { disc in
                Text("Disc \(disc)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                ForEach(discs[disc] ?? []) { row($0) }
            }
        } else {
            ForEach(tracks) { row($0) }
        }
    }

    private func row(_ track: MusicTrack) -> some View {
        let index = tracks.firstIndex(of: track) ?? 0
        return IOSMusicTrackRow(track: track, number: track.trackNumber ?? index + 1) {
            MusicActions.play(tracks: tracks, startingAt: index)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 8))
    }

    /// Release date, length, label: Apple's footer.
    private func footer(_ detail: MusicAlbumDetail) -> some View {
        let minutes = Int((detail.tracks.reduce(0) { $0 + $1.duration } / 60).rounded())
        return VStack(alignment: .leading, spacing: 2) {
            if let date = detail.releaseDate { Text(date.formatted(date: .long, time: .omitted)) }
            Text("\(detail.tracks.count) songs, \(minutes) minutes")
            if let studio = detail.studio { Text(studio) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.vertical, 12)
    }

    private func play(shuffled: Bool) {
        MusicActions.play(tracks: tracks, shuffled: shuffled)
    }

    private func load() async {
        failed = false
        guard let provider = MusicProviderRegistry.shared.provider(for: album.ref),
              let loaded = try? await provider.albumDetail(for: album.ref) else {
            return loadOffline()
        }
        detail = loaded
    }

    /// No server: the downloaded tracks still make the page.
    private func loadOffline() {
        let saved = DownloadCenter.shared.downloadedMusic.tracks
            .filter { $0.albumRef == album.ref }
            .sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
        if saved.isEmpty {
            failed = true
        } else {
            detail = MusicAlbumDetail(album: album, tracks: saved, genres: album.genres, contributors: [])
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
