// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The Music tab's one page: Apple Music's Library rows, then rows to play from: what was played last, the
/// server's mixes and stations, playlists, most played, recently added.
/// The rows stay usable while the shelves load. Edit works in place, as Apple's does.
struct IOSMusicLibraryPage: View {
    let library: MediaLibrary
    /// Only a tab root shows the avatar; a page pushed from the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    @StateObject private var home: MusicHomeModel
    @AppStorage("iosMusicMostPlayedPeriod") private var period = MusicPeriod.last30Days
    /// Every row while editing, the hidden ones where they were left; nil otherwise.
    @State private var editing: [MusicShortcut]?
    /// The edit List's edit mode, switched on a frame after the List replaces the rows, so the checks slide in.
    @State private var editActive = false
    @ScaledMetric(relativeTo: .title3) private var rowHeight: CGFloat = 48
    @AppStorage("iosMusicShortcuts") private var shortcuts = MusicShortcut.allCases.map(\.rawValue).joined(separator: ",")

    /// The rows under the shortcuts, in the user's order; a hidden one is left out.
    @AppStorage("iosMusicRows") private var savedRows = MusicRow.allCases.map(\.rawValue).joined(separator: ",")
    /// Every row while editing, as `editing` is for the shortcuts.
    @State private var editingRows: [MusicRow] = []

    private var visibleRows: [MusicRow] { savedRows.split(separator: ",").compactMap { MusicRow(rawValue: String($0)) } }

    private var visible: [MusicShortcut] {
        shortcuts.split(separator: ",").compactMap { MusicShortcut(rawValue: String($0)) }
    }

