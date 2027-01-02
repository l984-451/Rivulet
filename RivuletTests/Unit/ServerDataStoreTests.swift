// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import XCTest
@testable import Rivulet

@MainActor
final class ServerDataStoreTests: XCTestCase {
    private let jellyfin = StubMediaProvider(id: "jellyfin:srv", kind: .jellyfin)
    private let settings = LibrarySettingsManager.shared
    private var savedOrder: [String] = []
    private var savedHidden: Set<String> = []
    private var savedAccount: Data?

    override func setUp() async throws {
        try await super.setUp()
        savedOrder = settings.libraryOrder
        savedHidden = settings.hiddenLibraryKeys
        savedAccount = UserDefaults.standard.data(forKey: JellyfinSession.accountKey)
    }

    override func tearDown() async throws {
        settings.libraryOrder = savedOrder
        settings.hiddenLibraryKeys = savedHidden
        if let savedAccount {
            UserDefaults.standard.set(savedAccount, forKey: JellyfinSession.accountKey)
        } else {
            UserDefaults.standard.removeObject(forKey: JellyfinSession.accountKey)
        }
        try await super.tearDown()
    }

    private func library(_ id: String, _ kind: MediaLibrary.LibraryKind) -> MediaLibrary {
        MediaLibrary(id: id, providerID: "jellyfin:srv", title: id, kind: kind)
    }

    private func recentlyAdded(_ libraryID: String, _ itemID: String) -> MediaHub {
        MediaHub(id: "\(libraryID).recentlyAdded", providerID: "jellyfin:srv",
                 title: "Recently Added in \(libraryID)", style: .shelf,
                 items: [JellyfinFixtures.mediaItem(itemID)])
    }

    func test_row_carriesThePagingKey_andSurvivesTheCache() throws {
        let hub = MediaHub(id: "lib.recentlyAdded", providerID: "jellyfin:srv", title: "T", style: .shelf, items: [],
                           pagingKey: "Items?parentId=lib")
        let row = ServerDataStore.row(hub)
        XCTAssertEqual(row.pagingKey, "Items?parentId=lib")
        let decoded = try JSONDecoder().decode(CachedHomeHub.self, from: JSONEncoder().encode(row))
        XCTAssertEqual(decoded.pagingKey, "Items?parentId=lib")
        let old = #"{"id":"a","title":"T","isContinueWatching":false,"items":[]}"#
        XCTAssertNil(try JSONDecoder().decode(CachedHomeHub.self, from: Data(old.utf8)).pagingKey)
    }

    func test_load_keepsVideoPhotoAndMusicLibraries() async {
        jellyfin.libraryList = [library("m", .movies), library("t", .shows), library("mu", .music),
                                library("p", .photos), library("x", .mixed), library("l", .liveTV)]
        jellyfin.hubsByLibrary = ["p": [recentlyAdded("p", "z")], "mu": [recentlyAdded("mu", "y")]]
        let store = ServerDataStore(observesRefresh: false)

        await store.load(from: jellyfin)

        XCTAssertEqual(store.libraries.map(\.id), ["m", "t", "mu", "p", "x"])
        XCTAssertFalse(store.homeRows.contains { $0.id.hasSuffix("|p.recentlyAdded") },
                       "a photo library has no Home row")
        XCTAssertTrue(store.homeRows.contains { $0.id.hasSuffix("|mu.recentlyAdded") },
                      "a music library has a Recently Added row, as on Plex")
    }

    func test_load_rows_continueWatchingThenEachLibrarysRecentlyAdded() async {
        jellyfin.libraryList = [library("m", .movies), library("t", .shows)]
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("a")]
        jellyfin.hubsByLibrary = [
            "m": [MediaHub(id: "m.continueWatching", providerID: "jellyfin:srv", title: "Continue Watching",
                           style: .shelf, items: [JellyfinFixtures.mediaItem("a")]),
                  recentlyAdded("m", "b")],
            "t": [recentlyAdded("t", "c")]
        ]
        let store = ServerDataStore(observesRefresh: false)

        await store.load(from: jellyfin)

