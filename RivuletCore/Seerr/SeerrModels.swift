// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Seerr's request statuses and the rules for what can be requested.
// Pure values, so the status logic is tested without a server.

import Foundation

/// Seerr's `MediaStatus` (server/constants/media.ts). Its published OpenAPI spec is out of date:
/// 6 is Blocklisted and 7 Deleted in the server code, which is what the server sends.
nonisolated enum SeerrMediaStatus: Int, Sendable {
    case unknown = 1, pending, processing, partiallyAvailable, available, blocklisted, deleted
}

/// Seerr's `MediaRequestStatus`.
nonisolated enum SeerrRequestStatus: Int, Sendable {
    case pending = 1, approved, declined, failed, completed
}

/// What the app can do with a title or a season.
nonisolated enum SeerrAvailability: Equatable, Sendable {
    case requestable
    case requested
    case processing
    case partiallyAvailable
    case available
    case blocklisted

    /// No status, Unknown and Deleted all mean nothing is on its way, so it can be requested again.
    init(mediaStatus: SeerrMediaStatus?) {
        switch mediaStatus {
        case nil, .unknown, .deleted: self = .requestable
        case .pending: self = .requested
        case .processing: self = .processing
        case .partiallyAvailable: self = .partiallyAvailable
        case .available: self = .available
        case .blocklisted: self = .blocklisted
        }
    }

    fileprivate var precedence: Int {
        switch self {
        case .requestable: 0
        case .blocklisted: 1
        case .requested: 2
        case .processing: 3
        case .partiallyAvailable: 4
        case .available: 5
        }
    }

    /// A movie, or a season, that can still be asked for.
    var canRequest: Bool { self == .requestable }

    /// The tile badge. Requestable titles carry none: the section's header says what they are.
    var badge: String? {
        switch self {
        case .requestable: nil
        case .requested: String(localized: "Requested")
        case .processing: String(localized: "Processing")
        case .partiallyAvailable: String(localized: "Partially Available")
        case .available: String(localized: "Available")
        case .blocklisted: String(localized: "Unavailable")
        }
    }
}

/// A title's or season's state in HD and in 4K. Seerr tracks and requests the two apart, so one
/// being on its way never stands in the way of the other.
nonisolated struct SeerrStatus: Equatable, Sendable {
    var standard: SeerrAvailability
    var fourK: SeerrAvailability

    init(_ standard: SeerrAvailability, fourK: SeerrAvailability = .requestable) {
        self.standard = standard
        // Seerr rejects every request when the media record itself is blocklisted.
        self.fourK = standard == .blocklisted ? .blocklisted : fourK
    }

    subscript(is4K is4K: Bool) -> SeerrAvailability {
        get { is4K ? fourK : standard }
        set { if is4K { fourK = newValue } else { standard = newValue } }
    }

    /// The further along of the two, for a badge.
    var combined: SeerrAvailability { standard.precedence >= fourK.precedence ? standard : fourK }

    /// Whether it can still be asked for in one of `classes` (false HD, true 4K).
    func canRequest(in classes: Set<Bool>) -> Bool { classes.contains { self[is4K: $0].canRequest } }

    /// What to show someone who can request in `classes`: requestable while any of them is open.
    func shown(for classes: Set<Bool>) -> SeerrAvailability { canRequest(in: classes) ? .requestable : combined }
}

/// A movie or show from Seerr's search.
nonisolated struct SeerrTitle: Equatable, Sendable {
    enum Kind: String, Sendable { case movie, tv }

    let tmdbID: Int
    let kind: Kind
    let title: String
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    /// "2021-10-22" for a movie, the first air date for a show.
    let releaseDate: String?
    var availability: SeerrAvailability

    /// Search shows only what is worth requesting: a title Seerr already reports as Available is
    /// in the library, so the library's own results show it.
    static func requestable(_ titles: [SeerrTitle]) -> [SeerrTitle] {
        titles.filter { $0.availability != .available }
    }
}

/// A show as its detail page needs it: its own state and its seasons'.
nonisolated struct SeerrShow: Equatable, Sendable {
    var status: SeerrStatus
    var seasons: [SeerrSeason]

    init(status: SeerrStatus, seasons: [SeerrSeason]) {
        self.status = status
        self.seasons = status.standard == .blocklisted ? seasons.map {
            SeerrSeason(number: $0.number, name: $0.name, episodeCount: $0.episodeCount, status: SeerrStatus(.blocklisted))
        } : seasons
    }

    /// Request while any season can still be asked for in `classes`, otherwise the show's own state.
    /// An announced show with no seasons yet stays at its own state.
    func shown(for classes: Set<Bool>) -> SeerrAvailability {
        guard !seasons.isEmpty else { return status.shown(for: classes) }
        if seasons.contains(where: { $0.status.canRequest(in: classes) }) { return .requestable }
        return status.combined == .requestable ? .requested : status.combined
    }

    /// The seasons among `numbers` (all when nil) that can be asked for in HD or 4K.
    func open(_ numbers: [Int]?, is4K: Bool) -> [Int] {
        seasons.filter { $0.status[is4K: is4K].canRequest && numbers?.contains($0.number) != false }.map(\.number)
    }

    /// The show once `numbers` are asked for.
    func requested(_ numbers: [Int], is4K: Bool) -> SeerrShow {
        var show = self
        for index in show.seasons.indices where numbers.contains(show.seasons[index].number) {
            show.seasons[index].status[is4K: is4K] = .requested
        }
        if show.status[is4K: is4K] == .requestable { show.status[is4K: is4K] = .requested }
        return show
    }
}

