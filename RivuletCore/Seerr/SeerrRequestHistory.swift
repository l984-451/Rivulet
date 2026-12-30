// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The requests of the signed-in Seerr user, newest first, with each one's state. "Clear Available" hides the requests already in the library from this list only:
// the ids are kept on this device, and Seerr itself is unchanged.

import Foundation

/// One request from Seerr's `user/{id}/requests`. Seerr sends no title with a request; the
/// caller fills `title` from the movie or show's own details.
nonisolated struct SeerrUserRequest: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case pending, approved, processing, partiallyAvailable, available, declined, failed
    }

    let id: Int
    let kind: SeerrTitle.Kind
    let tmdbID: Int
    let state: State
    let requestedAt: Date?
    var title: String?

    /// The request's own status decides while it is waiting or was turned down; once approved,
    /// the media's status (4K's for a 4K request) says how far it got.
    static func state(request: SeerrRequestStatus?, media: SeerrMediaStatus?) -> State {
        switch request {
        case .declined: return .declined
        case .failed: return .failed
        default: break
        }
        switch media {
        case .available: return .available
        case .partiallyAvailable: return .partiallyAvailable
        case .processing: return .processing
        default: break
        }
        switch request {
        case .completed: return .available
        case .approved: return .approved
        default: return .pending
        }
    }

    /// "2026-11-12T18:04:31.000Z", with or without the fraction.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = precise.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}

extension SeerrUserRequest.State {
    var label: String {
        switch self {
        case .pending: String(localized: "Pending")
        case .approved: String(localized: "Approved")
        case .processing: String(localized: "Processing")
        case .partiallyAvailable: String(localized: "Partially Available")
        case .available: String(localized: "Available")
        case .declined: String(localized: "Declined")
        case .failed: String(localized: "Failed")
        }
    }

    var symbolName: String {
        switch self {
        case .pending, .approved, .processing: "clock"
        case .partiallyAvailable, .available: "checkmark.circle"
        case .declined, .failed: "xmark.circle"
        }
    }
}

/// The ids "Clear Available" hid, per Seerr server (request ids are only unique on one server).
nonisolated struct SeerrRequestHistory {
    static let hiddenKey = "seerrHiddenRequests"

    let defaults: UserDefaults
    let server: String

    init(defaults: UserDefaults = .standard, server: String) {
        self.defaults = defaults
        self.server = server
    }

    var hiddenIDs: Set<Int> {
        let all = defaults.dictionary(forKey: Self.hiddenKey) as? [String: [Int]] ?? [:]
        return Set(all[server] ?? [])
    }

    /// The requests to list: everything but what was hidden, newest first.
    func visible(_ requests: [SeerrUserRequest]) -> [SeerrUserRequest] {
        Self.visible(requests, hidden: hiddenIDs)
    }

    static func visible(_ requests: [SeerrUserRequest], hidden: Set<Int>) -> [SeerrUserRequest] {
        requests
            .filter { !hidden.contains($0.id) }
            .sorted { ($0.requestedAt ?? .distantPast, $0.id) > ($1.requestedAt ?? .distantPast, $1.id) }
    }

    /// Whether Clear Available has anything to hide.
    static func hasAvailable(_ requests: [SeerrUserRequest], hidden: Set<Int>) -> Bool {
        requests.contains { $0.state == .available && !hidden.contains($0.id) }
    }

    /// Hides every request now Available. Only ids still listed by Seerr are kept, so the stored
    /// set never outgrows the server's own list.
    func clearAvailable(from requests: [SeerrUserRequest]) {
        let listed = Set(requests.map(\.id))
        let keep = hiddenIDs.intersection(listed)
        let hide = keep.union(requests.filter { $0.state == .available }.map(\.id))
        var all = defaults.dictionary(forKey: Self.hiddenKey) as? [String: [Int]] ?? [:]
        all[server] = hide.sorted()
        defaults.set(all, forKey: Self.hiddenKey)
    }
}

nonisolated private struct RequestPageDTO: Decodable {
    struct MediaDTO: Decodable {
        let tmdbId: Int?
        let mediaType: String?
        let status: Int?
        let status4k: Int?
    }
    struct RequestDTO: Decodable {
        let id: Int
        let status: Int?
        let type: String?
        let is4k: Bool?
        let createdAt: String?
        let media: MediaDTO?
    }
    let results: [RequestDTO]
}

nonisolated private struct NameDTO: Decodable {
    let title: String?
    let name: String?
}

extension SeerrClient {
    /// The user's latest requests, titles not yet filled.
    func myRequests(take: Int = 50) async throws -> [SeerrUserRequest] {
        let user = try await me()
        return try Self.userRequests(fromPage: try await data("user/\(user.id)/requests",
                                                              query: [("take", "\(take)"), ("skip", "0")]))
    }

    /// A movie or show's name, for a request (Seerr sends none with it).
    func title(_ kind: SeerrTitle.Kind, _ tmdbID: Int) async throws -> String? {
        try Self.title(fromDetails: try await data("\(kind.rawValue)/\(tmdbID)"))
    }

    /// A request page's entries. One without a TMDB id or a known type is skipped.
    static func userRequests(fromPage data: Data) throws -> [SeerrUserRequest] {
        guard let page = try? JSONDecoder().decode(RequestPageDTO.self, from: data) else { throw SeerrError.notSeerr }
        return page.results.compactMap { request in
            guard let kind = (request.type ?? request.media?.mediaType).flatMap(SeerrTitle.Kind.init(rawValue:)),
                  let tmdbID = request.media?.tmdbId else { return nil }
            let mediaStatus = (request.is4k == true ? request.media?.status4k : request.media?.status)
                .flatMap(SeerrMediaStatus.init(rawValue:))
            return SeerrUserRequest(
                id: request.id, kind: kind, tmdbID: tmdbID,
                state: SeerrUserRequest.state(request: request.status.flatMap(SeerrRequestStatus.init(rawValue:)),
                                              media: mediaStatus),
                requestedAt: SeerrUserRequest.date(request.createdAt))
        }
    }

    /// A movie's `title` or a show's `name`.
    static func title(fromDetails data: Data) throws -> String? {
        guard let details = try? JSONDecoder().decode(NameDTO.self, from: data) else { throw SeerrError.notSeerr }
        return [details.title, details.name].compactMap { $0 }.first { !$0.isEmpty }
    }
}
