// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  TraktClient.swift
//  Rivulet
//
//  Trakt device sign-in, token refresh, scrobbling and the viewer's watchlist.
//  The app registration comes from the gitignored Secrets.swift; empty values
//  hide Trakt. Tokens are kept in the Keychain by TraktAccount.
//

import Foundation

nonisolated enum TraktConfig {
    static var clientID: String { Secrets.traktClientID.trimmingCharacters(in: .whitespaces) }
    static var clientSecret: String { Secrets.traktClientSecret.trimmingCharacters(in: .whitespaces) }
    static var isConfigured: Bool { !clientID.isEmpty && !clientSecret.isEmpty }
}

nonisolated struct TraktTokens: Codable, Equatable, Sendable {
    var access: String
    var refresh: String
    var expiresAt: Date

    func needsRefresh(now: Date = Date()) -> Bool { expiresAt.timeIntervalSince(now) < 3600 }
    static let keychainKey = "traktTokens"
    var encoded: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }

    static func decode(_ text: String?) -> TraktTokens? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TraktTokens.self, from: data)
    }

    static func from(_ json: [String: Any], now: Date = Date()) -> TraktTokens? {
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String else { return nil }
        let lifetime = Self.number(json["expires_in"]) ?? 86400
        let created = Self.number(json["created_at"])
        let start = created.map { Date(timeIntervalSince1970: $0) } ?? now
        return TraktTokens(access: access, refresh: refresh, expiresAt: start.addingTimeInterval(lifetime))
    }

    fileprivate static func number(_ value: Any?) -> Double? {
        (value as? Double) ?? (value as? Int).map(Double.init)
    }
}

nonisolated enum TraktTokenUpdate: Equatable, Sendable {
    /// The expected token was still current and the supplied replacement was stored.
    case stored(TraktTokens?)
    /// Sign-out or a newer login won the race; the old request must not continue.
    case changed(TraktTokens?)
}

nonisolated struct TraktTitle: Sendable, Equatable {
    let title: String
    let year: Int?
    let tmdb: Int?
    let imdb: String?
    let tvdb: Int?

    var externalIDs: [String: String] {
        var ids: [String: String] = [:]
        if let tmdb { ids["tmdb"] = String(tmdb) }
        if let imdb { ids["imdb"] = imdb }
        if let tvdb { ids["tvdb"] = String(tvdb) }
        return ids
    }
}

nonisolated struct TraktDeviceCode: Sendable, Equatable {
    let deviceCode: String
    let userCode: String
    let verificationURL: URL
    let expiresIn: TimeInterval
    let interval: TimeInterval
    var activationURL: URL { verificationURL.appending(component: userCode) }
}

nonisolated struct TraktWatchlistEntry: Sendable, Equatable {
    let kind: MediaKind
    let title: TraktTitle

    var match: TitleMatch {
        TitleMatch(kind: kind, externalIDs: title.externalIDs, plexGUID: nil)
    }
}

