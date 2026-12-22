// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import Foundation

/// Shows kept downloaded. Each check asks the show's server what comes next, downloads what is missing
/// through `DownloadCenter`, and deletes finished episodes when the show's setting says so.
/// Checks run at launch, on return to the app, when an episode is finished and when watched state changes.
@MainActor
final class ShowSyncCenter: ObservableObject {
    static let shared = ShowSyncCenter()

    /// Every profile's and server's syncs; views use `visibleSyncs`.
    @Published private(set) var syncs: [ShowSync] = []

    private static let fileURL = DownloadTransfer.directory.appending(path: "show-syncs.json")
    /// Read at call time: the two centers call each other, so neither may touch the other while it is made.
    private var downloads: DownloadCenter { .shared }
    /// False while the file is there but can't be read (a locked device): then nothing is saved over it.
    private var isReadable = false
    private var isChecking = false
    private var checkAgain = false
    private var removalTimer: Task<Void, Never>?

    private init() { load() }

    private func load() {
        guard !isReadable else { return }
        if FileManager.default.fileExists(atPath: Self.fileURL.path), (try? Data(contentsOf: Self.fileURL)) == nil { return }
        syncs = DownloadsJSONFile.load([ShowSync].self, from: Self.fileURL) ?? []
        isReadable = true
    }

    private func save() {
        guard isReadable else { return }
        try? DownloadsJSONFile.save(syncs, to: Self.fileURL)
    }

    // MARK: - Queries

    /// The current profile's synced shows, by title.
    var visibleSyncs: [ShowSync] {
        let profileID = downloads.currentProfileID, accounts = downloads.signedInAccounts
        let restricted = PlexUserProfileManager.shared.isRestrictedProfile
        return syncs.filter {
            DownloadRules.isVisible(providerID: $0.providerID, ownerProfileID: $0.profileID, ownerAccountID: $0.accountID,
                                    profileID: profileID, restricted: restricted, signedInAccounts: accounts)
        }
        .sorted { $0.show.title.localizedStandardCompare($1.show.title) == .orderedAscending }
    }

    func sync(for show: MediaItemRef) -> ShowSync? {
        guard let key = DownloadIdentity.providerID(for: show, selectedPlexMachineID: downloads.currentServerID) else { return nil }
        return visibleSyncs.first { $0.show.ref.itemID == show.itemID && DownloadIdentity.matches($0.providerID, key) }
    }

    /// This show's downloads, the viewer's own included.
    func records(of sync: ShowSync) -> [DownloadRecord] {
        downloads.visibleRecords.filter { Self.isEpisode($0, of: sync) }
    }

    /// By id too: a download just started may not name its show yet.
    private static func isEpisode(_ record: DownloadRecord, of sync: ShowSync) -> Bool {
        sync.recordIDs.contains(record.id) || (record.item.grandparentRef?.itemID == sync.show.ref.itemID
            && DownloadIdentity.matches(record.providerID, sync.providerID))
    }

    /// Every episode a sync of `show` could keep now, in order.
    func available(for show: MediaItem, sync: ShowSync?) async throws -> [MediaItem] {
        let provider = sync.map { downloads.provider(forDownloadKey: $0.providerID) }
            ?? MediaProviderRegistry.shared.provider(for: show.ref.providerID)
        guard let provider else { throw MediaProviderError.unreachable }
        let answer = try await Self.fetch(show.ref.itemID, from: provider)
        return DownloadRules.syncPicks(in: answer.episodes, onDeck: answer.detail.nextEpisode,
                                       finished: sync.map(finishedItemIDs) ?? [], count: nil)
    }

    // MARK: - Actions

