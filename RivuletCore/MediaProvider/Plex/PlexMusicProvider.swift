// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlexMusicProvider.swift
//  Rivulet
//
//  Plex implementation of MusicProvider. Wraps PlexNetworkManager + maps
//  responses through PlexMusicMapper.
//

import Foundation

final class PlexMusicProvider: MusicProvider, @unchecked Sendable {
    nonisolated let id: String
    nonisolated let kind: MediaProviderKind = .plex
    nonisolated let displayName: String
    private(set) var connectionState: ConnectionState = .connected

    let serverURL: String
    let authToken: String
    let networkManager: PlexNetworkManager

    init(
        machineIdentifier: String,
        displayName: String,
        serverURL: String,
        authToken: String,
        networkManager: PlexNetworkManager = .shared
    ) {
        self.id = "plex:\(machineIdentifier)"
        self.displayName = displayName
        self.serverURL = serverURL
        self.authToken = authToken
        self.networkManager = networkManager
    }

    // MARK: - Browse

    func musicLibraries() async throws -> [MediaLibrary] {
        try await plexCall {
            let all = try await networkManager.getLibraries(
                serverURL: serverURL, authToken: authToken
            )
            return all
                .filter { $0.type == "artist" }
                .map { PlexMediaMapper.library($0, providerID: id) }
        }
    }

    func artists(
        in library: MediaLibrary,
        sort: MusicSort,
        filter: MusicFilter,
        page: Page
    ) async throws -> PagedResult<MusicArtist> {
        try await sectionItems(in: library, type: 8, sort: sort, filter: filter, page: page) {
            PlexMusicMapper.artist($0, providerID: id, serverURL: serverURL, authToken: authToken)
        }
    }

    func albums(
        in library: MediaLibrary,
        sort: MusicSort,
        filter: MusicFilter,
        page: Page
    ) async throws -> PagedResult<MusicAlbum> {
        try await sectionItems(in: library, type: 9, sort: sort, filter: filter, page: page) {
            PlexMusicMapper.album($0, providerID: id, serverURL: serverURL, authToken: authToken)
        }
    }

    func tracks(
        in library: MediaLibrary,
        sort: MusicSort,
        filter: MusicFilter,
        page: Page
    ) async throws -> PagedResult<MusicTrack> {
        try await sectionItems(in: library, type: 10, sort: sort, filter: filter, page: page) {
            PlexMusicMapper.track($0, providerID: id, serverURL: serverURL, authToken: authToken)
        }
    }

    /// The same endpoint type the lists use (8, 9, 10), so the counts add up to the list's own order.
    func letterCounts(in library: MediaLibrary, kind: MusicKind) async throws -> [PlexFirstCharacter] {
        try await plexCall {
            try await networkManager.getLibraryFirstCharacters(
                serverURL: serverURL, authToken: authToken, sectionId: library.id,
                type: Self.sectionType(kind)
            )
        }
    }

    static func sectionType(_ kind: MusicKind) -> Int {
        switch kind {
        case .artist: 8
        case .album: 9
        case .track: 10
        }
    }

    func genres(in library: MediaLibrary) async throws -> [MusicGenre] {
        try await plexCall {
            try await networkManager.getGenres(
                serverURL: serverURL, authToken: authToken, sectionId: library.id, type: 9
            ).map { MusicGenre(id: $0.key, title: $0.title) }
        }
    }

    func search(_ query: String) async throws -> [MusicItem] {
        try await plexCall {
            let hubs = try await PlexHubSearch.fetch(query, serverURL: serverURL, token: authToken, network: networkManager)
            return PlexHubSearch.parse(hubs, query: query, visibleSections: nil).music.compactMap {
                PlexMusicMapper.item($0, providerID: id, serverURL: serverURL, authToken: authToken)
            }
        }
    }

    // MARK: - Hierarchy

