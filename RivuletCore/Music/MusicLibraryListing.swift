// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MusicLibraryListing.swift
//  Rivulet
//
//  The Music library's paged list for one destination, on every app. Sorting and
//  filtering are the server's, so they hold across every page. The tvOS browse pane
//  and the SwiftUI pages (through `MusicListingModel`) share it.
//

import Foundation

/// What the Music sidebar or list can show.
nonisolated enum MusicLibraryDestination: Hashable, Sendable {
    case recentlyAdded, playlists, artists, albums, songs
    case genre(MusicGenre)

    static let categories: [MusicLibraryDestination] = [.recentlyAdded, .playlists, .artists, .albums, .songs]

    var title: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently Added")
        case .playlists: String(localized: "Playlists")
        case .artists: String(localized: "Artists")
        case .albums: String(localized: "Albums")
        case .songs: String(localized: "Songs")
        case .genre(let genre): genre.title
        }
    }

    /// An SF Symbol name; genre rows carry no glyph.
    var symbol: String? {
        switch self {
        case .recentlyAdded: "clock"
        case .playlists: "music.note.list"
        case .artists: "music.microphone"
        case .albums: "square.stack"
        case .songs: "music.note"
        case .genre: nil
        }
    }

    /// The sorts a list of this destination offers. Recently Added has none.
    var sortOptions: [(title: String, sort: MusicSort)] {
        switch self {
        case .recentlyAdded: []
        case .playlists: [(String(localized: "Title"), .title), (String(localized: "Recently Added"), .recentlyAdded)]
        case .artists: [(String(localized: "Name"), .title), (String(localized: "Recently Added"), .recentlyAdded)]
        case .albums, .genre: [(String(localized: "Title"), .title), (String(localized: "Artist"), .artist),
                               (String(localized: "Year"), .year), (String(localized: "Recently Added"), .recentlyAdded)]
        case .songs: [(String(localized: "Title"), .title), (String(localized: "Artist"), .artist),
                      (String(localized: "Album"), .album), (String(localized: "Recently Added"), .recentlyAdded)]
        }
    }

    /// Favorites narrows albums, artists and songs. Plex cannot rate a playlist, so a playlist list has no filter.
    var offersFavoritesFilter: Bool {
        switch self {
        case .artists, .albums, .songs: true
        case .recentlyAdded, .playlists, .genre: false
        }
    }

    /// The Filter menu: everything, favorites where they apply, downloads.
    var offersFilter: Bool {
        switch self {
        case .artists, .albums, .songs, .playlists: true
        case .recentlyAdded, .genre: false
        }
    }

    /// The Filter menu's first row.
    var allTitle: String {
        switch self {
        case .playlists: String(localized: "All Playlists")
        case .artists: String(localized: "All Artists")
        case .songs: String(localized: "All Songs")
        case .albums, .recentlyAdded, .genre: String(localized: "All Albums")
        }
    }

    /// Play and Shuffle over the whole list.
    var offersPlay: Bool {
        switch self {
        case .recentlyAdded, .playlists: false
        case .artists, .albums, .songs, .genre: true
        }
    }
}

/// A list's Filter menu: everything, favorites, or what is on this device.
nonisolated enum MusicListFilter: Hashable, Sendable {
    case all, favorites, downloads
}

/// One row of a Music list.
nonisolated enum MusicLibraryEntry: Identifiable, Sendable {
    case album(MusicAlbum)
    case artist(MusicArtist)
    case playlist(MusicPlaylist)
    case track(MusicTrack)

    var id: MediaItemRef { ref }

    var ref: MediaItemRef {
        switch self {
        case .album(let album): album.ref
        case .artist(let artist): artist.ref
        case .playlist(let playlist): playlist.ref
        case .track(let track): track.ref
        }
    }

    var title: String {
        switch self {
        case .album(let album): album.title
        case .artist(let artist): artist.name
        case .playlist(let playlist): playlist.title
        case .track(let track): track.title
        }
    }
}

@MainActor
final class MusicLibraryListing {
    enum Change {
        /// The entries were emptied; a first page follows, or `.failed`.
        case reset
        case loaded(Loaded)
        /// The first page failed with nothing on screen.
        case failed
    }

    /// A page arrived and `entries` now holds it.
    struct Loaded {
        let isFirstPage: Bool
        /// A refresh: the whole list was swapped for a fresh read.
        let replaced: Bool
        /// After a refresh: the entry `focusedRef` named is no longer listed. Nil when none was named.
        let focusedLost: Bool?
        /// After a refresh: the list got shorter.
        let shrank: Bool
    }

    static let pageSize = 200

    let libraryKey: String
    let libraryTitle: String
    /// Nil is the signed-in Plex server, whose id can change mid-session.
    let providerID: String?

