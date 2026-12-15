// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  HomeFeed.swift
//  Rivulet
//
//  Home for the iOS app, built from the provider registry for every server: the selected Plex
//  server's promoted rows of its pinned libraries, each other server's Continue Watching and
//  Recently Added rows, and one libraries list. Continue Watching merges across servers in
//  `ContinueWatchingRow`. tvOS builds its own Home (`PlexDataStore`, `ServerDataStore`).
//

import Foundation

nonisolated enum HomeFeed {
    /// Rails stop here; the header's See All pages the rest.
    static let railLimit = 20
    static let continueWatchingLimit = 50
    /// The libraries Home and the Library tab list: iOS has no music or photo browser.
    static let videoKinds: Set<MediaLibrary.LibraryKind> = [.movies, .shows, .mixed]

    enum Role: Sendable {
        /// The selected Plex server: the rows its user promoted to the Plex home screen.
        case selected
        /// Every other server: its Recently Added row per library, as tvOS shows them.
        case secondary
    }

    /// One server's answer.
    struct ServerRows: Sendable, Equatable {
        var libraries: [MediaLibrary] = []
        /// Its photo libraries, listed only; no rows are fetched for them.
        var photoLibraries: [MediaLibrary] = []
        /// Nil when its fetch failed, so the last answer stands.
        var continueWatching: [MediaItem]?
        /// Rows after Continue Watching, by library id. A library missing here failed.
        var rowsByLibrary: [String: [MediaHub]] = [:]

        /// This answer with the last good one standing wherever a fetch failed.
        func keeping(_ previous: ServerRows?) -> ServerRows {
            guard let previous else { return self }
            var merged = self
            if continueWatching == nil { merged.continueWatching = previous.continueWatching }
            for library in libraries where rowsByLibrary[library.id] == nil {
                merged.rowsByLibrary[library.id] = previous.rowsByLibrary[library.id]
            }
            return merged
        }
    }

    struct Assembled: Sendable, Equatable {
        var libraries: [MediaLibrary]
        var photoLibraries: [MediaLibrary] = []
        /// Each server's Continue Watching items, the selected server first, for the merge.
        var continueWatching: [[MediaItem]]
        var shelves: [MediaHub]
        /// Servers whose fetch failed, by provider id, with the error's message. A server that failed
        /// but has older rows still has them in the lists above.
        var failures: [String: String] = [:]
    }

    /// `hiddenLibraries` (`SidebarLibraryVisibility` keys) leave their rows off Home, as on tvOS.
    static func assemble(selected: ServerRows?, others: [ServerRows], hiddenLibraries: Set<String> = []) -> Assembled {
        let servers = (selected.map { [$0] } ?? []) + others
        return Assembled(
            libraries: servers.flatMap(\.libraries),
            photoLibraries: servers.flatMap(\.photoLibraries),
            continueWatching: servers.map { $0.continueWatching ?? [] },
            shelves: servers.flatMap { server in
                server.libraries
                    .filter { !hiddenLibraries.contains(SidebarLibraryVisibility.key(for: $0)) }
                    .flatMap { server.rowsByLibrary[$0.id] ?? [] }
            })
    }

    /// Fetches one server's Home. Only the library list can fail the call; a failed
    /// Continue Watching or library row is recorded as missing (see `ServerRows`).
    static func fetch(_ provider: any MediaProvider, role: Role, generation: Int = 0) async throws -> ServerRows {
        async let continuing = try? await provider.continueWatching(limit: continueWatchingLimit)
        let all = try await provider.libraries()
        let libraries = all.filter { videoKinds.contains($0.kind) }
        var hubs: [String: [MediaHub]] = [:]
        switch role {
        case .selected:
            // A failed call leaves every library missing, so their last rows stand.
            let promoted = (try? await provider.promotedHubs(in: libraries.filter(\.isPinnedToHome))) ?? [:]
            hubs = promoted.mapValues { $0.filter { $0.isPromoted && !$0.isContinueWatchingFamily } }
        case .secondary:
            let found = await BoundedFanOut.map(libraries.filter(\.isPinnedToHome)) { library in
                (library.id, try? await provider.recentlyAddedHub(in: library).map { [$0] } ?? [])
            }
            for case let (id, rows?) in found { hubs[id] = rows }
        }
        // Two servers can share a hub id, so a row's id names its server.
        let rows = hubs.mapValues { rows in
            rows.filter { !$0.items.isEmpty }.map {
                MediaHub(id: "\(provider.id)|\($0.id)", providerID: $0.providerID, title: $0.title, style: $0.style,
                         items: $0.items, pagingKey: $0.pagingKey, isPromoted: $0.isPromoted,
                         featuredRefresh: $0.style == .featured ? generation : 0)
            }
        }
        return ServerRows(libraries: libraries, photoLibraries: all.filter { $0.kind == .photos },
                          continueWatching: await continuing, rowsByLibrary: rows)
    }

    /// A library's own page of rows (its Recommended), in the server's order, empty rows dropped.
    static func libraryRows(_ provider: any MediaProvider, _ library: MediaLibrary) async throws -> [MediaHub] {
        try await provider.hubs(in: library).filter { !$0.items.isEmpty }
    }

    /// The merged Continue Watching row: one card per title across servers.
    @MainActor
    static func continueWatchingCards(_ rows: [[MediaItem]], row: ContinueWatchingRow = .shared) -> [ContinueWatchingMerge.Card<MediaItem>] {
        row.cards(rows, identity: { $0.identity ?? [] }, showKey: { $0.showKey }, watched: { $0.userState.lastViewedAt })
    }
}

