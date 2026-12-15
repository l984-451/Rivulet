// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The Seerr REST API (https://docs.seerr.dev/api/seerr-api/), as far as
// requesting needs it: search, a show's seasons, and creating a request. Every call carries the
// admin API key in `X-Api-Key`, so requests are made as the Seerr admin and auto-approve.

import Foundation

nonisolated enum SeerrError: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case notSeerr
    case server(status: Int, message: String?)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            String(localized: "Seerr isn’t set up. Add it in Settings > Servers.")
        case .unauthorized:
            String(localized: "Seerr didn’t accept the API key.")
        case .notSeerr:
            String(localized: "That address didn’t answer like a Seerr server.")
        case .server(let status, let message):
            message ?? String(localized: "Seerr answered with an error (\(status)).")
        case .network(let message):
            message
        }
    }
}

/// What the connection check found.
nonisolated struct SeerrServerInfo: Equatable, Sendable {
    let version: String
    let user: String
}

/// The `_csrf` and `XSRF-TOKEN` pair Seerr requires on mutating requests when CSRF protection is
/// enabled. Parsed from `Set-Cookie` directly because `SeerrClient`'s session carries no cookie
/// storage and Seerr marks them `Secure`, which `HTTPCookieStorage` drops on plain-HTTP LAN hosts.
nonisolated struct SeerrCSRFTokens: Equatable, Sendable {
    let secret: String
    let token: String

    private static let cookiePattern = try? NSRegularExpression(
        pattern: #"(?:^|,)\s*(_csrf|XSRF-TOKEN)=([^;,\s]*)"#
    )

    /// Both cookies from `Set-Cookie` (URLSession folds several with commas); nil when protection is off.
    static func parse(setCookie header: String) -> SeerrCSRFTokens? {
        guard let pattern = cookiePattern else { return nil }
        let text = header as NSString
        var secret: String?
        var token: String?
        for match in pattern.matches(in: header, range: NSRange(location: 0, length: text.length)) {
            let value = text.substring(with: match.range(at: 2))
            guard !value.isEmpty else { continue }
            if text.substring(with: match.range(at: 1)) == "_csrf" {
                secret = value
            } else {
                token = value
            }
        }
        guard let secret, let token else { return nil }
        return SeerrCSRFTokens(secret: secret, token: token)
    }

    /// Adds the cookies to any already on the request, and the decoded token header.
    func apply(to request: URLRequest) -> URLRequest {
        var request = request
        let ours = "_csrf=\(secret); XSRF-TOKEN=\(token)"
        let existing = request.value(forHTTPHeaderField: "Cookie").flatMap { $0.isEmpty ? nil : $0 }
        request.setValue(existing.map { "\($0); \(ours)" } ?? ours, forHTTPHeaderField: "Cookie")
        request.setValue(token.removingPercentEncoding ?? token, forHTTPHeaderField: "X-XSRF-TOKEN")
        return request
    }
}

/// Caches CSRF tokens per Seerr API base URL across `SeerrClient` instances.
/// Storing `nil` for a checked host means protection is off, avoiding a `status` call on every POST.
actor SeerrCSRFCache {
    static let shared = SeerrCSRFCache()

    private var entries: [URL: SeerrCSRFTokens?] = [:]

    func cached(for base: URL) -> SeerrCSRFTokens?? {
        entries[base]
    }

    func store(_ tokens: SeerrCSRFTokens?, for base: URL) {
        entries[base] = tokens
    }
}

