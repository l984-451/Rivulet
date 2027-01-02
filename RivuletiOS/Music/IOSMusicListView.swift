// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// One Music destination, laid out as Apple Music's library lists: albums and playlists as a grid or a list,
/// artists and songs as lists. Filter and More menus in the bar, an A to Z strip while sorted by title.
struct IOSMusicListView: View {
    @StateObject private var model: MusicListingModel
    @AppStorage private var layout: String
    @State private var pendingJump: Int?
    @State private var query = ""
    @State private var letter = MusicScrollLetter()

    init(library: MediaLibrary, destination: MusicLibraryDestination, filter: MusicListFilter = .all) {
        _model = StateObject(wrappedValue: MusicListingModel(
            listing: MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID),
            destination: destination, filter: filter))
        _layout = AppStorage(wrappedValue: "grid", "iosMusicLayout.\(destination.layoutKey)")
    }

    private var destination: MusicLibraryDestination { model.destination }
    private var showsGrid: Bool { destination.offersLayout ? layout == "grid" : destination.isAlbums }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if showsGrid { grid } else { list }
            }
            .overlay(alignment: .trailing) {
                if let index = model.letterIndex, !model.entries.isEmpty {
                    IOSMusicLetterStrip(index: index, letter: letter) { jump(to: $0, proxy: proxy) }
                        .padding(.trailing, 2)
                }
            }
            .overlay { IOSMusicLetterBubble(letter: letter) }
            .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y } action: { _, offset in
                letter.scrolled(to: offset, at: ProcessInfo.processInfo.systemUptime, in: model.letterIndex)
            }
            .onChange(of: model.isLoading) { if model.isLoading { letter.visible = [] } }
            .onChange(of: model.entries.count) { scrollToPendingJump(proxy) }
        }
        .overlay {
            if model.entries.isEmpty {
                if !query.isEmpty, !model.isLoading, !model.failed {
                    ContentUnavailableView.search(text: query)
                } else {
                    IOSMusicStatus(isLoading: model.isLoading, failed: model.failed, isEmpty: true) { model.refresh() }
                }
            }
        }
        .navigationTitle(destination.title)
        .navigationBarTitleDisplayMode(.large)
        // Hidden until the list is pulled down, as Apple Music's.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: Text("Search \(destination.title)"))
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            if !Task.isCancelled { model.setQuery(query) }
        }
        .toolbar { toolbar }
        .refreshable { model.refresh() }
        .onChange(of: MusicProviderRegistry.shared.generation) { model.refresh() }
        .onReceive(DownloadCenter.shared.$records.map { $0.count { $0.state == .completed } }.removeDuplicates()) { _ in
            if model.filter == .downloads { model.refresh() }
        }
    }

    // MARK: - Layouts

    @ViewBuilder
    private var header: some View {
        if destination.offersPlay && destination != .artists && query.isEmpty {
            IOSMusicPlayButtons(play: { model.playAll(shuffled: false) }, shuffle: { model.playAll(shuffled: true) })
        }
    }

    private var grid: some View {
        ScrollView {
            header.padding(.horizontal, 20).padding(.bottom, 12)
            LazyVGrid(columns: IOSMusicTile.columns, spacing: 18) {
                ForEach(model.entries.enumerated(), id: \.element.ref) { index, entry in
                    tile(entry)
                        .onAppear { appeared(index) }
                        .onDisappear { letter.visible.remove(index) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder
    private func tile(_ entry: MusicLibraryEntry) -> some View {
        switch entry {
        case .album(let album):
            IOSAlbumLink(album: album, subtitle: destination == .recentlyAdded || destination.isAlbums ? album.artistName : nil)
        case .playlist(let playlist):
            NavigationLink(value: IOSMusicRoute.playlist(playlist)) {
                IOSMusicTile(url: playlist.artworkURL, title: playlist.title)
            }
            .buttonStyle(.plain)
            .contextMenu { IOSMusicPlaylistMenu(playlist: playlist) }
        case .artist, .track:
            EmptyView()
        }
    }

    private var list: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(model.entries.enumerated(), id: \.element.ref) { index, entry in
                row(entry, at: index)
                    .onAppear { appeared(index) }
                    .onDisappear { letter.visible.remove(index) }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func row(_ entry: MusicLibraryEntry, at index: Int) -> some View {
        switch entry {
        case .track(let track):
            IOSMusicTrackRow(track: track, showsArt: true) { model.playSong(at: index) }
        case .playlist(let playlist):
            NavigationLink(value: IOSMusicRoute.playlist(playlist)) {
                IOSMusicListRow(url: playlist.artworkURL, title: playlist.title,
                                subtitle: String(localized: "\(playlist.trackCount) songs"), symbol: "music.note.list")
            }
            .contextMenu { IOSMusicPlaylistMenu(playlist: playlist) }
        case .album(let album):
            NavigationLink(value: IOSMusicRoute.album(album)) {
                IOSMusicListRow(url: album.artwork.poster, title: album.title, subtitle: album.artistName)
            }
            .contextMenu { IOSMusicAlbumMenu(album: album) }
        case .artist(let artist):
            NavigationLink(value: IOSMusicRoute.artist(artist)) {
                HStack(spacing: 12) {
                    IOSMusicArt(url: artist.artwork.poster, pixels: 180, symbol: "music.microphone")
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())
                    Text(artist.name).lineLimit(2)
                }
            }
            .contextMenu { IOSMusicArtistMenu(artist: artist) }
        }
    }

    private func appeared(_ index: Int) {
        letter.visible.insert(index)
        model.loadMoreIfNeeded(displaying: index)
    }

    // MARK: - A to Z

    private func jump(to offset: Int, proxy: ScrollViewProxy) {
        pendingJump = offset
        if offset < model.entries.count {
            scrollToPendingJump(proxy)
        } else {
            Task { await model.loadThrough(offset) }
        }
    }

    /// Runs after the rows a jump loaded are in the list, so the scroll has a row to land on.
    private func scrollToPendingJump(_ proxy: ScrollViewProxy) {
        guard let offset = pendingJump, offset < model.entries.count else { return }
        pendingJump = nil
        proxy.scrollTo(model.entries[offset].ref, anchor: .top)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if destination.offersFilter {
                Menu {
                    Picker("Filter", selection: Binding(get: { model.filter }, set: { model.setFilter($0) })) {
                        Text(destination.allTitle).tag(MusicListFilter.all)
                        if destination.offersFavoritesFilter {
                            Label("Favorites", systemImage: "star").tag(MusicListFilter.favorites)
                        }
                        Label("Downloaded", systemImage: "arrow.down.circle").tag(MusicListFilter.downloads)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease")
                }
                .tint(model.filter == .all ? nil : .pink)
            }
            if destination.offersLayout || !destination.appleSorts.isEmpty {
                Menu {
                    if destination.offersLayout {
                        Picker("Layout", selection: $layout) {
                            Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                            Label("List", systemImage: "list.bullet").tag("list")
                        }
                        .pickerStyle(.inline)
                    }
                    Section("Sort By") {
                        ForEach(destination.appleSorts, id: \.sort) { option in
                            sortItem(option.title, sort: option.sort)
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
    }

    /// The selected sort carries its direction as a subtitle; choosing it again flips it.
    private func sortItem(_ title: String, sort: MusicSort) -> some View {
        let selected = model.sort == sort
        return Toggle(isOn: Binding(get: { selected }, set: { _ in
            model.setSort(sort, reversed: selected ? !model.isReversed : false)
        })) {
            Text(title)
            if selected { Text(sort.directionTitle(reversed: model.isReversed)) }
        }
    }
}

/// A list row with square art: an album or a playlist.
struct IOSMusicListRow: View {
    let url: URL?
    let title: String
    var subtitle: String?
    var symbol = "music.note"

    var body: some View {
        HStack(spacing: 12) {
            IOSMusicArt(url: url, pixels: 180, symbol: symbol)
                .frame(width: 56, height: 56)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

/// A playlist row or tile's long press.
struct IOSMusicPlaylistMenu: View {
    let playlist: MusicPlaylist

    var body: some View {
        let tracks: MusicActions.TrackSource = { [playlist] in try await MusicActions.playlistTracks(playlist) }
        ControlGroup {
            IOSMusicDownloadAction(source: tracks, playlist: playlist)
        }
        Button("Play", systemImage: "play.fill") { MusicActions.play(tracks) }
        Button("Shuffle", systemImage: "shuffle") {
            MusicActions.play(playlist: playlist, loaded: [], total: nil, hasMorePages: true, shuffled: true)
        }
        Divider()
        IOSMusicQueueActions(tracks: tracks, providerID: playlist.ref.providerID)
    }
}

extension MusicLibraryDestination {
    var isAlbums: Bool {
        switch self {
        case .albums, .recentlyAdded, .genre: true
        case .artists, .songs, .playlists: false
        }
    }

    /// Albums and playlists switch between a grid and a list.
    var offersLayout: Bool { self == .albums || self == .playlists }

    /// The layout key is per list, not per genre.
    var layoutKey: String {
        switch self {
        case .playlists: "playlists"
        case .artists: "artists"
        case .songs: "songs"
        case .albums, .recentlyAdded, .genre: "albums"
        }
    }

    /// Apple Music's sorts for this list. Artists has none.
    var appleSorts: [(title: String, sort: MusicSort)] {
        switch self {
        case .recentlyAdded, .artists: []
        case .playlists: [(String(localized: "Title"), .title), (String(localized: "Date Added"), .recentlyAdded)]
        case .albums, .genre: [(String(localized: "Title"), .title), (String(localized: "Date Added"), .recentlyAdded),
                               (String(localized: "Artist"), .artist), (String(localized: "Year"), .year)]
        case .songs: [(String(localized: "Title"), .title), (String(localized: "Date Added"), .recentlyAdded),
                      (String(localized: "Artist"), .artist)]
        }
    }
}

extension MusicSort {
    /// The selected sort's subtitle in a sort menu.
    func directionTitle(reversed: Bool) -> String {
        switch self {
        case .recentlyAdded, .year, .albumRecentlyAdded, .artistRecentlyAdded:
            reversed ? String(localized: "Oldest First") : String(localized: "Newest First")
        case .mostPlayed:
            reversed ? String(localized: "Least Played First") : String(localized: "Most Played First")
        case .title, .artist, .album, .random:
            reversed ? String(localized: "Z-A") : String(localized: "A-Z")
        }
    }
}
