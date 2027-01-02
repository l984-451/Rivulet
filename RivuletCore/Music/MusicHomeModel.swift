// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2027 Bain Gurley

import Combine
import Foundation

/// A row of the Music page the server makes up itself.
nonisolated struct MusicShelf: Identifiable, Sendable {
    enum Kind: Sendable {
        /// Playlists the server generates; each opens its page.
        case mixes
        /// Endless radio; a tap plays it.
        case stations
        /// Albums or artists to go back to ("Haven't played in 3 months", "More in Rap").
        case suggestion
    }

    let id: String
    let kind: Kind
    let title: String
    let items: [MusicLibraryEntry]
}

/// The Music page's rows for one library. Each fills in when its own request answers; a failed
/// request keeps what the row had.
@MainActor
final class MusicHomeModel: ObservableObject {
    nonisolated static let rowLimit = 20

    @Published private(set) var recentlyPlayed: [MusicAlbum] = []
    @Published private(set) var recentlyAdded: [MusicAlbum] = []
    @Published private(set) var mostPlayed: [MusicAlbum] = []
    @Published private(set) var playlists: [MusicPlaylist] = []
    @Published private(set) var shelves: [MusicShelf] = []
    @Published private(set) var hasLoaded = false
    /// A request of the last load failed.
    @Published private(set) var hasFailed = false
    @Published private(set) var offersPeriods = false

    let library: MediaLibrary
    private var generation: Int?
    private var mostPlayedRequest = 0

    init(library: MediaLibrary) { self.library = library }

    var isEmpty: Bool {
        recentlyPlayed.isEmpty && recentlyAdded.isEmpty && mostPlayed.isEmpty && playlists.isEmpty && shelves.isEmpty
    }

    func shelves(_ kind: MusicShelf.Kind) -> [MusicShelf] { shelves.filter { $0.kind == kind } }

    func load(period: MusicPeriod) async {
        let registry = MusicProviderRegistry.shared
        // Another account's rows must not stay up while this one's load.
        if generation != registry.generation {
            generation = registry.generation
            (recentlyPlayed, recentlyAdded, mostPlayed, playlists, shelves) = ([], [], [], [], [])
            hasLoaded = false
        }
        hasFailed = false
        guard let provider = registry.provider(for: library.providerID) else { (hasLoaded, hasFailed) = (true, true); return }
        offersPeriods = provider.countsPlaysByPeriod
        async let played: Void = fill({ self.recentlyPlayed = $0 }) { [library] in
            try await provider.recentlyPlayed(in: library, limit: Self.rowLimit)
        }
        async let added: Void = fill({ self.recentlyAdded = $0 }) { [library] in
            try await provider.albums(in: library, sort: .recentlyAdded, filter: MusicFilter(),
                                      page: Page(offset: 0, limit: Self.rowLimit)).items
        }
        async let lists: Void = fill({ self.playlists = $0 }) { [library] in
            Self.recent(try await provider.playlists(in: library, sort: .title))
        }
        async let made: Void = fill({ self.shelves = $0 }) { [library] in try await provider.shelves(in: library) }
        async let top: Void = loadMostPlayed(period)
        _ = await (played, added, lists, made, top)
        if !Task.isCancelled { hasLoaded = true }
    }

    /// Also called alone when the period changes; the last one asked for wins.
    func loadMostPlayed(_ period: MusicPeriod) async {
        guard let provider = MusicProviderRegistry.shared.provider(for: library.providerID) else { return }
        mostPlayedRequest += 1
        let request = mostPlayedRequest
        guard let albums = try? await provider.mostPlayed(in: library, period: period, limit: Self.rowLimit),
              request == mostPlayedRequest, !Task.isCancelled else { return }
        mostPlayed = albums
    }

    private func fill<T: Sendable>(_ row: @MainActor ([T]) -> Void, _ fetch: () async throws -> [T]) async {
        let generation = generation
        let items = try? await fetch()
        guard !Task.isCancelled, generation == self.generation else { return }
        if let items { row(items) } else { hasFailed = true }
    }

    /// Last played first, then the never played ones, newest first.
    nonisolated static func recent(_ playlists: [MusicPlaylist], limit: Int = rowLimit) -> [MusicPlaylist] {
        Array(playlists.sorted {
            ($0.lastPlayedAt ?? .distantPast, $0.addedAt ?? .distantPast)
                > ($1.lastPlayedAt ?? .distantPast, $1.addedAt ?? .distantPast)
        }.prefix(limit))
    }

    /// The albums of `tracks`, in the order they first appear.
    nonisolated static func albums(of tracks: [MusicTrack], limit: Int = rowLimit) -> [MusicAlbum] {
        var seen = Set<MediaItemRef>()
        return Array(tracks.compactMap { track in
            guard let ref = track.albumRef, seen.insert(ref).inserted else { return nil }
            return MusicAlbum(ref: ref, title: track.albumTitle ?? "", sortTitle: nil, artistRef: track.artistRef,
                              artistName: track.artistName, year: nil, artwork: track.artwork, trackCount: nil,
                              totalDuration: nil, genres: [], userState: .empty)
        }.prefix(limit))
    }
}
