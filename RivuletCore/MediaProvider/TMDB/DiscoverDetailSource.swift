// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Fills the detail page of a title the library doesn't have (a Discover pick, a Seerr request
// result) the way a library title's page is filled: from Plex metadata, through the same
// `getFullMetadata` + `PlexMediaMapper.detail` a server's title goes through. Plex Discover
// (metadata.provider.plex.tv) answers `/library/metadata/<key>` for every title, owned or not.
//
// It wraps the TMDB catalog source under the same id, so the item stays metadata-only (no Play,
// no Watched). Without a Plex account it asks Seerr when that is set up. `itemDetail` never waits
// for either: a page shows TMDB's answer at once and `fullDetail` fills in the rest.

import Foundation
import os

private let log = Logger(subsystem: "com.rivulet.app", category: "DiscoverDetail")

final class DiscoverDetailSource: MetadataSource, @unchecked Sendable {
    static let discoverHost = "https://metadata.provider.plex.tv"

    private static let discoverSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    private let fallback: any MetadataSource
    /// The last few titles' details: expanding a card asks again for the one its top already showed.
    private let cache = DetailCache(limit: 20)
    private var settingsObserver: NSObjectProtocol?

    init(fallback: any MetadataSource) {
        self.fallback = fallback
        let cache = self.cache
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SeerrSettings.didChangeNotification, object: nil, queue: nil
        ) { _ in
            cache.clear()
        }
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func curatedSection(_ section: CuratedSection) async throws -> [MediaItem] {
        try await fallback.curatedSection(section)
    }

    func search(_ query: String) async throws -> [MediaItem] {
        try await fallback.search(query)
    }

    func recommendations(for ref: MediaItemRef) async throws -> [MediaItem] {
        try await fallback.recommendations(for: ref)
    }

    func itemDetail(_ ref: MediaItemRef) async throws -> MediaItemDetail {
        if let cached = cache.value(ref.itemID) { return cached }
        return try await fallback.itemDetail(ref)
    }

    func fullDetail(_ ref: MediaItemRef) async throws -> MediaItemDetail {
        try await cache.value(ref.itemID) { [self] in try await findDetail(ref) }
    }