        XCTAssertEqual(store.homeRows.map(\.id),
                       ["jellyfin:srv|continueWatching", "jellyfin:srv|m.recentlyAdded", "jellyfin:srv|t.recentlyAdded"],
                       "Home takes each library's Recently Added; its library Continue Watching row is page-only")
        XCTAssertEqual(store.homeRows.map(\.hubIdentifier), store.homeRows.map(\.id))
        XCTAssertEqual(store.homeRows.map(\.isContinueWatching), [true, false, false])
        XCTAssertEqual(store.homeRows.map(\.title), ["Continue Watching", "Recently Added in m", "Recently Added in t"])
        XCTAssertTrue(store.homeRows.allSatisfy { $0.hubKey == nil }, "a hub key would turn on Plex row paging")
        XCTAssertFalse(store.isLoading)
    }

    func test_load_failure_keepsWhatWasThere() async {
        jellyfin.libraryList = [library("m", .movies)]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)

        jellyfin.librariesError = URLError(.timedOut)
        await store.load(from: jellyfin)

        XCTAssertEqual(store.libraries.map(\.id), ["m"], "a server that drops off must not empty the sidebar")
        XCTAssertFalse(store.isLoading)
    }

    func test_load_continueWatchingFailure_keepsItsRow() async {
        jellyfin.libraryList = [library("m", .movies)]
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("a")]
        jellyfin.hubsByLibrary = ["m": [recentlyAdded("m", "b")]]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)

        jellyfin.continueWatchingError = URLError(.timedOut)
        await store.load(from: jellyfin)

        XCTAssertEqual(store.homeRows.map(\.id), ["jellyfin:srv|continueWatching", "jellyfin:srv|m.recentlyAdded"])
        jellyfin.continueWatchingError = nil
        jellyfin.continueWatchingItems = []
        await store.load(from: jellyfin)
        XCTAssertEqual(store.homeRows.map(\.id), ["jellyfin:srv|m.recentlyAdded"], "an empty answer still removes the row")
    }

    func test_load_hubsFailure_keepsThatLibrarysRow() async {
        jellyfin.libraryList = [library("m", .movies)]
        jellyfin.hubsByLibrary = ["m": [recentlyAdded("m", "b")]]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)

        jellyfin.hubsError = URLError(.timedOut)
        await store.load(from: jellyfin)

        XCTAssertEqual(store.homeRows.map(\.id), ["jellyfin:srv|m.recentlyAdded"])

        jellyfin.hubsError = nil
        jellyfin.hubsByLibrary = ["m": []]
        await store.load(from: jellyfin)
        XCTAssertEqual(store.homeRows.map(\.id), [], "a library with nothing new drops its row")
    }

    func test_reload_afterAUserSwitch_dropsTheLastUsersRows() async throws {
        let account = JellyfinSession.Account(serverURL: URL(string: "http://127.0.0.1:9")!, serverID: "srv",
                                              serverName: "S", userID: "u1", userName: "A")
        UserDefaults.standard.set(try JSONEncoder().encode(account), forKey: JellyfinSession.accountKey)
        let registry = MediaProviderRegistry.shared
        registry.register(jellyfin)
        defer { registry.unregister(providerID: jellyfin.id) }
        jellyfin.accountIDValue = "u1"
        jellyfin.libraryList = [library("m", .movies)]
        jellyfin.hubsByLibrary = ["m": [recentlyAdded("m", "b")]]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)
        XCTAssertFalse(store.homeRows.isEmpty)

        jellyfin.accountIDValue = "u2"
        store.reload()

        XCTAssertTrue(store.homeRows.isEmpty, "the same server id, another user: nothing of the last user's stays")
        XCTAssertTrue(store.libraries.isEmpty)
        XCTAssertEqual(store.sources.first?.accountID, "u2")
    }

    func test_sourceEquality_includesTheProviderAccount() {
        let first = ServerDataStore.Source(providerID: "jellyfin:srv", name: "S", accountID: "u1")
        let second = ServerDataStore.Source(providerID: "jellyfin:srv", name: "S", accountID: "u2")
        XCTAssertNotEqual(first, second)
    }

    func test_reload_withoutAccount_clearsEverything() async {
        UserDefaults.standard.removeObject(forKey: JellyfinSession.accountKey)
        jellyfin.libraryList = [library("m", .movies)]
        jellyfin.hubsByLibrary = ["m": [recentlyAdded("m", "b")]]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)
        XCTAssertFalse(store.homeRows.isEmpty)

        store.reload()

        XCTAssertTrue(store.libraries.isEmpty)
        XCTAssertTrue(store.homeRows.isEmpty)
        XCTAssertFalse(store.isLoading)
    }

    func test_reload_withoutAccount_publishesNothingWhenAlreadyEmpty() {
        UserDefaults.standard.removeObject(forKey: JellyfinSession.accountKey)
        let store = ServerDataStore(observesRefresh: false)
        var publishes = 0
        let sub = store.objectWillChange.sink { publishes += 1 }
        store.reload()
        store.reload()
        sub.cancel()
        XCTAssertEqual(publishes, 0, "a Plex-only user's every foreground would redraw Home")
    }

    func test_visibleHomeRows_followRowAndLibraryVisibility() async {
        jellyfin.libraryList = [library("m", .movies), library("t", .shows)]
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("a")]
        jellyfin.hubsByLibrary = ["m": [recentlyAdded("m", "b")], "t": [recentlyAdded("t", "c")]]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)
        let cw = "jellyfin:srv|continueWatching"
        HomeRowSettings.setHidden(true, for: cw)
        defer { HomeRowSettings.setHidden(false, for: cw) }
        settings.hiddenLibraryKeys.insert(library("t", .shows).settingsKey)

        XCTAssertEqual(store.visibleHomeRows.map(\.id), ["jellyfin:srv|m.recentlyAdded"])
        XCTAssertEqual(store.homeRowsInSidebarOrder.map(\.id), [cw, "jellyfin:srv|m.recentlyAdded"],
                       "Settings lists Home-hidden rows, never sidebar-hidden libraries' rows")
        XCTAssertEqual(store.homeRows.count, 3, "Settings lists hidden rows too, so they can come back")
    }

    func test_visibleLibraries_followSidebarOrderAndVisibility() async {
        jellyfin.libraryList = [library("m", .movies), library("t", .shows), library("x", .mixed)]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)
        settings.libraryOrder = [library("x", .mixed).settingsKey, library("m", .movies).settingsKey]
        settings.hiddenLibraryKeys.insert(library("t", .shows).settingsKey)

        XCTAssertEqual(store.visibleLibraries.map(\.id), ["x", "m"])
    }

    func test_sort_keepsHiddenLibrariesInPlace() {
        let libs = [library("m", .movies), library("t", .shows), library("x", .mixed)]
        settings.libraryOrder = [library("x", .mixed).settingsKey, library("t", .shows).settingsKey, library("m", .movies).settingsKey]
        settings.hiddenLibraryKeys.insert(library("t", .shows).settingsKey)

        XCTAssertEqual(settings.sort(libs).map(\.id), ["x", "t", "m"])
        XCTAssertEqual(settings.filterAndSort(libs).map(\.id), ["x", "m"])
    }

    func test_plexSync_keepsJellyfinKeys() {
        let jellyfinKey = library("m", .movies).settingsKey
        settings.libraryOrder = ["1", jellyfinKey]
        settings.hiddenLibraryKeys = [jellyfinKey, "gone"]

        settings.syncOrderWithLibraries([])

        XCTAssertEqual(settings.libraryOrder, [jellyfinKey], "a Plex refresh must not delete Jellyfin settings")
        XCTAssertEqual(settings.hiddenLibraryKeys, [jellyfinKey])
    }

    func test_moveLibrary_staysInsideItsOwnRun() {
        let a = library("a", .movies).settingsKey, b = library("b", .shows).settingsKey
        settings.libraryOrder = ["1", "2", a, b]

        settings.moveLibrary(key: b, up: true, among: [a, b])
        XCTAssertEqual(Array(settings.libraryOrder.prefix(2)), [b, a])
        XCTAssertEqual(Set(settings.libraryOrder), ["1", "2", a, b], "nothing dropped")

        let before = settings.libraryOrder
        settings.moveLibrary(key: b, up: true, among: [b, a])
        XCTAssertEqual(settings.libraryOrder, before, "the first of a run cannot move up into another server's run")
    }

    /// Settings re-reads the order per move (its page is not rebuilt between
    /// moves); a stale order would swap C against A,B,C twice and save A,C,B.
    func test_moveLibrary_twice_withOrderReReadEachMove() {
        let libs = [library("a", .movies), library("b", .shows), library("c", .mixed)]
        let (a, b, c) = (libs[0].settingsKey, libs[1].settingsKey, libs[2].settingsKey)
        settings.libraryOrder = [a, b, c]

        settings.moveLibrary(key: c, up: true, among: settings.sort(libs).map(\.settingsKey))
        settings.moveLibrary(key: c, up: true, among: settings.sort(libs).map(\.settingsKey))

        XCTAssertEqual(settings.sort(libs).map(\.id), ["c", "a", "b"])
    }

    func test_labelsServers_falseWithoutAJellyfinAccount() {
        XCTAssertFalse(ServerDataStore(observesRefresh: false).labelsServers)
    }

    func test_shown_keepsExtraPlexServers_andOtherKindsOnlyForTheirSignedInAccount() {
        let office = StubMediaProvider(id: "plex:office", kind: .plex)
        let stale = StubMediaProvider(id: "jellyfin:old", kind: .jellyfin)
        let all: [any MediaProvider] = [office, jellyfin, stale]

        XCTAssertEqual(ServerDataStore.shown(all, accountIDs: [.jellyfin: "jellyfin:srv"]).map(\.id),
                       ["plex:office", "jellyfin:srv"])
        XCTAssertEqual(ServerDataStore.shown(all, accountIDs: [:]).map(\.id), ["plex:office"],
                       "a restricted profile, or a signed-out kind, shows none of the other kinds")
    }

    func test_displayName() {
        XCTAssertEqual(MediaProviderKind.plex.displayName, "Plex")
        XCTAssertEqual(MediaProviderKind.jellyfin.displayName, "Jellyfin")
    }

    // MARK: - Several servers (#87)

    func test_twoServers_keepTheirOwnRows_evenWhenLibraryIDsCollide() async {
        let office = StubMediaProvider(id: "plex:office", kind: .plex)
        office.libraryList = [MediaLibrary(id: "1", providerID: "plex:office", title: "Movies", kind: .movies),
                              MediaLibrary(id: "2", providerID: "plex:office", title: "Music", kind: .music)]
        office.hubsByLibrary = ["1": [MediaHub(id: "1.recentlyAdded", providerID: "plex:office", title: "Recently Added in Movies",
                                               style: .shelf, items: [JellyfinFixtures.mediaItem("o", providerID: "plex:office")])]]
        jellyfin.libraryList = [MediaLibrary(id: "1", providerID: "jellyfin:srv", title: "Films", kind: .movies)]
        jellyfin.hubsByLibrary = ["1": [MediaHub(id: "1.recentlyAdded", providerID: "jellyfin:srv", title: "Recently Added in Films",
                                                 style: .shelf, items: [JellyfinFixtures.mediaItem("j")])]]
        let store = ServerDataStore(observesRefresh: false)

        await store.load(from: jellyfin)
        await store.load(from: office)

        XCTAssertEqual(store.libraries.map(\.settingsKey), ["jellyfin:srv/1", "plex:office/1"],
                       "an extra Plex server's music stays on the selected server")
        XCTAssertEqual(store.homeRowsInSidebarOrder.map(\.id),
                       ["jellyfin:srv|1.recentlyAdded", "plex:office|1.recentlyAdded"],
                       "each server's row matches its own library, not the other's with the same id")
    }

    func test_oneServerFailing_keepsTheOthersRows() async {
        let office = StubMediaProvider(id: "plex:office", kind: .plex)
        office.libraryList = [MediaLibrary(id: "1", providerID: "plex:office", title: "Movies", kind: .movies)]
        jellyfin.libraryList = [library("m", .movies)]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)
        await store.load(from: office)

        office.librariesError = URLError(.timedOut)
        await store.load(from: office)

        XCTAssertEqual(store.libraries.map(\.settingsKey), ["jellyfin:srv/m", "plex:office/1"])
    }

    // MARK: - Continue Watching alone

    /// A store loaded with Continue Watching [a] and one Recently Added row.
    private func loadedStore() async -> ServerDataStore {
        jellyfin.libraryList = [library("m", .movies)]
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("a")]
        jellyfin.hubsByLibrary = ["m": [recentlyAdded("m", "x")]]
        let store = ServerDataStore(observesRefresh: false)
        await store.load(from: jellyfin)
        return store
    }

    private func continueWatching(_ store: ServerDataStore) -> [String] {
        store.homeRows.first(where: \.isContinueWatching)?.items.map(\.ref.itemID) ?? []
    }

    func test_refreshContinueWatching_replacesTheRowAndKeepsRecentlyAdded() async {
        let store = await loadedStore()

        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("b")]
        await store.refreshContinueWatching(from: [jellyfin])

        XCTAssertEqual(continueWatching(store), ["b"])
        XCTAssertEqual(store.homeRows.map(\.id), ["jellyfin:srv|continueWatching", "jellyfin:srv|m.recentlyAdded"])
    }

    func test_refreshContinueWatching_anEmptyAnswerDropsTheRow() async {
        let store = await loadedStore()

        jellyfin.continueWatchingItems = []
        await store.refreshContinueWatching(from: [jellyfin])

        XCTAssertEqual(store.homeRows.map(\.id), ["jellyfin:srv|m.recentlyAdded"])
    }

    func test_refreshContinueWatching_aFailedFetchKeepsTheRow() async {
        let store = await loadedStore()

        jellyfin.continueWatchingError = URLError(.timedOut)
        await store.refreshContinueWatching(from: [jellyfin])

        XCTAssertEqual(continueWatching(store), ["a"])
    }

    func test_refreshContinueWatching_skipsAServerNotLoadedYet() async {
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("a")]
        let store = ServerDataStore(observesRefresh: false)

        await store.refreshContinueWatching(from: [jellyfin])

        XCTAssertTrue(store.homeRows.isEmpty, "its libraries decide which rows show; the full load brings it in")
    }

    func test_refreshContinueWatching_dropsAnAnswerForAUserWhoLeftDuringTheFetch() async throws {
        let store = await loadedStore()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("b")]
        jellyfin.continueWatchingGate = { for await _ in held { break } }
        let refresh = Task { await store.refreshContinueWatching(from: [self.jellyfin]) }
        try await Task.sleep(for: .milliseconds(50))

        jellyfin.accountIDValue = "someone else"
        release.yield()
        await refresh.value

        XCTAssertEqual(continueWatching(store), ["a"], "the next user must not see this one's row")
    }

    func test_refreshContinueWatching_anAnswerAskedBeforeANewerLoadIsDropped() async throws {
        let store = await loadedStore()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("stale")]
        jellyfin.continueWatchingGate = { for await _ in held { break } }
        let refresh = Task { await store.refreshContinueWatching(from: [self.jellyfin]) }
        try await Task.sleep(for: .milliseconds(50))

        jellyfin.continueWatchingGate = nil
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("new")]
        await store.load(from: jellyfin)
        release.yield()
        await refresh.value

        XCTAssertEqual(continueWatching(store), ["new"], "the answer to the older question must not replace it")
    }

    func test_refreshContinueWatching_aSlowServerDoesNotHoldAnothersRow() async throws {
        let office = StubMediaProvider(id: "plex:office", kind: .plex)
        office.libraryList = [MediaLibrary(id: "1", providerID: "plex:office", title: "Movies", kind: .movies)]
        office.continueWatchingItems = [JellyfinFixtures.mediaItem("o", providerID: "plex:office")]
        let store = await loadedStore()
        await store.load(from: office)
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        office.continueWatchingGate = { for await _ in held { break } }
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("b")]

        let refresh = Task { await store.refreshContinueWatching(from: [self.jellyfin, office]) }
        try await Task.sleep(for: .milliseconds(50))

        let row = store.homeRows.first { $0.id == "jellyfin:srv|continueWatching" }
        XCTAssertEqual(row?.items.map(\.ref.itemID), ["b"], "one server's answer shows while another's is still out")
        release.yield()
        await refresh.value
    }

    func test_load_whoseOwnFetchFailedKeepsARowFetchedSince() async throws {
        let store = await loadedStore()
        // The fetch alone is asked first and answers late.
        let (heldRow, releaseRow) = AsyncStream.makeStream(of: Void.self)
        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("b")]
        jellyfin.continueWatchingGate = { for await _ in heldRow { break } }
        let refresh = Task { await store.refreshContinueWatching(from: [self.jellyfin]) }
        try await Task.sleep(for: .milliseconds(50))
        // A load begins after it, and its own Continue Watching fetch fails.
        let (heldLoad, releaseLoad) = AsyncStream.makeStream(of: Void.self)
        jellyfin.continueWatchingError = URLError(.timedOut)
        jellyfin.hubsGate = { for await _ in heldLoad { break } }
        let load = Task { await store.load(from: self.jellyfin) }
        try await Task.sleep(for: .milliseconds(50))

        releaseRow.yield()
        await refresh.value
        releaseLoad.yield()
        await load.value

        XCTAssertEqual(continueWatching(store), ["b"], "a load with no answer of its own has nothing newer to put back")
    }

    func test_load_begunBeforeARowWasFetchedAloneKeepsTheNewerRow() async throws {
        let store = await loadedStore()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        jellyfin.hubsGate = { for await _ in held { break } }
        // This load reads Continue Watching [a], then waits on the library's row.
        let slow = Task { await store.load(from: jellyfin) }
        try await Task.sleep(for: .milliseconds(50))

        jellyfin.continueWatchingItems = [JellyfinFixtures.mediaItem("b")]
        await store.refreshContinueWatching(from: [jellyfin])
        release.yield()
        await slow.value

        XCTAssertEqual(continueWatching(store), ["b"], "the older load must not put [a] back")
    }
}