nonisolated struct SeerrClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let base: URL
    let apiKey: String
    private let csrfCache: SeerrCSRFCache
    private let transport: Transport

    init(base: URL, apiKey: String,
         csrfCache: SeerrCSRFCache = .shared,
         transport: @escaping Transport = { try await Self.session.data(for: $0) }) {
        self.base = base
        self.apiKey = apiKey
        self.csrfCache = csrfCache
        self.transport = transport
    }

    /// The client for the saved settings, or nil until Seerr is set up.
    @MainActor static var configured: SeerrClient? {
        guard let creds = SeerrSettings.credentials else { return nil }
        return SeerrClient(base: creds.base, apiKey: creds.apiKey)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    // MARK: - Calls

    /// Checks the address with the unauthenticated status call, then the key with `auth/me`.
    func check() async throws -> SeerrServerInfo {
        let status: StatusDTO = try await get("status", authenticated: false)
        let me: UserDTO = try await get("auth/me")
        let candidates = [me.displayName, me.username, me.plexUsername, me.jellyfinUsername, me.email]
        let name = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "#\(me.id)"
        return SeerrServerInfo(version: status.version, user: name)
    }

    /// Movies and shows for `query`, in Seerr's order; people are left out.
    func search(_ query: String) async throws -> [SeerrTitle] {
        try Self.titles(fromSearch: try await data("search", query: [("query", query), ("page", "1")]))
    }

    /// A show's state and its seasons'.
    func show(_ tmdbID: Int) async throws -> SeerrShow {
        try Self.show(fromDetails: try await data("tv/\(tmdbID)"))
    }

    /// The title's YouTube trailer, for the detail page's Trailers row.
    func trailerKey(_ kind: SeerrTitle.Kind, _ tmdbID: Int) async throws -> String? {
        try Self.trailerKey(fromDetails: try await data("\(kind.rawValue)/\(tmdbID)"))
    }

    /// TMDB's recommendations for the title, for the detail page's More Like This row.
    func recommendations(_ kind: SeerrTitle.Kind, _ tmdbID: Int) async throws -> [SeerrTitle] {
        try Self.titles(fromSearch: try await data("\(kind.rawValue)/\(tmdbID)/recommendations",
                                                   query: [("page", "1")]), defaultKind: kind)
    }

    /// A movie's state.
    func movieAvailability(_ tmdbID: Int) async throws -> SeerrAvailability {
        try Self.movieAvailability(fromDetails: try await data("movie/\(tmdbID)"))
    }

    // MARK: - Parsing (separate from transport, for tests)

    /// `defaultKind` names results that carry no `mediaType` (recommendations lists don't always).
    static func titles(fromSearch data: Data, defaultKind: SeerrTitle.Kind? = nil) throws -> [SeerrTitle] {
        try decode(SearchPageDTO.self, data).results.compactMap { $0.seerrTitle(defaultKind: defaultKind) }
    }

    /// The first YouTube trailer, else the first YouTube teaser.
    static func trailerKey(fromDetails data: Data) throws -> String? {
        let videos = try decode(VideosDTO.self, data).relatedVideos ?? []
        let youTube = videos.filter { ($0.site ?? "").caseInsensitiveCompare("YouTube") == .orderedSame && !($0.key ?? "").isEmpty }
        return (youTube.first { $0.type == "Trailer" } ?? youTube.first { $0.type == "Teaser" })?.key
    }

    static func movieAvailability(fromDetails data: Data) throws -> SeerrAvailability {
        let movie = try decode(MovieDetailsDTO.self, data)
        return movie.mediaInfo?.effectiveAvailability ?? .requestable
    }

    static func show(fromDetails data: Data) throws -> SeerrShow {
        let show = try decode(TvDetailsDTO.self, data)
        let availability = show.mediaInfo?.effectiveAvailability ?? .requestable
        return SeerrShow(availability: availability, seasons: try seasons(from: show))
    }

    static func seasons(fromShow data: Data) throws -> [SeerrSeason] {
        try seasons(from: try decode(TvDetailsDTO.self, data))
    }

    private static func seasons(from show: TvDetailsDTO) throws -> [SeerrSeason] {
        let media = show.mediaInfo
        var status: [Int: SeerrMediaStatus] = [:]
        for season in media?.seasons ?? [] {
            let std = season.status.flatMap(SeerrMediaStatus.init(rawValue:))
            let fourK = season.status4k.flatMap(SeerrMediaStatus.init(rawValue:))
            let combined = SeerrAvailability.combined(
                SeerrAvailability(mediaStatus: std),
                SeerrAvailability(mediaStatus: fourK)
            )
            if let mapped = combined.mediaStatus {
                status[season.seasonNumber] = mapped
            }
        }
        let live: Set<SeerrRequestStatus> = [.pending, .approved]
        var requested = Set<Int>()
        for request in media?.requests ?? [] {
            guard let state = request.status.flatMap(SeerrRequestStatus.init(rawValue:)), live.contains(state) else { continue }
            for season in request.seasons ?? [] {
                let seasonState = season.status.flatMap(SeerrRequestStatus.init(rawValue:)) ?? .pending
                if live.contains(seasonState) { requested.insert(season.seasonNumber) }
            }
        }
        return SeerrSeasons.merge(
            seasons: (show.seasons ?? []).map { ($0.seasonNumber, $0.name ?? "", $0.episodeCount) },
            mediaStatus: status, requested: requested)
    }

    /// `quality` nil leaves the server and profile to Seerr's defaults.
    func requestMovie(_ tmdbID: Int, quality: SeerrQualityOption? = nil) async throws {
        try await post("request", body: RequestBody(mediaType: "movie", mediaId: tmdbID, seasons: nil, quality: quality))
    }

    func requestShow(_ tmdbID: Int, seasons: [Int], quality: SeerrQualityOption? = nil) async throws {
        try await post("request", body: RequestBody(mediaType: "tv", mediaId: tmdbID, seasons: seasons, quality: quality))
    }

    /// The quality profiles a movie (Radarr) or show (Sonarr) can be requested in.
    func qualityOptions(_ kind: SeerrTitle.Kind) async throws -> [SeerrQualityOption] {
        let service = kind == .movie ? "radarr" : "sonarr"
        let servers: [ServiceServerDTO] = try await get("service/\(service)")
        guard !servers.isEmpty else { return [] }
        var profiles: [Int: [(id: Int, name: String)]] = [:]
        var succeeded = 0
        var lastError: Error?
        try await withThrowingTaskGroup(of: (Int, [(id: Int, name: String)]?, Error?).self) { group in
            for server in servers {
                group.addTask {
                    do {
                        let detail: ServiceDetailDTO = try await get("service/\(service)/\(server.id)")
                        return (server.id, (detail.profiles ?? []).map { ($0.id, $0.name) }, nil)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return (server.id, nil, error)
                    }
                }
            }
            for try await (id, list, err) in group {
                if let list {
                    profiles[id] = list
                    succeeded += 1
                } else if let err {
                    lastError = err
                }
            }
        }
        // If every configured server failed, throw so callers don't cache an empty profile list.
        if succeeded == 0, let lastError { throw lastError }
        return SeerrQualityOption.options(
            servers: servers.map { .init(id: $0.id, is4K: $0.is4k ?? false, isDefault: $0.isDefault ?? false,
                                         activeProfileID: $0.activeProfileId) },
            profiles: profiles)
    }

    // MARK: - Transport

    /// Percent-encodes everything but unreserved characters. Seerr validates the query against its
    /// OpenAPI spec and rejects characters `URLComponents` leaves bare (`'`, `!`, `(`, `)`).
    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    func url(_ path: String, query: [(String, String)] = []) -> URL {
        var text = base.absoluteString + "/" + path
        if !query.isEmpty {
            text += "?" + query.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }.joined(separator: "&")
        }
        return URL(string: text) ?? base
    }

    private func request(_ url: URL, method: String, authenticated: Bool = true) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated { request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key") }
        return request
    }

    func data(_ path: String, query: [(String, String)] = [], authenticated: Bool = true) async throws -> Data {
        try await send(request(url(path, query: query), method: "GET", authenticated: authenticated))
    }

    private func get<T: Decodable>(_ path: String, query: [(String, String)] = [],
                                   authenticated: Bool = true) async throws -> T {
        try Self.decode(T.self, try await data(path, query: query, authenticated: authenticated))
    }

    /// Anything that isn't the expected JSON (a login page, a proxy's error page) is "not Seerr".
    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw SeerrError.notSeerr
        }
    }

    private func post(_ path: String, body: some Encodable) async throws {
        var request = request(url(path), method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        _ = try await send(request)
    }

    private func raw(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SeerrError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw SeerrError.notSeerr }
        return (data, http)
    }

    private func csrfTokens(refresh: Bool) async throws -> SeerrCSRFTokens? {
        if !refresh, let cached = await csrfCache.cached(for: base) {
            return cached
        }
        let (_, http) = try await raw(request(url("status"), method: "GET", authenticated: false))
        let tokens = http.value(forHTTPHeaderField: "Set-Cookie")
            .flatMap(SeerrCSRFTokens.parse(setCookie:))
        if tokens != nil || (200..<300).contains(http.statusCode) {
            await csrfCache.store(tokens, for: base)
        }
        return tokens
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let method = (request.httpMethod ?? "GET").uppercased()
        let data: Data
        let http: HTTPURLResponse
        if method == "GET" || method == "HEAD" || method == "OPTIONS" {
            (data, http) = try await raw(request)
        } else {
            let tokens = try await csrfTokens(refresh: false)
            var result = try await raw(tokens.map { $0.apply(to: request) } ?? request)
            if result.1.statusCode == 403 {
                let fresh = try await csrfTokens(refresh: true)
                if fresh != tokens {
                    result = try await raw(fresh.map { $0.apply(to: request) } ?? request)
                }
            }
            (data, http) = result
        }
        switch http.statusCode {
        case 200..<300: return data
        case 401: throw SeerrError.unauthorized
        default:
            // Never echo the body itself: only Seerr's own `message`/`error` field, which names
            // the problem ("Request already exists", a quota) and carries no credentials.
            let message = (try? JSONDecoder().decode(MessageDTO.self, from: data))?.text
            throw SeerrError.server(status: http.statusCode, message: message)
        }
    }
}

