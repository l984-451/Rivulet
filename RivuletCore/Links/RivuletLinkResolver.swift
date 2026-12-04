// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// Turns a `rivulet://` link into the item it names, on whichever signed-in server owns it.
enum RivuletLinkResolver {
    /// Any app can open a link and the key goes into a server path: letters and digits only.
    static func isSafe(_ link: RivuletLink) -> Bool {
        link.ratingKey.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The server a link names, else the selected Plex server (whose link carries its URL, informational).
    @MainActor
    static func provider(for link: RivuletLink, in browse: BrowseStore) -> (any MediaProvider)? {
        if let server = link.server, MediaProviderKind(providerID: server) != nil,
           !MediaItemRef(providerID: server, itemID: link.ratingKey).isPlex,
           let named = browse.provider(for: server) {
            return named
        }
        return browse.providersInPlay.selected
    }

    @MainActor
    static func item(for link: RivuletLink, in browse: BrowseStore) async -> MediaItem? {
        guard isSafe(link), let provider = provider(for: link, in: browse) else { return nil }
        return try? await provider.fullDetail(for: MediaItemRef(providerID: provider.id, itemID: link.ratingKey)).item
    }

    // MARK: - Title links

    /// A server as a title link's `server=` names it.
    nonisolated struct Server: Equatable, Sendable {
        let id: String
        let name: String
    }

    /// Where a title link leads.
    nonisolated enum TitleOutcome: Equatable, Sendable {
        case found(MediaItem)
        /// No server answered with it (a server that failed or timed out counts as not having it).
        case notFound
        /// More than one server has it, and the link did not say which.
        case ambiguous(title: String, servers: [Server])
        /// `server=` names no signed-in server.
        case unknownServer(String)
    }

    /// The title on the link's server, or on every server in play. It must be on exactly one server;
    /// a server holding it twice (a 4K library) opens its first copy, whose page lists the other.
    @MainActor
    static func outcome(for title: RivuletLink.Title, server: String?, in browse: BrowseStore) async -> TitleOutcome {
        await outcome(for: title, server: server, among: browse.allProviders,
                      linkID: linkIDs(selectedPlex: browse.providersInPlay.selected?.id,
                                      machineID: PlexAuthManager.shared.selectedServerMachineID))
    }

    /// `outcome(for:server:in:)` over the servers in play, in their order. `linkID` is the id a link
    /// names a server by, from its provider id.
    static func outcome(for title: RivuletLink.Title, server: String?, among providers: [any MediaProvider],
                        linkID: @Sendable (String) -> String = { $0 }) async -> TitleOutcome {
        let servers: [any MediaProvider]
        if let server {
            guard let named = providers.first(where: { $0.id == server || linkID($0.id) == server }) else {
                return .unknownServer(server)
            }
            servers = [named]
        } else {
            servers = providers
        }
        let found = await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, provider) in servers.enumerated() {
                // Each server gets the same allowance Watch Together gives, so one that is down can't hold the link.
                group.addTask { (index, await WatchTogetherSession.within(.seconds(12)) { await find(title, on: provider) }) }
            }
            return await group.reduce(into: [Int: MediaItem]()) { $0[$1.0] = $1.1 }
        }
        let hits = servers.indices.compactMap { index in
            found[index].map { (server: Server(id: linkID(servers[index].id), name: servers[index].displayName), item: $0) }
        }
        return outcome(hits)
    }

    /// The selected Plex server's provider id is `plex:<hash of its URL>` after a relaunch, until it is picked
    /// again; links name it by its machine id, which the sign-in keeps across launches. Other ids are as given.
    nonisolated static func linkIDs(selectedPlex: String?, machineID: String?) -> @Sendable (String) -> String {
        guard let selectedPlex, let machineID, !machineID.isEmpty else { return { $0 } }
        let stable = "plex:\(machineID)"
        return { $0 == selectedPlex ? stable : $0 }
    }

    /// At most one hit per server, in server order.
    nonisolated private static func outcome(_ hits: [(server: Server, item: MediaItem)]) -> TitleOutcome {
        switch hits.count {
        case 0: .notFound
        case 1: .found(hits[0].item)
        default: .ambiguous(title: hits[0].item.title, servers: hits.map(\.server))
        }
    }

    /// The title's ids as servers are asked about them: one kind when the link says, else both.
    nonisolated static func matches(for title: RivuletLink.Title) -> [TitleMatch] {
        var ids: [String: String] = [:]
        if let tmdb = title.tmdb { ids["tmdb"] = String(tmdb) }
        if let imdb = title.imdb { ids["imdb"] = imdb }
        let kinds: [MediaKind] = switch title.kind {
        case .movie: [.movie]
        case .show: [.show]
        case nil: [.movie, .show]
        }
        return kinds.map { TitleMatch(kind: $0, externalIDs: ids, plexGUID: nil) }
    }

    /// The movie or show by its ids (`ownedItems`, as Discover asks), then a season and episode by number.
    nonisolated private static func find(_ title: RivuletLink.Title, on provider: any MediaProvider) async -> MediaItem? {
        let asked = matches(for: title)
        guard let owned = try? await provider.ownedItems(matching: asked, limit: asked.count),
              let match = owned.first(where: { item in
                  asked.contains { $0.matches(kind: item.kind, ids: item.externalIDs ?? [:]) }
              }) else { return nil }
        guard let season = title.season else { return match }
        guard match.kind == .show,
              let seasons = try? await provider.children(of: match.ref),
              let seasonItem = seasons.first(where: { $0.kind == .season && $0.seasonNumber == season })
        else { return nil }
        guard let episode = title.episode else { return seasonItem }
        // A server can list specials inside a season; they keep season 0 (`EpisodePicker.upNext`).
        return try? await provider.children(of: seasonItem.ref).first {
            $0.episodeNumber == episode && ($0.seasonNumber ?? season) == season
        }
    }
}
