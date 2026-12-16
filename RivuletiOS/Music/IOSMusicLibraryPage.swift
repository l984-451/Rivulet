// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// The Music tab's one page: Apple Music's Library rows, then Home's shelves and Recently Added.
/// The rows stay usable while the shelves load. Edit works in place, as Apple's does.
struct IOSMusicLibraryPage: View {
    let library: MediaLibrary
    /// Only a tab root shows the avatar; a page pushed from the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    @StateObject private var recent: MusicListingModel
    @State private var played: [MusicItem] = []
    @State private var mostPlayed: [MusicAlbum] = []
    /// Every row while editing, the hidden ones where they were left; nil otherwise.
    @State private var editing: [MusicShortcut]?
    /// The edit List's edit mode, switched on a frame after the List replaces the rows, so the checks slide in.
    @State private var editActive = false
    @ScaledMetric(relativeTo: .title3) private var rowHeight: CGFloat = 48
    @AppStorage("iosMusicShortcuts") private var shortcuts = MusicShortcut.allCases.map(\.rawValue).joined(separator: ",")

    private var visible: [MusicShortcut] {
        shortcuts.split(separator: ",").compactMap { MusicShortcut(rawValue: String($0)) }
    }

    init(library: MediaLibrary, showsAccount: Bool = false) {
        self.library = library
        self.showsAccount = showsAccount
        _recent = StateObject(wrappedValue: MusicListingModel(
            listing: MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID),
            destination: .recentlyAdded))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if editing == nil { rows } else { editList }
                if !editActive {
                    if !played.isEmpty {
                        shelf("Recently Played", scope: "musicPlayed", played) { tile($0) }
                    }
                    if !mostPlayed.isEmpty {
                        shelf("Most Played", scope: "musicMostPlayed", mostPlayed) { IOSAlbumLink(album: $0, subtitle: $0.artistName) }
                    }
                    recentlyAdded
                }
            }
            .padding(.bottom, 20)
        }
        .navigationBarTitleDisplayMode(.large)
        .navigationTitle(browse.labels.title(library.title, providerID: library.providerID))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editActive ? "Done" : "Edit") {
                    if editing == nil {
                        editing = visible + MusicShortcut.allCases.filter { !visible.contains($0) }
                        DispatchQueue.main.async { if editing != nil { withAnimation { editActive = true } } }
                    } else {
                        withAnimation { editActive = false } completion: { editing = nil }
                    }
                }
                .fontWeight(editActive ? .semibold : .regular)
            }
            if showsAccount { IOSAccountToolbarItem() }
        }
        .refreshable {
            recent.refresh()
            await loadShelves()
        }
        .onChange(of: MusicProviderRegistry.shared.generation) { recent.refresh() }
        .task(id: MusicProviderRegistry.shared.generation) { await loadShelves() }
    }

    /// The Library rows. A List here would collapse the large title on a push, so it stands in only while editing.
    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(visible, id: \.self) { item in
                NavigationLink(value: item.route(in: library)) {
                    HStack {
                        IOSMusicShortcutLabel(title: item.title, symbol: item.symbol)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .frame(height: rowHeight)
                    .contentShape(.rect)
                    .overlay(alignment: .bottom) { Color(uiColor: .separator).frame(height: 1 / 3).padding(.leading, 42) }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }

    /// The rows as a List sized to fit, for its edit mode's checks and grips. The page stays a
    /// ScrollView, where each album tile keeps its own long-press menu.
    private var editList: some View {
        let items = editActive ? (editing ?? visible) : visible
        return List {
            Section {
                ForEach(items, id: \.self) { item in
                    NavigationLink(value: item.route(in: library)) {
                        IOSEditableRow(isOn: editActive ? visible.contains(item) : nil, toggle: { toggle(item) }) {
                            IOSMusicShortcutLabel(title: item.title, symbol: item.symbol)
                        }
                        .frame(height: rowHeight)
                    }
                    .navigationLinkIndicatorVisibility(editActive ? .hidden : .automatic)
                }
                .onMove(perform: editActive ? { from, to in
                    editing?.move(fromOffsets: from, toOffset: to)
                    save()
                } : nil)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .listStyle(.plain)
        .scrollDisabled(true)
        .tint(.pink)
        .environment(\.defaultMinListRowHeight, rowHeight)
        .environment(\.editMode, .constant(editActive ? .active : .inactive))
        .frame(height: rowHeight * CGFloat(items.count))
    }

    private func toggle(_ item: MusicShortcut) {
        var shown = Set(visible)
        if shown.remove(item) == nil { shown.insert(item) }
        save(shown)
    }

    private func save(_ shown: Set<MusicShortcut>? = nil) {
        guard let editing else { return }
        let shown = shown ?? Set(visible)
        shortcuts = editing.filter(shown.contains).map(\.rawValue).joined(separator: ",")
    }

    private var recentlyAdded: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recently Added").font(.title2.bold()).accessibilityAddTraits(.isHeader)

            if recent.entries.isEmpty {
                IOSMusicStatus(isLoading: recent.isLoading, failed: recent.failed, isEmpty: true) { recent.refresh() }
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                LazyVGrid(columns: IOSMusicTile.columns, spacing: 18) {
                    // Apple's grid keeps going as it scrolls; there is no separate page.
                    ForEach(recent.entries.enumerated(), id: \.element.ref) { index, entry in
                        if case .album(let album) = entry {
                            IOSAlbumLink(album: album, subtitle: album.artistName)
                                .onAppear { recent.loadMoreIfNeeded(displaying: index) }
                        }
                    }
                }
                .environment(\.plexZoomScope, "musicRecent")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
    }

    /// A Home-style shelf: a header over a row of 162 pt tiles that rests on a tile edge.
    private func shelf<Item: Identifiable, Tile: View>(_ title: LocalizedStringKey, scope: String, _ items: [Item],
                                                      @ViewBuilder tile: @escaping (Item) -> Tile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { tile($0).frame(width: 162) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
        .padding(.top, 26)
        .environment(\.plexZoomScope, scope)
    }

    @ViewBuilder
    private func tile(_ item: MusicItem) -> some View {
        switch item {
        case .album(let album):
            IOSAlbumLink(album: album, subtitle: album.artistName)
        case .artist(let artist):
            NavigationLink(value: IOSMusicRoute.artist(artist)) {
                IOSMusicTile(url: artist.artwork.poster, title: artist.name, isArtist: true)
            }
            .buttonStyle(.plain)
            .contextMenu { IOSMusicArtistMenu(artist: artist) }
        case .track(let track):
            Button { MusicActions.play(tracks: [track]) } label: {
                IOSMusicTile(url: track.artwork.poster, title: track.title, subtitle: track.artistName)
            }
            .buttonStyle(.plain)
        }
    }

    /// Recently Played is the server's; Most Played is its most played songs' albums. Either hides when it fails.
    private func loadShelves() async {
        guard let provider = MusicProviderRegistry.shared.provider(for: library.providerID) else { return }
        async let recentItems = provider.recentlyPlayed(limit: 20)
        async let top = provider.tracks(in: library, sort: .mostPlayed, filter: MusicFilter(),
                                        page: Page(offset: 0, limit: 100))
        var seen = Set<MediaItemRef>()
        played = ((try? await recentItems) ?? []).filter { seen.insert($0.ref).inserted }
        mostPlayed = Array(Self.albums(of: (try? await top)?.items ?? []).prefix(20))
    }

    /// The albums of `tracks`, in the order they first appear.
    private static func albums(of tracks: [MusicTrack]) -> [MusicAlbum] {
        var seen = Set<MediaItemRef>()
        return tracks.compactMap { track in
            guard let ref = track.albumRef, seen.insert(ref).inserted else { return nil }
            return MusicAlbum(ref: ref, title: track.albumTitle ?? "", sortTitle: nil, artistRef: track.artistRef,
                              artistName: track.artistName, year: nil, artwork: track.artwork, trackCount: nil,
                              totalDuration: nil, genres: [], userState: .empty)
        }
    }
}

/// A Library row: a glyph, a title, the List's chevron, as Apple Music's Library and Downloaded pages.
struct IOSMusicShortcutRow: View {
    let title: String
    let symbol: String
    let route: IOSMusicRoute

    var body: some View {
        NavigationLink(value: route) { IOSMusicShortcutLabel(title: title, symbol: symbol) }
    }
}

struct IOSMusicShortcutLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 30).foregroundStyle(.primary)
            Text(title)
        }
        .font(.title3)
        .padding(.vertical, 6)
    }
}