    func albums(for artistRef: MediaItemRef) async throws -> [MusicAlbum] {
        try await artistDetail(for: artistRef).albums
    }

    /// The artist's albums by section search: with "group albums by type" on, PMS
    /// leaves singles and EPs out of the artist's `/children` (#749).
    private func albumsMetadata(of artist: PlexMetadata, key: String) async throws -> [PlexMetadata] {
        guard let section = artist.librarySectionID else {
            return try await networkManager.getChildren(
                serverURL: serverURL, authToken: authToken, ratingKey: key
            ).filter { $0.type == "album" }
        }
        return try await networkManager.getLibraryItemsWithTotal(
            serverURL: serverURL, authToken: authToken, sectionId: String(section),
            size: 1000, type: 9, filters: [URLQueryItem(name: "artist.id", value: key)]
        ).items
    }

    func tracks(for albumRef: MediaItemRef) async throws -> [MusicTrack] {
        try await plexCall {
            let kids = try await networkManager.getChildren(
                serverURL: serverURL, authToken: authToken, ratingKey: albumRef.itemID
            )
            return kids.compactMap { meta -> MusicTrack? in
                guard meta.type == "track" else { return nil }
                return PlexMusicMapper.track(
                    meta, providerID: id,
                    serverURL: serverURL, authToken: authToken
                )
            }
        }
    }

    func allTracks(for artistRef: MediaItemRef) async throws -> [MusicTrack] {
        try await plexCall {
            let leaves = try await networkManager.getAllLeaves(
                serverURL: serverURL, authToken: authToken, ratingKey: artistRef.itemID
            )
            return leaves.map {
                PlexMusicMapper.track(
                    $0, providerID: id,
                    serverURL: serverURL, authToken: authToken
                )
            }
        }
    }

    // MARK: - Playlists

    func playlists(in library: MediaLibrary, sort: MusicSort) async throws -> [MusicPlaylist] {
        try await plexCall {
            try await networkManager.getAudioPlaylists(
                serverURL: serverURL, authToken: authToken, sectionId: library.id,
                sort: Self.sortString(sort, type: 15)
            ).map {
                PlexMusicMapper.playlist($0, providerID: id, serverURL: serverURL, authToken: authToken)
            }
        }
    }

    func tracks(
        inPlaylist playlistRef: MediaItemRef,
        page: Page
    ) async throws -> PagedResult<MusicTrack> {
        try await plexCall {
            // A station or a mix has no playlist id: its ref carries the server path (`PlexMusicMapper.shelves`).
            if playlistRef.itemID.hasPrefix("/") {
                return try await generatedTracks(path: playlistRef.itemID)
            }
            let result = try await networkManager.getPlaylistItemsWithTotal(
                serverURL: serverURL, authToken: authToken,
                ratingKey: playlistRef.itemID, start: page.offset, size: page.limit
            )
            let tracks = result.items.filter { $0.type == "track" }.map {
                PlexMusicMapper.track($0, providerID: id, serverURL: serverURL, authToken: authToken)
            }
            return Self.paged(tracks, total: result.totalSize, page: page)
        }
    }

    /// A mix is a filtered song list the server groups by artist, so it is read whole (about 100 songs) and
    /// mixed here. A station is a play queue the server draws
    /// afresh each time.
    // ponytail: a station plays the 200 songs of one window, about 12 hours, then ends.
    private func generatedTracks(path: String) async throws -> PagedResult<MusicTrack> {
        let map = { [id, serverURL, authToken] (meta: PlexMetadata) in
            PlexMusicMapper.track(meta, providerID: id, serverURL: serverURL, authToken: authToken)
        }
        if path.contains("/stations/") {
            let machineID = try await networkManager.getMachineIdentifier(serverURL: serverURL, authToken: authToken)
            let tracks = try await networkManager.getStationTracks(
                serverURL: serverURL, authToken: authToken, machineIdentifier: machineID, path: path)
            return PagedResult(items: tracks.map(map), total: tracks.count, nextPage: nil)
        }
        let songs = try await networkManager.getMixTracks(
            serverURL: serverURL, authToken: authToken, path: path, start: 0, size: 500).items.map(map)
        return PagedResult(items: Self.mixed(songs), total: songs.count, nextPage: nil)
    }

