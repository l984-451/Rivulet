// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The Seerr REST API (https://docs.seerr.dev/api/seerr-api/), as far as
// requesting needs it: search, a show's seasons, creating a request, plus
// signing in. A call carries either the user's session cookie (signed in with Plex, Jellyfin or Emby:
// requests follow that user's rights and may wait for approval) or the admin API key in `X-Api-Key`
// (requests are made as the Seerr admin and auto-approve).

import Foundation

nonisolated enum SeerrError: LocalizedError, Equatable {
    case notConfigured
    case storage
    case unauthorized
    case signInRefused
    /// The signed-in session is no longer accepted: sign in again.
    case sessionExpired
    case quickConnectTimedOut
    case quickConnectUnavailable
    /// The sign-in answered without a session cookie.
    case noSession
    case notSeerr
    /// The address sends its callers elsewhere, usually from http to https.
    case redirected
    /// Seerr made the request, and Radarr or Sonarr turned it down.
    case requestFailed
    case server(status: Int, message: String?)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            String(localized: "Seerr isn’t set up. Add it in Settings > Servers.")
        case .storage:
            String(localized: "Couldn’t update Seerr settings in Keychain.")
        case .signInRefused:
            String(localized: "Seerr didn’t accept those credentials.")
        case .unauthorized:
            String(localized: "Seerr didn’t accept the API key.")
        case .sessionExpired:
            String(localized: "Your Seerr session has expired. Sign in again in Seerr settings.")
        case .quickConnectTimedOut:
            String(localized: "Quick Connect timed out. Try again.")
        case .quickConnectUnavailable:
            String(localized: "This Seerr server doesn’t offer Quick Connect. Sign in with your user name and password instead.")
        case .noSession:
            String(localized: "Seerr accepted the sign-in but didn’t start a session.")
        case .notSeerr:
            String(localized: "That address didn’t answer like a Seerr server.")
        case .redirected:
            String(localized: "That address redirects to another one. Enter the address Seerr opens at in a browser, including https://.")
        case .requestFailed:
            String(localized: "Seerr has the request but couldn’t pass it on to Radarr or Sonarr. Check it in Seerr.")
        case .server(let status, let message):
            message ?? String(localized: "Seerr answered with an error (\(status)).")
        case .network(let message):
            message
        }
    }
}

extension SeerrError {
    /// Quick Connect failed in a way a password may get past: Seerr refused it (403). Anything else
    /// (unreachable, not Seerr, a Seerr without Quick Connect) is shown as it is, with no password asked.
    nonisolated var offersPasswordAfterQuickConnect: Bool { self == .quickConnectUnavailable }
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

    func clear() {
        entries.removeAll()
    }
}

/// How a call proves who it is.
nonisolated enum SeerrCredential: Equatable, Sendable {
    /// The admin API key, sent as `X-Api-Key`.
    case apiKey(String)
    /// A signed-in user's session, the `Cookie` header value ("connect.sid=…").
    case session(cookie: String)
}

/// A sign-in's result: the session to keep and who it is.
nonisolated struct SeerrSession: Codable, Equatable, Sendable {
    let cookie: String
    let user: String
    var userID: Int?
}

/// A Quick Connect code to enter in Jellyfin, and the secret that follows it.
nonisolated struct SeerrQuickConnect: Equatable, Sendable {
    let code: String
    let secret: String
}

