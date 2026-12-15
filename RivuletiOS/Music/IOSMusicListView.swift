// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// One Music destination: albums as a grid, artists, playlists and songs as lists. Paged by the shared listing.
struct IOSMusicListView: View {
    @StateObject private var model: MusicListingModel

    init(library: MediaLibrary, destination: MusicLibraryDestination) {
        _model = StateObject(wrappedValue: MusicListingModel(
            listing: MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID),
            destination: destination))
    }

    private var isList: Bool { [.artists, .songs, .playlists].contains(model.destination) }

    var body: some View {
        Group {
            if isList { list } else { grid }
        }
        .overlay {
            if model.entries.isEmpty {
                IOSMusicStatus(isLoading: model.isLoading, failed: model.failed, isEmpty: true) { model.refresh() }
            }
        }
        .navigationTitle(model.destination.title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbar }
        .refreshable { model.refresh() }
        .onChange(of: MusicProviderRegistry.shared.generation) { model.refresh() }
    }

    // MARK: - Layouts

    @ViewBuilder
    private var header: some View {
        VStack(spacing: 12) {
            if let count = model.countText {
                Text(count).font(.subheadline).foregroundStyle(.secondary)
            }
            if model.destination.offersPlay {
                IOSMusicPlayButtons(play: { model.playAll(shuffled: false) }, shuffle: { model.playAll(shuffled: true) })
            }
        }
    }

    private var grid: some View {
        ScrollView {
            header.padding(.horizontal, 20).padding(.bottom, 8)
            LazyVGrid(columns: IOSMusicTile.columns, spacing: 18) {
                ForEach(model.entries.enumerated(), id: \.element.ref) { index, entry in
                    if case .album(let album) = entry {
                        IOSAlbumLink(album: album, subtitle: album.subtitleLine)
                            .onAppear { model.loadMoreIfNeeded(displaying: index) }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    private var list: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(model.entries.enumerated(), id: \.element.ref) { index, entry in
                row(entry, at: index)
                    .onAppear { model.loadMoreIfNeeded(displaying: index) }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func row(_ entry: MusicLibraryEntry, at index: Int) -> some View {
        switch entry {
        case .track(let track):
            IOSMusicTrackRow(track: track, showsArt: true, showsAlbum: true) { model.playSong(at: index) }
        case .playlist(let playlist):
            NavigationLink(value: IOSMusicRoute.playlist(playlist)) {
                HStack(spacing: 12) {
                    IOSMusicArt(url: playlist.artworkURL, pixels: 180, symbol: "music.note.list")
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.title).lineLimit(1)
                        Text("\(playlist.trackCount) songs").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .contextMenu {
                Button("Play", systemImage: "play.fill") {
                    MusicActions.play { try await MusicActions.playlistTracks(playlist) }
                }
                Button("Shuffle", systemImage: "shuffle") {
                    MusicActions.play(playlist: playlist, loaded: [], total: nil, hasMorePages: true, shuffled: true)
                }
                Divider()
                IOSMusicQueueActions(tracks: { try await MusicActions.playlistTracks(playlist) }, providerID: playlist.ref.providerID)
            }
        case .artist(let artist):
            NavigationLink(value: IOSMusicRoute.artist(artist)) {
                HStack(spacing: 14) {
                    IOSMusicArt(url: artist.artwork.poster, pixels: 180, symbol: "music.microphone")
                        .frame(width: 54, height: 54)
                        .clipShape(Circle())
                    Text(artist.name).lineLimit(2)
                }
            }
        case .album:
            EmptyView()
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.destination.offersFavoritesFilter {
                Toggle("Favorites", systemImage: model.isFavoritesOnly ? "star.fill" : "star",
                       isOn: Binding(get: { model.isFavoritesOnly }, set: { model.setFavoritesOnly($0) }))
            }
            let options = model.destination.sortOptions
            if !options.isEmpty {
                Menu {
                    Picker("Sort By", selection: Binding(get: { model.sort }, set: { model.setSort($0) })) {
                        ForEach(options, id: \.sort) { Text($0.title).tag($0.sort) }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
        }
    }
}