actor TraktClient {
    enum Kind: String, Sendable { case movies, shows }

    enum PollResult: Equatable, Sendable {
        case pending
        case slowDown
        case signedIn(TraktTokens)
        case failed
    }

    enum ScrobbleAction: String, Sendable { case start, stop }

    private struct WatchlistCacheKey: Hashable {
        let kind: Kind
        let access: String
    }

    static let shared = TraktClient()
    static let host = URL(string: "https://api.trakt.tv")!

    private let session: URLSession
    private let clientID: @Sendable () -> String
    private let clientSecret: @Sendable () -> String
    private let load: @Sendable () async -> TraktTokens?
    private let save: @Sendable (TraktTokens?) async -> Void
    private let compareAndSave: @Sendable (TraktTokens, TraktTokens?) async -> TraktTokenUpdate
    private let accountGeneration: @Sendable () async -> Int
    private var refreshing: (refreshToken: String, task: Task<TraktTokenUpdate?, Never>)?
    private var refreshGeneration = 0
    private var watchlistCache: [WatchlistCacheKey: (at: Date, entries: [TraktWatchlistEntry])] = [:]

    init(session: URLSession = .shared,
         clientID: @escaping @Sendable () -> String = { TraktConfig.clientID },
         clientSecret: @escaping @Sendable () -> String = { TraktConfig.clientSecret },
         load: @escaping @Sendable () async -> TraktTokens? = {
             await MainActor.run { TraktTokens.decode(KeychainHelper.get(TraktTokens.keychainKey)) }
         },
         save: @escaping @Sendable (TraktTokens?) async -> Void = { tokens in
             await MainActor.run { TraktAccount.shared.store(tokens) }
         },
         compareAndSave: @escaping @Sendable (TraktTokens, TraktTokens?) async -> TraktTokenUpdate = { expected, fresh in
             await MainActor.run { TraktAccount.shared.storeIfCurrent(expected, fresh) }
         },
         accountGeneration: @escaping @Sendable () async -> Int = {
             await MainActor.run { TraktAccount.shared.generation }
         }) {
        self.session = session
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.load = load
        self.save = save
        self.compareAndSave = compareAndSave
        self.accountGeneration = accountGeneration
    }

    // MARK: - Sign-in

    func deviceCode() async -> TraktDeviceCode? {
        guard let (status, json) = await send("oauth/device/code", body: ["client_id": clientID()], token: nil),
              status == 200, let json = json as? [String: Any],
              let device = json["device_code"] as? String, let user = json["user_code"] as? String,
              let page = (json["verification_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return TraktDeviceCode(deviceCode: device, userCode: user, verificationURL: page,
                               expiresIn: TraktTokens.number(json["expires_in"]) ?? 600,
                               interval: max(TraktTokens.number(json["interval"]) ?? 5, 1))
    }

    func poll(_ code: TraktDeviceCode,
              store: (@Sendable (TraktTokens) async -> Bool)? = nil) async -> PollResult {
        let body = ["code": code.deviceCode, "client_id": clientID(), "client_secret": clientSecret()]
        guard let (status, json) = await send("oauth/device/token", body: body, token: nil) else { return .pending }
        switch status {
        case 200:
            guard let tokens = (json as? [String: Any]).flatMap({ TraktTokens.from($0) }) else { return .failed }
            if let store {
                guard await store(tokens) else { return .failed }
            } else {
                await save(tokens)
            }
            return .signedIn(tokens)
        case 400: return .pending
        case 429: return .slowDown
        default: return .failed
        }
    }

    func revoke(_ tokens: TraktTokens) async {
        _ = await send("oauth/revoke", body: ["token": tokens.access, "client_id": clientID(),
                                              "client_secret": clientSecret()], token: nil)
    }

    func username(with tokens: TraktTokens? = nil, accountGeneration: Int? = nil) async -> String? {
        guard let (status, json, _) = await authorized("users/settings", tokens: tokens,
                                                       accountGeneration: accountGeneration) else { return "" }
        guard status == 200 else { return nil }
        let user = (json as? [String: Any])?["user"] as? [String: Any]
        return (user?["username"] as? String) ?? ""
    }

    // MARK: - Scrobble

    @discardableResult
    func scrobble(_ action: ScrobbleAction, body: [String: any Sendable], progress: Double,
                  accountGeneration: Int? = nil) async -> Bool {
        var payload = body
        payload["progress"] = (progress * 100).rounded() / 100
        guard let (status, _, _) = await authorized("scrobble/\(action.rawValue)", method: "POST", body: payload,
                                                       accountGeneration: accountGeneration) else { return false }
        return status == 201 || status == 409
    }

    // MARK: - Watchlist

    /// The viewer's actual Trakt watchlist: movies then shows, in Trakt's returned order.
    /// The short cache is account-scoped and prevents every Discover appearance refetching both lists.
    func watchlist(now: Date = Date(), limit: Int = 50, force: Bool = false,
                   accountGeneration: Int? = nil) async -> [TraktWatchlistEntry] {
        async let movies = watchlistKind(.movies, now: now, force: force, accountGeneration: accountGeneration)
        async let shows = watchlistKind(.shows, now: now, force: force, accountGeneration: accountGeneration)
        let (movieEntries, showEntries) = await (movies, shows)
        guard await isCurrent(accountGeneration) else { return [] }
        return Array((movieEntries + showEntries).prefix(max(limit, 0)))
    }

    private func watchlistKind(_ kind: Kind, now: Date, force: Bool,
                               accountGeneration: Int?) async -> [TraktWatchlistEntry] {
        guard let stored = await load(), await isCurrent(accountGeneration) else { return [] }
        let initialKey = WatchlistCacheKey(kind: kind, access: stored.access)
        if !force, let cached = watchlistCache[initialKey], now.timeIntervalSince(cached.at) < 300 {
            return cached.entries
        }
        let query = [URLQueryItem(name: "extended", value: "full")]
        guard let (status, json, access) = await authorized("sync/watchlist/\(kind.rawValue)", query: query,
                                                               accountGeneration: accountGeneration),
              status == 200, let list = json as? [[String: Any]] else { return [] }
        let key = WatchlistCacheKey(kind: kind, access: access)
        if !force, let cached = watchlistCache[key], now.timeIntervalSince(cached.at) < 300 {
            return cached.entries
        }
        let mediaKind: MediaKind = kind == .movies ? .movie : .show
        let entries = Self.titles(list).map { TraktWatchlistEntry(kind: mediaKind, title: $0) }
        watchlistCache[key] = (now, entries)
        return entries
    }

    /// Trakt wraps watchlist rows in `movie` or `show`; recommendations and history use the same shape.
    static func titles(_ list: [[String: Any]]) -> [TraktTitle] {
        list.compactMap { entry in
            let object = (entry["movie"] as? [String: Any]) ?? (entry["show"] as? [String: Any]) ?? entry
            guard let title = object["title"] as? String else { return nil }
            let ids = object["ids"] as? [String: Any] ?? [:]
            return TraktTitle(title: title, year: object["year"] as? Int,
                              tmdb: ids["tmdb"] as? Int, imdb: ids["imdb"] as? String, tvdb: ids["tvdb"] as? Int)
        }
    }

    // MARK: - Requests

    private func authorized(_ path: String, method: String = "GET", query: [URLQueryItem] = [],
                            body: [String: any Sendable]? = nil, tokens given: TraktTokens? = nil,
                            accountGeneration: Int? = nil)
    async -> (status: Int, json: Any?, access: String)? {
        if let given {
            guard let result = await send(path, method: method, query: query, body: body, token: given.access,
                                          accountGeneration: accountGeneration) else { return nil }
            return (result.0, result.1, given.access)
        }
        guard var tokens = await load(), await isCurrent(accountGeneration) else { return nil }
        if tokens.needsRefresh() {
            guard let outcome = await refreshed(from: tokens, accountGeneration: accountGeneration),
                  case .stored(let fresh) = outcome, let fresh, await isCurrent(accountGeneration) else { return nil }
            tokens = fresh
        }
        guard let first = await send(path, method: method, query: query, body: body, token: tokens.access,
                                     accountGeneration: accountGeneration) else { return nil }
        if first.0 != 401 { return (first.0, first.1, tokens.access) }
        guard let outcome = await refreshed(from: tokens, accountGeneration: accountGeneration),
              case .stored(let fresh) = outcome, let fresh, await isCurrent(accountGeneration)
        else { return (first.0, first.1, tokens.access) }
        guard let second = await send(path, method: method, query: query, body: body, token: fresh.access,
                                      accountGeneration: accountGeneration) else { return nil }
        return (second.0, second.1, fresh.access)
    }

    private func refreshed(from tokens: TraktTokens, accountGeneration: Int?) async -> TraktTokenUpdate? {
        if let running = refreshing, running.refreshToken == tokens.refresh {
            return await running.task.value
        }
        refreshGeneration += 1
        let generation = refreshGeneration
        let task = Task { () -> TraktTokenUpdate? in
            let body = ["refresh_token": tokens.refresh, "client_id": clientID(), "client_secret": clientSecret(),
                        "redirect_uri": "urn:ietf:wg:oauth:2.0:oob", "grant_type": "refresh_token"]
            guard let (status, json) = await send("oauth/token", body: body, token: nil,
                                                  accountGeneration: accountGeneration) else { return nil }
            if status == 200, let fresh = (json as? [String: Any]).flatMap({ TraktTokens.from($0) }) {
                return await compareAndSave(tokens, fresh)
            }
            guard status == 401 || status == 400 else { return nil }
            return await compareAndSave(tokens, nil)
        }
        refreshing = (tokens.refresh, task)
        let result = await task.value
        if refreshGeneration == generation { refreshing = nil }
        return result
    }

    private func send(_ path: String, method: String = "POST", query: [URLQueryItem] = [],
                      body: [String: any Sendable]?, token: String?,
                      accountGeneration: Int? = nil) async -> (Int, Any?)? {
        guard await isCurrent(accountGeneration) else { return nil }
        var components = URLComponents(url: Self.host.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil && method == "POST" ? "GET" : method
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientID(), forHTTPHeaderField: "trakt-api-key")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        guard await isCurrent(accountGeneration),
              let (data, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (status, data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data))
    }

    private func isCurrent(_ generation: Int?) async -> Bool {
        guard let generation else { return true }
        return await accountGeneration() == generation
    }

    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Rivulet/\(version)"
    }()
}