    init(library: MediaLibrary, showsAccount: Bool = false) {
        self.library = library
        self.showsAccount = showsAccount
        _home = StateObject(wrappedValue: MusicHomeModel(library: library))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if editing == nil { rows } else { editList }
                if editActive { rowsEditList } else { shelves }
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
                        editingRows = (visibleRows + MusicRow.allCases.filter { !visibleRows.contains($0) }).filter(isAvailable)
                        DispatchQueue.main.async { if editing != nil { withAnimation { editActive = true } } }
                    } else {
                        withAnimation { editActive = false } completion: { editing = nil }
                    }
                }
                .fontWeight(editActive ? .semibold : .regular)
            }
            if showsAccount { IOSAccountToolbarItem() }
        }
        .refreshable { await home.load(period: period) }
        .task(id: MusicProviderRegistry.shared.generation) { await home.load(period: period) }
        .onChange(of: period) { Task { await home.loadMostPlayed(period) } }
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

    /// The rows below, with the same checks and grips.
    private var rowsEditList: some View {
        List {
            Section {
                ForEach(editingRows, id: \.self) { item in
                    IOSEditableRow(isOn: visibleRows.contains(item), toggle: { toggle(item) }) {
                        IOSMusicShortcutLabel(title: item.title, symbol: item.symbol)
                    }
                    .frame(height: rowHeight)
                }
                .onMove { from, to in
                    editingRows.move(fromOffsets: from, toOffset: to)
                    saveRows(Set(visibleRows))
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .listStyle(.plain)
        .scrollDisabled(true)
        .tint(.pink)
        .environment(\.defaultMinListRowHeight, rowHeight)
        .environment(\.editMode, .constant(.active))
        .frame(height: rowHeight * CGFloat(editingRows.count))
        .padding(.top, 26)
    }

    private func toggle(_ item: MusicRow) {
        var shown = Set(visibleRows)
        if shown.remove(item) == nil { shown.insert(item) }
        saveRows(shown)
    }

    /// A row this server has none of is not listed, and keeps its place for a server that does.
    private func saveRows(_ shown: Set<MusicRow>) {
        let order = editingRows + visibleRows.filter { !isAvailable($0) }
        savedRows = order.filter(shown.contains).map(\.rawValue).joined(separator: ",")
    }

    private func isAvailable(_ item: MusicRow) -> Bool {
        switch item {
        case .mixes, .stations, .suggestions: home.offersPeriods  // Plex alone makes these, and keeps a history
        case .recentlyPlayed, .playlists, .mostPlayed, .recentlyAdded: true
        }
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

    @ViewBuilder
    private var shelves: some View {
        if home.isEmpty {
            IOSMusicStatus(isLoading: !home.hasLoaded, failed: home.hasLoaded && home.hasFailed, isEmpty: true) {
                Task { await home.load(period: period) }
            }
            .frame(maxWidth: .infinity, minHeight: 240)
        } else {
            ForEach(visibleRows, id: \.self) { content(of: $0) }
        }
    }

    @ViewBuilder
    private func content(of item: MusicRow) -> some View {
        switch item {
        case .recentlyPlayed: albumShelf("Recently Played", scope: "musicPlayed", home.recentlyPlayed)
        case .mixes: entryShelves(.mixes)
        case .playlists:
            if !home.playlists.isEmpty {
                row(Text("Recent Playlists"), scope: "musicPlaylists", home.playlists,
                    all: .destination(library, .playlists)) { playlistTile($0) }
            }
        case .stations:
            ForEach(home.shelves(.stations)) { shelf in
                row(Text(verbatim: shelf.title), scope: shelf.id, shelf.items) { entry in
                    if case .playlist(let station) = entry { IOSMusicStationTile(station: station) }
                }
            }
        case .mostPlayed: mostPlayed
        case .recentlyAdded:
            albumShelf("Recently Added", scope: "musicRecent", home.recentlyAdded, all: .destination(library, .recentlyAdded))
        case .suggestions: entryShelves(.suggestion)
        }
    }

    private func entryShelves(_ kind: MusicShelf.Kind) -> some View {
        ForEach(home.shelves(kind)) { shelf in
            row(Text(verbatim: shelf.title), scope: shelf.id, shelf.items) { entryTile($0) }
        }
    }

    /// Stays up with no albums while a period can be chosen, or an empty month would take the menu with it.
    @ViewBuilder
    private var mostPlayed: some View {
        if home.offersPeriods || !home.mostPlayed.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    header(Text("Most Played"))
                    Spacer()
                    if home.offersPeriods { periodMenu }
                }
                .padding(.horizontal, 20)
                if home.mostPlayed.isEmpty {
                    Text("Nothing played in this time.").foregroundStyle(.secondary).padding(.horizontal, 20)
                } else {
                    tiles(home.mostPlayed) { IOSAlbumLink(album: $0, subtitle: $0.artistName) }
                }
            }
            .padding(.top, 26)
            .environment(\.plexZoomScope, "musicMostPlayed")
        }
    }

    private var periodMenu: some View {
        Menu {
            Picker("Most Played", selection: $period) {
                ForEach(MusicPeriod.spans, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Month", selection: $period) {
                ForEach(MusicPeriod.months(), id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(period.title)
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
            }
            .font(.subheadline)
        }
        .tint(.pink)
    }

    private func header(_ title: Text) -> some View {
        title.font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func albumShelf(_ title: LocalizedStringKey, scope: String, _ albums: [MusicAlbum], all: IOSMusicRoute? = nil) -> some View {
        if !albums.isEmpty {
            row(Text(title), scope: scope, albums, all: all) { IOSAlbumLink(album: $0, subtitle: $0.artistName) }
        }
    }

    /// A header over a row of tiles. With `all`, the header opens the whole list, as Apple Music's do.
    private func row<Item: Identifiable, Tile: View>(_ title: Text, scope: String, _ items: [Item], all: IOSMusicRoute? = nil,
                                                    @ViewBuilder tile: @escaping (Item) -> Tile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let all {
                    NavigationLink(value: all) {
                        HStack(spacing: 6) {
                            header(title)
                            Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    header(title)
                }
            }
            .padding(.horizontal, 20)
            tiles(items, tile: tile)
        }
        .padding(.top, 26)
        .environment(\.plexZoomScope, scope)
    }

    /// 162 pt tiles in a row that rests on a tile edge.
    private func tiles<Item: Identifiable, Tile: View>(_ items: [Item], @ViewBuilder tile: @escaping (Item) -> Tile) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { tile($0).frame(width: 162) }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    @ViewBuilder
    private func entryTile(_ entry: MusicLibraryEntry) -> some View {
        switch entry {
        case .album(let album): IOSAlbumLink(album: album, subtitle: album.artistName)
        case .artist(let artist):
            NavigationLink(value: IOSMusicRoute.artist(artist)) {
                IOSMusicTile(url: artist.artwork.poster, title: artist.name, isArtist: true)
            }
            .buttonStyle(.plain)
            .contextMenu { IOSMusicArtistMenu(artist: artist) }
        case .playlist(let playlist): playlistTile(playlist)
        case .track: EmptyView()
        }
    }

    private func playlistTile(_ playlist: MusicPlaylist) -> some View {
        NavigationLink(value: IOSMusicRoute.playlist(playlist)) {
            IOSMusicTile(url: playlist.artworkURL, title: playlist.title)
        }
        .buttonStyle(.plain)
        .contextMenu {
            let tracks: MusicActions.TrackSource = { try await MusicActions.playlistTracks(playlist) }
            Button("Play", systemImage: "play.fill") { MusicActions.play(tracks) }
            Button("Shuffle", systemImage: "shuffle") { MusicActions.play(tracks, shuffled: true) }
            Divider()
            IOSMusicQueueActions(tracks: tracks, providerID: playlist.ref.providerID)
        }
    }
}

/// A radio station. It has no cover and no page: a tap starts it.
private struct IOSMusicStationTile: View {
    let station: MusicPlaylist

    var body: some View {
        Button { MusicActions.play({ try await MusicActions.playlistTracks(station) }) } label: {
            VStack(alignment: .leading) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.title2)
                Spacer(minLength: 12)
                Text(station.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 104)
            .background(.pink.gradient, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Plays the station")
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

/// The page's rows below the shortcuts, in their first order. Raw values are saved.
private enum MusicRow: String, CaseIterable {
    case recentlyPlayed, mixes, playlists, stations, mostPlayed, recentlyAdded, suggestions

    var title: String {
        switch self {
        case .recentlyPlayed: String(localized: "Recently Played")
        case .mixes: String(localized: "Mixes For You")
        case .playlists: String(localized: "Recent Playlists")
        case .stations: String(localized: "Stations")
        case .mostPlayed: String(localized: "Most Played")
        case .recentlyAdded: String(localized: "Recently Added")
        case .suggestions: String(localized: "Suggestions")
        }
    }

    var symbol: String {
        switch self {
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .mixes: "sparkles"
        case .playlists: "music.note.list"
        case .stations: "dot.radiowaves.left.and.right"
        case .mostPlayed: "chart.bar"
        case .recentlyAdded: "clock"
        case .suggestions: "lightbulb"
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
