// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Resolves a show's TMDB id when Plex gives no tmdb:// guid: episodes carry a plex:// or tvdb://
// grandparent guid, so tvdb/imdb ids go through `tmdb/find` (`TMDBTransport`), cached per show.
// A movie known by its IMDb id only goes the same way (`movieID(imdb:)`).

import Foundation

actor InsightsShowIDResolver {
    static let shared = InsightsShowIDResolver()

    private let session: URLSession
    private let baseURL: URL
    // Cache keyed by the external id we looked up ("tvdb:409104" / "imdb:tt...")
    // so repeated episodes of the same show don't re-hit the network. nil is
    // cached too (a negative result) to avoid hammering find for an unmatchable
    // show every episode.
    private var cache: [String: Int?] = [:]

    init(baseURL: URL = TMDBConfig.proxyBaseURL, session: URLSession? = nil) {
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 15
            self.session = URLSession(configuration: cfg)
        }
    }

    /// Best show TMDB id from the given external ids: a direct tmdb id wins
    /// (no network), else resolve tvdb -> tmdb, else imdb -> tmdb. `nil` if none
    /// resolve.
    func resolve(_ ids: ShowExternalIDs) async -> Int? {
        if let tmdb = ids.tmdb { return tmdb }
        if let tvdb = ids.tvdb, let id = await find(external: String(tvdb), source: "tvdb_id", cacheKey: "tvdb:\(tvdb)") {
            return id
        }
        if let imdb = ids.imdb, let id = await find(external: imdb, source: "imdb_id", cacheKey: "imdb:\(imdb)") {
            return id
        }
        return nil
    }

    /// A movie's TMDB id from its IMDb id (a Jellyfin or Emby movie matched on IMDb only), cached.
    func movieID(imdb: String) async -> Int? {
        await find(external: imdb, source: "imdb_id", cacheKey: "movie-imdb:\(imdb)", movie: true)
    }

    /// Hit `/tmdb/find/{externalId}?source={source}` and return the first TV
    /// (or movie) result's TMDB id. Result (including nil) cached per external id.
    private func find(external: String, source: String, cacheKey: String, movie: Bool = false) async -> Int? {
        if let cached = cache[cacheKey] { return cached }
        let id = await performFind(external: external, source: source, movie: movie)
        // A cancelled request says nothing about the id.
        if !Task.isCancelled { cache[cacheKey] = id }
        return id
    }

    private func performFind(external: String, source: String, movie: Bool) async -> Int? {
        guard let encoded = external.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let data = try? await TMDBTransport.data("tmdb/find/\(encoded)", query: [URLQueryItem(name: "source", value: source)],
                                                       session: session, baseURL: baseURL),
              let decoded = try? JSONDecoder().decode(FindResponse.self, from: data) else {
            return nil
        }
        return movie ? decoded.movieResults?.first?.id : decoded.tvResults?.first?.id
    }

    private struct FindResponse: Decodable {
        let tvResults: [Result]?
        let movieResults: [Result]?
        struct Result: Decodable { let id: Int }
        enum CodingKeys: String, CodingKey { case tvResults = "tv_results", movieResults = "movie_results" }
    }
}