    /// Random order with each artist's songs spread evenly over the whole list.
    nonisolated static func mixed(_ tracks: [MusicTrack]) -> [MusicTrack] {
        let byArtist = Dictionary(grouping: tracks) { (track: MusicTrack) -> String in
            track.artistRef?.itemID ?? track.artistName ?? ""
        }
        var placed: [(at: Double, song: MusicTrack)] = []
        for songs in byArtist.values {
            let start = Double.random(in: 0..<1)
            for (index, song) in songs.shuffled().enumerated() {
                placed.append((at: (Double(index) + start) / Double(songs.count), song: song))
            }
        }
        return placed.sorted { $0.at < $1.at }.map(\.song)
    }

    func addToPlaylist(_ playlistRef: MediaItemRef, tracks: [MediaItemRef]) async throws {
        guard !tracks.isEmpty else { return }
        try await plexCall {
            // Asked of the server: the id this provider was built with can be
            // a URL hash when the server list had not loaded yet.
            let machineID = try await networkManager.getMachineIdentifier(
                serverURL: serverURL, authToken: authToken
            )
            try await networkManager.addToPlaylist(
                serverURL: serverURL, authToken: authToken,
                playlistRatingKey: playlistRef.itemID,
                machineIdentifier: machineID,
                ratingKeys: tracks.map(\.itemID)
            )
        }
    }

    func createPlaylist(title: String, seededWith tracks: [MediaItemRef]) async throws -> MusicPlaylist {
        try await plexCall {
            let machineID = try await networkManager.getMachineIdentifier(serverURL: serverURL, authToken: authToken)
            let created = try await networkManager.createPlaylist(
                serverURL: serverURL, authToken: authToken, type: "audio", title: title,
                uri: PlexNetworkManager.libraryURI(machineIdentifier: machineID, ratingKeys: tracks.map(\.itemID))
            )
            return PlexMusicMapper.playlist(created, providerID: id, serverURL: serverURL, authToken: authToken)
        }
    }

    // MARK: - Detail

    func artistDetail(for ref: MediaItemRef) async throws -> MusicArtistDetail {
        try await plexCall {
            let meta = try await networkManager.getFullMetadata(
                serverURL: serverURL, authToken: authToken, ratingKey: ref.itemID
            )
            let albums = try await albumsMetadata(of: meta, key: ref.itemID)
            // TODO(post-wave-1): wire /library/metadata/{id}/similar.
            return PlexMusicMapper.artistDetail(
                meta,
                albums: albums,
                similarArtists: [],
                providerID: id,
                serverURL: serverURL, authToken: authToken
            )
        }
    }

    func albumDetail(for ref: MediaItemRef) async throws -> MusicAlbumDetail {
        try await plexCall {
            async let metaFetch = networkManager.getFullMetadata(
                serverURL: serverURL, authToken: authToken, ratingKey: ref.itemID
            )
            async let childrenFetch = networkManager.getChildren(
                serverURL: serverURL, authToken: authToken, ratingKey: ref.itemID
            )
            let meta = try await metaFetch
            let allChildren = try await childrenFetch
            let tracks = allChildren.filter { $0.type == "track" }
            return PlexMusicMapper.albumDetail(
                meta, tracks: tracks,
                providerID: id,
                serverURL: serverURL, authToken: authToken
            )
        }
    }

