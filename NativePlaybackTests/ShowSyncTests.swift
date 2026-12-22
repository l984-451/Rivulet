// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

#if os(iOS)
import Foundation
import Testing
@testable import Rivulet_iOS

/// Which episodes a synced show keeps, and which of its downloads it may delete.
@Suite
@MainActor
struct ShowSyncTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    private func episode(_ season: Int, _ number: Int, played: Bool = false, offset: TimeInterval = 0,
                         viewed: Date? = nil) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "plex:srv", itemID: "s\(season)e\(number)"), kind: .episode, title: "e", sortTitle: nil,
            overview: nil, year: nil, runtime: 1800, parentRef: nil,
            grandparentRef: MediaItemRef(providerID: "plex:srv", itemID: "show"),
            episodeNumber: number, seasonNumber: season, childProgress: nil,
            userState: MediaUserState(isPlayed: played, viewOffset: offset, isFavorite: false, lastViewedAt: viewed),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil)
    }

    private func record(_ item: MediaItem, state: DownloadState = .completed, completed: Date? = nil) -> DownloadRecord {
        DownloadRecord(id: "r-" + item.ref.itemID, providerID: "plex:srv", itemID: item.ref.itemID, quality: "original",
                       state: state, item: item, metadata: PlexMetadata(ratingKey: item.ref.itemID), completedAt: completed)
    }

    private func sync(_ records: [DownloadRecord] = [], finished: [String: Date] = [:], removes: Bool = true) -> ShowSync {
        var sync = ShowSync(providerID: "plex:srv", show: episode(1, 1), count: 3, quality: "original", removesWatched: removes)
        sync.recordIDs = Set(records.map(\.id))
        sync.finishedAt = finished
        return sync
    }

    private func picks(_ episodes: [MediaItem], onDeck: MediaItem?, finished: Set<String> = [],
                       count: Int? = 3) -> [String] {
        DownloadRules.syncPicks(in: episodes, onDeck: onDeck, finished: finished, count: count).map(\.ref.itemID)
    }

    // MARK: Picks

    @Test func keepsTheNextEpisodesAcrossSeasons() {
        let all = [episode(1, 1, played: true), episode(1, 2, offset: 600), episode(1, 3), episode(2, 1), episode(2, 2)]
        #expect(picks(all, onDeck: all[1]) == ["s1e2", "s1e3", "s2e1"])
        #expect(picks(all, onDeck: all[1], count: nil) == ["s1e2", "s1e3", "s2e1", "s2e2"])
    }

    /// Finishing an episode brings in one more, before the server has counted the play.
    @Test func finishingMovesOnByOne() {
        let all = (1...5).map { episode(1, $0) }
        #expect(picks(all, onDeck: all[0]) == ["s1e1", "s1e2", "s1e3"])
        #expect(picks(all, onDeck: all[0], finished: ["s1e1"]) == ["s1e2", "s1e3", "s1e4"])
    }

    /// An unwatched episode from long before is not what comes next.
    @Test func finishingDoesNotGoBackToEarlierEpisodes() {
        let all = [episode(1, 1), episode(3, 1), episode(3, 2)]
        #expect(picks(all, onDeck: all[1], finished: ["s3e1"]) == ["s3e2"])
        #expect(picks(all, onDeck: all[2], finished: ["s3e2"]) == [])
    }

    /// Without On Deck it goes on after the last watched episode, never back to skipped ones.
    @Test func missingOnDeckDoesNotStartOver() {
        let all = [episode(1, 1), episode(2, 1, played: true), episode(2, 2), episode(2, 3)]
        #expect(picks(all, onDeck: nil) == ["s2e2", "s2e3"])
        #expect(picks([episode(1, 1), episode(1, 2), episode(2, 1, played: true)], onDeck: nil) == ["s1e1", "s1e2"])
        let special = episode(0, 1)
        #expect(picks([special] + all, onDeck: special, finished: ["s0e1"]) == ["s2e2", "s2e3"])
        #expect(picks([special] + all, onDeck: special) == ["s0e1", "s2e2", "s2e3"])
        #expect(picks([episode(0, 1, offset: 600)] + all, onDeck: nil) == ["s2e2", "s2e3"])
        #expect(picks((1...4).map { episode(1, $0) }, onDeck: nil) == ["s1e1", "s1e2", "s1e3"])
    }

    @Test func fullyWatchedShowKeepsNothing() {
        #expect(picks([episode(1, 1, played: true), episode(1, 2, played: true)], onDeck: nil) == [])
    }

    // MARK: Finishes

    private func finishes(_ sync: ShowSync, _ records: [DownloadRecord], _ episodes: [MediaItem], picks: [MediaItem] = [],
                          pending: Set<String> = []) -> [String: Date] {
        DownloadRules.syncFinishes(sync, records: records, episodes: episodes, picks: picks, pending: pending, now: now)
    }

    /// However long ago the server says it was watched: the viewer may be rewatching it.
    @Test func watchedElsewhereGetsItsFull24Hours() {
        let watched = episode(1, 1, played: true, viewed: now - 900 * hour)
        let r = record(watched, completed: now - 900 * hour)
        let s = sync([r])
        #expect(finishes(s, [r], [watched]) == [r.id: now])
        #expect(finishes(sync([r], finished: [r.id: now - 5 * hour]), [r], [watched]) == [r.id: now - 5 * hour])
    }

    @Test func markedUnwatchedIsKept() {
        let e = episode(1, 1), r = record(e)
        #expect(finishes(sync([r], finished: [r.id: now - 5 * hour]), [r], [e]) == [:])
    }

    @Test func rewatchingIsKept() {
        let e = episode(1, 1, played: true, offset: 600), r = record(e)
        #expect(finishes(sync([r], finished: [r.id: now - 5 * hour]), [r], [e]) == [:])
    }

    @Test func pickedEpisodeIsKept() {
        let e = episode(1, 1, played: true), r = record(e)
        #expect(finishes(sync([r], finished: [r.id: now - 5 * hour]), [r], [e], picks: [e]) == [:])
    }

    /// The server may not count the play yet, or may not have heard of it.
    @Test func recentAndOfflineFinishesStand() {
        let e = episode(1, 1), r = record(e)
        #expect(finishes(sync([r], finished: [r.id: now - 60]), [r], [e]) == [r.id: now - 60])
        #expect(finishes(sync([r], finished: [r.id: now - 5 * hour]), [r], [e], pending: ["s1e1"]) == [r.id: now - 5 * hour])
    }

    @Test func viewersOwnDownloadIsNeverTracked() {
        let e = episode(1, 1, played: true), r = record(e)
        #expect(finishes(sync(), [r], [e]) == [:])
    }

    // MARK: Removal

    @Test func removesOnlyAfter24Hours() {
        let a = record(episode(1, 1)), b = record(episode(1, 2)), c = record(episode(1, 3))
        let s = sync([a, b, c], finished: [a.id: now - 24 * hour, b.id: now - 23 * hour])
        #expect(DownloadRules.syncRemovals(s, now: now) == [a.id])
        #expect(DownloadRules.nextSyncRemoval([s]) == now)
    }

    @Test func removesNothingWhenOffOrNotItsOwn() {
        let a = record(episode(1, 1))
        #expect(DownloadRules.syncRemovals(sync([a], finished: [a.id: now - 99 * hour], removes: false), now: now).isEmpty)
        #expect(DownloadRules.syncRemovals(sync([], finished: [a.id: now - 99 * hour]), now: now).isEmpty)
        #expect(DownloadRules.nextSyncRemoval([sync([a], finished: [a.id: now], removes: false)]) == nil)
    }

    /// A lower count cancels what is still on its way, never a finished download or the viewer's own.
    @Test func cancelsOnlyItsUnfinishedDownloads() {
        let items = (1...4).map { episode(1, $0) }
        let done = record(items[0]), kept = record(items[1], state: .downloading)
        let dropped = record(items[2], state: .waitingForServer), own = record(items[3], state: .downloading)
        #expect(DownloadRules.syncCancellations(sync([done, kept, dropped]), records: [done, kept, dropped, own],
                                                picks: [items[1]]) == [dropped.id])
    }

    @Test func survivesSavingAndLoading() throws {
        let a = record(episode(1, 1))
        var s = sync([a], finished: [a.id: now])
        s.count = nil
        s.skippedItemIDs = ["s1e2"]
        #expect(try JSONDecoder().decode([ShowSync].self, from: JSONEncoder().encode([s])) == [s])
    }
}
#endif
