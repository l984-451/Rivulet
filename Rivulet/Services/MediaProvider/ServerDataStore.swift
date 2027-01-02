// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ServerDataStore.swift
//  Rivulet
//
//  What the browse surfaces show from every server beside the selected Plex
//  one (the account's other Plex servers, each other kind's server): their libraries (sidebar,
//  Settings) and their Home rows. The counterpart of PlexDataStore's library
//  list and Home projection, without disk caches. Rows are never merged across
//  servers; each server's sit together, in `sources` order.
//

import Combine
import Foundation

@MainActor
final class ServerDataStore: ObservableObject {
    static let shared = ServerDataStore()

    /// One signed-in server.
    struct Source: Equatable {
        let providerID: String
        let name: String
    }

    /// The servers shown, in order: extra Plex servers by name, then each other kind's.
    @Published private(set) var sources: [Source] = []
    /// Every browsable library, server by server in server order. The sidebar
    /// and Home use `visibleLibraries`; Settings > Sidebar Libraries lists these.
    @Published private(set) var libraries: [MediaLibrary] = []
    /// Every row, hidden ones included: Settings > Home Rows lists them so a
    /// hidden row can be switched back on. Per server: Continue Watching first,
    /// then one Recently Added row per library in server order.
    @Published private(set) var homeRows: CachedHomeRail = []
    @Published private(set) var isLoading = false
    /// Each library's titles on TMDB's trending lists, in trending order, by
    /// `settingsKey`. Home's hero reads them through `visibleTrending`.
    @Published private(set) var trending: [String: [MediaItem]] = [:]

    /// Video, photo and music libraries.
    static let browsableKinds: Set<MediaLibrary.LibraryKind> = [.movies, .shows, .mixed, .photos, .music]

    /// Video libraries: trending titles for the hero. Photo tiles would open the video detail.
    static let homeRowKinds: Set<MediaLibrary.LibraryKind> = [.movies, .shows, .mixed]

    /// Libraries with a Recently Added row, as on Plex: music too, whose album
    /// tiles open the album page (`PlexHomeViewController.withMusicItem`).
    static let recentlyAddedKinds = homeRowKinds.union([.music])

    private struct Slice {
        var libraries: [MediaLibrary] = []
        var rows: CachedHomeRail = []
        var trending: [String: [MediaItem]] = [:]
        var trendingAt: Date?
    }

    /// TMDB's own list cache lifetime; each server's matches are refetched no sooner.
    private static let trendingLifetime: TimeInterval = 3600

    private var slices: [String: Slice] = [:]
    /// The user each slice was fetched for: a switch keeps the provider id, not the user's rows.
    private var sliceUsers: [String: String] = [:]
    private var loadTask: Task<Void, Never>?
    private var loadsInFlight = 0
    private var refreshObserver: NSObjectProtocol?
    /// Orders each server's Continue Watching answers: a load and a fetch of the row alone overlap.
    private var continueWatchingOrder = AnswerOrder<String>()

