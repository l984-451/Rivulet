// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// A show kept downloaded: its next unwatched episodes, topped up as they are watched.
nonisolated struct ShowSync: Codable, Sendable, Hashable, Identifiable {
    /// How many episodes the sheet offers to keep; nil keeps every unwatched one.
    static let countChoices: [Int?] = [3, 5, 10, nil]
    static let defaultCount = 5

    var id: String = UUID().uuidString
    /// The server, profile and account, as `DownloadRecord` names them.
    var providerID: String
    var profileID: String?
    var accountID: String?
    /// The show as lists show it, on the download's server key and without credentials.
    var show: MediaItem
    var posterFileName: String?
    /// Nil keeps every unwatched episode.
    var count: Int?
    /// `StreamingQuality` raw value, applied to the downloads this sync starts.
    var quality: String
    /// Deletes this sync's own downloads `DownloadRules.syncRemovalDelay` after they are finished.
    var removesWatched: Bool
    /// The downloads this sync started. Any other download is the viewer's and is never removed.
    var recordIDs: Set<String> = []
    /// When each of `recordIDs` was finished.
    var finishedAt: [String: Date] = [:]
    /// Episodes whose download the viewer deleted; this sync does not fetch them again.
    var skippedItemIDs: Set<String> = []
    /// The last check found fewer unwatched episodes than `count`.
    var isCaughtUp = false
}

extension DownloadRules {
    /// How long a finished episode stays before Remove Watched Episodes deletes it.
    static let syncRemovalDelay: TimeInterval = 24 * 60 * 60
    /// A finish this recent stands even when the server does not show it yet.
    static let syncFinishGrace: TimeInterval = 10 * 60

    /// The episodes a sync keeps: `nextUnwatched`, past the ones finished here that the server has not
    /// counted yet.
    static func syncPicks(in episodes: [MediaItem], onDeck: MediaItem?, finished: Set<String>, count: Int?) -> [MediaItem] {
        // Specials sort before season 1, so what follows one is found without it.
        if let onDeck, onDeck.seasonNumber == 0, !finished.contains(onDeck.ref.itemID) {
            return [onDeck] + syncPicks(in: episodes.filter { $0.ref != onDeck.ref }, onDeck: nil, finished: finished,
                                        count: count.map { $0 - 1 })
        }
        let ordered = EpisodePicker.inPlaybackOrder(episodes.filter { $0.kind == .episode })
        func isDone(_ episode: MediaItem) -> Bool { episode.userState.isPlayed || finished.contains(episode.ref.itemID) }
        let open = episodes.filter { !finished.contains($0.ref.itemID) }
        var start = onDeck
        if let onDeck, onDeck.seasonNumber != 0 {
            if finished.contains(onDeck.ref.itemID) {
                start = ordered.drop { $0.ref != onDeck.ref }.dropFirst().first { !isDone($0) && $0.seasonNumber != 0 }
                // Nothing follows it, and an earlier unwatched episode is not what comes next.
                guard start != nil else { return [] }
            }
        } else if !open.contains(where: { $0.userState.isInProgress && $0.seasonNumber != 0 }) {
            // A finished special, or no On Deck: Jellyfin and Emby also answer that when only that request failed.
            let last = ordered.lastIndex { isDone($0) && $0.seasonNumber != 0 }
            start = last.flatMap { ordered[$0...].first { !isDone($0) && $0.seasonNumber != 0 } }
        }
        return nextUnwatched(in: open, onDeck: start, count: count ?? .max)
    }

    /// The finish times after the server's answer. An episode it shows as watched is finished; one marked
    /// unwatched, being watched again or picked to keep is not. An episode the server left out is unchanged.
    static func syncFinishes(_ sync: ShowSync, records: [DownloadRecord], episodes: [MediaItem],
                             picks: [MediaItem], pending: Set<String>, now: Date) -> [String: Date] {
        let byID = Dictionary(episodes.map { ($0.ref.itemID, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Set(picks.map(\.ref.itemID))
        var result = sync.finishedAt
        for record in records where sync.recordIDs.contains(record.id) {
            guard let episode = byID[record.itemID] else { continue }
            let known = sync.finishedAt[record.id]
            if kept.contains(record.itemID) {
                result[record.id] = nil
            } else if episode.countsAsWatched {
                // From now, not from when the server says: an old view must not delete a file as it lands or is rewatched.
                result[record.id] = known ?? now
            } else if pending.contains(record.itemID) {
                result[record.id] = known ?? now
            } else if let known, now.timeIntervalSince(known) >= syncFinishGrace {
                result[record.id] = nil
            }
        }
        return result
    }

    /// The downloads whose time is up.
    static func syncRemovals(_ sync: ShowSync, now: Date) -> Set<String> {
        guard sync.removesWatched else { return [] }
        return sync.recordIDs.filter { id in
            sync.finishedAt[id].map { now.timeIntervalSince($0) >= syncRemovalDelay } ?? false
        }
    }

    /// When the next download's time is up, nil when none is waiting.
    static func nextSyncRemoval(_ syncs: [ShowSync]) -> Date? {
        syncs.filter(\.removesWatched)
            .flatMap { sync in sync.recordIDs.compactMap { sync.finishedAt[$0] } }
            .min()?.addingTimeInterval(syncRemovalDelay)
    }

    /// This sync's unfinished downloads that are no longer wanted: the count went down, or the viewer moved on.
    static func syncCancellations(_ sync: ShowSync, records: [DownloadRecord], picks: [MediaItem]) -> [String] {
        let kept = Set(picks.map(\.ref.itemID))
        return records.filter { sync.recordIDs.contains($0.id) && $0.state != .completed && !kept.contains($0.itemID) }
            .map(\.id)
    }
}
