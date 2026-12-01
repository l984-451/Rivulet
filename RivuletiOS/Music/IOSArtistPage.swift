// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// An artist: portrait, Play and Shuffle over every track, the bio, albums and similar artists.
struct IOSArtistPage: View {
    let artist: MusicArtist
    @State private var detail: MusicArtistDetail?
    @State private var failed = false
    @State private var bioExpanded = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header
                if let detail {
                    if let bio = detail.bio, !bio.isEmpty { bioView(bio) }
                    if !detail.albums.isEmpty {
                        section("Albums") {
                            LazyVGrid(columns: columns, spacing: 20) {
                                ForEach(detail.albums) { album in
                                    NavigationLink(value: IOSMusicRoute.album(album)) {
                                        IOSMusicTile(url: album.artwork.poster, title: album.title,
                                                     subtitle: album.year.map(String.init))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    if !detail.similarArtists.isEmpty {
                        section("Similar Artists") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 16) {
                                    ForEach(detail.similarArtists) { similar in
                                        NavigationLink(value: IOSMusicRoute.artist(similar)) {
                                            IOSMusicTile(url: similar.artwork.poster, title: similar.name, isArtist: true)
                                                .frame(width: 110)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .overlay {
            if detail == nil { IOSMusicStatus(isLoading: !failed, failed: failed, isEmpty: false) { Task { await load() } } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onDisappear { MusicActions.cancelPendingPlay() }
    }

    private var header: some View {
        VStack(spacing: 6) {
            IOSMusicArt(url: artist.artwork.poster, pixels: 600, symbol: "music.mic")
                .frame(width: 200)
                .clipShape(Circle())
                .padding(.bottom, 10)
            Text(artist.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            if let genres = (detail?.genres ?? artist.genres).prefix(3).joined(separator: " · ").nonEmpty {
                Text(genres).font(.footnote).foregroundStyle(.secondary)
            }
            IOSMusicPlayButtons(play: { play(shuffled: false) }, shuffle: { play(shuffled: true) })
                .padding(.top, 10)
        }
    }

    private func bioView(_ bio: String) -> some View {
        Button { withAnimation { bioExpanded.toggle() } } label: {
            Text(bio).font(.subheadline).multilineTextAlignment(.leading)
                .lineLimit(bioExpanded ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.bold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func play(shuffled: Bool) {
        let ref = artist.ref
        MusicActions.play({
            try await MusicProviderRegistry.shared.provider(for: ref)?.allTracks(for: ref) ?? []
        }, shuffled: shuffled)
    }

    private func load() async {
        failed = false
        guard let provider = MusicProviderRegistry.shared.provider(for: artist.ref),
              let loaded = try? await provider.artistDetail(for: artist.ref) else {
            failed = true
            return
        }
        detail = loaded
    }
}
