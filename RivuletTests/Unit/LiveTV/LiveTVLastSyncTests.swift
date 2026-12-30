// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// Answers from its server once, then from its cache, as the real sources do.
private final class CachingSource: LiveTVProvider, @unchecked Sendable {
    let sourceType = LiveTVSourceType.genericM3U
    let sourceId: String
    let displayName = "Stub"
    private let fails: Bool
    var isConnected: Bool { get async { true } }
    private(set) var lastChannelFetch: Date?

    init(id: String, fails: Bool = false) {
        sourceId = id
        self.fails = fails
    }

    func fetchChannels() async throws -> [UnifiedChannel] {
        lastChannelFetch == nil ? try await refreshChannels() : [channel]
    }
    func refreshChannels() async throws -> [UnifiedChannel] {
        if fails { throw LiveTVProviderError.notConnected }
        lastChannelFetch = Date()
        return [channel]
    }
    private var channel: UnifiedChannel {
        UnifiedChannel(id: "ch-\(sourceId)", sourceType: .genericM3U, sourceId: sourceId, name: "Stub")
    }
    func fetchEPG(for channels: [UnifiedChannel], startDate: Date, endDate: Date) async throws -> [String: [UnifiedProgram]] { [:] }
    func getCurrentProgram(for channel: UnifiedChannel) async -> UnifiedProgram? { nil }
    func buildStreamURL(for channel: UnifiedChannel) -> URL? { nil }
}

/// "Last Synced" in a source's settings is when its server last answered, not when its cache did.
@MainActor
final class LiveTVLastSyncTests: XCTestCase {
    private let store = LiveTVDataStore.shared
    private func lastSync(_ id: String) -> Date? { store.sources.first { $0.id == id }?.lastSync }

    func test_lastSyncIsTheServersAnswer() async throws {
        let good = CachingSource(id: "m3u:lastsync-good"), bad = CachingSource(id: "m3u:lastsync-bad", fails: true)
        store.debugAddTransientSource(good)
        store.debugAddTransientSource(bad)

        // Publishes `sources` before it returns.
        await store.refreshChannels()
        let first = try XCTUnwrap(lastSync(good.sourceId))
        XCTAssertTrue(store.sources.contains { $0.id == bad.sourceId })
        XCTAssertNil(lastSync(bad.sourceId), "a source that never answered has no time")

        await store.loadChannels()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(lastSync(good.sourceId), first, "channels from the cache are not a sync")

        await store.removeSourceLocally(id: good.sourceId)
        await store.removeSourceLocally(id: bad.sourceId)
    }
}