    private(set) var destination: MusicLibraryDestination = .recentlyAdded
    private(set) var entries: [MusicLibraryEntry] = []
    /// The server's count; nil while the first page loads.
    private(set) var total: Int?
    private(set) var hasFailed = false
    var onChange: ((Change) -> Void)?
    /// The A to Z index arrived or went away.
    var onIndexChange: (() -> Void)?
    /// Offsets per first letter, for a title-sorted Artists, Albums or Songs list with no filter.
    private(set) var letterIndex: LibraryAlphabetIndex?
    /// The entry the UI has focus on, so a refresh can tell whether the account's new list lost it.
    var focusedRef: () -> MediaItemRef? = { nil }
    /// How long a reload waits before asking the server, so a sweep down a sidebar fetches only where it stops.
    var settle: Duration = .zero

    private var seen = Set<MediaItemRef>()
    private var nextPage: Page?
    private(set) var isLoadingPage = false
    /// Bumped on every swap, so a page that returns late is dropped.
    private var generation = 0
    private var loadTask: Task<Void, Never>?
    /// Kept per category for the session. Every genre sorts as Albums.
    private var sorts: [MusicLibraryDestination: MusicSort] = [:]
    private var filters: [MusicLibraryDestination: MusicListFilter] = [:]
    private var reversedSorts = Set<MusicLibraryDestination>()
    /// The search field's text; nil lists everything.
    private(set) var query: String?

    init(libraryKey: String, libraryTitle: String, providerID: String? = nil) {
        self.libraryKey = libraryKey
        self.libraryTitle = libraryTitle
        self.providerID = providerID
    }

    /// The provider and this library as it knows it; nil until the registry has one.
    var source: (provider: any MusicProvider, library: MediaLibrary)? {
        let registry = MusicProviderRegistry.shared
        let provider = if let providerID { registry.provider(for: providerID) } else { registry.primaryProvider }
        guard let provider else { return nil }
        return (provider, MediaLibrary(id: libraryKey, providerID: provider.id, title: libraryTitle, kind: .music))
    }

    // MARK: - Sort and filter

    var sort: MusicSort {
        if destination == .recentlyAdded { return .recentlyAdded }
        return sorts[sortKey] ?? .title
    }

    private var sortKey: MusicLibraryDestination {
        if case .genre = destination { return .albums }
        return destination
    }

    var listFilter: MusicListFilter { filters[destination] ?? .all }
    var isFavoritesOnly: Bool { listFilter == .favorites }
    /// The sort runs against its natural direction (Z to A, oldest first).
    var isReversed: Bool { reversedSorts.contains(sortKey) }

    private var filter: MusicFilter {
        var filter = MusicFilter(favoritesOnly: isFavoritesOnly, reversed: isReversed)
        if case .genre(let genre) = destination { filter.genreID = genre.id }
        filter.query = query
        return filter
    }

    /// Starts the list over narrowed to titles matching `text`; blank lists everything.
    func setQuery(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = trimmed.isEmpty ? nil : trimmed
        guard query != self.query else { return }
        self.query = query
        reload()
    }

    /// Starts the list over in `sort`.
    func setSort(_ sort: MusicSort, reversed: Bool = false) {
        sorts[sortKey] = sort
        if reversed { reversedSorts.insert(sortKey) } else { reversedSorts.remove(sortKey) }
        reload()
    }

    func setFilter(_ filter: MusicListFilter) {
        filters[destination] = filter
        reload()
    }

    func setFavoritesOnly(_ on: Bool) { setFilter(on ? .favorites : .all) }

    /// The header's count line, e.g. "42 albums"; nil while the first page loads.
    var countText: String? {
        guard let total else { return nil }
        return switch destination {
        case .playlists: String(localized: "\(total) playlists")
        case .artists: String(localized: "\(total) artists")
        case .songs: String(localized: "\(total) songs")
        case .recentlyAdded, .albums, .genre: String(localized: "\(total) albums")
        }
    }

    // MARK: - Loading

    /// Swaps the list to `destination`. Nothing is cached per destination, so a swap, a sort and a filter all start over.
    func show(_ destination: MusicLibraryDestination, filter: MusicListFilter? = nil) {
        self.destination = destination
        if let filter { filters[destination] = filter }
        reload()
    }

