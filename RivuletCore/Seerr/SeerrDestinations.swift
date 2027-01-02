// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Choosing where a request goes: the destination servers (Radarr or Sonarr) among the qualities a user
// can still ask for, then a profile on one of them. The request itself stays `SeerrRequestModel`'s.

import Foundation
import os

/// A Radarr or Sonarr server Seerr requests through, as `service/radarr` lists it.
nonisolated struct SeerrDestination: Equatable, Sendable {
    let id: Int
    let name: String
    let is4K: Bool
    let isDefault: Bool
    let activeProfileID: Int?
}

/// The request popup's content: the servers that still have something to offer, and their profiles.
nonisolated struct SeerrDestinationMenu: Equatable, Sendable {
    /// HD first, the default one first among each, else in Seerr's order.
    let servers: [SeerrDestination]
    private let options: [SeerrQualityOption]

    /// Nil when none of `options` belongs to a known server.
    init?(destinations: [SeerrDestination], options: [SeerrQualityOption]) {
        let offered = Set(options.map(\.serverID))
        let usable = destinations.filter { offered.contains($0.id) }
        guard !usable.isEmpty else { return nil }
        servers = usable.enumerated().sorted { a, b in
            if a.element.is4K != b.element.is4K { return !a.element.is4K }
            if a.element.isDefault != b.element.isDefault { return a.element.isDefault }
            return a.offset < b.offset
        }.map(\.element)
        self.options = options
    }

    /// The server's profiles, its own active one first.
    func profiles(on server: SeerrDestination) -> [SeerrQualityOption] {
        let list = options.filter { $0.serverID == server.id }
        return list.filter { $0.profileID == server.activeProfileID } + list.filter { $0.profileID != server.activeProfileID }
    }

    /// What picking the server alone asks for: its active profile.
    func choice(for server: SeerrDestination) -> SeerrQualityOption? { profiles(on: server).first }

    /// Two or more servers are listed; the only one is the Request row.
    var listsServers: Bool { servers.count >= 2 }

    /// Whether Advanced has a profile to choose.
    var offersProfiles: Bool { servers.contains { profiles(on: $0).count > 1 } }

    /// The server row's label: its name, "(Default)" on the default one, "· 4K" on a 4K one.
    static func title(of server: SeerrDestination) -> String {
        let base = server.is4K ? String(localized: "\(server.name) · 4K") : server.name
        return server.isDefault ? String(localized: "\(base) (Default)") : base
    }

    /// A profile row's label, the server's active one marked.
    static func title(of profile: SeerrQualityOption, on server: SeerrDestination) -> String {
        profile.profileID == server.activeProfileID ? String(localized: "\(profile.name) (Default)") : profile.name
    }

    /// The rows of the popup's short list.
    enum Row: Equatable, Sendable {
        /// A destination server (several servers): requests with the server's defaults.
        case server(SeerrDestination)
        /// The only server's Request row.
        case request(SeerrDestination)
        /// Opens the two-column Advanced view.
        case advanced
    }

    var rows: [Row] {
        (listsServers ? servers.map { .server($0) } : servers.map { .request($0) }) + (offersProfiles ? [.advanced] : [])
    }
}

nonisolated private struct DestinationDTO: Decodable {
    let id: Int
    let name: String?
    let is4k: Bool?
    let isDefault: Bool?
    let activeProfileId: Int?
}

extension SeerrClient {
    /// The Radarr (movies) or Sonarr (shows) servers. A user without the right to choose gets a 403.
    func destinations(_ kind: SeerrTitle.Kind) async throws -> [SeerrDestination] {
        try Self.destinations(from: try await data("service/\(kind == .movie ? "radarr" : "sonarr")"))
    }

    static func destinations(from data: Data) throws -> [SeerrDestination] {
        guard let servers = try? JSONDecoder().decode([DestinationDTO].self, from: data) else { throw SeerrError.notSeerr }
        return servers.map {
            SeerrDestination(id: $0.id, name: $0.name ?? "#\($0.id)", is4K: $0.is4k ?? false,
                             isDefault: $0.isDefault ?? false, activeProfileID: $0.activeProfileId)
        }
    }
}

extension SeerrCatalog {
    private static var destinationCache: [String: (fetched: Date, revision: Int, servers: [SeerrDestination])] = [:]

    /// The popup's content for `options`, or nil when the servers can't be read (the plain quality list
    /// then does). Kept for five minutes, as the qualities are; an account change starts over.
    static func destinationMenu(_ kind: SeerrTitle.Kind, options: [SeerrQualityOption]) async -> SeerrDestinationMenu? {
        let revision = SeerrSettings.revision
        if let cached = destinationCache[kind.rawValue], cached.revision == revision,
           Date().timeIntervalSince(cached.fetched) < 300 {
            return SeerrDestinationMenu(destinations: cached.servers, options: options)
        }
        guard let client = SeerrClient.configured else { return nil }
        do {
            let servers = try await client.destinations(kind)
            guard revision == SeerrSettings.revision else { return nil }
            destinationCache[kind.rawValue] = (Date(), revision, servers)
            return SeerrDestinationMenu(destinations: servers, options: options)
        } catch {
            log.error("Seerr servers failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
