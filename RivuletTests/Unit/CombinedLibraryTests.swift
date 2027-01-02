// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class CombinedLibraryTests: XCTestCase {
    private func item(_ id: String, provider: String, title: String, kind: MediaKind = .movie,
                      year: Int? = 1995, ids: [String: String] = [:], releaseDate: String? = nil) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: provider, itemID: id), kind: kind, title: title,
            sortTitle: nil, overview: nil, year: year, releaseDate: releaseDate, runtime: nil,
            parentRef: nil, grandparentRef: nil, episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil, externalIDs: ids)
    }

    private func library(_ id: String, provider: String, kind: MediaLibrary.LibraryKind = .movies) -> MediaLibrary {
        MediaLibrary(id: id, providerID: provider, title: id, kind: kind)
    }

    func test_sharedExternalIDs_mergeAndKeepEveryCopy() {
        let a = item("a", provider: "plex:a", title: "Heat", ids: ["tmdb": "949"])
        let b = item("b", provider: "jellyfin:b", title: "Heat", ids: ["tmdb": "949"])
        let groups = CombinedLibraryGrouping.groups([a, b], kind: .movie)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.ref), [a.ref, b.ref])
        XCTAssertEqual(groups[0].representative.ref, a.ref)
        XCTAssertEqual(groups[0].copy(providerID: "jellyfin:b")?.ref, b.ref)
    }

    func test_conflictingIDsAndRemakes_staySeparate() {
        let original = item("a", provider: "plex:a", title: "Heat", year: 1995, ids: ["tmdb": "949"])
        let conflict = item("b", provider: "jellyfin:b", title: "Heat", year: 1995, ids: ["tmdb": "950"])
        let remake = item("c", provider: "plex:c", title: "Heat", year: 2015, ids: [:])
        XCTAssertEqual(CombinedLibraryGrouping.groups([original, conflict], kind: .movie).count, 2)
        XCTAssertEqual(CombinedLibraryGrouping.groups([original, remake], kind: .movie).count, 2)
    }

    func test_idlessFallback_requiresExactlyTwoMatchingCopies() {
        let a = item("a", provider: "plex:a", title: "Heat", year: 1995)
        let b = item("b", provider: "jellyfin:b", title: " heat ", year: 1995)
        XCTAssertEqual(CombinedLibraryGrouping.groups([a, b], kind: .movie).count, 1)

        let c = item("c", provider: "emby:c", title: "HEAT", year: 1995)
        XCTAssertEqual(CombinedLibraryGrouping.groups([a, b, c], kind: .movie).count, 3,
                       "three ambiguous copies must not collapse into one guessed title")
        let unknownYear = item("d", provider: "emby:d", title: "Heat", year: nil)
        XCTAssertEqual(CombinedLibraryGrouping.groups([a, unknownYear], kind: .movie).count, 2)
    }

    func test_movieAndShowNumericIDs_haveDifferentScopes() {
        let movie = item("m", provider: "plex:a", title: "Same", kind: .movie, ids: ["tmdb": "1"])
        let show = item("s", provider: "jellyfin:b", title: "Same", kind: .show, ids: ["tmdb": "1"])
        XCTAssertEqual(CombinedLibraryGrouping.groups([movie, show], kind: .movie).count, 1)
        XCTAssertEqual(CombinedLibraryGrouping.groups([movie, show], kind: .show).count, 1)
        XCTAssertEqual(CombinedLibraryGrouping.groups([movie, show], kind: .movie)[0].items.map(\.kind), [.movie])
        XCTAssertEqual(CombinedLibraryGrouping.groups([movie, show], kind: .show)[0].items.map(\.kind), [.show])
    }

    func test_transitiveBridge_mergesOnlyCompatibleGroups() {
        let a = item("a", provider: "plex:a", title: "A", ids: ["tmdb": "1"])
        let b = item("b", provider: "jellyfin:b", title: "B", ids: ["imdb": "tt1"])
        let bridge = item("c", provider: "emby:c", title: "C", ids: ["tmdb": "1", "imdb": "tt1"])
        let groups = CombinedLibraryGrouping.groups([a, b, bridge], kind: .movie)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups[0].items.map(\.ref)), Set([a.ref, b.ref, bridge.ref]))

        let conflict = item("d", provider: "plex:d", title: "D", ids: ["tmdb": "2", "imdb": "tt1"])
        XCTAssertEqual(CombinedLibraryGrouping.groups([a, b, bridge, conflict], kind: .movie).count, 2)
    }

    func test_globalSort_precedesPagination() {
        let items = ["D", "B", "A", "C"].enumerated().map { index, title in
            item("\(index)", provider: "plex:a", title: title, ids: ["tmdb": "\(index)"])
        }
        let groups = CombinedLibraryGrouping.groups(items, kind: .movie)
        let first = CombinedLibraryGrouping.page(groups, sort: .titleAsc, page: Page(offset: 1, limit: 2))
        XCTAssertEqual(first.items.map(\.title), ["B", "C"])
        XCTAssertEqual(first.total, 4)
        XCTAssertEqual(first.nextPage, Page(offset: 3, limit: 2))
        let last = CombinedLibraryGrouping.page(groups, sort: .titleAsc, page: first.nextPage!)
        XCTAssertEqual(last.items.map(\.title), ["D"])
        XCTAssertNil(last.nextPage)
    }

    func test_catalog_honorsHiddenLibraries() async {
        let provider = StubMediaProvider(id: "plex:a", kind: .plex)
        let visible = library("visible", provider: provider.id)
        let hidden = library("hidden", provider: provider.id)
        provider.libraryList = [visible, hidden]
        provider.itemsByLibrary = [
            visible.id: [item("v", provider: provider.id, title: "Visible", ids: ["tmdb": "1"])],
            hidden.id: [item("h", provider: provider.id, title: "Hidden", ids: ["tmdb": "2"])],
        ]
        let catalog = CombinedLibraryCatalog(providerList: { [provider] }, libraryIsVisible: { library, _ in library.id != "hidden" })
        let libraries = await catalog.libraries()
        let page = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        XCTAssertEqual(libraries.map(\.id), ["movies"])
        XCTAssertEqual(page.items.map(\.title), ["Visible"])
    }

    func test_catalog_keepsLastGoodItemsWhenAProviderFails() async {
        let provider = StubMediaProvider(id: "plex:a", kind: .plex)
        let movies = library("movies", provider: provider.id)
        provider.libraryList = [movies]
        provider.itemsByLibrary = [movies.id: [item("a", provider: provider.id, title: "A", ids: ["tmdb": "1"])]]
        let catalog = CombinedLibraryCatalog(providerList: { [provider] }, libraryIsVisible: { _, _ in true })
        let first = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        XCTAssertEqual(first.items.map(\.title), ["A"])

        provider.itemsError = URLError(.timedOut)
        let cached = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        XCTAssertEqual(cached.items.map(\.title), ["A"])

        provider.itemsError = nil
        provider.itemsByLibrary = [movies.id: [item("b", provider: provider.id, title: "B", ids: ["tmdb": "2"])]]
        let refreshed = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        XCTAssertEqual(refreshed.items.map(\.title), ["B"])
    }

    func test_catalog_drainsProviderPagesBeforeGlobalPage() async {
        let provider = StubMediaProvider(id: "plex:a", kind: .plex)
        let movies = library("movies", provider: provider.id)
        provider.libraryList = [movies]
        provider.itemsPageSize = 2
        provider.itemsByLibrary = [movies.id: ["D", "B", "A", "C"].enumerated().map { index, title in
            item("\(index)", provider: provider.id, title: title, ids: ["tmdb": "\(index)"])
        }]
        let catalog = CombinedLibraryCatalog(providerList: { [provider] }, libraryIsVisible: { _, _ in true })
        let page = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 3))
        XCTAssertEqual(page.items.map(\.title), ["A", "B", "C"])
        XCTAssertEqual(page.total, 4)
        XCTAssertEqual(provider.itemsRequests.count, 2)
    }

    func test_providerID_isColonQualified_andInvalidLibrariesThrow() async {
        XCTAssertEqual(CombinedLibraryProvider.id, "combined:library")
        XCTAssertEqual(MediaProviderKind(providerID: CombinedLibraryProvider.id), .combined)
        let provider = CombinedLibraryProvider(providerList: { [] }, libraryIsVisible: { _, _ in true })
        let invalid = library("other", provider: CombinedLibraryProvider.id)
        do {
            _ = try await provider.items(in: invalid, sort: .titleAsc, page: Page(offset: 0, limit: 20))
            XCTFail("an unknown combined library must not be treated as Shows")
        } catch {
            guard case MediaProviderError.notFound = error else { return XCTFail("wrong error: \(error)") }
        }
        let wrongOwner = library("movies", provider: "plex:a")
        do {
            _ = try await provider.items(in: wrongOwner, sort: .titleAsc, page: Page(offset: 0, limit: 20))
            XCTFail("another provider's library must not be accepted")
        } catch {
            guard case MediaProviderError.notFound = error else { return XCTFail("wrong error: \(error)") }
        }
    }

    func test_lastGood_isIndependentPerKind() async {
        let provider = StubMediaProvider(id: "plex:a", kind: .plex)
        let movies = library("movies", provider: provider.id, kind: .movies)
        let shows = library("shows", provider: provider.id, kind: .shows)
        provider.libraryList = [movies, shows]
        provider.itemsByLibrary = [
            movies.id: [item("m", provider: provider.id, title: "Movie", ids: ["tmdb": "1"])],
            shows.id: [item("s", provider: provider.id, title: "Show", kind: .show, ids: ["tmdb": "2"])],
        ]
        let catalog = CombinedLibraryCatalog(providerList: { [provider] }, libraryIsVisible: { _, _ in true })
        _ = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        _ = await catalog.page(kind: .show, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        provider.itemsError = URLError(.timedOut)
        let cachedMovies = await catalog.page(kind: .movie, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        let cachedShows = await catalog.page(kind: .show, sort: .titleAsc, page: Page(offset: 0, limit: 20))
        XCTAssertEqual(cachedMovies.items.map(\.title), ["Movie"])
        XCTAssertEqual(cachedShows.items.map(\.title), ["Show"])
    }

    func test_visibility_usesTheExactAccountScope() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CombinedLibraryVisibilityTests"))
        defer { defaults.removePersistentDomain(forName: "CombinedLibraryVisibilityTests") }
        let movies = library("movies", provider: "jellyfin:a")
        let key = SidebarLibraryVisibility.key(for: movies)
        defaults.set([key], forKey: "hiddenLibraryKeys_provider_jellyfin:a_u1")
        XCTAssertFalse(CombinedLibrarySettings.isLibraryVisible(movies, accountID: "u1", defaults: defaults))
        XCTAssertTrue(CombinedLibrarySettings.isLibraryVisible(movies, accountID: "u2", defaults: defaults))
    }

    func test_restrictedProfile_filtersCombinedProvider() {
        let real = StubMediaProvider(id: "plex:a", kind: .plex)
        let combined = StubMediaProvider(id: CombinedLibraryProvider.id, kind: .combined)
        let providers: [any MediaProvider] = [real, combined]
        XCTAssertEqual(OtherServerKind.shown(providers, accountIDs: [:]).map(\.id),
                       ["plex:a", CombinedLibraryProvider.id])
        XCTAssertEqual(OtherServerKind.shown(providers, accountIDs: [:], restricted: true).map(\.id), ["plex:a"])
    }

    func test_settingIsOffByDefault_andRegistryToggleAddsAndRemovesProvider() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CombinedLibraryTests"))
        defer { defaults.removePersistentDomain(forName: "CombinedLibraryTests") }
        XCTAssertFalse(CombinedLibrarySettings.isOn(defaults: defaults))
        var changes = 0
        let observer = NotificationCenter.default.addObserver(forName: CombinedLibrarySettings.changedNotification,
                                                               object: nil, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        CombinedLibrarySettings.set(true, defaults: defaults)
        XCTAssertTrue(CombinedLibrarySettings.isOn(defaults: defaults))
        XCTAssertEqual(changes, 1)
        CombinedLibrarySettings.set(true, defaults: defaults)
        XCTAssertEqual(changes, 1, "a no-op write does not rebuild the registry")
        CombinedLibrarySettings.set(false, defaults: defaults)
        XCTAssertFalse(CombinedLibrarySettings.isOn(defaults: defaults))
        XCTAssertEqual(changes, 2)

        let registry = MediaProviderRegistry()
        let combined = StubMediaProvider(id: CombinedLibraryProvider.id, kind: .combined)
        registry.populate(plexServerURL: "http://plex.test", plexToken: "t", plexMachineID: "m", plexName: "Plex")
        XCTAssertNil(registry.provider(for: CombinedLibraryProvider.id), "default off registers no aggregate")
        registry.populate(plexServerURL: "http://plex.test", plexToken: "t", plexMachineID: "m", plexName: "Plex",
                          combinedLibrary: combined)
        XCTAssertNotNil(registry.provider(for: CombinedLibraryProvider.id))
        registry.populate(plexServerURL: "http://plex.test", plexToken: "t", plexMachineID: "m", plexName: "Plex")
        XCTAssertNil(registry.provider(for: CombinedLibraryProvider.id))
    }
}