    /// Starts syncing a show, or changes how it syncs. False when its server is not known.
    @discardableResult
    func save(_ show: MediaItem, replacing existing: ShowSync?, count: Int?, quality: StreamingQuality, removesWatched: Bool) -> Bool {
        load()
        guard isReadable else { return false }
        if let existing, let index = syncs.firstIndex(where: { $0.id == existing.id }) {
            // Turning removal on gives episodes finished long ago their 24 hours too.
            if removesWatched, !syncs[index].removesWatched {
                syncs[index].finishedAt = syncs[index].finishedAt.mapValues { _ in Date() }
            }
            syncs[index].count = count
            syncs[index].quality = quality.rawValue
            syncs[index].removesWatched = removesWatched
        } else {
            guard IOSDownloadGate.canDownload(show.ref),
                  let key = DownloadIdentity.providerID(for: show.ref, selectedPlexMachineID: downloads.currentServerID),
                  key != "plex:" else { return false }
            syncs.append(ShowSync(
                providerID: key, profileID: downloads.currentProfileID,
                accountID: key.hasPrefix("plex:") ? nil : MediaProviderRegistry.shared.provider(for: show.ref.providerID)?.accountID,
                show: show.storedForDownload(providerID: key), count: count, quality: quality.rawValue,
                removesWatched: removesWatched))
        }
        save()
        Task { await refresh() }
        return true
    }

    /// Stops topping the show up. Finished downloads stay unless `deletingEpisodes`, which takes every one
    /// on the show's page; ones still on their way are cancelled.
    func stop(_ sync: ShowSync, deletingEpisodes: Bool = false) {
        guard let current = syncs.first(where: { $0.id == sync.id }) else { return }
        let episodes = deletingEpisodes ? records(of: current).map(\.id) : []
        syncs.removeAll { $0.id == sync.id }
        save()
        if let poster = current.posterFileName {
            try? FileManager.default.removeItem(at: DownloadTransfer.directory.appending(path: poster))
        }
        for id in episodes + DownloadRules.syncCancellations(current, records: downloads.records, picks: []) {
            downloads.delete(recordID: id, bySync: true)
        }
        scheduleRemoval()
    }

    // MARK: - From the download center

    /// A downloaded episode was watched to the end. The viewer's own download moves its show on too.
    func finished(recordID id: String) {
        if let index = syncs.firstIndex(where: { $0.recordIDs.contains(id) }) {
            syncs[index].finishedAt[id] = Date()
            save()
        }
        Task { await refresh() }
    }

    /// A downloaded episode is playing again, so it stays.
    func watchingAgain(recordID id: String) {
        guard let index = syncs.firstIndex(where: { $0.finishedAt[id] != nil }) else { return }
        syncs[index].finishedAt[id] = nil
        save()
    }

    /// The viewer deleted a download: a sync must not fetch it straight back.
    func viewerDeleted(_ record: DownloadRecord) {
        let visible = Set(visibleSyncs.map(\.id))
        for index in syncs.indices where syncs[index].recordIDs.contains(record.id)
            || (visible.contains(syncs[index].id) && Self.isEpisode(record, of: syncs[index])) {
            syncs[index].recordIDs.remove(record.id)
            syncs[index].finishedAt[record.id] = nil
            syncs[index].skippedItemIDs.insert(record.itemID)
        }
        save()
    }

    // MARK: - Checking

    /// Checks every visible sync. A call during a check runs one more after it.
    func refresh() async {
        load()
        guard isReadable, !visibleSyncs.isEmpty else { return }
        guard !isChecking else {
            checkAgain = true
            return
        }
        isChecking = true
        repeat {
            checkAgain = false
            for sync in visibleSyncs { await check(sync.id) }
        } while checkAgain
        isChecking = false
        scheduleRemoval()
    }