// MARK: - Wire types

nonisolated private struct StatusDTO: Decodable { let version: String }

nonisolated private struct UserDTO: Decodable {
    let id: Int
    let displayName: String?
    let username: String?
    let plexUsername: String?
    let jellyfinUsername: String?
    let email: String?
}

nonisolated private struct MessageDTO: Decodable {
    let message: String?
    let error: String?
    var text: String? {
        [message, error].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}

nonisolated private struct RequestBody: Encodable {
    let mediaType: String
    let mediaId: Int
    let seasons: [Int]?
    let serverId: Int?
    let profileId: Int?
    let is4k: Bool?

    init(mediaType: String, mediaId: Int, seasons: [Int]?, quality: SeerrQualityOption?) {
        self.mediaType = mediaType
        self.mediaId = mediaId
        self.seasons = seasons
        serverId = quality?.serverID
        profileId = quality?.profileID
        is4k = quality.map(\.is4K)
    }
}

nonisolated private struct ServiceServerDTO: Decodable {
    let id: Int
    let is4k: Bool?
    let isDefault: Bool?
    let activeProfileId: Int?
}

nonisolated private struct ServiceDetailDTO: Decodable {
    struct Profile: Decodable { let id: Int; let name: String }
    let profiles: [Profile]?
}

nonisolated private struct MediaInfoDTO: Decodable {
    struct SeasonDTO: Decodable {
        let seasonNumber: Int
        let status: Int?
        let status4k: Int?
    }
    struct RequestDTO: Decodable {
        let status: Int?
        let is4k: Bool?
        let seasons: [SeasonDTO]?
    }
    let status: Int?
    let status4k: Int?
    let seasons: [SeasonDTO]?
    let requests: [RequestDTO]?

    var effectiveAvailability: SeerrAvailability {
        SeerrAvailability.combined(
            SeerrAvailability(mediaStatus: status.flatMap(SeerrMediaStatus.init(rawValue:))),
            SeerrAvailability(mediaStatus: status4k.flatMap(SeerrMediaStatus.init(rawValue:)))
        )
    }
}

nonisolated private struct SearchPageDTO: Decodable {
    let results: [ResultDTO]
}

/// One search hit. Movies carry `title`/`releaseDate`, shows `name`/`firstAirDate`; people are skipped.
nonisolated private struct ResultDTO: Decodable {
    let id: Int
    let mediaType: String?
    let title: String?
    let name: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let mediaInfo: MediaInfoDTO?

    var seerrTitle: SeerrTitle? { seerrTitle(defaultKind: nil) }

    func seerrTitle(defaultKind: SeerrTitle.Kind?) -> SeerrTitle? {
        guard let kind = mediaType.flatMap(SeerrTitle.Kind.init(rawValue:)) ?? (mediaType == nil ? defaultKind : nil),
              let name = title ?? self.name, !name.isEmpty else { return nil }
        return SeerrTitle(tmdbID: id, kind: kind, title: name, overview: overview,
                          posterPath: posterPath, backdropPath: backdropPath,
                          releaseDate: kind == .movie ? releaseDate : firstAirDate,
                          availability: mediaInfo?.effectiveAvailability ?? .requestable)
    }
}

nonisolated private struct VideosDTO: Decodable {
    struct Video: Decodable { let key: String?; let site: String?; let type: String? }
    let relatedVideos: [Video]?
}

nonisolated private struct MovieDetailsDTO: Decodable {
    let mediaInfo: MediaInfoDTO?
}

nonisolated private struct TvDetailsDTO: Decodable {
    struct SeasonDTO: Decodable {
        let seasonNumber: Int
        let name: String?
        let episodeCount: Int?
    }
    let seasons: [SeasonDTO]?
    let mediaInfo: MediaInfoDTO?
}