/// Manual refresh and a watch-state change can request the same library concurrently.
@Observable @MainActor
final class LibraryRowLoader {
    private(set) var rows: [MediaHub] = []
    @ObservationIgnored private var order = AnswerOrder<MediaLibrary>()

    func load(_ provider: any MediaProvider, _ library: MediaLibrary) async throws -> Bool {
        let ticket = order.ask()
        var rows = try await HomeFeed.libraryRows(provider, library)
        try Task.checkCancellation()
        guard order.takes(ticket, for: library) else { return false }
        for index in rows.indices where rows[index].style == .featured {
            rows[index].featuredRefresh = ticket
        }
        self.rows = rows
        return true
    }
}

extension MediaHub {
    /// Continue Watching, On Deck and in-progress rows, matched on the identifier like tvOS
    /// `PlexDataStore.isContinueWatchingFamily`, never on the localized title.
    nonisolated var isContinueWatchingFamily: Bool {
        let id = id.lowercased()
        return id.contains("continue") || id.contains("inprogress") || id.contains("ondeck")
    }
}

/// Loads `HomeFeed` for the providers in play and keeps each server's last good answer. The
/// selected server loads first; the others fill in behind it. A server that fails is reported in
/// `Assembled.failures` and keeps its old rows; the servers that answered are shown regardless.
/// `load` throws only when there is no other server to show (the selected server alone failed).
@MainActor
final class HomeFeedLoader {
    private(set) var servers: [String: HomeFeed.ServerRows] = [:]
    private(set) var failures: [String: String] = [:]
    private(set) var isLoadingSecondary = false
    /// Called with the latest home as each server answers.
    var onChange: ((HomeFeed.Assembled) -> Void)?
    /// Called once the secondary servers have all answered.
    var onSecondaryFinished: (() -> Void)?
    /// Libraries left off Home; set it, then `publish()`.
    var hiddenLibraries: Set<String> = []

    private var selectedID: String?
    private var secondaryIDs: [String] = []
    private var generation = 0
    /// Counts resets: an answer asked for before one belongs to the last server or profile.
    private var session = 0
    /// Orders each server's Continue Watching answers: a load and a fetch of the row alone overlap.
    private var continueWatchingOrder = AnswerOrder<String>()
    private var secondaryTask: Task<Void, Never>?
    /// The selected server's fetch; a newer load cancels it rather than leave its requests running.
    private var selectedTask: Task<HomeFeed.ServerRows, Error>?

    /// Forgets every answer: a different server or profile.
    func reset() {
        generation += 1
        session += 1
        continueWatchingOrder = AnswerOrder()
        secondaryTask?.cancel()
        selectedTask?.cancel()
        servers = [:]
        failures = [:]
        isLoadingSecondary = false
    }