    func lyrics(for trackRef: MediaItemRef) async throws -> [MusicLyricLine]? {
        try await plexCall {
            // Lyric streams are listed on single-item metadata only.
            let meta = try await networkManager.getMetadata(
                serverURL: serverURL, authToken: authToken, ratingKey: trackRef.itemID
            )
            for key in PlexMusicMapper.lyricStreamKeys(meta) {
                // A LyricFind stream is often listed and then answers 404: try the next.
                if let lyrics = try? await networkManager.getLyrics(
                    serverURL: serverURL, authToken: authToken, streamKey: key
                ), let lines = PlexMusicMapper.lyricLines(lyrics) {
                    return lines
                }
            }
            return nil
        }
    }

    // MARK: - Home rails

    func recentlyPlayed(in library: MediaLibrary, limit: Int) async throws -> [MusicAlbum] {
        try await plexCall {
            try await networkManager.getLibraryItemsWithTotal(
                serverURL: serverURL, authToken: authToken, sectionId: library.id, size: limit,
                sort: "lastViewedAt:desc", type: 9, filters: [URLQueryItem(name: "viewCount>", value: "1")]
            ).items.map(album)
        }
    }

    var countsPlaysByPeriod: Bool { true }

    func mostPlayed(in library: MediaLibrary, period: MusicPeriod, limit: Int) async throws -> [MusicAlbum] {
        try await plexCall {
            try await networkManager.getTopAlbums(
                serverURL: serverURL, authToken: authToken, sectionId: library.id, interval: period.interval(),
                accountID: await historyAccountID(), limit: limit
            ).map(album)
        }
    }

    /// The owner's token counts everyone's plays unless told the owner's id. The server scopes any other token itself.
    private func historyAccountID() async -> Int? {
        let accounts = try? await networkManager.getDailyMediaStatistics(
            serverURL: serverURL, authToken: authToken, since: Date()).accountIDs
        return (accounts?.count ?? 0) > 1 ? YearInReviewStore.ownerAccountID : nil
    }

    func shelves(in library: MediaLibrary) async throws -> [MusicShelf] {
        try await plexCall {
            let hubs = try await networkManager.getMusicHubs(
                serverURL: serverURL, authToken: authToken, sectionId: library.id, count: MusicHomeModel.rowLimit)
            return PlexMusicMapper.shelves(hubs, providerID: id, serverURL: serverURL, authToken: authToken)
        }
    }

    private func album(_ meta: PlexMetadata) -> MusicAlbum {
        PlexMusicMapper.album(meta, providerID: id, serverURL: serverURL, authToken: authToken)
    }

    // MARK: - Playback

    func resolveStream(for trackRef: MediaItemRef) async throws -> StreamInfo {
        try await plexCall {
            let meta = try await networkManager.getMetadata(
                serverURL: serverURL, authToken: authToken, ratingKey: trackRef.itemID
            )
            let sources: [MediaSource] = (meta.Media ?? []).flatMap { media in
                (media.Part ?? []).map { part in
                    PlexMediaMapper.mediaSource(
                        media, part,
                        serverURL: serverURL, authToken: authToken
                    )
                }
            }
            guard let source = sources.first else {
                throw MediaProviderError.notFound
            }
            let audio = meta.Media?.first?.Part?.first?.Stream?.first { $0.streamType == 2 }
            return StreamInfo(source: source, playSessionID: nil, trackInfoAvailable: true,
                              normalizationGainDB: audio?.gain?.value)
        }
    }

    func progressReporter(for trackRef: MediaItemRef, stream: StreamInfo) -> (any ProgressReporter)? { nil }

    // MARK: - State

    func setRating(_ rating: Double?, for ref: MediaItemRef) async throws {
        try await plexCall {
            try await networkManager.setRating(
                serverURL: serverURL, authToken: authToken,
                ratingKey: ref.itemID,
                rating: rating.map { Int(($0 * PlexUserRating.starScale).rounded()) }
            )
        }
    }

    func setFavorite(_ favorite: Bool, for ref: MediaItemRef) async throws {
        // Plex has no favorite flag: a rating above three stars is one
        // (PlexUserRating). Unfavoriting clears the rating.
        try await setRating(favorite ? 5.0 : nil, for: ref)
    }

