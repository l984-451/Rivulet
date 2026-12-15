// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// An album: cover, Play and Shuffle, then its numbered tracks (by disc when it has several).
struct IOSAlbumPage: View {
    let album: MusicAlbum
    @State private var detail: MusicAlbumDetail?
    @State private var failed = false

    private var tracks: [MusicTrack] { detail?.tracks ?? [] }
    /// The loaded album where it says more than the tile this page opened from.
    private var artistName: String? { detail?.album.artistName ?? album.artistName }
    private var year: Int? { detail?.album.year ?? album.year }

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            if let detail {
                trackRows
                Text(footer(detail)).font(.footnote).foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .overlay {
            if detail == nil { IOSMusicStatus(isLoading: !failed, failed: failed, isEmpty: false) { Task { await load() } } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !tracks.isEmpty {
                Menu {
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
        VStack(spacing: 6) {
            IOSMusicArt(url: album.artwork.poster, pixels: 900)
                .frame(maxWidth: 280)
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                .padding(.bottom, 10)
            Text(album.title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            if let artist = artistName {
                Text(artist).font(.title3).foregroundStyle(.pink)
            }
            if let line = caption {
                Text(line).font(.footnote).foregroundStyle(.secondary)
            }
            IOSMusicPlayButtons(play: { play(shuffled: false) }, shuffle: { play(shuffled: true) })
                .padding(.top, 10)
                .disabled(tracks.isEmpty)
        }
        .frame(maxWidth: .infinity)
    }

    private var caption: String? {
        let genre = (detail?.genres ?? album.genres).first
        return [genre, year.map(String.init)].compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    /// One section per disc once there is more than one.
    @ViewBuilder
    private var trackRows: some View {
        let discs = Dictionary(grouping: tracks) { $0.discNumber ?? 1 }
        if discs.count > 1 {
            ForEach(discs.keys.sorted(), id: \.self) { disc in
                Text("Disc \(disc)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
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
    }

    private func footer(_ detail: MusicAlbumDetail) -> String {
        let minutes = Int((detail.tracks.reduce(0) { $0 + $1.duration } / 60).rounded())
        return String(localized: "\(detail.tracks.count) songs, \(minutes) minutes")
    }

    private func play(shuffled: Bool) {
        MusicActions.play(tracks: tracks, shuffled: shuffled)
    }

    private func load() async {
        failed = false
        guard let provider = MusicProviderRegistry.shared.provider(for: album.ref),
              let loaded = try? await provider.albumDetail(for: album.ref) else {
            failed = true
            return
        }
        detail = loaded
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
