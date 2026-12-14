// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI
import Testing
@testable import Rivulet

private extension FeaturedShelfPages.Feed {
    init(_ hub: MediaHub, refresh: Int) {
        var updated = hub
        updated.featuredRefresh = refresh
        self.init(updated)
    }
}

extension FeaturedShelfTests {
    private func makeMovie(_ id: Int, title: String) -> MediaItem {
        mediaItem(PlexMetadata(ratingKey: String(id), type: "movie", title: title))
    }

    private func makeMovies(_ ids: some Sequence<Int>) -> [MediaItem] {
        ids.map { makeMovie($0, title: "Movie \($0)") }
    }

    private func makeHub(_ items: [MediaItem], pagingKey: String? = "/hubs/items") -> MediaHub {
        MediaHub(id: "curated", providerID: "plex:server", title: "Picks",
                 style: .featured, items: items, pagingKey: pagingKey)
    }

    @Test(arguments: [MediaLibrary.LibraryKind.movies, .shows, .mixed])
    func libraryRefreshChangesTheFeedEvenWithAnIdenticalFirstPage(kind: MediaLibrary.LibraryKind) async throws {
        let provider = StubMediaProvider(id: "plex:server")
        let library = MediaLibrary(id: "7", providerID: provider.id, title: "Library", kind: kind)
        provider.hubsByLibrary[library.id] = [makeHub(makeMovies(1...2))]
        let loader = LibraryRowLoader()

        #expect(try await loader.load(provider, library))
        let hub = try #require(loader.rows.first)
        var pages = FeaturedShelfPages()
        let last = try #require(hub.items.last)
        let page = try #require(pages.page(for: hub, approaching: last))
        pages.apply(PagedResult(items: [], total: hub.items.count, nextPage: nil), request: page, hub: hub)
        #expect(pages.page(for: hub, approaching: last) == nil)

        #expect(try await loader.load(provider, library))
        let updated = try #require(loader.rows.first)
        #expect(hub.items == updated.items)
        let old = FeaturedShelfPages.Feed(hub)
        let new = FeaturedShelfPages.Feed(updated)
        #expect(old != new)
        #expect(pages.reload(from: old, to: new, pending: nil, visible: [last.id]) == page)
    }

    @Test
    func lateLibraryResponseCannotRestoreAnOlderFeaturedRow() async throws {
        let loader = LibraryRowLoader()
        let library = MediaLibrary(id: "7", providerID: "plex:server", title: "Library", kind: .movies)
        let old = StubMediaProvider(id: library.providerID)
        let current = StubMediaProvider(id: library.providerID)
        old.hubsByLibrary[library.id] = [makeHub(makeMovies(1...2))]
        current.hubsByLibrary[library.id] = [makeHub(makeMovies(3...4))]
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        old.hubsGate = { for await _ in held { break } }
        let first = Task.immediate { @MainActor in try await loader.load(old, library) }
        #expect(try await loader.load(current, library))
        release.finish()
        #expect(try await first.value == false)
        #expect(loader.rows.first?.items.first?.ref.itemID == "3")
    }

    private final class LibraryNetwork: PlexNetworkManager, @unchecked Sendable {
        var calls: [(key: String, offset: Int)] = []
        var reply = "2"
        var beforeReply: (() -> Void)?

        override func getHubItems(serverURL: String, authToken: String, hubKey: String, hubIdentifier: String?,
                                  start: Int, count: Int) async throws -> (items: [PlexMetadata], totalSize: Int?) {
            calls.append((hubKey, start))
            let item = PlexMetadata(ratingKey: reply, type: "show", title: "Series")
            beforeReply?()
            return ([item], 2)
        }
    }