nonisolated struct SeerrClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let base: URL
    let credential: SeerrCredential?
    private let csrfCache: SeerrCSRFCache
    private let transport: Transport
    let canSubmit: @MainActor @Sendable () -> Bool

    init(base: URL, credential: SeerrCredential?,
         csrfCache: SeerrCSRFCache = .shared,
         canSubmit: @escaping @MainActor @Sendable () -> Bool = { !PlexUserProfileManager.shared.isRestrictedProfile },
         transport: @escaping Transport = { try await Self.session.data(for: $0) }) {
        self.base = base
        self.credential = credential
        self.canSubmit = canSubmit
        self.csrfCache = csrfCache
        self.transport = transport
    }

    init(base: URL, apiKey: String,
         csrfCache: SeerrCSRFCache = .shared,
         canSubmit: @escaping @MainActor @Sendable () -> Bool = { !PlexUserProfileManager.shared.isRestrictedProfile },
         transport: @escaping Transport = { try await Self.session.data(for: $0) }) {
        self.init(base: base, credential: .apiKey(apiKey), csrfCache: csrfCache, canSubmit: canSubmit, transport: transport)
    }

    /// Sign-in always starts anonymously. Discard replies after switching profiles or editing settings.
    @MainActor static func signInClient(base: URL, stillEditing: @escaping @MainActor @Sendable () -> Bool = { true }) -> SeerrClient {
        let revision = SeerrSettings.revision
        return SeerrClient(base: base, credential: nil, canSubmit: {
            !PlexUserProfileManager.shared.isRestrictedProfile && revision == SeerrSettings.revision && stillEditing()
        })
    }

    /// The client for the saved settings, or nil until Seerr is set up.
    @MainActor static var configured: SeerrClient? {
        guard SeerrCatalog.isAvailable, let creds = SeerrSettings.saved.credentials else { return nil }
        let revision = SeerrSettings.revision
        return SeerrClient(base: creds.base, credential: creds.credential, canSubmit: {
            SeerrCatalog.isAvailable && SeerrSettings.revision == revision
        })
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    // Redirects could forward a Plex token, password or API key to a different endpoint.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    // MARK: - Calls

    /// Checks the address with the unauthenticated status call, then the credential with `auth/me`.
    func check() async throws -> SeerrServerInfo {
        let status: StatusDTO = try await get("status", authenticated: false)
        return SeerrServerInfo(version: status.version, user: try await me().name)
    }

    /// Movies and shows for `query`, in Seerr's order; people are left out.
    func search(_ query: String) async throws -> [SeerrTitle] {
        try Self.titles(fromSearch: try await data("search", query: [("query", query), ("page", "1")]))
    }

    /// A show's state and its seasons'.
    func show(_ tmdbID: Int) async throws -> SeerrShow {
        try Self.show(fromDetails: try await data("tv/\(tmdbID)"))
    }

    /// TMDB's recommendations for the title, for the detail page's More Like This row.
    func recommendations(_ kind: SeerrTitle.Kind, _ tmdbID: Int) async throws -> [SeerrTitle] {
        try Self.titles(fromSearch: try await data("\(kind.rawValue)/\(tmdbID)/recommendations",
                                                   query: [("page", "1")]), defaultKind: kind)
    }

    /// A movie's state.
    func movieStatus(_ tmdbID: Int) async throws -> SeerrStatus {
        try Self.movieStatus(fromDetails: try await data("movie/\(tmdbID)"))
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

    static func movieStatus(fromDetails data: Data) throws -> SeerrStatus {
        try decode(MovieDetailsDTO.self, data).mediaInfo?.availability ?? SeerrStatus(.requestable)
    }

    static func show(fromDetails data: Data) throws -> SeerrShow {
        let show = try decode(TvDetailsDTO.self, data)
        return SeerrShow(status: show.mediaInfo?.availability ?? SeerrStatus(.requestable), seasons: seasons(from: show))
    }

    private static func seasons(from show: TvDetailsDTO) -> [SeerrSeason] {
        let media = show.mediaInfo
        var status: [Int: SeerrStatus] = [:]
        for season in media?.seasons ?? [] {
            status[season.seasonNumber] = SeerrStatus(SeerrAvailability(season.status, downloading: false),
                                                      fourK: SeerrAvailability(season.status4k, downloading: false))
        }
        let live: Set<SeerrRequestStatus> = [.pending, .approved]
        func requested(is4K: Bool) -> Set<Int> {
            var numbers = Set<Int>()
            for request in media?.requests ?? [] where (request.is4k ?? false) == is4K {
                guard let state = request.status.flatMap(SeerrRequestStatus.init(rawValue:)), live.contains(state) else { continue }
                for season in request.seasons ?? [] {
                    let seasonState = season.status.flatMap(SeerrRequestStatus.init(rawValue:)) ?? .pending
                    if live.contains(seasonState) { numbers.insert(season.seasonNumber) }
                }
            }
            return numbers
        }
        return SeerrSeasons.merge(
            seasons: (show.seasons ?? []).map { ($0.seasonNumber, $0.name ?? "", $0.episodeCount) },
            status: status, requested: requested(is4K: false), requested4K: requested(is4K: true))
    }

    /// No `quality`, or Seerr's default, leaves the server and profile to Seerr. The request's state, as Seerr
    /// set it: Pending when the signed-in user's requests wait for approval.
    @discardableResult
    func requestMovie(_ tmdbID: Int, quality: SeerrQualityOption? = nil) async throws -> SeerrRequestStatus {
        try await submit(RequestBody(mediaType: "movie", mediaId: tmdbID, seasons: nil, quality: quality))
    }

    @discardableResult
    func requestShow(_ tmdbID: Int, seasons: [Int], quality: SeerrQualityOption? = nil) async throws -> SeerrRequestStatus {
        try await submit(RequestBody(mediaType: "tv", mediaId: tmdbID, seasons: seasons, quality: quality))
    }

    private func submit(_ body: RequestBody) async throws -> SeerrRequestStatus {
        let data = try await send(jsonRequest("request", body: body))
        let created = try Self.decode(CreatedRequestDTO.self, data)
        guard created.id > 0, created.media.tmdbId == body.mediaId,
              created.type == body.mediaType, created.is4k == (body.is4k ?? false),
              let status = SeerrRequestStatus(rawValue: created.status) else { throw SeerrError.notSeerr }
        guard status != .failed else { throw SeerrError.requestFailed }
        guard [.pending, .approved, .completed].contains(status) else { throw SeerrError.notSeerr }
        return status
    }

    // MARK: - Signing in

    /// Signs in with the Plex account's token (Overseerr, Jellyseerr set up for Plex).
    func signInWithPlex(token: String) async throws -> SeerrSession {
        try await signIn("auth/plex", body: ["authToken": token])
    }

    /// Signs in with a Jellyfin or Emby user (Jellyseerr). The password goes in this one request only.
    func signInWithJellyfin(username: String, password: String) async throws -> SeerrSession {
        try await signIn("auth/jellyfin", body: ["username": username, "password": password])
    }

    /// Starts Jellyfin Quick Connect. A Seerr set up for Plex or Emby refuses it.
    func quickConnectInitiate() async throws -> SeerrQuickConnect {
        do {
            return try Self.quickConnect(fromInitiate: try await send(
                jsonRequest("auth/jellyfin/quickconnect/initiate", body: [String: String](), authenticated: false)))
        } catch SeerrError.server(status: 403, _) {
            throw SeerrError.quickConnectUnavailable
        }
    }

    /// Whether the code has been entered in Jellyfin yet.
    func quickConnectCheck(secret: String) async throws -> Bool {
        try Self.quickConnectAuthenticated(fromCheck: try await data(
            "auth/jellyfin/quickconnect/check", query: [("secret", secret)], authenticated: false))
    }

    func me() async throws -> SeerrUser {
        let me: UserDTO = try await get("auth/me")
        return SeerrUser(id: me.id, name: me.name, permissions: me.permissions ?? 0)
    }

    func logout() async throws {
        guard case .session = credential else { return }
        _ = try await send(jsonRequest("auth/logout", body: [String: String]()))
    }

    /// The session, once `quickConnectCheck` has said yes.
    func quickConnectAuthenticate(secret: String) async throws -> SeerrSession {
        try await signIn("auth/jellyfin/quickconnect/authenticate", body: ["secret": secret])
    }

    static func quickConnect(fromInitiate data: Data) throws -> SeerrQuickConnect {
        let dto = try decode(QuickConnectDTO.self, data)
        guard !dto.code.isEmpty, !dto.secret.isEmpty else { throw SeerrError.notSeerr }
        return SeerrQuickConnect(code: dto.code, secret: dto.secret)
    }

    static func quickConnectAuthenticated(fromCheck data: Data) throws -> Bool {
        try decode(QuickConnectCheckDTO.self, data).authenticated
    }

    private func signIn(_ path: String, body: [String: String]) async throws -> SeerrSession {
        let (data, response) = try await exchange(jsonRequest(path, body: body, authenticated: false))
        guard let cookie = Self.sessionCookie(from: response) else { throw SeerrError.noSession }
        let user = try Self.decode(UserDTO.self, data)
        return SeerrSession(cookie: cookie, user: user.name, userID: user.id)
    }

    /// "connect.sid=…" from the answer's `Set-Cookie`, the only cookie Seerr's session needs.
    static func sessionCookie(from response: HTTPURLResponse) -> String? {
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        let url = response.url ?? URL(string: "http://localhost")!
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).first { $0.name == "connect.sid" }
        guard let cookie, !cookie.value.isEmpty else { return nil }
        return "\(cookie.name)=\(cookie.value)"
    }

    /// The quality profiles the signed-in user can request a movie (Radarr) or show (Sonarr) in.
    func qualityOptions(_ kind: SeerrTitle.Kind) async throws -> [SeerrQualityOption] {
        let service = kind == .movie ? "radarr" : "sonarr"
        async let signedIn = me()
        let servers: [ServiceServerDTO] = try await get("service/\(service)")
        guard !servers.isEmpty else { return [] }
        let user = try await signedIn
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
            servers: servers.map { .init(id: $0.id, name: $0.name, is4K: $0.is4k ?? false, isDefault: $0.isDefault ?? false,
                                         activeProfileID: $0.activeProfileId) },
            profiles: profiles, user: user, kind: kind)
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

    /// A session goes as its cookie, a key as `X-Api-Key`; never both.
    func request(_ url: URL, method: String, authenticated: Bool = true) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard authenticated else { return request }
        switch credential {
        case .apiKey(let key): request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        case .session(let cookie): request.setValue(cookie, forHTTPHeaderField: "Cookie")
        case nil: break
        }
        return request
    }

    func jsonRequest(_ path: String, body: some Encodable, authenticated: Bool = true) throws -> URLRequest {
        var request = request(url(path), method: "POST", authenticated: authenticated)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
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

    private func send(_ request: URLRequest) async throws -> Data {
        do {
            return try await exchange(request).data
        } catch SeerrError.sessionExpired {
            if await canSubmit() { await SeerrCatalog.expired(credential, at: base) }
            throw SeerrError.sessionExpired
        }
    }

    /// Seerr answers 403 both to a session it no longer knows and to a user without the right, so a
    /// 403 on a session asks `auth/me`: refused there too, the session is gone. A call that isn't a GET
    /// carries Seerr's CSRF cookies and token, merged with the session cookie, and is tried once more
    /// with fresh ones after a 403.
    private func exchange(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let sentSession = request.value(forHTTPHeaderField: "Cookie") != nil
        let sentKey = request.value(forHTTPHeaderField: "X-Api-Key") != nil
        let method = (request.httpMethod ?? "GET").uppercased()
        var data: Data
        var http: HTTPURLResponse
        if method == "GET" || method == "HEAD" || method == "OPTIONS" {
            (data, http) = try await raw(request)
        } else {
            let tokens = try await csrfTokens(refresh: false)
            guard await canSubmit() else { throw CancellationError() }
            (data, http) = try await raw(tokens.map { $0.apply(to: request) } ?? request)
            if http.statusCode == 403 {
                let fresh = try await csrfTokens(refresh: true)
                if fresh != tokens {
                    guard await canSubmit() else { throw CancellationError() }
                    (data, http) = try await raw(fresh.map { $0.apply(to: request) } ?? request)
                }
            }
        }
        switch http.statusCode {
        case 200..<300: return (data, http)
        case 401 where sentSession: throw SeerrError.sessionExpired
        case 401 where sentKey: throw SeerrError.unauthorized
        case 401: throw SeerrError.signInRefused
        case 403 where sentSession && request.url?.path.hasSuffix("/auth/me") == false:
            if let me = try? await raw(self.request(url("auth/me"), method: "GET")),
               me.1.statusCode == 401 || me.1.statusCode == 403 {
                throw SeerrError.sessionExpired
            }
            throw Self.serverError(http.statusCode, data)
        case 403 where sentSession:
            throw SeerrError.sessionExpired
        // Every known user may read itself, so this is a key Seerr doesn't know.
        case 403 where sentKey && request.url?.path.hasSuffix("/auth/me") == true:
            throw SeerrError.unauthorized
        case 300..<400: throw SeerrError.redirected
        default:
            throw Self.serverError(http.statusCode, data)
        }
    }

    private static func serverError(_ status: Int, _ data: Data) -> SeerrError {
        // Never echo the body itself: only Seerr's own `message`/`error` field, which names
        // the problem ("Request already exists", a quota) and carries no credentials.
        let message = (try? JSONDecoder().decode(MessageDTO.self, from: data))?.text
        return SeerrError.server(status: status, message: message)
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
    let permissions: Int?

    var name: String {
        [displayName, username, plexUsername, jellyfinUsername, email]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "#\(id)"
    }
}

nonisolated private struct QuickConnectDTO: Decodable {
    let code: String
    let secret: String
}

nonisolated private struct QuickConnectCheckDTO: Decodable { let authenticated: Bool }

nonisolated private struct MessageDTO: Decodable {
    let message: String?
    let error: String?
    var text: String? {
        [message, error].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}

nonisolated private struct CreatedRequestDTO: Decodable {
    struct Media: Decodable { let tmdbId: Int }
    let id: Int
    let status: Int
    let type: String
    let is4k: Bool
    let media: Media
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
        let named = quality?.isDefault == false ? quality : nil
        serverId = named?.serverID
        profileId = named?.profileID
        is4k = quality.map(\.is4K)
    }
}

nonisolated private struct ServiceServerDTO: Decodable {
    let id: Int
    let name: String?
    let is4k: Bool?
    let isDefault: Bool?
    let activeProfileId: Int?
}

nonisolated private struct ServiceDetailDTO: Decodable {
    struct Profile: Decodable { let id: Int; let name: String }
    let profiles: [Profile]?
}

private extension SeerrAvailability {
    /// From the number Seerr sends. Its Processing starts when Radarr or Sonarr takes the request, so
    /// Seerr's own pages say Requested until something downloads. It has no downloads by season.
    nonisolated init(_ mediaStatus: Int?, downloading: Bool) {
        self.init(mediaStatus: mediaStatus.flatMap(SeerrMediaStatus.init(rawValue:)))
        if self == .processing, !downloading { self = .requested }
    }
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
    /// What Radarr or Sonarr is downloading for the title.
    let downloadStatus: [DownloadDTO]?
    let downloadStatus4k: [DownloadDTO]?
    struct DownloadDTO: Decodable {}

    var availability: SeerrStatus {
        SeerrStatus(SeerrAvailability(status, downloading: downloadStatus?.isEmpty == false),
                    fourK: SeerrAvailability(status4k, downloading: downloadStatus4k?.isEmpty == false))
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
                          availability: mediaInfo?.availability.combined ?? .requestable)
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

// MARK: - Quick Connect

extension SeerrClient {
    /// Asks `check` every `interval` until the code is entered, then trades the secret for a session.
    /// Nil when `limit` passes first; cancelling the task stops it.
    nonisolated func waitForQuickConnect(secret: String, interval: Duration = .seconds(3), limit: Duration = .seconds(300),
                             sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) })
        async throws -> SeerrSession? {
        var waited: Duration = .zero
        while waited < limit {
            try Task.checkCancellation()
            guard await canSubmit() else { throw CancellationError() }
            if try await quickConnectCheck(secret: secret) {
                try Task.checkCancellation()
                return try await quickConnectAuthenticate(secret: secret)
            }
            try await sleep(interval)
            waited += interval
        }
        return nil
    }
}
