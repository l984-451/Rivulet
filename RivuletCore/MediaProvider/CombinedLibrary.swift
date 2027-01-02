// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  CombinedLibrary.swift
//  Rivulet
//
//  Optional Movies and TV Shows libraries across providers. Items keep their
//  original refs, so detail and playback still belong to the owning server.
//

import Foundation

nonisolated struct CombinedLibraryGroup: Sendable {
    let kind: MediaKind
    let items: [MediaItem]
    var representative: MediaItem { items[0] }

    func copy(providerID: String) -> MediaItem? {
        items.first { $0.ref.providerID == providerID }
    }
}

nonisolated enum CombinedLibraryGrouping {
    /// Groups in first-seen order, with every copy retained in each group.
    static func groups(_ input: [MediaItem], kind: MediaKind) -> [CombinedLibraryGroup] {
        var seen = Set<MediaItemRef>()
        let items = input.filter { $0.kind == kind && seen.insert($0.ref).inserted }
        let rank = Dictionary(items.enumerated().map { ($0.element.ref, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var fallbackCounts: [String: Int] = [:]
        let fallbackKeys = items.map { fallbackKey($0) }
        for key in fallbackKeys.compactMap({ $0 }) { fallbackCounts[key, default: 0] += 1 }
        var fallbackRefs = Set<MediaItemRef>()
        for (index, item) in items.enumerated() {
            if let key = fallbackKeys[index], fallbackCounts[key] == 2 { fallbackRefs.insert(item.ref) }
        }
        var groups: [[MediaItem]] = []

        for item in items {
            let candidates = groups.indices.filter { index in
                let group = groups[index]
                guard group.allSatisfy({ compatible(item, $0) }) else { return false }
                return group.contains { sharedIdentity(item, $0) }
            }
            let fallback = candidates.isEmpty && fallbackRefs.contains(item.ref) ? groups.indices.filter { index in
                let group = groups[index]
                return group.count == 1 && fallbackRefs.contains(group[0].ref) && titleFallback(item, group[0])
            } : []
            // More than one possible fallback is ambiguous; leave a new separate group.
            let hits = candidates.isEmpty ? (fallback.count == 1 ? fallback : []) : candidates
            guard let first = hits.first else {
                groups.append([item])
                continue
            }
            groups[first].append(item)
            // A bridge can join groups transitively, but never across an ID conflict.
            for index in hits.dropFirst().sorted(by: >) {
                let merged = groups[first] + groups[index]
                guard canMerge(merged) else { continue }
                groups[first] = merged
                groups.remove(at: index)
            }
        }

        return groups.map { group in
            let ordered = group.sorted { (rank[$0.ref] ?? 0) < (rank[$1.ref] ?? 0) }
            return CombinedLibraryGroup(kind: kind, items: ordered)
        }.sorted { a, b in
            (a.items.compactMap { rank[$0.ref] }.min() ?? 0) < (b.items.compactMap { rank[$0.ref] }.min() ?? 0)
        }
    }

    /// Globally sorts representatives, then applies the requested page.
    static func page(_ groups: [CombinedLibraryGroup], sort: SortOption, page: Page) -> PagedResult<MediaItem> {
        let ordered = sorted(groups, by: sort)
        let start = min(max(page.offset, 0), ordered.count)
        let end = min(start + max(page.limit, 0), ordered.count)
        let items = ordered[start..<end].map(\.representative)
        return PagedResult(items: items, total: ordered.count,
                           nextPage: end < ordered.count ? Page(offset: end, limit: page.limit) : nil)
    }

    static func sorted(_ groups: [CombinedLibraryGroup], by sort: SortOption) -> [CombinedLibraryGroup] {
        let representatives = groups.map(\.representative)
        let ordered = FavoritesPage.sorted(representatives, by: librarySort(sort))
        return ordered.compactMap { item in groups.first { $0.representative.ref == item.ref } }
    }

    private static func librarySort(_ sort: SortOption) -> LibrarySortOption {
        switch sort {
        case .titleAsc: .titleAsc
        case .titleDesc: .titleDesc
        case .releaseDateDesc, .addedAtDesc, .ratingDesc, .lastContentAddedDesc: .releaseDateDesc
        case .releaseDateAsc, .addedAtAsc: .releaseDateAsc
        }
    }

    private static func normalizedIDs(_ item: MediaItem) -> [String: String] {
        var ids: [String: String] = [:]
        for (key, value) in item.externalIDs ?? [:] where !value.isEmpty { ids[key.lowercased()] = value }
        return ids
    }

    private static func compatible(_ a: MediaItem, _ b: MediaItem) -> Bool {
        a.kind == b.kind && !TitleCopies.idsConflict(normalizedIDs(a), normalizedIDs(b))
    }

    private static func canMerge(_ group: [MediaItem]) -> Bool {
        guard group.count > 1 else { return true }
        for i in group.indices {
            for j in group.indices where j > i {
                guard compatible(group[i], group[j]) else { return false }
            }
        }
        return true
    }

    private static func sharedIdentity(_ a: MediaItem, _ b: MediaItem) -> Bool {
        !identityKeys(a).isDisjoint(with: identityKeys(b))
    }

    private static func identityKeys(_ item: MediaItem) -> Set<String> {
        let ids = normalizedIDs(item)
        let scope = item.kind == .movie ? "m" : "s"
        var keys = Set(ContinueWatchingMerge.providerIDKeys(ids, scope: scope))
        if let guid = ids["plex"], let key = ContinueWatchingMerge.key(fromPlexGuid: guid, scope: scope) { keys.insert(key) }
        return keys
    }

    private static func fallbackKey(_ item: MediaItem) -> String? {
        guard normalizedIDs(item).isEmpty, let year = item.year else { return nil }
        return "\(item.kind)|\(TitleCopies.foldedTitle(item.title))|\(year)"
    }

    /// Only two id-less copies with the same folded title and a known, equal year use this fallback.
    private static func titleFallback(_ a: MediaItem, _ b: MediaItem) -> Bool {
        guard normalizedIDs(a).isEmpty, normalizedIDs(b).isEmpty,
              let year = a.year, year == b.year else { return false }
        return TitleCopies.foldedTitle(a.title) == TitleCopies.foldedTitle(b.title)
    }
}

actor CombinedLibraryCatalog {
    private let providerList: @Sendable () async -> [any MediaProvider]
    private let libraryIsVisible: @Sendable (MediaLibrary, String?) -> Bool
    private var lastGood: [String: [MediaItem]] = [:]

    init(providerList: @escaping @Sendable () async -> [any MediaProvider],
         libraryIsVisible: @escaping @Sendable (MediaLibrary, String?) -> Bool = { library, accountID in
             CombinedLibrarySettings.isLibraryVisible(library, accountID: accountID)
         }) {
        self.providerList = providerList
        self.libraryIsVisible = libraryIsVisible
    }

    func libraries() async -> [MediaLibrary] {
        let providers = await providerList()
        var result: [MediaLibrary] = []
        for kind in [MediaKind.movie, .show] {
            var found = false
            for provider in providers {
                let accountID = await MainActor.run { provider.accountID }
                let libraries = (try? await provider.libraries()) ?? []
                if libraries.contains(where: { matches($0, kind: kind) && libraryIsVisible($0, accountID) }) {
                    found = true
                    break
                }
            }
            if found {
                var library = MediaLibrary(id: kind == .movie ? "movies" : "shows", providerID: CombinedLibraryProvider.id,
                                           title: kind == .movie ? String(localized: "Movies") : String(localized: "TV Shows"),
                                           kind: kind == .movie ? .movies : .shows)
                library.isPinnedToHome = false
                if libraryIsVisible(library, nil) { result.append(library) }
            }
        }
        return result
    }

    func groups(kind: MediaKind) async -> [CombinedLibraryGroup] {
        let providers = await providerList()
        var all: [MediaItem] = []
        for provider in providers {
            let key = cacheKey(provider.id, kind: kind)
            do {
                let items = try await fetch(kind: kind, from: provider)
                lastGood[key] = items
                all += items
            } catch {
                // A failed refresh keeps the last good copy for this kind, if this launch has one.
                all += await cachedItems(for: key, provider: provider, kind: kind)
            }
        }
        return CombinedLibraryGrouping.groups(all, kind: kind)
    }

    func page(kind: MediaKind, sort: SortOption, page: Page) async -> PagedResult<MediaItem> {
        CombinedLibraryGrouping.page(await groups(kind: kind), sort: sort, page: page)
    }

    func owner(for ref: MediaItemRef) async -> (any MediaProvider)? {
        await providerList().first { $0.id == ref.providerID }
    }

    func reporter(for ref: MediaItemRef, sourceID: String?, playSessionID: String?) async -> (any ProgressReporter)? {
        await owner(for: ref)?.progressReporter(for: ref, sourceID: sourceID, playSessionID: playSessionID)
    }

    private func fetch(kind: MediaKind, from provider: any MediaProvider) async throws -> [MediaItem] {
        let accountID = await MainActor.run { provider.accountID }
        let libraries = try await provider.libraries().filter {
            matches($0, kind: kind) && libraryIsVisible($0, accountID)
        }
        var items: [MediaItem] = []
        for library in libraries {
            var page = Page(offset: 0, limit: 200)
            while true {
                let result = try await provider.items(in: library, sort: .titleAsc, page: page)
                for var item in result.items {
                    item.libraryID = library.id
                    items.append(item)
                }
                guard let next = result.nextPage, next.offset > page.offset else { break }
                page = next
            }
        }
        return items
    }

    private func cachedItems(for key: String, provider: any MediaProvider, kind: MediaKind) async -> [MediaItem] {
        let accountID = await MainActor.run { provider.accountID }
        let libraryKind: MediaLibrary.LibraryKind = kind == .movie ? .movies : .shows
        return (lastGood[key] ?? []).filter { item in
            guard let libraryID = item.libraryID else { return true }
            let library = MediaLibrary(id: libraryID, providerID: provider.id, title: "", kind: libraryKind)
            return libraryIsVisible(library, accountID)
        }
    }

    private nonisolated func cacheKey(_ providerID: String, kind: MediaKind) -> String {
        "\(providerID)|\(kind)"
    }

    private nonisolated func matches(_ library: MediaLibrary, kind: MediaKind) -> Bool {
        switch kind {
        case .movie: library.kind == .movies || library.kind == .mixed
        case .show: library.kind == .shows || library.kind == .mixed
        default: false
        }
    }
}

/// The synthetic provider registered only while CombinedLibrarySettings is on.
final class CombinedLibraryProvider: MediaProvider, @unchecked Sendable {
    static let id = "combined:library"
    nonisolated let id = "combined:library"
    nonisolated let kind: MediaProviderKind = .combined
    nonisolated let displayName = String(localized: "Combined")
    let connectionState: ConnectionState = .connected
    let supportsWatchlist = false

    private let catalog: CombinedLibraryCatalog

    init(providerList: @escaping @Sendable () async -> [any MediaProvider] = {
        await MainActor.run {
            guard !PlexUserProfileManager.shared.isRestrictedProfile else { return [] }
            return TitleCopies.servers(in: .shared).filter { $0.id != CombinedLibraryProvider.id }
        }
    }, libraryIsVisible: @escaping @Sendable (MediaLibrary, String?) -> Bool = { library, accountID in
        CombinedLibrarySettings.isLibraryVisible(library, accountID: accountID)
    }) {
        catalog = CombinedLibraryCatalog(providerList: providerList, libraryIsVisible: libraryIsVisible)
    }

    func libraries() async throws -> [MediaLibrary] { await catalog.libraries() }

    func items(in library: MediaLibrary, sort: SortOption, page: Page) async throws -> PagedResult<MediaItem> {
        let kind = try mediaKind(for: library)
        return await catalog.page(kind: kind, sort: sort, page: page)
    }

    func groups(for library: MediaLibrary) async throws -> [CombinedLibraryGroup] {
        let kind = try mediaKind(for: library)
        return await catalog.groups(kind: kind)
    }

    private func mediaKind(for library: MediaLibrary) throws -> MediaKind {
        guard library.providerID == id else { throw MediaProviderError.notFound }
        switch library.id {
        case "movies": return .movie
        case "shows": return .show
        default: throw MediaProviderError.notFound
        }
    }

    func children(of itemRef: MediaItemRef) async throws -> [MediaItem] {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        return try await owner.children(of: itemRef)
    }

    func allEpisodes(of showRef: MediaItemRef) async throws -> [MediaItem] {
        guard let owner = await catalog.owner(for: showRef) else { throw MediaProviderError.notFound }
        return try await owner.allEpisodes(of: showRef)
    }

    func fullDetail(for itemRef: MediaItemRef) async throws -> MediaItemDetail {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        return try await owner.fullDetail(for: itemRef)
    }

    func related(for ref: MediaItemRef, kind: MediaKind) async throws -> RelatedContent {
        RelatedContent(items: [], collection: nil)
    }

    func search(_ query: String) async throws -> [MediaItem] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func recentlyAdded(limit: Int) async throws -> [MediaItem] { [] }
    func hubs() async throws -> [MediaHub] { [] }
    func hubs(in library: MediaLibrary) async throws -> [MediaHub] { [] }

    func sortOptions(for kind: MediaLibrary.LibraryKind) -> [LibrarySortOption] {
        [.titleAsc, .titleDesc, .releaseDateDesc, .releaseDateAsc]
    }

    func resolveStream(for itemRef: MediaItemRef, sourceID: String?, maxBitrate: Int?) async throws -> StreamInfo {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        return try await owner.resolveStream(for: itemRef, sourceID: sourceID, maxBitrate: maxBitrate)
    }

    func progressReporter(for itemRef: MediaItemRef, sourceID: String?, playSessionID: String?) -> any ProgressReporter {
        CombinedProgressReporter(catalog: catalog, ref: itemRef, sourceID: sourceID, playSessionID: playSessionID)
    }

    func setSelectedAudioTrack(_ trackID: String, source sourceID: String, of itemRef: MediaItemRef) async throws {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        try await owner.setSelectedAudioTrack(trackID, source: sourceID, of: itemRef)
    }

    func setSelectedSubtitleTrack(_ trackID: String?, source sourceID: String, of itemRef: MediaItemRef) async throws {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        try await owner.setSelectedSubtitleTrack(trackID, source: sourceID, of: itemRef)
    }

    func markPlayed(_ itemRef: MediaItemRef) async throws {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        try await owner.markPlayed(itemRef)
    }

    func markUnplayed(_ itemRef: MediaItemRef) async throws {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        try await owner.markUnplayed(itemRef)
    }

    func updateProgress(_ itemRef: MediaItemRef, position: TimeInterval) async throws {
        guard let owner = await catalog.owner(for: itemRef) else { throw MediaProviderError.notFound }
        try await owner.updateProgress(itemRef, position: position)
    }

    func isOnWatchlist(_ ref: MediaItemRef) async -> Bool { false }
    func addToWatchlist(_ ref: MediaItemRef) async throws { throw MediaProviderError.backendSpecific(underlying: "combined watchlist not supported") }
    func removeFromWatchlist(_ ref: MediaItemRef) async throws { throw MediaProviderError.backendSpecific(underlying: "combined watchlist not supported") }
}

private struct CombinedProgressReporter: ProgressReporter {
    let catalog: CombinedLibraryCatalog
    let ref: MediaItemRef
    let sourceID: String?
    let playSessionID: String?

    func start(position: TimeInterval) async throws { try await send { try await $0.start(position: position) } }
    func progress(position: TimeInterval) async { await send { await $0.progress(position: position) } }
    func paused(at position: TimeInterval) async { await send { await $0.paused(at: position) } }
    func stopped(at position: TimeInterval) async { await send { await $0.stopped(at: position) } }

    private func send(_ body: @Sendable (any ProgressReporter) async throws -> Void) async throws {
        guard let reporter = await catalog.reporter(for: ref, sourceID: sourceID, playSessionID: playSessionID) else {
            throw MediaProviderError.notFound
        }
        try await body(reporter)
    }

    private func send(_ body: @Sendable (any ProgressReporter) async -> Void) async {
        guard let reporter = await catalog.reporter(for: ref, sourceID: sourceID, playSessionID: playSessionID) else { return }
        await body(reporter)
    }
}