    func reload() {
        generation += 1
        loadTask?.cancel()
        entries = []
        seen = []
        total = nil
        nextPage = nil
        isLoadingPage = false
        hasFailed = false
        if letterIndex != nil {
            letterIndex = nil
            onIndexChange?()
        }
        onChange?(.reset)

        let generation = generation, settle = settle
        loadTask = Task { [weak self] in
            if settle > .zero {
                try? await Task.sleep(for: settle)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            async let index: Void = loadLetterIndex(generation: generation)
            await loadPage(Page(offset: 0, limit: Self.pageSize), generation: generation)
            await index
        }
    }

    /// The server's counts per letter match only its own title order with nothing filtered out.
    private func loadLetterIndex(generation: Int) async {
        guard sort == .title, listFilter == .all, query == nil, let source else { return }
        let kind: MusicKind
        switch destination {
        case .artists: kind = .artist
        case .albums: kind = .album
        case .songs: kind = .track
        case .recentlyAdded, .playlists, .genre: return
        }
        let reversed = isReversed
        guard let counts = try? await source.provider.letterCounts(in: source.library, kind: kind),
              !counts.isEmpty, generation == self.generation else { return }
        letterIndex = LibraryAlphabetIndex(characters: counts, descending: reversed)
        onIndexChange?()
    }

    /// Loads every row before `offset` and a page past it, so a jump to a letter lands on a loaded row.
    // ponytail: one request for the whole gap; a sparse list if a far jump in a huge Songs list is too slow.
    func loadThrough(_ offset: Int) async {
        guard offset >= entries.count, let next = nextPage else { return }
        loadTask?.cancel()
        let page = Page(offset: next.offset, limit: offset - next.offset + Self.pageSize)
        let generation = generation
        let task = Task { [weak self] in
            guard let self else { return }
            await loadPage(page, generation: generation)
        }
        loadTask = task
        await task.value
    }

    /// An account change: the same list refetched under the user, so scroll and focus stay put.
    func refresh() {
        // Past a thousand rows one request for them all is megabytes: start over instead.
        guard source != nil, !entries.isEmpty, entries.count <= 1000 else { return reload() }
        generation += 1
        loadTask?.cancel()
        // Set here, not in the task: a row appearing meanwhile must not start a page of the old list.
        isLoadingPage = true
        let generation = generation, count = entries.count
        loadTask = Task { [weak self] in
            await self?.loadPage(Page(offset: 0, limit: max(Self.pageSize, count)), generation: generation,
                                 replacing: true)
        }
    }

    /// Call as row `index` appears: loads the next page once it is within 12 of the end.
    /// Keyed on display, not focus: after a fast scroll the focus engine stops issuing moves.
    func loadMoreIfNeeded(displaying index: Int) {
        guard index >= entries.count - 12, !isLoadingPage, let page = nextPage else { return }
        isLoadingPage = true
        let generation = generation
        loadTask = Task { [weak self] in await self?.loadPage(page, generation: generation) }
    }

    private func loadPage(_ page: Page, generation: Int, replacing: Bool = false, attempt: Int = 0) async {
        guard generation == self.generation else { return }
        isLoadingPage = true
        let result = try? await fetch(page)
        guard generation == self.generation, !Task.isCancelled else { return }
        isLoadingPage = false
        guard let result else {
            // A failed refresh starts over: the old account's list must not stay up.
            if replacing {
                reload()
            } else if entries.isEmpty {
                hasFailed = true
                onChange?(.failed)
            } else if attempt < 3 {
                // The last rows may all be on screen already, so none would ask again.
                isLoadingPage = true
                try? await Task.sleep(for: .seconds(3))
                await loadPage(page, generation: generation, attempt: attempt + 1)
            }
            // After that `nextPage` is kept, so the next row to appear asks.
            return
        }
        let focused = replacing ? focusedRef() : nil
        let oldCount = entries.count
        if replacing { (entries, seen) = ([], []) }
        total = result.total
        // A refresh asks for every loaded row at once; the pages after it are the usual size.
        nextPage = result.next.map { Page(offset: $0.offset, limit: Self.pageSize) }
        // The same item twice would crash a diffable data source.
        entries += result.entries.filter { seen.insert($0.ref).inserted }
        onChange?(.loaded(Loaded(isFirstPage: page.offset == 0, replaced: replacing,
                                 focusedLost: focused.map { !seen.contains($0) },
                                 shrank: replacing && entries.count < oldCount)))
    }

    private func fetch(_ page: Page) async throws -> (entries: [MusicLibraryEntry], total: Int, next: Page?) {
        if listFilter == .downloads {
            let entries = downloadedEntries().filter(matchesQuery)
            return (entries, entries.count, nil)
        }
        guard let source else { throw MediaProviderError.unreachable }
        let (provider, library) = source
        switch destination {
        case .playlists:
            var playlists = try await provider.playlists(in: library, sort: sort)
            if isReversed { playlists.reverse() }
            let entries = playlists.map(MusicLibraryEntry.playlist).filter(matchesQuery)
            return (entries, entries.count, nil)
        case .artists:
            let result = try await provider.artists(in: library, sort: sort, filter: filter, page: page)
            return (result.items.map(MusicLibraryEntry.artist), result.total, result.nextPage)
        case .songs:
            let result = try await provider.tracks(in: library, sort: sort, filter: filter, page: page)
            return (result.items.map(MusicLibraryEntry.track), result.total, result.nextPage)
        case .recentlyAdded, .albums, .genre:
            let result = try await provider.albums(in: library, sort: sort, filter: filter, page: page)
            return (result.items.map(MusicLibraryEntry.album), result.total, result.nextPage)
        }
    }

    /// Lists read whole (playlists, downloads) search on the device.
    private func matchesQuery(_ entry: MusicLibraryEntry) -> Bool {
        query.map { entry.title.localizedStandardContains($0) } ?? true
    }

    /// This server's downloads, read on the device so the list works offline.
    // ponytail: listed by title only (Z to A when reversed); other sorts when someone asks.
    private func downloadedEntries() -> [MusicLibraryEntry] {
        let music = MusicHost.downloadedMusic()
        let server = providerID ?? MusicProviderRegistry.shared.primaryProvider?.id
        func here(_ ref: MediaItemRef) -> Bool { server == nil || ref.providerID == server }
        let entries: [MusicLibraryEntry] = switch destination {
        case .playlists: music.playlists.filter { here($0.ref) }.map(MusicLibraryEntry.playlist)
        case .artists: music.artists.filter { here($0.ref) }.map(MusicLibraryEntry.artist)
        case .songs: music.tracks.filter { here($0.ref) }.map(MusicLibraryEntry.track)
        case .recentlyAdded, .albums, .genre: music.albums.filter { here($0.ref) }.map(MusicLibraryEntry.album)
        }
        return isReversed ? entries.reversed() : entries
    }

    /// The downloaded tracks under the listed rows, in list order.
    private func downloadedTracks() -> [MusicTrack] {
        let tracks = MusicHost.downloadedMusic().tracks
        return entries.flatMap { entry -> [MusicTrack] in
            switch entry {
            case .track(let track): [track]
            case .album(let album): tracks.filter { $0.albumRef == album.ref }.sorted(by: Self.albumOrder)
            case .artist(let artist): tracks.filter { $0.artistRef == artist.ref }.sorted(by: Self.albumOrder)
            case .playlist: []
            }
        }
    }

    private static func albumOrder(_ a: MusicTrack, _ b: MusicTrack) -> Bool {
        (a.albumTitle ?? "", a.discNumber ?? 1, a.trackNumber ?? 0) < (b.albumTitle ?? "", b.discNumber ?? 1, b.trackNumber ?? 0)
    }

    // MARK: - Play

    // ponytail: one request of at most 2000 tracks feeds the queue, so Play on a larger
    // library plays its first 2000 in the shown order. Page the queue itself if that matters.
    private func tracks(sort: MusicSort, from offset: Int = 0) -> MusicActions.TrackSource {
        var filter = filter
        // Favorites narrows albums and artists by their own rating; only Songs filters tracks by it.
        // A search names album or artist titles, which a track query can't match.
        if destination != .songs { filter.favoritesOnly = false; filter.query = nil }
        return { [source] in
            guard let source else { throw MediaProviderError.unreachable }
            return try await source.provider.tracks(in: source.library, sort: sort, filter: filter,
                                                    page: Page(offset: offset, limit: MusicActions.playlistCap)).items
        }
    }

    /// A row tap in Songs: the queue is the server's list from this row on, not the pages scrolled into view.
    func playSong(at index: Int) {
        if listFilter == .downloads { return MusicActions.play(tracks: downloadedTracks(), startingAt: index) }
        MusicActions.play(tracks(sort: sort, from: index))
    }

    /// Header Play follows the order on screen; Shuffle asks the server for a random draw.
    func playAll(shuffled: Bool) {
        if listFilter == .downloads { return MusicActions.play(tracks: downloadedTracks(), shuffled: shuffled) }
        // Favorite or searched albums and artists: a track query cannot say that, so play what is listed.
        if destination != .songs, isFavoritesOnly || query != nil {
            let listed = entries, source = source
            return MusicActions.play({
                var tracks: [MusicTrack] = []
                for entry in listed where tracks.count < MusicActions.playlistCap {
                    switch entry {
                    case .album(let album): tracks += try await source?.provider.tracks(for: album.ref) ?? []
                    case .artist(let artist): tracks += try await source?.provider.allTracks(for: artist.ref) ?? []
                    case .playlist, .track: break
                    }
                }
                return tracks
            }, shuffled: shuffled)
        }
        // The same order for tracks: albums by title means tracks by album, artists by name by artist,
        // and a list by date added plays each album whole, not track by track date.
        let trackSort: MusicSort = switch (destination, sort) {
        case (.songs, _): sort
        case (.artists, .title): .artist
        case (.artists, .recentlyAdded): .artistRecentlyAdded
        case (_, .title): .album
        case (_, .recentlyAdded): .albumRecentlyAdded
        default: sort
        }
        MusicActions.play(tracks(sort: shuffled ? .random : trackSort), shuffled: shuffled)
    }
}
