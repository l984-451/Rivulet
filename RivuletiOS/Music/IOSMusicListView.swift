// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// One Music destination: albums and artists as a grid, playlists and songs as a list. Paged by the shared listing.
struct IOSMusicListView: View {
    @StateObject private var model: MusicListingModel

    init(library: MediaLibrary, destination: MusicLibraryDestination) {
        _model = StateObject(wrappedValue: MusicListingModel(
            listing: MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID),
            destination: destination))
    }

    private var isList: Bool { model.destination == .songs || model.destination == .playlists }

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
        .navigationBarTitleDisplayMode(.inline)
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
            let isArtist = model.destination == .artists
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isArtist ? 120 : 150), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(model.entries.indices, id: \.self) { index in
                    entryTile(model.entries[index])
                        .onAppear { model.loadMoreIfNeeded(displaying: index) }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private func entryTile(_ entry: MusicLibraryEntry) -> some View {
        switch entry {
        case .album(let album):
            NavigationLink(value: IOSMusicRoute.album(album)) {
                IOSMusicTile(url: album.artwork.poster, title: album.title, subtitle: album.subtitleLine)
            }
            .buttonStyle(.plain)
        case .artist(let artist):
            NavigationLink(value: IOSMusicRoute.artist(artist)) {
                IOSMusicTile(url: artist.artwork.poster, title: artist.name, isArtist: true)
            }
            .buttonStyle(.plain)
        case .playlist, .track:
            EmptyView()
        }
    }

    private var list: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(model.entries.indices, id: \.self) { index in
                row(model.entries[index], at: index)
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
        case .album, .artist:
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