    init(observesRefresh: Bool = true) {
        guard observesRefresh else { return }
        // Before the first sidebar render, so a launch with only another
        // server never flashes the signed-out welcome.
        if !PlexUserProfileManager.shared.isRestrictedProfile {
            sources = OtherServerKind.all.compactMap { $0.account().map { Source(providerID: $0.providerID, name: $0.name) } }
            // Xtream films and series follow their Live TV sources: without them here the
            // first render sees Live TV alone and opens on it.
            if MediaProviderRegistry.includesXtreamVOD {
                sources += LiveTVDataStore.shared.xtreamSources.filter { XtreamVODSources.isEnabled($0.id) }
                    .map { Source(providerID: $0.id, name: $0.name) }
            }
        }
        // Watch-state changes (detail page, tile menus, playback) post this.
        refreshObserver = NotificationCenter.default.addObserver(
            forName: .plexDataNeedsRefresh, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Continue Watching first: the reload also waits on every library row.
                Task { await self.refreshContinueWatching() }
                self.reload()
            }
        }
    }

    var isSignedIn: Bool { !sources.isEmpty }

    /// The sidebar's server sections, in the user's order.
    var visibleLibraries: [MediaLibrary] {
        LibrarySettingsManager.shared.filterAndSort(libraries)
    }

    /// Per server: Continue Watching, then each visible library's row in
    /// sidebar order. Settings > Home Rows lists these, hidden rows included.
    var homeRowsInSidebarOrder: CachedHomeRail {
        let visible = visibleLibraries
        let providerIDs = sources.map(\.providerID)
            + Set(homeRows.map(\.providerID)).subtracting(sources.map(\.providerID)).sorted()
        return providerIDs.flatMap { providerID in
            homeRows.filter { $0.isContinueWatching && $0.providerID == providerID }
                + visible.filter { $0.providerID == providerID }.compactMap { library in
                    let id = Self.rowID(providerID, "\(library.id).recentlyAdded")
                    return homeRows.first { $0.id == id }
                }
        }
    }

    /// The rows Home draws: `homeRowsInSidebarOrder` minus rows hidden in
    /// Settings > Home Rows. Home's empty check reads this too, so a Home
    /// whose only rows are hidden takes the empty state rather than drawing
    /// nothing.
    var visibleHomeRows: CachedHomeRail {
        homeRowsInSidebarOrder.filter { !HomeRowSettings.isHidden($0.hubIdentifier) }
    }

    /// `trending` for the sidebar's visible libraries, in sidebar order.
    var visibleTrending: [[MediaItem]] {
        visibleLibraries.filter(\.isPinnedToHome).compactMap { trending[$0.settingsKey] }
    }

    /// More than one source is signed in, so rows and tiles name their server.
    var labelsServers: Bool {
        sources.count + (PlexAuthManager.shared.hasCredentials ? 1 : 0) > 1
    }

    /// Re-reads the signed-in servers and refetches each. Called at launch,
    /// from each server session's `onChanged`, when the extra Plex servers change,
    /// on `.plexDataNeedsRefresh`, and on foreground.
    // ponytail: no timed poll for libraries and Recently Added; content added on a
    // server shows on the next foreground or watch-state change. Continue Watching
    // alone rides PlexDataStore's 30s poll (`refreshContinueWatching`).
    func reload() {
        loadTask?.cancel()
        // The sidebar's Playlists rows follow every server reload, the selected Plex server's included.
        if self === Self.shared { Task { await PlaylistAvailability.shared.refresh() } }
        // A restricted profile does not see the other kinds' servers; a signed-out one is gone.
        let restricted = PlexUserProfileManager.shared.isRestrictedProfile
        let accountIDs = Dictionary(uniqueKeysWithValues: restricted ? [] : OtherServerKind.all.compactMap { other in
            other.account().map { (other.kind, $0.providerID) }
        })
        let providers = Self.shown(MediaProviderRegistry.shared.secondaryProviders, accountIDs: accountIDs,
                                   restricted: restricted)
        // Assigned only on change: Plex-only users reach here on every launch,
        // foreground and watch-state change, and each publish redraws Home.
        update(\.sources, providers.map { Source(providerID: $0.id, name: $0.displayName) })
        // The Continue Watching poll runs for any server: a sign-in with no Plex server starts it here.
        if self === Self.shared { PlexDataStore.shared.startPollingIfNeeded() }
        // The server's Live TV follows the account into and out of Live TV (shared with iOS).
        OtherServerKind.configureLiveTV(restricted: restricted)
        let switched = providers.filter { slices[$0.id] != nil && sliceUsers[$0.id] != ($0.accountID ?? "") }.map(\.id)
        let gone = Set(slices.keys).subtracting(providers.map(\.id)).union(switched)
        gone.forEach { slices.removeValue(forKey: $0); sliceUsers.removeValue(forKey: $0) }
        if !gone.isEmpty || providers.isEmpty { publish() }
        guard !providers.isEmpty else {
            update(\.isLoading, false)
            return
        }
        // Synchronous, so the first render after sign-in shows loading, not empty.
        update(\.isLoading, true)
        loadTask = Task {
            await withTaskGroup(of: Void.self) { group in
                for provider in providers {
                    group.addTask { await self.load(from: provider) }
                }
            }
            // Shared store only: tests load providers without reaching TMDB.
            if self === Self.shared { await self.loadTrending(from: providers) }
        }
    }

    /// Continue Watching alone, for the poll and the way back to Home: `reload` also
    /// refetches every library and Recently Added row, and the row would wait on them.
    func refreshContinueWatching() async {
        await refreshContinueWatching(from: MediaProviderRegistry.shared.secondaryProviders)
    }

    /// Only servers already loaded for the same user; `reload` brings in the rest.
    func refreshContinueWatching(from providers: [any MediaProvider]) async {
        let loaded = providers.filter { slices[$0.id] != nil && sliceUsers[$0.id] == ($0.accountID ?? "") }
        guard !loaded.isEmpty else { return }
        let ticket = continueWatchingOrder.ask()
        await withTaskGroup(of: (String, [MediaItem]?).self) { group in
            for provider in loaded {
                group.addTask { (provider.id, try? await provider.continueWatching(limit: 20)) }
            }
            // Each answer shows as it arrives: a server that is down must not hold the others' rows.
            for await (id, items) in group {
                // A user switch or sign-out during the fetch: `reload` owns that server now.
                guard let items, let provider = loaded.first(where: { $0.id == id }),
                      sliceUsers[id] == (provider.accountID ?? ""), var slice = slices[id],
                      continueWatchingOrder.takes(ticket, for: id),
                      (slice.rows.first(where: \.isContinueWatching)?.items ?? []) != items else { continue }
                slice.rows = Self.continueWatchingRow(providerID: id, items: items) + slice.rows.filter { !$0.isContinueWatching }
                slices[id] = slice
                publish()
            }
        }
    }

    private static func continueWatchingRow(providerID: String, items: [MediaItem]) -> [CachedHomeHub] {
        guard !items.isEmpty else { return [] }
        let id = rowID(providerID, "continueWatching")
        return [CachedHomeHub(id: id, title: String(localized: "Continue Watching"), isContinueWatching: true, hubKey: nil,
                              hubIdentifier: id, totalSize: nil, items: items)]
    }

    static func shown(_ providers: [any MediaProvider], accountIDs: [MediaProviderKind: String],
                      restricted: Bool = false) -> [any MediaProvider] {
        OtherServerKind.shown(providers, accountIDs: accountIDs, restricted: restricted)
    }

    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<ServerDataStore, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// One server's fetch. A failed fetch keeps what was there: a server that
    /// drops off for a moment must not empty the sidebar or Home under the user.
    func load(from provider: any MediaProvider) async {
        loadsInFlight += 1
        update(\.isLoading, true)
        defer {
            loadsInFlight -= 1
            if loadsInFlight == 0 { update(\.isLoading, false) }
        }
        let previous = slices[provider.id] ?? Slice()
        let ticket = continueWatchingOrder.ask()
        async let fetchedContinuing = provider.continueWatching(limit: 20)
        let fetched: [MediaLibrary]
        do {
            fetched = try await provider.libraries()
        } catch {
            DiagLog.error(.servers, "\(provider.kind) libraries failed: \(DiagLog.describe(error))")
            _ = try? await fetchedContinuing
            return
        }
        var browsable = fetched.filter { Self.browsableKinds.contains($0.kind) }
        // Music plays through the selected server only (MusicProviderRegistry).
        if provider.kind == .plex { browsable.removeAll { $0.kind == .music } }
        let recentLibraries = browsable.filter { $0.isPinnedToHome && Self.recentlyAddedKinds.contains($0.kind) }
        // Four at a time; results arrive in completion order, so each carries its index.
        let fetchedRecent = await BoundedFanOut.map(Array(recentLibraries.enumerated())) { index, library in
            do {
                return (index, Result<MediaHub?, Error>.success(try await provider.recentlyAddedHub(in: library)))
            } catch {
                return (index, .failure(error))
            }
        }
        var recent: [CachedHomeHub] = []
        for (index, outcome) in fetchedRecent.sorted(by: { $0.0 < $1.0 }) {
            let library = recentLibraries[index]
            switch outcome {
            case .success(let hub):
                if let hub {
                    var row = Self.row(hub)
                    row.libraryKey = library.settingsKey
                    recent.append(row)
                }
            case .failure(let error):
                DiagLog.error(.servers, "\(provider.kind) recently added failed: \(DiagLog.describe(error))")
                // This library's fetch failed: keep its row.
                let id = Self.rowID(provider.id, "\(library.id).recentlyAdded")
                if let previous = previous.rows.first(where: { $0.id == id }) { recent.append(previous) }
            }
        }
        var continuingRow: [CachedHomeHub] = []
        var fetchedContinue: [MediaItem]?
        do {
            fetchedContinue = try await fetchedContinuing
        } catch {
            DiagLog.error(.servers, "\(provider.kind) continue watching failed: \(DiagLog.describe(error))")
        }
        guard !Task.isCancelled else { return }
        if let continuing = fetchedContinue, continueWatchingOrder.takes(ticket, for: provider.id) {
            continuingRow = Self.continueWatchingRow(providerID: provider.id, items: continuing)
        } else {
            // Its fetch failed, or a row asked for since this load began is newer: keep what is there.
            continuingRow = slices[provider.id]?.rows.filter(\.isContinueWatching) ?? []
        }
        DiagLog.notice(.servers, "\(provider.kind) loaded: \(browsable.count) libraries, continue watching \(continuingRow.first?.items.count ?? 0), recent rows \(recent.count)")
        slices[provider.id] = Slice(libraries: browsable, rows: continuingRow + recent,
                                    trending: previous.trending, trendingAt: previous.trendingAt)
        sliceUsers[provider.id] = provider.accountID ?? ""
        publish()
    }

    /// Each server's trending matches, at most once per `trendingLifetime`.
    /// A failed library keeps its previous matches.
    private func loadTrending(from providers: [any MediaProvider]) async {
        let due = providers.filter { provider in
            guard let slice = slices[provider.id] else { return false }
            return slice.trendingAt.map { Date().timeIntervalSince($0) > Self.trendingLifetime } ?? true
        }
        guard !due.isEmpty else { return }
        async let movies = TMDBDiscoverService.shared.fetchSection(.movieTrending)
        async let shows = TMDBDiscoverService.shared.fetchSection(.tvTrending)
        let titles = TrendingMatch.interleave(movies: await movies, shows: await shows)
        guard !titles.isEmpty else { return }
        for provider in due {
            guard var slice = slices[provider.id] else { continue }
            let libraries = slice.libraries.filter { $0.isPinnedToHome && Self.homeRowKinds.contains($0.kind) }
                .map { ($0.settingsKey, $0) }
            let found = await BoundedFanOut.map(libraries) { key, library in
                do {
                    return (key, Result<[MediaItem], Error>.success(try await provider.trending(in: library, from: titles, limit: 10)))
                } catch {
                    return (key, .failure(error))
                }
            }
            for (key, outcome) in found {
                switch outcome {
                case .success(let items): slice.trending[key] = items
                case .failure(let error):
                    DiagLog.error(.servers, "\(provider.kind) trending failed: \(DiagLog.describe(error))")
                }
            }
            guard !Task.isCancelled else { return }
            slices[provider.id]?.trending = slice.trending
            slices[provider.id]?.trendingAt = Date()
        }
        publish()
    }

    /// Flattens the slices in `sources` order; a slice whose source is not
    /// listed (tests load providers directly) follows.
    private func publish() {
        let order = sources.map(\.providerID) + slices.keys.sorted().filter { id in !sources.contains { $0.providerID == id } }
        let ordered = order.compactMap { slices[$0] }
        update(\.libraries, ordered.flatMap(\.libraries))
        update(\.trending, ordered.reduce(into: [:]) { $0.merge($1.trending) { a, _ in a } })
        let rows = ordered.flatMap(\.rows)
        guard !(rows.isEmpty && homeRows.isEmpty) else { return }
        homeRows = rows
        refreshTopShelf()
    }

    private func refreshTopShelf() {
        guard self === Self.shared else { return }
        Task { await TopShelfFeed.refresh() }
    }

    /// Provider-prefixed ids keep each server's rows distinct from every other
    /// server's in the Home snapshot and in `HomeRowSettings`.
    static func rowID(_ providerID: String, _ hubID: String) -> String { "\(providerID)|\(hubID)" }

    static func row(_ hub: MediaHub) -> CachedHomeHub {
        let id = rowID(hub.providerID, hub.id)
        return CachedHomeHub(id: id, title: hub.title, isContinueWatching: hub.id.hasSuffix(".continueWatching"),
                             hubKey: nil, hubIdentifier: id, totalSize: nil, items: hub.items, pagingKey: hub.pagingKey)
    }
}

extension CachedHomeHub {
    /// The server a row came from: its id is "<providerID>|<hub id>".
    var providerID: String { String(id.prefix { $0 != "|" }) }
}