    /// `complete` is false for TMDB's answer alone: shown, but asked again on the next visit.
    private func findDetail(_ ref: MediaItemRef) async throws -> (detail: MediaItemDetail, complete: Bool) {
        async let tmdb = try? fallback.itemDetail(ref)
        // Plex Discover first (what a library title's page reads), then Seerr (a Jellyfin or
        // Emby install has no Plex account), then TMDB's catalog as before.
        var rich: MediaItemDetail?
        var trailer: URL?
        if await MainActor.run(body: { PlexAuthManager.shared.authToken != nil }) {
            async let pendingTrailer = seerrTrailer(ref)
            do {
                rich = try await plexDetail(ref)
                trailer = await pendingTrailer
            } catch is CancellationError {
                throw CancellationError()
            } catch is NothingToAsk {
            } catch {
                log.error("Discover detail failed for \(ref.itemID, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        if rich == nil {
            do {
                let result = try await seerrDetail(ref)
                rich = result.detail
                trailer = result.trailer
            } catch is CancellationError {
                throw CancellationError()
            } catch is NothingToAsk {
            } catch {
                log.error("Seerr detail failed for \(ref.itemID, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        try Task.checkCancellation()
        guard let rich else {
            if let tmdb = await tmdb { return (tmdb, false) }
            throw MediaProviderError.notFound
        }
        return (Self.merge(rich, tmdb: await tmdb, trailer: trailer, ref: ref), true)
    }

    // MARK: - Sources

    /// No Plex account, or no Seerr: an expected fallback, not a failure to log.
    private struct NothingToAsk: Error {}

    private func plexDetail(_ ref: MediaItemRef) async throws -> MediaItemDetail {
        guard let (tmdbID, type) = TMDBMediaMapper.decodeItemID(ref.itemID),
              let token = await MainActor.run(body: { PlexAuthManager.shared.authToken }) else {
            throw NothingToAsk()
        }
        let key = try await discoverKey(tmdbID: tmdbID, isMovie: type == .movie, token: token)
        let meta = try await PlexNetworkManager.shared.getFullMetadata(
            serverURL: Self.discoverHost, authToken: token, ratingKey: key)
        return PlexMediaMapper.detail(meta, providerID: TMDBMediaMapper.providerID,
                                      serverURL: Self.discoverHost, authToken: token)
    }

    private func seerrDetail(_ ref: MediaItemRef) async throws -> (detail: MediaItemDetail, trailer: URL?) {
        guard let (tmdbID, type) = TMDBMediaMapper.decodeItemID(ref.itemID),
              let client = await MainActor.run(body: { SeerrClient.configured }) else { throw NothingToAsk() }
        let (detail, key) = try await client.titleDetailWithTrailer(type == .movie ? .movie : .tv, tmdbID)
        return (detail, key.flatMap { URL(string: "https://www.youtube.com/watch?v=\($0)") })
    }

    /// The title's YouTube trailer from Seerr, which each app's Extras row already plays
    /// (`MediaItemDetail.youTubeTrailerID`). Discover's own extras are server files.
    private func seerrTrailer(_ ref: MediaItemRef) async -> URL? {
        guard let (tmdbID, type) = TMDBMediaMapper.decodeItemID(ref.itemID),
              let client = await MainActor.run(body: { SeerrClient.configured }),
              let key = try? await client.trailerKey(type == .movie ? .movie : .tv, tmdbID) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(key)")
    }

    /// The Discover ratingKey for a TMDB id. The type is always given: TMDB numbers movies and
    /// shows separately, so an untyped probe can land on an unrelated title (#269).
    private func discoverKey(tmdbID: Int, isMovie: Bool, token: String) async throws -> String {
        guard var components = URLComponents(string: "\(Self.discoverHost)/library/metadata/matches") else {
            throw MediaProviderError.notFound
        }
        components.queryItems = [
            URLQueryItem(name: "type", value: isMovie ? "1" : "2"),
            URLQueryItem(name: "guid", value: "tmdb://\(tmdbID)"),
        ]
        guard let url = components.url else { throw MediaProviderError.notFound }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue(PlexAPI.clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue(PlexAPI.productName, forHTTPHeaderField: "X-Plex-Product")
        request.setValue(PlexAPI.platform, forHTTPHeaderField: "X-Plex-Platform")
        let (data, response) = try await Self.discoverSession.data(for: request)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              let key = try Self.ratingKey(fromMatches: data), !key.isEmpty else {
            throw MediaProviderError.notFound
        }
        return key
    }

    static func ratingKey(fromMatches data: Data) throws -> String? {
        struct Container: Decodable {
            struct Inner: Decodable { let Metadata: [Raw]? }
            struct Raw: Decodable { let ratingKey: String? }
            let MediaContainer: Inner
        }
        return try JSONDecoder().decode(Container.self, from: data).MediaContainer.Metadata?.first?.ratingKey
    }

    // MARK: - Merge

    /// The richer detail, carried on the TMDB item so the page still treats the title as not in
    /// the library. Files, chapters and Plex extras are dropped: they would offer versions and
    /// extras only a server can play; `trailer` (YouTube) stands in. The item gains the age rating
    /// and runtime when TMDB has none.
    static func merge(_ rich: MediaItemDetail, tmdb: MediaItemDetail?, trailer: URL? = nil,
                      ref: MediaItemRef) -> MediaItemDetail {
        let base = tmdb?.item ?? rich.item
        let other = rich.item
        let item = MediaItem(
            ref: ref,
            kind: base.kind,
            title: base.title,
            sortTitle: base.sortTitle,
            overview: base.overview ?? other.overview,
            year: base.year ?? other.year,
            releaseDate: base.releaseDate ?? other.releaseDate,
            contentRating: base.contentRating ?? other.contentRating ?? rich.contentRating,
            runtime: base.runtime ?? other.runtime,
            parentRef: nil,
            grandparentRef: nil,
            episodeNumber: nil,
            seasonNumber: nil,
            childProgress: nil,
            userState: base.userState,
            artwork: base.artwork,
            parentArtwork: nil,
            grandparentArtwork: nil
        )
        var detail = MediaItemDetail(
            item: item,
            tagline: rich.tagline,
            genres: rich.genres.isEmpty ? (tmdb?.genres ?? []) : rich.genres,
            studios: rich.studios,
            cast: rich.cast.isEmpty ? (tmdb?.cast ?? []) : rich.cast,
            directors: rich.directors,
            writers: rich.writers,
            chapters: [],
            mediaSources: [],
            trailerURL: trailer,
            contentRating: rich.contentRating,
            ratings: rich.ratings.isEmpty ? (tmdb?.ratings ?? []) : rich.ratings,
            nextEpisode: nil,
            collections: []
        )
        detail.regionOfOrigin = rich.regionOfOrigin
        detail.reviews = rich.reviews
        detail.contentAdvisory = rich.contentAdvisory
        detail.externalIDs = rich.externalIDs
        return detail
    }
}

/// The last few details, and the lookups under way: the page's top and its rows ask for the same title at once.
private final class DetailCache: @unchecked Sendable {
    typealias Lookup = Task<(detail: MediaItemDetail, complete: Bool), Error>

    private let lock = NSLock()
    private var entries: [String: MediaItemDetail] = [:]
    private var order: [String] = []
    private var lookups: [String: Lookup] = [:]
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func value(_ key: String) -> MediaItemDetail? { lock.withLock { entries[key] } }

    func value(_ key: String, find: @escaping () async throws -> (detail: MediaItemDetail, complete: Bool)) async throws -> MediaItemDetail {
        if let kept = value(key) { return kept }
        let lookup = lock.withLock {
            let lookup = lookups[key] ?? Task { try await find() }
            lookups[key] = lookup
            return lookup
        }
        let result = await lookup.result
        lock.withLock {
            // Settings changed while it ran: it may hold the last connection's answer.
            guard lookups[key] == lookup else { return }
            lookups[key] = nil
            guard case .success(let found) = result, found.complete else { return }
            if entries[key] == nil { order.append(key) }
            entries[key] = found.detail
            while order.count > limit { entries.removeValue(forKey: order.removeFirst()) }
        }
        return try result.get().detail
    }

    func clear() {
        lock.withLock {
            entries.removeAll()
            order.removeAll()
            lookups.removeAll()
        }
    }
}