    // MARK: - Helpers

    /// One page of a section's artists (8), albums (9) or tracks (10).
    private func sectionItems<T: Sendable>(
        in library: MediaLibrary,
        type: Int,
        sort: MusicSort,
        filter: MusicFilter,
        page: Page,
        map: (PlexMetadata) -> T
    ) async throws -> PagedResult<T> {
        try await plexCall {
            let result = try await networkManager.getLibraryItemsWithTotal(
                serverURL: serverURL, authToken: authToken,
                sectionId: library.id,
                start: page.offset,
                size: page.limit,
                sort: Self.sortString(sort, type: type, reversed: filter.reversed),
                type: type,
                filters: Self.filterItems(filter, type: type, sort: sort)
            )
            return Self.paged(result.items.map(map), total: result.totalSize, page: page)
        }
    }

    private static func paged<T: Sendable>(_ items: [T], total: Int?, page: Page) -> PagedResult<T> {
        let total = total ?? items.count
        let next: Page? = (page.offset + page.limit < total)
            ? Page(offset: page.offset + page.limit, limit: page.limit) : nil
        return PagedResult(items: items, total: total, nextPage: next)
    }

    /// Plex `sort` value for artists (8), albums (9), tracks (10) and playlists (15).
    /// The artist sorts are the server's own "Album Artist" keys.
    static func sortString(_ sort: MusicSort, type: Int, reversed: Bool = false) -> String {
        let natural = naturalSortString(sort, type: type)
        return reversed && sort != .random ? flipped(natural) : natural
    }

    /// Reverses a multi-key sort by flipping every key's direction.
    static func flipped(_ sort: String) -> String {
        sort.split(separator: ",").map { key -> String in
            if key.hasSuffix(":desc") { return String(key.dropLast(5)) + ":asc" }
            if key.hasSuffix(":asc") { return String(key.dropLast(4)) + ":desc" }
            return key + ":desc"
        }.joined(separator: ",")
    }

    private static func naturalSortString(_ sort: MusicSort, type: Int) -> String {
        let trackOrder = "track.absoluteIndex,track.index,track.titleSort,track.id"
        switch (sort, type) {
        case (.recentlyAdded, _): return "addedAt:desc"
        case (.albumRecentlyAdded, _): return "album.addedAt:desc,album.id,\(trackOrder)"
        case (.artistRecentlyAdded, _):
            return "artist.addedAt:desc,artist.id,album.titleSort,album.year,\(trackOrder)"
        case (.random, _): return "random"
        case (.artist, 9):
            return "artist.titleSort,album.titleSort,album.index,album.id,album.originallyAvailableAt"
        case (.artist, 10):
            return "artist.titleSort,album.titleSort,album.year,\(trackOrder)"
        case (.year, 9): return "year:desc,titleSort"
        case (.year, 10): return "album.year:desc,album.titleSort,\(trackOrder)"
        case (.album, 10): return "album.titleSort,album.year,\(trackOrder)"
        case (.mostPlayed, 10): return "viewCount:desc,titleSort:asc"
        default: return "titleSort:asc"
        }
    }

    /// Plex filter query items. Genre ids come from the ALBUM genre directory.
    static func filterItems(_ filter: MusicFilter, type: Int, sort: MusicSort = .title) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        // ">>" is "greater than": most played leaves out tracks never played.
        if sort == .mostPlayed, type == 10 { items.append(URLQueryItem(name: "viewCount>>", value: "0")) }
        if let genreID = filter.genreID {
            items.append(URLQueryItem(name: type == 9 ? "genre" : "album.genre", value: genreID))
        }
        if filter.favoritesOnly { items.append(PlexUserRating.favoriteQueryItem) }
        if let query = filter.query { items.append(URLQueryItem(name: "title", value: query)) }
        return items
    }
}
