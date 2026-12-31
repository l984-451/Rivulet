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

    init(baseURL: URL = InsightsConfig.apiBaseURL, session: URLSession? = nil, lookup: TMDBLookup? = nil) {
        self.baseURL = baseURL
        self.lookup = lookup ?? Self.findTMDBID
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: cfg)
        }
    }

    /// Scores for a movie or show; empty for other kinds or without a TMDB id.
    func ratings(for detail: MediaItemDetail) async -> [MediaRating] {
        let type: String
        switch detail.item.kind {
        case .movie: type = "movie"
        case .show: type = "show"
        default: return []
        }
        guard let id = await Self.tmdbID(detail.externalIDs, kind: detail.item.kind, lookup: lookup) else { return [] }
        let key = "\(type)/\(id)"
        if let cached = cache[key] { return cached }
        let url = baseURL.appendingPathComponent("v1/ratings/\(key)")
        guard let (data, response) = try? await session.attestedData(for: URLRequest(url: url)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let ratings = Self.decode(data)
        cache[key] = ratings
        return ratings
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