    @Test(arguments: [false, true])
    func tvCachedFeaturedRowPagesThroughTheLiveSelectedServer(connectionChangesWhileVisible: Bool) async throws {
        let network = LibraryNetwork()
        let registry = MediaProviderRegistry()
        let cached = makeHub([makeMovie(1, title: "One")])
        let live = PlexProvider(machineIdentifier: "restored", displayName: "Plex", serverURL: "https://plex.test",
                                authToken: "test", networkManager: network)
        if connectionChangesWhileVisible {
            registry.register(StubMediaProvider(id: cached.providerID))
        } else {
            registry.register(live)
        }
        let shelf = TVFeaturedShelf(hub: cached, registry: registry, visible: { [] }, onChange: {})
        let visible = try #require(shelf.items.last)
        func focusIdentity(_ item: MediaItem) -> String? {
            var section = HomeSectionData.hub(id: .hub(cached.id), title: cached.title, items: [item],
                                              isContinueWatching: false, hubKey: nil, hubIdentifier: "movie.curated")
            section.isFeatured = true
            return PlexHomeViewController.shelfIdentity(section, at: 0)
        }
        let originalIdentity = try #require(focusIdentity(visible))
        if connectionChangesWhileVisible { registry.register(live) }
        shelf.willDisplay(try #require(shelf.items.last))
        try await waitForPlayerCondition { !shelf.isLoading }
        #expect(shelf.items.map(\.ref.itemID) == ["1", "2"])
        #expect(shelf.items.allSatisfy { registry.provider(for: $0.ref.providerID)?.id == live.id })

        let movie = PlexMediaMapper.item(PlexMetadata(ratingKey: "1", type: "movie", title: "One"),
                                         providerID: live.id, serverURL: live.serverURL, authToken: "test")
        let fresh = MediaHub(id: cached.id, providerID: live.id, title: cached.title, style: .featured,
                             items: [movie], pagingKey: cached.pagingKey, featuredRefresh: 1)
        network.reply = "3"
        shelf.update(fresh)
        try await waitForPlayerCondition { !shelf.isLoading }
        #expect(network.calls.map(\.offset) == [1, 1])
        #expect(shelf.items.map(\.ref.itemID) == ["1", "3"])
        #expect(shelf.items.allSatisfy { registry.provider(for: $0.ref.providerID)?.id == live.id })
        let refreshed = try #require(shelf.items.first)
        #expect(focusIdentity(refreshed) == originalIdentity)
    }

    @Test
    func tvLibraryPagesOnItsOwnServerAndRefreshesOncePerPublishedRow() async throws {
        let network = LibraryNetwork()
        let provider = PlexProvider(machineIdentifier: "server", displayName: "Library", serverURL: "https://plex.test",
                                    authToken: "test", networkManager: network)
        let registry = MediaProviderRegistry()
        registry.register(provider)
        registry.register(StubMediaProvider(id: "plex:selected"))
        let movie = makeMovie(1, title: "One")
        let key = "/hubs/items?identifier=movie.curated.7&curatedHubSeed=library"
        let hub = MediaHub(id: "movie.curated.7", providerID: provider.id, title: "Picks",
                           style: .featured, items: [movie], pagingKey: key)
        let row = ServerDataStore.row(hub)
        let initial = try #require(row.featuredHub(provider: .plex, refresh: 1))
        #expect(initial.id == row.id)
        #expect(initial.providerID == provider.id)
        #expect(row.featuredHub(provider: .jellyfin, refresh: 1) == nil)
        let shelf = TVFeaturedShelf(hub: initial, registry: registry, secondaryProviderID: provider.id,
                                    visible: { [movie.id] }, onChange: {})
        shelf.willDisplay(movie)
        shelf.willDisplay(movie)
        try await waitForPlayerCondition { !shelf.isLoading }
        #expect(shelf.items.map(\.ref.itemID) == ["1", "2"])
        #expect(shelf.total == 2)
        #expect(shelf.items.allSatisfy { $0.ref.providerID == provider.id })
        shelf.update(initial)
        #expect(!shelf.isLoading)

        network.reply = "3"
        shelf.update(try #require(row.featuredHub(provider: .plex, refresh: 2)))
        try await waitForPlayerCondition { !shelf.isLoading }
        #expect(shelf.items.map(\.ref.itemID) == ["1", "3"])
        #expect(network.calls.map(\.key) == [key, key])
        #expect(network.calls.map(\.offset) == [1, 1])

        registry.unregister(providerID: provider.id)
        shelf.update(try #require(row.featuredHub(provider: .plex, refresh: 3)))
        try await waitForPlayerCondition { !shelf.isLoading }
        #expect(shelf.items.map(\.ref.itemID) == ["1", "3"])
    }

    @Test
    func tvLibraryDiscardsAnInFlightPageAfterPlexChangesTheSeed() async throws {
        let network = LibraryNetwork()
        let registry = MediaProviderRegistry()
        registry.register(PlexProvider(machineIdentifier: "server", displayName: "Library", serverURL: "https://plex.test",
                                       authToken: "test", networkManager: network))
        let movie = makeMovie(1, title: "One")
        let row = CachedHomeHub(id: "hub:7:movie.curated.7", title: "Picks", isContinueWatching: false,
                                hubKey: "/hubs/items", hubIdentifier: "movie.curated.7", totalSize: nil, items: [movie])
        let initial = try #require(row.featuredHub(provider: .plex, refresh: 1))
        let newKey = "/hubs/items?identifier=movie.curated.7&curatedHubSeed=new"
        var replacement = initial
        replacement.pagingKey = newKey
        var updates = 0
        let shelf = TVFeaturedShelf(hub: initial, registry: registry, visible: { [] }, onChange: { updates += 1 })
        network.beforeReply = { [weak network, weak shelf] in
            network?.beforeReply = nil
            network?.reply = "3"
            shelf?.update(replacement)
        }
        shelf.willDisplay(movie)
        try await waitForPlayerCondition { !shelf.isLoading }
        #expect(network.calls.map(\.key) == ["/hubs/items?identifier=movie.curated.7", newKey])
        #expect(shelf.items.map(\.ref.itemID) == ["1", "3"])
        #expect(updates == 2)
    }

    @Test(arguments: [false, true])
    func refreshRechecksVisibleMoviesWhenPagingBecomesPossible(hadKey: Bool) {
        let movies = makeMovies(1...20)
        let promoted = Array(movies.prefix(10))
        let old = makeHub(hadKey ? movies : promoted, pagingKey: hadKey ? "/movies" : nil)
        let new = makeHub(promoted, pagingKey: "/movies")
        var pages = FeaturedShelfPages()
        let visible = movies[9]
        #expect(pages.page(for: old, approaching: visible) == nil)
        let initial = FeaturedShelfPages.Feed(old)
        let refreshed = FeaturedShelfPages.Feed(new, refresh: 1)
        let inactive = pages.reload(from: initial, to: refreshed, pending: nil, visible: [movies[0].id])
        #expect(inactive == nil)
        let page = pages.reload(from: initial, to: refreshed, pending: nil, visible: [visible.id])
        #expect(page?.offset == new.items.count)
        #expect(page == pages.page(for: new, approaching: visible))
    }

    @Test(ExclusiveKeyWindowTrait())
    func failedPageCanBeRetriedWithoutLeavingTheLastCard() async throws {
        let movie = makeMovie(1, title: "One")
        let hub = MediaHub(id: "curated", providerID: "missing-provider", title: "Picks",
                           style: .featured, items: [movie], pagingKey: "/movies")
        var appearances = 0
        var retries: [() -> Void] = []
        let shelf = FeaturedShelf(hub: hub) { _, _, retry, visibilityChanged in
            Color.clear
                .onAppear {
                    appearances += 1
                    visibilityChanged(movie, true)
                }
                .onChange(of: retry != nil) {
                    if let retry { retries.append(retry) }
                }
        }
        .environmentObject(BrowseStore())
        let window = try show(shelf)
        defer { window.restorePreviousWindow() }
        try await waitForPlayerCondition { retries.count == 1 }
        retries[0]()
        try await waitForPlayerCondition { retries.count == 2 }
        #expect(appearances == 1)
    }

    @Test
    func homeRefreshRetriesFailedPaginationWithoutAnotherAppearance() throws {
        let movie = makeMovie(1, title: "One")
        let other = makeMovie(2, title: "Two")
        let hub = makeHub([movie])
        let initial = FeaturedShelfPages.Feed(hub)
        let refreshed = FeaturedShelfPages.Feed(hub, refresh: 1)
        var pages = FeaturedShelfPages()
        let unvisited = pages.reload(from: initial, to: refreshed, pending: nil)
        #expect(unvisited == nil)
        let first = try #require(pages.page(for: hub, approaching: movie))
        let followUp = pages.apply(nil, request: first, hub: hub)
        #expect(followUp == nil)
        #expect(pages.failedPage == first)
        let retry = pages.reload(from: initial, to: refreshed, pending: nil)
        let request = try #require(retry)
        #expect(request == first)
        pages.apply(PagedResult(items: [other], total: 2, nextPage: nil), request: request, hub: hub)
        #expect(pages.failedPage == nil)
        #expect(pages.extra.map(\.id) == [other.id])
        #expect(pages.page(for: hub, approaching: other) == nil)
    }

    @Test
    func failedRefreshKeepsLoadedCardsAndRetriesTheWholeRequestedRange() throws {
        let items = makeMovies(1...3)
        let hub = makeHub([items[0]])
        var pages = FeaturedShelfPages()
        let first = try #require(pages.page(for: hub, approaching: items[0]))
        let next = Page(offset: 2, limit: first.limit)
        pages.apply(PagedResult(items: [items[1]], total: 3, nextPage: next), request: first, hub: hub)
        pages.apply(nil, request: next, hub: hub)
        let refresh = pages.reload(from: .init(hub), to: .init(hub, refresh: 1), pending: nil)
        let request = try #require(refresh)
        #expect(request.offset == first.offset)
        #expect(request.offset + request.limit == next.offset + next.limit)
        pages.apply(nil, request: request, hub: hub)
        #expect(pages.extra.map(\.id) == [items[1].id])
        #expect(pages.page(for: hub, approaching: items[1]) == request)
        let retry = pages.reload(from: .init(hub, refresh: 1), to: .init(hub, refresh: 2), pending: nil)
        #expect(retry == request)
        pages.apply(PagedResult(items: [items[2]], total: 2, nextPage: nil), request: request, hub: hub)
        #expect(pages.extra.map(\.id) == [items[2].id])
        #expect(pages.page(for: hub, approaching: items[2]) == nil)
    }

    private func beginRefresh(_ pages: inout FeaturedShelfPages, hub: MediaHub, tail: [MediaItem]) throws -> (Page, Page) {
        let first = try #require(pages.page(for: hub, approaching: hub.items[0]))
        let result = PagedResult(items: tail, total: hub.items.count + tail.count, nextPage: nil)
        pages.apply(result, request: first, hub: hub)
        let last = try #require(tail.last)
        #expect(pages.page(for: hub, approaching: last) == nil)
        let reload = pages.reload(from: .init(hub), to: .init(hub, refresh: 1), pending: nil)
        return (first, try #require(reload))
    }

    @Test
    func partialRefreshKeepsLoadedCardsUntilTheWholeRangeArrives() throws {
        let movies = makeMovies(0..<12)
        let hub = makeHub([movies[0]])
        var pages = FeaturedShelfPages()
        let original = Array(movies[1...8])
        let (first, request) = try beginRefresh(&pages, hub: hub, tail: original)
        let start = PagedResult(items: [movies[9], movies[2]], total: 12, nextPage: Page(offset: 3, limit: request.limit))
        let next = pages.apply(start, request: request, hub: hub, visible: [movies[8].id])
        #expect(pages.extra.map(\.id) == original.map(\.id))
        let middle = try #require(next)
        #expect(middle == Page(offset: 3, limit: 6))
        let duplicates = PagedResult(items: [movies[2], movies[0]], total: 12, nextPage: Page(offset: 5, limit: middle.limit))
        let followUp = pages.apply(duplicates, request: middle, hub: hub)
        #expect(pages.extra.map(\.id) == original.map(\.id))
        let last = try #require(followUp)
        #expect(last == Page(offset: 5, limit: 4))
        let end = PagedResult(items: Array(movies[5...8]), total: 12, nextPage: Page(offset: 9, limit: last.limit))
        let more = pages.apply(end, request: last, hub: hub, visible: [movies[8].id])
        #expect(pages.extra.map(\.id) == [9, 2, 5, 6, 7, 8].map { movies[$0].id })
        #expect(more == Page(offset: 9, limit: first.limit))
    }

    @Test(arguments: [false, true])
    func interruptedRefreshRestartsWithoutMixingResults(failed: Bool) throws {
        let movies = makeMovies(0..<6)
        let hub = makeHub([movies[0]])
        var pages = FeaturedShelfPages()
        let original = Array(movies[1...3])
        let (_, request) = try beginRefresh(&pages, hub: hub, tail: original)
        let start = PagedResult(items: [movies[4]], total: 6, nextPage: Page(offset: 2, limit: 3))
        let partial = pages.apply(start, request: request, hub: hub)
        let next = try #require(partial)
        if failed {
            pages.apply(nil, request: next, hub: hub)
            #expect(pages.page(for: hub, approaching: movies[3]) == request)
        }
        let retry = pages.reload(from: .init(hub, refresh: 1), to: .init(hub, refresh: 2), pending: failed ? nil : next)
        #expect(retry == request)
        #expect(pages.extra.map(\.id) == original.map(\.id))
        pages.apply(PagedResult(items: [movies[5]], total: 2, nextPage: nil), request: request, hub: hub)
        #expect(pages.extra.map(\.id) == [movies[5].id])
        #expect(pages.page(for: hub, approaching: movies[5]) == nil)
    }

    @Test
    func duplicateOnlyBatchCanReachTheNextTitle() throws {
        let movie = makeMovie(1, title: "One")
        let hub = makeHub([movie])
        var pages = FeaturedShelfPages()
        let first = try #require(pages.page(for: hub, approaching: movie))
        let next = Page(offset: 3, limit: first.limit)
        let followUp = pages.apply(PagedResult(items: [movie, movie], total: 4, nextPage: next), request: first, hub: hub)
        let request = try #require(followUp)
        #expect(request == next)
        let other = makeMovie(2, title: "Two")
        pages.apply(PagedResult(items: [other], total: 4, nextPage: nil), request: request, hub: hub)
        #expect(pages.extra.map(\.id) == [other.id])
        #expect(pages.page(for: hub, approaching: other) == nil)
    }

    @Test
    func homeRefreshReplacesTheLoadedTailWhenPromotedIDsStayTheSame() throws {
        let items = makeMovies(1...3)
        var hub = makeHub([items[0]], pagingKey: "/original")
        let initial = FeaturedShelfPages.Feed(hub)
        let refreshed = FeaturedShelfPages.Feed(hub, refresh: 1)
        #expect(initial != refreshed)
        var pages = FeaturedShelfPages()
        let first = try #require(pages.page(for: hub, approaching: items[0]))
        pages.apply(PagedResult(items: [items[1]], total: 2, nextPage: nil), request: first, hub: hub)
        let reload = pages.reload(from: initial, to: refreshed, pending: nil)
        let request = try #require(reload)
        #expect(pages.extra.map(\.id) == [items[1].id])
        pages.apply(PagedResult(items: [items[2]], total: 2, nextPage: nil), request: request, hub: hub)
        #expect(pages.extra.map(\.id) == [items[2].id])

        hub.pagingKey = "/replacement"
        let changed = FeaturedShelfPages.Feed(hub, refresh: 1)
        #expect(changed != refreshed)
        let replacement = pages.reload(from: refreshed, to: changed, pending: nil)
        #expect(pages.extra.isEmpty)
        #expect(replacement?.offset == hub.items.count)
        hub.pagingKey = nil
        let removed = pages.reload(from: changed, to: .init(hub, refresh: 1), pending: replacement)
        #expect(removed == nil)
    }

    @Test(arguments: [2, 3, 4])
    func changingPromotedTitlesKeepsTheLoadedRangeAndPendingPage(promotedCount: Int) throws {
        let movies = makeMovies(0..<60)
        let original = makeHub(Array(movies.prefix(3)))
        let updated = makeHub(Array([movies[3], movies[1], movies[2], movies[0]].prefix(promotedCount)))
        var pages = FeaturedShelfPages()
        let first = try #require(pages.page(for: original, approaching: movies[2]))
        let next = Page(offset: first.offset + first.limit, limit: first.limit)
        pages.apply(PagedResult(items: Array(movies[first.offset..<next.offset]), total: movies.count, nextPage: next),
                    request: first, hub: original)
        let reload = pages.reload(from: .init(original), to: .init(updated, refresh: 1), pending: next)
        #expect(pages.extra.map(\.id) == movies[4..<next.offset].map(\.id))
        let request = try #require(reload)
        #expect(request.offset == updated.items.count)
        #expect(request.offset + request.limit == next.offset + next.limit)
        let replacement = Array(movies[5...12])
        pages.apply(PagedResult(items: replacement, total: updated.items.count + replacement.count, nextPage: nil),
                    request: request, hub: updated)
        #expect(pages.extra.map(\.id) == replacement.map(\.id))
    }

    @Test
    func refreshCanExtendAPreviouslyCompleteShelfWithoutAnotherAppearance() throws {
        let movies = makeMovies(0..<12)
        let hub = makeHub([movies[0]])
        var pages = FeaturedShelfPages()
        let tail = Array(movies[1...10])
        let (first, request) = try beginRefresh(&pages, hub: hub, tail: tail)
        let result = PagedResult(items: tail, total: 12, nextPage: Page(offset: 11, limit: request.limit))
        var atStart = pages
        let paused = atStart.apply(result, request: request, hub: hub, visible: [movies[0].id])
        #expect(paused == nil)
        let next = pages.apply(result, request: request, hub: hub, visible: [movies[10].id])
        #expect(next == Page(offset: 11, limit: first.limit))
        let continuation = try #require(next)
        let end = pages.apply(PagedResult(items: [movies[11]], total: 12, nextPage: nil),
                              request: continuation, hub: hub, visible: [movies[10].id])
        #expect(end == nil)
        #expect(pages.extra.map(\.id) == movies.dropFirst().map(\.id))
    }

    @Test
    func duplicatePagesStopOnAnEmptyResponseOrAStalledCursor() throws {
        let movie = makeMovie(1, title: "One")
        let hub = makeHub([movie])
        for (items, offset) in [([movie], 1), ([movie], 4), ([], 2)] {
            var pages = FeaturedShelfPages()
            let first = try #require(pages.page(for: hub, approaching: movie))
            let result = PagedResult(items: items, total: 4, nextPage: Page(offset: offset, limit: first.limit))
            let followUp = pages.apply(result, request: first, hub: hub)
            #expect(followUp == nil)
            #expect(pages.page(for: hub, approaching: movie) == nil)
        }
    }

    @Test
    func hubGridKeepsTheFirstCopyOfEachTitleInServerOrder() {
        let first = makeMovie(1, title: "First")
        let duplicate = makeMovie(1, title: "Duplicate")
        let other = makeMovie(2, title: "Other")
        #expect([other, first, duplicate, other].uniqued().map(\.title) == ["Other", "First"])
    }

    @Test
    func featuredShelfContinuesPastThePromotedBatchInServerOrder() throws {
        let movies = makeMovies(1...27)
        var hub = makeHub(Array(movies.prefix(24)), pagingKey: nil)
        var pages = FeaturedShelfPages()
        #expect(pages.page(for: hub, approaching: movies[23]) == nil)
        hub.pagingKey = "/hubs/items?identifier=movie.curated"
        #expect(pages.page(for: hub, approaching: movies[0]) == nil)
        let first = try #require(pages.page(for: hub, approaching: movies[18]))
        #expect(first.offset == 24)
        let next = Page(offset: 27, limit: 24)
        pages.apply(PagedResult(items: [movies[23], movies[24], movies[24]], total: 28, nextPage: next),
                    request: first, hub: hub)
        #expect(pages.page(for: hub, approaching: movies[24]) == next)
        var refreshing = pages
        let refresh = refreshing.reload(from: .init(hub), to: .init(hub, refresh: 1), pending: nil)
        #expect(refresh == Page(offset: 24, limit: 3))
        pages.apply(PagedResult(items: Array(movies.suffix(2)), total: 29, nextPage: nil), request: next, hub: hub)
        #expect((hub.items + pages.extra).map(\.id) == movies.map(\.id))
        #expect(pages.page(for: hub, approaching: movies[26]) == nil)
        let neighbors = FeaturedShelfPages.neighbors(of: movies[22], in: hub.items + pages.extra)
        #expect(neighbors.artwork.map(\.id) == [23, 24, 25, 26, 21, 20].map { movies[$0].id })
    }

    @Test
    func refreshingSeveralFeaturedPagesKeepsTheNormalPageSize() throws {
        let movies = makeMovies(0..<100)
        let hub = makeHub(Array(movies.prefix(20)))
        var pages = FeaturedShelfPages()
        let first = try #require(pages.page(for: hub, approaching: movies[19]))
        for offset in [first.offset, first.offset + first.limit] {
            let end = offset + first.limit
            pages.apply(PagedResult(items: Array(movies[offset..<end]), total: movies.count,
                                    nextPage: Page(offset: end, limit: first.limit)),
                        request: Page(offset: offset, limit: first.limit), hub: hub)
        }
        let reload = pages.reload(from: .init(hub), to: .init(hub, refresh: 1), pending: nil)
        let refresh = try #require(reload)
        #expect(refresh.limit == first.limit * 2)
        let end = refresh.offset + refresh.limit
        let result = PagedResult(items: Array(movies[refresh.offset..<end]), total: movies.count,
                                 nextPage: Page(offset: end, limit: refresh.limit))
        pages.apply(result, request: refresh, hub: hub)
        let next = try #require(pages.page(for: hub, approaching: movies[end - 1]))
        #expect(next.offset == end)
        #expect(next.limit == first.limit)
    }

    @Test
    func featuredLogosWarmFartherInBothDirectionsAfterNearCards() {
        let items = makeMovies(0..<16)
        let neighbors = FeaturedShelfPages.neighbors(of: items[5], in: items)
        #expect(neighbors.logos.starts(with: neighbors.artwork, by: { $0.id == $1.id }))
        #expect(Set(neighbors.logos.map(\.id)) == Set((0...13).filter { $0 != 5 }.map { items[$0].id }))
        #expect(FeaturedShelfPages.neighbors(of: items[0], in: items).logos.map(\.id) == items[1...8].map(\.id))
        #expect(FeaturedShelfPages.neighbors(of: items[15], in: items).logos.map(\.id) == items[7...14].reversed().map(\.id))
    }
}
