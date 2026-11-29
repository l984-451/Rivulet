// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  RatingsClient.swift
//  Rivulet
//
//  Review scores from the insights-api Worker (MDBList behind it), keyed by
//  TMDB id only; a title known by its IMDb id alone gets one from TMDB find.
//  Every failure is soft: an empty list.
//

import Foundation

actor RatingsClient {
    static let shared = RatingsClient()

    private let session: URLSession
    private let baseURL: URL
    /// Answers by "type/tmdbID", so the info popup reuses what the detail page already fetched.
    private var cache: [String: [MediaRating]] = [:]

    /// A TMDB id for ids that carry none: TMDB find by IMDb id (a show also by TVDB id).
    typealias TMDBLookup = @Sendable (_ ids: [String: String], _ kind: MediaKind) async -> String?
    private let lookup: TMDBLookup

    /// An episode's show, for its ids: the Worker knows movies and shows, not episodes.
    typealias ShowFetch = @Sendable (MediaItemRef) async -> MediaItemDetail?
    private let fetchShow: ShowFetch
    /// Each show's external ids by its ref, so the episodes of one show fetch it once.
    private var showIDs: [MediaItemRef: [String: String]] = [:]

    init(baseURL: URL = InsightsConfig.apiBaseURL, session: URLSession? = nil, lookup: TMDBLookup? = nil,
         fetchShow: ShowFetch? = nil) {
        self.baseURL = baseURL
        self.lookup = lookup ?? Self.findTMDBID
        self.fetchShow = fetchShow ?? Self.providerDetail
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: cfg)
        }
    }

    /// Scores for a movie or show; for an episode, its show's IMDb score (`episodeScores`), which
    /// the episode's own IMDb score outranks when callers merge it in after theirs. Empty for
    /// other kinds or without a TMDB id.
    func ratings(for detail: MediaItemDetail) async -> [MediaRating] {
        if detail.item.kind == .episode { return await showScores(for: detail.item) }
        guard let key = await key(kind: detail.item.kind, externalIDs: detail.externalIDs) else { return [] }
        return await scores(for: key)
    }

    private func showScores(for episode: MediaItem) async -> [MediaRating] {
        guard let showRef = episode.grandparentRef, !showRef.itemID.isEmpty else { return [] }
        let ids: [String: String]
        if let known = showIDs[showRef] {
            ids = known
        } else {
            guard let show = await fetchShow(showRef) else { return [] }
            ids = show.externalIDs
            showIDs[showRef] = ids
        }
        guard let key = await key(kind: .show, externalIDs: ids) else { return [] }
        return Self.episodeScores(fromShow: await scores(for: key))
    }

    /// What an episode borrows from its show: the IMDb score only. The other sources would
    /// pass the show's critics off as the episode's.
    nonisolated static func episodeScores(fromShow scores: [MediaRating]) -> [MediaRating] {
        scores.filter { $0.source == .imdb }
    }

    /// The show's detail from its server, or TMDB for a catalog-only show.
    static let providerDetail: ShowFetch = { ref in
        if let provider = await MainActor.run(body: { MediaProviderRegistry.shared.provider(for: ref.providerID) }) {
            return try? await provider.fullDetail(for: ref)
        }
        if let source = await MainActor.run(body: { MetadataSourceRegistry.shared.source(for: ref.providerID) }) {
            return try? await source.itemDetail(ref)
        }
        return nil
    }

    /// The Worker's scores for "type/tmdbID", cached once answered.
    private func scores(for key: String) async -> [MediaRating] {
        if let cached = cache[key] { return cached }
        let url = baseURL.appendingPathComponent("v1/ratings/\(key)")
        guard let (data, response) = try? await session.attestedData(for: URLRequest(url: url)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let ratings = Self.decode(data)
        cache[key] = ratings
        return ratings
    }

    private func key(kind: MediaKind, externalIDs: [String: String]) async -> String? {
        let type: String
        switch kind {
        case .movie: type = "movie"
        case .show: type = "show"
        default: return nil
        }
        guard let id = await Self.tmdbID(externalIDs, kind: kind, lookup: lookup) else { return nil }
        return "\(type)/\(id)"
    }

    /// The TMDB id the Worker is asked by: the title's own, else what `lookup` finds from its
    /// IMDb id (a show's also from its TVDB id). Nil without either.
    nonisolated static func tmdbID(_ ids: [String: String], kind: MediaKind, lookup: TMDBLookup) async -> String? {
        func valid(_ id: String) -> Bool { !id.isEmpty && id.allSatisfy(\.isNumber) }
        if let id = ids["tmdb"], valid(id) { return id }
        guard ids["imdb"] != nil || (kind == .show && ids["tvdb"] != nil) else { return nil }
        guard let found = await lookup(ids, kind), valid(found) else { return nil }
        return found
    }

    /// TMDB find through the app's TMDB proxy, cached per external id by `InsightsShowIDResolver`.
    static let findTMDBID: TMDBLookup = { ids, kind in
        switch kind {
        case .movie:
            guard let imdb = ids["imdb"] else { return nil }
            return await InsightsShowIDResolver.shared.movieID(imdb: imdb).map(String.init)
        case .show:
            let show = ShowExternalIDs(tmdb: nil, tvdb: ids["tvdb"].flatMap { Int($0) }, imdb: ids["imdb"])
            guard show.tvdb != nil || show.imdb != nil else { return nil }
            return await InsightsShowIDResolver.shared.resolve(show).map(String.init)
        default:
            return nil
        }
    }

    /// `ratings(for:)`, giving up with an empty list after `seconds`. The lookup and fetch run on a
    /// task of their own that giving up does not cancel, so a slow answer still reaches the cache.
    func ratings(for detail: MediaItemDetail, within seconds: Double) async -> [MediaRating] {
        let fetch = Task { await self.ratings(for: detail) }
        return await withTaskGroup(of: [MediaRating]?.self) { group in
            group.addTask { await fetch.value }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    private struct Payload: Decodable {
        struct Entry: Decodable { let source: String; let value: Double }
        let ratings: [Entry]
    }

    /// Maps the Worker's native scales onto `MediaRating`'s 0–10.
    nonisolated static func decode(_ data: Data) -> [MediaRating] {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return [] }
        return MediaRating.ordered(payload.ratings.map { entry in
            switch entry.source {
            case "tomatoes": MediaRating(entry.value / 10, source: .rottenTomatoes)
            case "popcorn": MediaRating(entry.value / 10, source: .rottenTomatoesAudience)
            case "imdb": MediaRating(entry.value, source: .imdb)
            case "metacritic": MediaRating(entry.value / 10, source: .metacritic)
            case "letterboxd": MediaRating(entry.value * 2, source: .letterboxd)
            case "tmdb": MediaRating(entry.value / 10, source: .tmdb)
            default: nil
            }
        })
    }
}