/// One season of a show, with what Seerr knows about it.
nonisolated struct SeerrSeason: Equatable, Sendable {
    let number: Int
    let name: String
    let episodeCount: Int?
    var status: SeerrStatus
}

nonisolated enum SeerrSeasons {
    /// Each season's state, from the show's seasons, the media's per-season status, and the
    /// requests that name it. Specials (season 0) are left out, as Seerr's own page does.
    /// A season named in a live request (pending or approved) is Requested even before Seerr's
    /// media record catches up; a declined or failed request does not hold it.
    static func merge(seasons: [(number: Int, name: String, episodeCount: Int?)],
                      status: [Int: SeerrStatus],
                      requested: Set<Int>, requested4K: Set<Int>) -> [SeerrSeason] {
        seasons
            .filter { $0.number > 0 }
            .sorted { $0.number < $1.number }
            .map { season in
                var status = status[season.number] ?? SeerrStatus(.requestable)
                if status.standard == .requestable, requested.contains(season.number) { status.standard = .requested }
                if status.fourK == .requestable, requested4K.contains(season.number) { status.fourK = .requested }
                return SeerrSeason(number: season.number, name: season.name,
                                   episodeCount: season.episodeCount, status: status)
            }
    }
}

/// The signed-in Seerr user, and what Seerr's permission bits (server/lib/permissions.ts) let them ask for.
nonisolated struct SeerrUser: Equatable, Sendable {
    let id: Int
    let name: String
    let permissions: Int

    private func has(any bits: Int) -> Bool { permissions & (2 | bits) != 0 }

    /// Seerr ignores a server or profile named by anyone without Manage Requests or Advanced Requests.
    var choosesProfile: Bool { has(any: 16 | 8192) }

    /// Seerr refuses a request from anyone without the right to it, and 4K has its own.
    func requests(_ kind: SeerrTitle.Kind, is4K: Bool) -> Bool {
        is4K ? has(any: 1024 | (kind == .movie ? 2048 : 4096)) : has(any: 32 | (kind == .movie ? 262_144 : 524_288))
    }
}

/// One quality profile on one Radarr or Sonarr server that Seerr requests through.
nonisolated struct SeerrQualityOption: Equatable, Sendable {
    let serverID: Int
    let profileID: Int
    let name: String
    /// Set when another server has a profile of the same name.
    var serverName: String?
    let is4K: Bool
    /// Seerr's own choice in HD or 4K. It is requested without naming a server or profile, which leaves
    /// Seerr's override rules and its anime profile in charge.
    let isDefault: Bool

    struct Server: Sendable {
        let id: Int
        var name: String?
        let is4K: Bool
        let isDefault: Bool
        let activeProfileID: Int?
    }

    /// What `user` can request `kind` in: every profile of every server for someone who may choose,
    /// else only Seerr's defaults. HD comes before 4K, each with its default first. A server whose
    /// profiles couldn't be read is left out.
    static func options(servers: [Server], profiles: [Int: [(id: Int, name: String)]],
                        user: SeerrUser, kind: SeerrTitle.Kind) -> [SeerrQualityOption] {
        var options: [SeerrQualityOption] = []
        for server in servers where user.requests(kind, is4K: server.is4K) {
            for profile in profiles[server.id] ?? [] {
                let isDefault = server.isDefault && server.activeProfileID == profile.id
                guard isDefault || user.choosesProfile else { continue }
                options.append(SeerrQualityOption(serverID: server.id, profileID: profile.id, name: profile.name,
                                                  serverName: server.name, is4K: server.is4K, isDefault: isDefault))
            }
        }
        let all = options
        for index in options.indices where !all.contains(where: {
            $0.name == all[index].name && $0.is4K == all[index].is4K && $0.serverID != all[index].serverID
        }) {
            options[index].serverName = nil
        }
        return options.sorted { a, b in
            if a.is4K != b.is4K { return !a.is4K }
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The menu row: "HD-1080p", "Ultra-HD · 4K", with Seerr's default marked.
    var title: String {
        let named = serverName.map { "\(name) · \($0)" } ?? name
        let base = is4K ? String(localized: "\(named) · 4K") : named
        return isDefault ? String(localized: "\(base) (Default)") : base
    }
}
