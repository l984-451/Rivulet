// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Fills the detail page of a title the library doesn't have (a Discover pick, a Seerr request
// result) the way a library title's page is filled: from Plex metadata, through the same
// `getFullMetadata` + `PlexMediaMapper.detail` a server's title goes through. Plex Discover
// (metadata.provider.plex.tv) answers `/library/metadata/<key>` for every title, owned or not.
//
// It wraps the TMDB catalog source under the same id, so the item stays metadata-only (no Play,
// no Watched). Seerr, when it is set up, is asked at the same time: it has the trailer, and the whole
// detail when there is no Plex account. `itemDetail` never waits for either: a page shows TMDB's answer
// at once and `fullDetails` fills in the rest as each source answers.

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

    func fullDetails(_ ref: MediaItemRef) -> AsyncStream<MediaItemDetail> {
        cache.updates(ref.itemID) { [self] publish in await findDetail(ref, publish: publish) }
    }

    private enum Answer {
        case tmdb(MediaItemDetail?)
        case plex(MediaItemDetail?)
        case seerr(MediaItemDetail?, trailer: URL?)
        case scores([MediaRating])
    }

    /// Asks every source at once and publishes what is known after each answer. Plex's detail is
    /// preferred to Seerr's. False when only TMDB answered: shown, but asked again on the next visit.
    private func findDetail(_ ref: MediaItemRef, publish: @escaping (MediaItemDetail) -> Void) async -> Bool {
        await withTaskGroup(of: Answer.self) { group in
            group.addTask { [self] in .tmdb(try? await fallback.itemDetail(ref)) }
            group.addTask { [self] in .plex(await answer("Discover", ref) { try await self.plexDetail(ref) }) }
            group.addTask { [self] in
                let found = await answer("Seerr", ref) { try await self.seerrDetail(ref) }
                return .seerr(found?.detail, trailer: found?.trailer)
            }
            var tmdb: MediaItemDetail?, plex: MediaItemDetail?, seerr: MediaItemDetail?, trailer: URL?
            for await answer in group {
                switch answer {
                case .tmdb(let detail): tmdb = detail
                case .plex(let detail):
                    plex = detail
                    // Plex has its own scores; Seerr's are looked up only without them.
                    if detail == nil { group.addTask { [self] in .scores(await seerrScores(ref)) } }
                case .seerr(let detail, let link): (seerr, trailer) = (detail, link)
                case .scores(let scores):
                    let known = Set(scores.map(\.source))
                    let others = (seerr?.ratings ?? []).filter { !known.contains($0.source) }
                    seerr?.ratings = MediaRating.ordered(scores + others)
                }
                if let rich = plex ?? seerr { publish(Self.merge(rich, tmdb: tmdb, trailer: trailer, ref: ref)) }
            }
            let complete = plex != nil || seerr != nil
            if !complete, let tmdb { publish(tmdb) }
            return complete
        }
    }

    /// A source's answer, or nil: one that fails leaves the page to the others.
    private func answer<T>(_ name: String, _ ref: MediaItemRef, _ ask: () async throws -> T) async -> T? {
        do {
            return try await ask()
        } catch is NothingToAsk {
        } catch {
            log.error("\(name, privacy: .public) detail failed for \(ref.itemID, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        return nil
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

    /// Seerr's detail, and its YouTube trailer, which each app's Extras row already plays
    /// (`MediaItemDetail.youTubeTrailerID`). Discover's own extras are server files.
    private func seerrDetail(_ ref: MediaItemRef) async throws -> (detail: MediaItemDetail, trailer: URL?) {
        guard let (tmdbID, type) = TMDBMediaMapper.decodeItemID(ref.itemID),
              let client = await MainActor.run(body: { SeerrClient.configured }) else { throw NothingToAsk() }
        let (detail, key) = try await client.titleDetailWithTrailer(type == .movie ? .movie : .tv, tmdbID)
        return (detail, key.flatMap { URL(string: "https://www.youtube.com/watch?v=\($0)") })
    }

    private func seerrScores(_ ref: MediaItemRef) async -> [MediaRating] {
        guard let (tmdbID, type) = TMDBMediaMapper.decodeItemID(ref.itemID),
              let client = await MainActor.run(body: { SeerrClient.configured }) else { return [] }
        return await client.scores(type == .movie ? .movie : .tv, tmdbID)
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
    private final class Lookup {
        var latest: MediaItemDetail?
        var watchers: [AsyncStream<MediaItemDetail>.Continuation] = []
    }

    private let lock = NSLock()
    private var entries: [String: MediaItemDetail] = [:]
    private var order: [String] = []
    private var lookups: [String: Lookup] = [:]
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func value(_ key: String) -> MediaItemDetail? { lock.withLock { entries[key] } }

    /// Everything the lookup of `key` publishes, joining one already under way. `find` says whether its last answer may be kept.
    func updates(_ key: String, find: @escaping (_ publish: @escaping (MediaItemDetail) -> Void) async -> Bool) -> AsyncStream<MediaItemDetail> {
        AsyncStream { continuation in
            let started: Lookup? = lock.withLock {
                if let kept = entries[key] {
                    continuation.yield(kept)
                    continuation.finish()
                    return nil
                }
                let running = lookups[key]
                let lookup = running ?? Lookup()
                lookups[key] = lookup
                if let latest = lookup.latest { continuation.yield(latest) }
                lookup.watchers.append(continuation)
                return running == nil ? lookup : nil
            }
            guard let started else { return }
            Task { [self] in
                let complete = await find { detail in
                    self.lock.withLock {
                        started.latest = detail
                        started.watchers.forEach { $0.yield(detail) }
                    }
                }
                finish(started, key, complete: complete)
            }
        }
    }

    private func finish(_ lookup: Lookup, _ key: String, complete: Bool) {
        lock.withLock {
            lookup.watchers.forEach { $0.finish() }
            // Settings changed while it ran: it may hold the last connection's answer.
            guard lookups[key] === lookup else { return }
            lookups[key] = nil
            guard complete, let detail = lookup.latest else { return }
            if entries[key] == nil { order.append(key) }
            entries[key] = detail
            while order.count > limit { entries.removeValue(forKey: order.removeFirst()) }
        }
    }

    func clear() {
        lock.withLock {
            entries.removeAll()
            order.removeAll()
            lookups.removeAll()
        }
    }
}
