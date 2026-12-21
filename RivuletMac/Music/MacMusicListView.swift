// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// One music library's destination: Recently Added, Playlists, Artists, Albums or Songs.
/// Albums and artists are a grid, playlists and songs a list. Paging, sort and filter are the shared listing's.
struct MacMusicListView: View {
    let library: MediaLibrary
    let destination: MusicLibraryDestination
    @StateObject private var model: MusicListingModel
    @Environment(\.macOpen) private var open
    @State private var query = ""

    init(library: MediaLibrary, destination: MusicLibraryDestination) {
        self.library = library
        self.destination = destination
        let listing = MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID)
        _model = StateObject(wrappedValue: MusicListingModel(listing: listing, destination: destination))
    }

    var body: some View {
        // Read here so a sign-in, sign-out or server switch re-runs `onChange` below.
        let generation = MusicProviderRegistry.shared.generation
        content
            .navigationTitle(destination.title)
            .navigationSubtitle(model.countText ?? "")
            .macPageRefresh { model.refresh() }
            .onChange(of: generation) { model.refresh() }
            .onReceive(DownloadCenter.shared.$records.map { $0.count { $0.state == .completed } }.removeDuplicates()) { _ in
                if model.filter == .downloads { model.refresh() }
            }
            .toolbar { toolbar }
            .searchable(text: $query, prompt: Text("Search \(destination.title)"))
            .task(id: query) {
                if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
                if !Task.isCancelled { model.setQuery(query) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if model.failed {
            MacErrorView(title: "Couldn't Load Music", message: String(localized: "The server didn't answer as expected.")) {
                model.listing.reload()
            }
        } else if model.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.entries.isEmpty, !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if model.entries.isEmpty {
            switch model.filter {
            case .favorites: ContentUnavailableView("No Favorites", systemImage: destination.symbol ?? "music.note")
            case .downloads: ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
            case .all: ContentUnavailableView("Nothing Here", systemImage: destination.symbol ?? "music.note")
            }
        } else {
            switch destination {
            case .songs: songs
            case .playlists: playlists
            default: grid
            }
        }
    }

    // MARK: Layouts

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 20, alignment: .top)], spacing: 24) {
                ForEach(model.entries.indices, id: \.self) { index in
                    tile(model.entries[index])
                        .onAppear { model.loadMoreIfNeeded(displaying: index) }
                }
            }
            .padding(MacMetrics.pageMargin)
        }
    }

    @ViewBuilder
    private func tile(_ entry: MusicLibraryEntry) -> some View {
        switch entry {
        case .album(let album):
            MacMusicTile(title: album.title, caption: album.artistName, artwork: album.artwork.poster,
                         providerID: album.ref.providerID) { open(.album(album)) }
                .contextMenu { MacMusicPlayMenu(entry: entry) }
        case .artist(let artist):
            MacMusicTile(title: artist.name, caption: nil, artwork: artist.artwork.poster,
                         providerID: artist.ref.providerID, circular: true) { open(.artist(artist)) }
                .contextMenu { MacMusicPlayMenu(entry: entry) }
        case .playlist, .track:
            EmptyView()
        }
    }

    private var playlists: some View {
        List(model.entries.indices, id: \.self) { index in
            if case .playlist(let playlist) = model.entries[index] {
                Button { open(.musicPlaylist(playlist)) } label: {
                    HStack(spacing: 12) {
                        MacMusicArt(url: playlist.artworkURL, providerID: playlist.ref.providerID, size: 48)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(playlist.title).lineLimit(1)
                            Text("\(playlist.trackCount) songs").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { MacMusicPlayMenu(entry: model.entries[index]) }
                .onAppear { model.loadMoreIfNeeded(displaying: index) }
            }
        }
        .listStyle(.inset)
    }

    private var songs: some View {
        let tracks = model.entries.compactMap { entry -> MusicTrack? in
            if case .track(let track) = entry { return track }
            return nil
        }
        return MacMusicTrackList(tracks: tracks, numbered: false, showsArtist: true,
                                 onPlay: { model.playSong(at: $0) }, onAppear: { model.loadMoreIfNeeded(displaying: $0) }) {
            EmptyView()
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if destination.offersPlay {
                Button("Play", systemImage: "play.fill") { model.playAll(shuffled: false) }
                    .disabled(model.entries.isEmpty)
                Button("Shuffle", systemImage: "shuffle") { model.playAll(shuffled: true) }
                    .disabled(model.entries.isEmpty)
            }
            if destination.offersFilter {
                Menu("Filter", systemImage: model.filter == .all ? "line.3.horizontal.decrease.circle"
                                                                   : "line.3.horizontal.decrease.circle.fill") {
                    Picker("Filter", selection: Binding(get: { model.filter }, set: { model.setFilter($0) })) {
                        Text(destination.allTitle).tag(MusicListFilter.all)
                        if destination.offersFavoritesFilter { Text("Favorites").tag(MusicListFilter.favorites) }
                        Text("Downloaded").tag(MusicListFilter.downloads)
                    }
                    .pickerStyle(.inline)
                }
                .help("Filter")
            }
            if !destination.sortOptions.isEmpty {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort", selection: Binding(get: { model.sort }, set: { model.setSort($0) })) {
                        ForEach(destination.sortOptions, id: \.sort) { Text($0.title).tag($0.sort) }
                    }
                    .pickerStyle(.inline)
                }
            }
        }
    }
}

/// Numbered or cover-led track rows under an optional header. A double click plays from the row,
/// as in Music; the context menu queues the selection.
struct MacMusicTrackList<Header: View>: View {
    let tracks: [MusicTrack]
    let numbered: Bool
    var showsArtist = false
    let onPlay: (Int) -> Void
    var onAppear: ((Int) -> Void)?
    @ViewBuilder let header: Header
    /// Row positions, not refs: a playlist can hold one track twice.
    @State private var selection = Set<Int>()

    var body: some View {
        List(selection: $selection) {
            header.listRowSeparator(.hidden).selectionDisabled()
            ForEach(tracks.indices, id: \.self) { index in
                let track = tracks[index]
                MacMusicTrackRow(track: track, lead: numbered ? .number(track.trackNumber ?? index + 1) : .art,
                                 showsArtist: showsArtist)
                    .onAppear { onAppear?(index) }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: Int.self) { rows in
            let chosen = rows.sorted().compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
            if !chosen.isEmpty {
                Button("Play", systemImage: "play.fill") { onPlay(rows.min() ?? 0) }
                Divider()
                Button("Play Next", systemImage: "text.insert") { MusicActions.playNext { chosen } }
                Button("Play Last", systemImage: "text.append") { MusicActions.playAfter { chosen } }
                if let providerID = chosen.first?.ref.providerID {
                    MacAddToPlaylistMenu(tracks: { chosen }, providerID: providerID)
                }
                Divider()
                let downloads = DownloadCenter.shared
                if chosen.allSatisfy({ downloads.musicRecord(for: $0.ref) != nil }) {
                    Button("Remove Download", systemImage: "trash") { downloads.removeMusicDownloads(chosen.map(\.ref)) }
                } else {
                    Button("Download", systemImage: "arrow.down.circle") { downloads.downloadMusic(chosen) }
                }
                if chosen.count == 1, let track = chosen.first {
                    Divider()
                    let favorite = MusicQueue.shared.isFavorite(track)
                    Button(favorite ? "Remove from Favorites" : "Add to Favorites",
                           systemImage: favorite ? "star.slash" : "star") { MusicQueue.shared.toggleFavorite(track) }
                }
            }
        } primaryAction: { rows in
            if let first = rows.min() { onPlay(first) }
        }
    }
}