/// Downloaded: the library's lists, narrowed to what is on this device.
struct IOSMusicDownloadedView: View {
    let library: MediaLibrary

    var body: some View {
        List {
            Section {
                ForEach([MusicLibraryDestination.playlists, .artists, .albums, .songs], id: \.self) { destination in
                    IOSMusicShortcutRow(title: destination.title, symbol: destination.symbol ?? "music.note",
                                        route: .destination(library, destination, filter: .downloads))
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                }
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .listStyle(.plain)
        .navigationTitle("Downloaded")
        .navigationBarTitleDisplayMode(.large)
    }
}

/// Stable keys keep the user's choice independent of the current language and server.
private enum MusicShortcut: String, CaseIterable {
    case playlists, artists, albums, songs, genres, downloaded

    var destination: MusicLibraryDestination? {
        switch self {
        case .playlists: .playlists
        case .artists: .artists
        case .albums: .albums
        case .songs: .songs
        case .genres, .downloaded: nil
        }
    }

    var title: String {
        switch self {
        case .genres: String(localized: "Genres")
        case .downloaded: String(localized: "Downloaded")
        default: destination?.title ?? ""
        }
    }

    var symbol: String {
        switch self {
        case .genres: "guitars"
        case .downloaded: "arrow.down.circle"
        default: destination?.symbol ?? "music.note"
        }
    }

    func route(in library: MediaLibrary) -> IOSMusicRoute {
        switch self {
        case .genres: .genres(library)
        case .downloaded: .downloaded(library)
        default: destination.map { .destination(library, $0) } ?? .genres(library)
        }
    }
}

/// A library's genres, each opening its albums.
struct IOSMusicGenresView: View {
    let library: MediaLibrary
    @State private var genres: [MusicGenre]?
    @State private var failed = false

    var body: some View {
        List(genres ?? [], id: \.self) { genre in
            NavigationLink(genre.title, value: IOSMusicRoute.destination(library, .genre(genre)))
        }
        .overlay { IOSMusicStatus(isLoading: genres == nil, failed: failed, isEmpty: genres?.isEmpty == true) { Task { await load() } } }
        .navigationTitle("Genres")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        failed = false
        guard let provider = MusicProviderRegistry.shared.provider(for: library.providerID),
              let found = try? await provider.genres(in: library) else {
            failed = true
            return
        }
        genres = found
    }
}

extension View {
    /// The mini player above the tab bar, only while a song is loaded. `isEnabled` needs iOS 26.1; 26.0 uses an inset to keep the same tab hierarchy.
    @ViewBuilder
    func musicMiniPlayer(isEnabled: Bool, namespace: Namespace.ID, open: @escaping () -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled) {
                IOSMiniPlayer(open: open)
                    .matchedTransitionSource(id: "nowPlaying", in: namespace)
            }
        } else {
            safeAreaInset(edge: .bottom) {
                if isEnabled {
                    IOSMiniPlayer(open: open)
                        .frame(height: 54)
                        .glassEffect()
                        .matchedTransitionSource(id: "nowPlaying", in: namespace)
                        .padding(.horizontal, 12)
                }
            }
        }
    }