    /// Awaits the secondary servers, for tests and callers that need them all.
    func finishSecondary() async {
        await secondaryTask?.value
    }

    func load(selected: (any MediaProvider)?, secondary: [any MediaProvider]) async throws {
        secondaryTask?.cancel()
        selectedTask?.cancel()
        generation += 1
        let current = generation
        let ticket = continueWatchingOrder.ask()
        selectedID = selected?.id
        secondaryIDs = secondary.map(\.id)
        let present = Set(secondaryIDs + [selected?.id].compactMap { $0 })
        let gone = servers.keys.contains { !present.contains($0) } || failures.keys.contains { !present.contains($0) }
        servers = servers.filter { present.contains($0.key) }
        failures = failures.filter { present.contains($0.key) }
        isLoadingSecondary = !secondary.isEmpty
        if gone { publish() }

        let task = Task { [weak self] in
            await withTaskGroup(of: (String, Result<HomeFeed.ServerRows, Error>).self) { group in
                for provider in secondary {
                    group.addTask {
                        do { return (provider.id, .success(try await HomeFeed.fetch(provider, role: .secondary))) } catch {
                            return (provider.id, .failure(error))
                        }
                    }
                }
                for await (id, result) in group {
                    guard let self, self.generation == current else { return group.cancelAll() }
                    self.record(result, for: id, ticket: ticket)
                    self.publish()
                }
            }
            guard let self, self.generation == current else { return }
            self.isLoadingSecondary = false
            self.onSecondaryFinished?()
        }
        secondaryTask = task

        guard let selected else {
            await task.value
            if servers.isEmpty, let message = failures.values.first { throw HomeFeedError(message: message) }
            return
        }
        let fetch = Task { try await HomeFeed.fetch(selected, role: .selected, generation: current) }
        selectedTask = fetch
        do {
            let rows = try await withTaskCancellationHandler { try await fetch.value } onCancel: { fetch.cancel() }
            guard generation == current else { return }
            record(.success(rows), for: selected.id, ticket: ticket)
            publish()
        } catch {
            guard generation == current else { return }
            guard !secondary.isEmpty else {
                task.cancel()
                throw error
            }
            record(.failure(error), for: selected.id, ticket: ticket)
            publish()
        }
    }

    /// Continue Watching alone, for each server already loaded: the poll and the way back to Home.
    /// A server whose last load failed is left to the next load: asking it waits out its timeout.
    func refreshContinueWatching(_ providers: [any MediaProvider]) async {
        let current = session
        let ticket = continueWatchingOrder.ask()
        let loaded = providers.filter { servers[$0.id] != nil && failures[$0.id] == nil }
        await withTaskGroup(of: (String, [MediaItem]?).self) { group in
            for provider in loaded {
                group.addTask { (provider.id, try? await provider.continueWatching(limit: HomeFeed.continueWatchingLimit)) }
            }
            // Each answer shows as it arrives: one slow server must not hold the others' rows.
            for await (id, items) in group {
                guard session == current else { return group.cancelAll() }
                guard let items, servers[id] != nil, continueWatchingOrder.takes(ticket, for: id),
                      servers[id]?.continueWatching != items else { continue }
                servers[id]?.continueWatching = items
                publish()
            }
        }
    }

    private func record(_ result: Result<HomeFeed.ServerRows, Error>, for id: String, ticket: Int) {
        switch result {
        case .success(var rows):
            // A Continue Watching row asked for since this load began is the newer one.
            if rows.continueWatching != nil, !continueWatchingOrder.takes(ticket, for: id) { rows.continueWatching = nil }
            servers[id] = rows.keeping(servers[id])
            failures[id] = nil
        case .failure(let error):
            failures[id] = error.localizedDescription
        }
    }

    /// Waits for the selected server's first answer, or its failure, then publishes everything known.
    func publish() {
        if let selectedID, servers[selectedID] == nil, failures[selectedID] == nil { return }
        var home = HomeFeed.assemble(selected: selectedID.flatMap { servers[$0] },
                                     others: secondaryIDs.compactMap { servers[$0] }, hiddenLibraries: hiddenLibraries)
        home.failures = failures
        onChange?(home)
    }
}

/// A failure known only by its message, thrown when no server answered.
struct HomeFeedError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