    private func check(_ id: String) async {
        guard let before = syncs.first(where: { $0.id == id }),
              let provider = downloads.provider(forDownloadKey: before.providerID),
              // Another account's watched state would pick the wrong episodes.
              before.accountID == nil || before.accountID == provider.accountID,
              let answer = try? await Self.fetch(before.show.ref.itemID, from: provider) else { return }
        // Changed, stopped or switched to another profile while the server answered.
        guard let index = syncs.firstIndex(where: { $0.id == id }), visibleSyncs.contains(where: { $0.id == id }),
              // After a server switch the old server's ids would be asked of the new one.
              let key = DownloadIdentity.providerID(for: answer.detail.item.ref, selectedPlexMachineID: downloads.currentServerID),
              DownloadIdentity.matches(key, before.providerID) else { return }
        var sync = syncs[index]
        let next = DownloadRules.syncPicks(in: answer.episodes, onDeck: answer.detail.nextEpisode,
                                           finished: finishedItemIDs(sync), count: sync.count)
        // A deleted one keeps its place in the count, so deleting never pulls in another.
        let picks = next.filter { !sync.skippedItemIDs.contains($0.ref.itemID) }
        sync.finishedAt = DownloadRules.syncFinishes(sync, records: downloads.records, episodes: answer.episodes,
                                                     picks: picks, pending: pendingItemIDs(sync), now: Date())
        sync.isCaughtUp = sync.count.map { next.count < $0 } ?? true
        // Removal waits for the server's answer, so an episode marked unwatched elsewhere is kept.
        let unwanted = DownloadRules.syncRemovals(sync, now: Date())
            .union(DownloadRules.syncCancellations(sync, records: downloads.records, picks: picks))
        for record in unwanted {
            sync.recordIDs.remove(record)
            sync.finishedAt[record] = nil
            downloads.delete(recordID: record, bySync: true)
        }
        for episode in picks {
            if let record = downloads.download(episode, quality: StreamingQuality(rawValue: sync.quality) ?? .original) {
                sync.recordIDs.insert(record)
            }
        }
        if sync != syncs[index] {
            syncs[index] = sync
            save()
        }
        if sync.posterFileName == nil { await savePoster(id, art: answer.detail.item.artwork.poster, provider: provider) }
    }

    /// Both must answer: without On Deck the next episode would be a guess.
    private static func fetch(_ showID: String, from provider: any MediaProvider) async throws
        -> (detail: MediaItemDetail, episodes: [MediaItem]) {
        let ref = MediaItemRef(providerID: provider.id, itemID: showID)
        async let detail = provider.fullDetail(for: ref)
        async let episodes = provider.allEpisodes(of: ref)
        return try await (detail, episodes)
    }

    private func savePoster(_ id: String, art: URL?, provider: any MediaProvider) async {
        guard let key = syncs.first(where: { $0.id == id })?.providerID,
              let data = await downloads.posterData(art, from: provider, downloadKey: key),
              let index = syncs.firstIndex(where: { $0.id == id }) else { return }
        // Not named by a bare UUID: the download center sweeps those when no record owns them.
        let name = "sync-\(id).poster.jpg"
        guard (try? data.write(to: DownloadTransfer.directory.appending(path: name), options: .atomic)) != nil else { return }
        syncs[index].posterFileName = name
        save()
    }

    /// Episodes finished offline, not yet sent to the server.
    private func pendingItemIDs(_ sync: ShowSync) -> Set<String> {
        Set(OfflineProgress.log.entries.filter {
            $0.watched && $0.profileID == downloads.currentProfileID && DownloadIdentity.matches($0.providerID, sync.providerID)
        }.map(\.itemID))
    }

    /// Those, and the ones finished moments ago, which the server may not count yet.
    private func finishedItemIDs(_ sync: ShowSync) -> Set<String> {
        let recent = Set(sync.finishedAt.filter { Date().timeIntervalSince($0.value) < DownloadRules.syncFinishGrace }.keys)
        return pendingItemIDs(sync).union(downloads.records.filter { recent.contains($0.id) }.map(\.itemID))
    }

    // MARK: - Removal

    /// While the app stays open, checks again when the next episode's 24 hours are up. Already up means
    /// the server did not answer, so that waits a while.
    private func scheduleRemoval() {
        removalTimer?.cancel()
        guard let due = DownloadRules.nextSyncRemoval(visibleSyncs) else { return }
        let wait = due.timeIntervalSinceNow
        removalTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait > 0 ? wait : 15 * 60))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }
}
