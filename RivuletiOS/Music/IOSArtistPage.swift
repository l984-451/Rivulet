// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// An artist, as Apple Music's library draws one: a small portrait, the name, Play and Shuffle over every
/// track, the albums as a grid or a list. The server's bio and similar artists follow the albums.
struct IOSArtistPage: View {
    let artist: MusicArtist
    @State private var detail: MusicArtistDetail?
    @State private var failed = false
    @State private var bioExpanded = false
    @State private var sort: MusicSort = .year
    @State private var reversed = false
    @State private var query = ""
    @AppStorage("iosMusicLayout.artistAlbums") private var layout = "grid"
    @ObservedObject private var now = IOSMusicNowState.shared

    private var albums: [MusicAlbum] {
        let albums = (detail?.albums ?? []).sorted { a, b in
            switch sort {
            case .recentlyAdded: (a.addedAt ?? .distantPast) > (b.addedAt ?? .distantPast)
            case .year: (a.year ?? 0) > (b.year ?? 0)
            default: (a.sortTitle ?? a.title).localizedStandardCompare(b.sortTitle ?? b.title) == .orderedAscending
            }
        }
        let ordered = reversed ? albums.reversed() : albums
        return query.isEmpty ? ordered : ordered.filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                if let detail {
                    albumsView
                    if let bio = detail.bio, !bio.isEmpty { bioView(bio) }
                    if !detail.similarArtists.isEmpty { similar(detail.similarArtists) }
                }
            }
            .padding(.bottom, 20)
        }
        .overlay {
            if detail == nil { IOSMusicStatus(isLoading: !failed, failed: failed, isEmpty: false) { Task { await load() } } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search Albums"))
        .toolbar { toolbar }
        .task { await load() }
        .onDisappear { MusicActions.cancelPendingPlay() }
    }

    private var header: some View {
        VStack(spacing: 14) {
            IOSMusicArt(url: detail?.artist.artwork.poster ?? artist.artwork.poster, pixels: 300, symbol: "music.mic")
                .frame(width: 85)
                .clipShape(Circle())
            Text(artist.name).font(.title.weight(.bold)).multilineTextAlignment(.center)
            IOSMusicPlayButtons(play: { play(shuffled: false) }, shuffle: { play(shuffled: true) })
                .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 24)
    }

    @ViewBuilder
    private var albumsView: some View {
        if layout == "list" {
            LazyVStack(spacing: 0) {
                ForEach(albums) { album in
                    NavigationLink(value: IOSMusicRoute.album(album)) {
                        HStack {
                            IOSMusicListRow(url: album.artwork.poster, title: album.title, subtitle: album.year.map(String.init))
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { IOSMusicAlbumMenu(album: album) }
                }
            }
            .padding(.horizontal, 20)
        } else {
            LazyVGrid(columns: IOSMusicTile.columns, spacing: 18) {
                ForEach(albums) { album in
                    IOSAlbumLink(album: album, subtitle: album.year.map(String.init))
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func bioView(_ bio: String) -> some View {
        Button { withAnimation(.snappy) { bioExpanded.toggle() } } label: {
            Text(bio).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                .lineLimit(bioExpanded ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 28)
    }

    private func similar(_ artists: [MusicArtist]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Similar Artists").font(.title2.weight(.bold)).padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(artists) { similar in
                        NavigationLink(value: IOSMusicRoute.artist(similar)) {
                            IOSMusicTile(url: similar.artwork.poster, title: similar.name, isArtist: true)
                                .frame(width: 110)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { IOSMusicArtistMenu(artist: similar) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 28)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            let stored = detail?.artist.userState.isFavorite ?? artist.userState.isFavorite
            let favorite = MusicQueue.shared.isFavorite(artist.ref, stored: stored)
            Button(favorite ? "Undo Favorite" : "Favorite", systemImage: favorite ? "star.fill" : "star") {
                MusicQueue.shared.toggleFavorite(artist.ref, stored: stored)
            }
            .symbolEffect(.bounce, value: favorite)
            let tracks: MusicActions.TrackSource = { [ref = artist.ref] in try await MusicActions.tracks(under: ref, artist: true) }
            Menu {
                ControlGroup {
                    IOSMusicDownloadAction(source: tracks, under: artist.ref)
                    IOSMusicFavoriteAction(ref: artist.ref, stored: stored)
                }
                IOSMusicQueueActions(tracks: tracks, providerID: artist.ref.providerID)
                Picker("Layout", selection: $layout) {
                    Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                    Label("List", systemImage: "list.bullet").tag("list")
                }
                .pickerStyle(.inline)
                Section("Sort By") {
                    sortItem("Title", .title)
                    sortItem("Date Added", .recentlyAdded)
                    sortItem("Year", .year)
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
    }

    /// The selected sort carries its direction; choosing it again flips it.
    private func sortItem(_ title: LocalizedStringKey, _ option: MusicSort) -> some View {
        let selected = sort == option
        return Toggle(isOn: Binding(get: { selected }, set: { _ in
            withAnimation(.snappy) {
                reversed = selected ? !reversed : false
                sort = option
            }
        })) {
            Text(title)
            if selected { Text(option.directionTitle(reversed: reversed)) }
        }
    }

    private func play(shuffled: Bool) {
        MusicActions.play({ [ref = artist.ref] in try await MusicActions.tracks(under: ref, artist: true) }, shuffled: shuffled)
    }

    private func load() async {
        failed = false
        guard let provider = MusicProviderRegistry.shared.provider(for: artist.ref),
              let loaded = try? await provider.artistDetail(for: artist.ref) else {
            return loadOffline()
        }
        detail = loaded
    }

    /// No server: the downloaded albums still make the page.
    private func loadOffline() {
        let saved = DownloadCenter.shared.downloadedMusic.albums.filter { $0.artistRef == artist.ref }
        if saved.isEmpty {
            failed = true
        } else {
            detail = MusicArtistDetail(artist: artist, bio: nil, genres: [], albums: saved, similarArtists: [])
        }
    }
}