    /// The root's music plumbing: the libraries the Library list shows, the Now Playing sheet's state, failures.
    func musicHost(showingNowPlaying: Binding<Bool>) -> some View {
        modifier(IOSMusicHost(showingNowPlaying: showingNowPlaying))
    }

    /// Registers the pages a music link pushes.
    func iosMusicDestinations() -> some View {
        navigationDestination(for: IOSMusicRoute.self) { route in
            switch route {
            case .destination(let library, let destination, let filter):
                IOSMusicListView(library: library, destination: destination, filter: filter)
            case .genres(let library): IOSMusicGenresView(library: library)
            case .downloaded(let library): IOSMusicDownloadedView(library: library)
            case .album(let album, let zoom): IOSAlbumPage(album: album).musicZoomDestination(zoom)
            case .artist(let artist): IOSArtistPage(artist: artist)
            case .playlist(let playlist): IOSPlaylistPage(playlist: playlist)
            }
        }
    }
}

private struct IOSMusicHost: ViewModifier {
    @Binding var showingNowPlaying: Bool
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var now = IOSMusicNowState.shared

    func body(content: Content) -> some View {
        content
            // Lyrics are fetched only while Now Playing is up.
            .onChange(of: showingNowPlaying) { _, shown in MusicQueue.shared.showNowPlaying = shown }
            .onChange(of: now.track == nil) { _, none in if none { showingNowPlaying = false } }
            // A film starting needs the screen: the sheet would block its cover.
            .onReceive(NotificationCenter.default.publisher(for: .plexPlaybackStarted)) { _ in showingNowPlaying = false }
            .modifier(IOSMusicAlerts(enabled: !showingNowPlaying))
            .task(id: "\(MusicProviderRegistry.shared.generation)|\(browse.sessionGeneration)|\(browse.hasServers)") {
                if browse.hasServers {
                    await MusicLibraries.shared.reload()
                    await MusicActions.loadPlaylists()
                } else {
                    MusicLibraries.shared.clear()
                }
            }
    }
}

/// Present from whichever surface is frontmost, including the player sheet.
struct IOSMusicAlerts: ViewModifier {
    var enabled = true
    @ObservedObject private var session = IOSMusicSession.shared
    @State private var playlistName = ""

    func body(content: Content) -> some View {
        content
            .alert("Couldn't Play", isPresented: Binding(get: { enabled && session.failure != nil }, set: { if enabled && !$0 { session.failure = nil } }),
                   actions: { Button("OK") {} }, message: { Text(session.failure ?? "") })
            .alert("New Playlist", isPresented: Binding(get: { enabled && session.newPlaylist != nil }, set: { if enabled && !$0 { session.newPlaylist = nil } })) {
                TextField("Name", text: $playlistName)
                Button("Create") {
                    let name = playlistName.trimmingCharacters(in: .whitespaces)
                    if let request = session.newPlaylist, !name.isEmpty {
                        MusicActions.createPlaylist(named: name, seededWith: request.tracks, on: request.providerID)
                    }
                    playlistName = ""
                }
                Button("Cancel", role: .cancel) { playlistName = "" }
            }
    }
}
