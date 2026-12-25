// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

private struct SyncStub: LiveTVProvider {
    let sourceType = LiveTVSourceType.genericM3U
    let sourceId: String
    let displayName: String
    var isConnected: Bool { get async { true } }
    func fetchChannels() async throws -> [UnifiedChannel] {
        [UnifiedChannel(id: "ch-\(sourceId)", sourceType: sourceType, sourceId: sourceId, name: displayName)]
    }
    func refreshChannels() async throws -> [UnifiedChannel] { try await fetchChannels() }
    func fetchEPG(for channels: [UnifiedChannel], startDate: Date, endDate: Date) async throws -> [String: [UnifiedProgram]] { [:] }
    func getCurrentProgram(for channel: UnifiedChannel) async -> UnifiedProgram? { nil }
    func buildStreamURL(for channel: UnifiedChannel) -> URL? { nil }
}

/// Answers the fetch but throws on refresh, to prove a failed refresh keeps the earlier time.
private struct RefreshFailStub: LiveTVProvider {
    let sourceType = LiveTVSourceType.genericM3U
    let sourceId: String
    let displayName: String
    var isConnected: Bool { get async { true } }
    func fetchChannels() async throws -> [UnifiedChannel] {
        [UnifiedChannel(id: "ch-\(sourceId)", sourceType: sourceType, sourceId: sourceId, name: displayName)]
    }
    func refreshChannels() async throws -> [UnifiedChannel] {
        throw LiveTVProviderError.networkError(NSError(domain: "stub", code: 1))
    }
    func fetchEPG(for channels: [UnifiedChannel], startDate: Date, endDate: Date) async throws -> [String: [UnifiedProgram]] { [:] }
    func getCurrentProgram(for channel: UnifiedChannel) async -> UnifiedProgram? { nil }
    func buildStreamURL(for channel: UnifiedChannel) -> URL? { nil }
}

private struct FetchFailStub: LiveTVProvider {
    let sourceType = LiveTVSourceType.genericM3U
    let sourceId: String
    let displayName: String
    var isConnected: Bool { get async { true } }
    func fetchChannels() async throws -> [UnifiedChannel] {
        throw LiveTVProviderError.networkError(NSError(domain: "stub", code: 1))
    }
    func refreshChannels() async throws -> [UnifiedChannel] { try await fetchChannels() }
    func fetchEPG(for channels: [UnifiedChannel], startDate: Date, endDate: Date) async throws -> [String: [UnifiedProgram]] { [:] }
    func getCurrentProgram(for channel: UnifiedChannel) async -> UnifiedProgram? { nil }
    func buildStreamURL(for channel: UnifiedChannel) -> URL? { nil }
}

/// Every source's "Last Synced" comes from the channel load: a source that answered
/// has a time, one that never answered stays nil so the settings row stays hidden.
@MainActor
final class LiveTVLastSyncTests: XCTestCase {
    private func uniqueId(_ tag: String) -> String { "m3u:lastsync\(tag):\(UInt32.random(in: 0...UInt32.max))" }

    /// Waits for the un-awaited `updateSourceInfo` the load kicks off to publish.
    private func waitUntilPublished(_ id: String, timeout: TimeInterval = 5) async -> LiveTVDataStore.LiveTVSourceInfo? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let info = LiveTVDataStore.shared.sources.first(where: { $0.id == id }) { return info }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return LiveTVDataStore.shared.sources.first(where: { $0.id == id })
    }

    func test_answeredSourceHasLastSync_neverAnsweredOneDoesNot() async {
        let store = LiveTVDataStore.shared
        let okId = uniqueId("ok")
        let badId = uniqueId("bad")
        store.debugAddTransientSource(SyncStub(sourceId: okId, displayName: "OK"))
        store.debugAddTransientSource(FetchFailStub(sourceId: badId, displayName: "Bad"))

        await store.loadChannels()
        let ok = await waitUntilPublished(okId)
        let bad = await waitUntilPublished(badId)

        XCTAssertNotNil(ok?.lastSync, "a source whose fetch succeeded must carry its time")
        XCTAssertNil(bad?.lastSync, "a source that never answered must stay nil")

        await store.removeSourceLocally(id: okId)
        await store.removeSourceLocally(id: badId)
    }

    func test_failedRefreshKeepsTheEarlierSyncTime() async {
        let store = LiveTVDataStore.shared
        let id = uniqueId("stale")
        store.debugAddTransientSource(RefreshFailStub(sourceId: id, displayName: "Stale"))

        await store.loadChannels()
        let first = await waitUntilPublished(id)
        XCTAssertNotNil(first?.lastSync)

        await store.refreshChannels()
        let after = store.sources.first(where: { $0.id == id })
        XCTAssertEqual(after?.lastSync, first?.lastSync, "a failed refresh must not clear the last good time")

        await store.removeSourceLocally(id: id)
    }

    func test_removedSourceIsGoneFromSources() async {
        let store = LiveTVDataStore.shared
        let id = uniqueId("gone")
        store.debugAddTransientSource(SyncStub(sourceId: id, displayName: "Gone"))

        await store.loadChannels()
        _ = await waitUntilPublished(id)
        await store.removeSourceLocally(id: id)

        XCTAssertNil(store.sources.first(where: { $0.id == id }))
    }
}