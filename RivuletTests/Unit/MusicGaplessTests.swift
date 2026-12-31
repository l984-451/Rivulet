// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

private final class ReportLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var events: [String] { lock.lock(); defer { lock.unlock() }; return items }
    func count(_ prefix: String) -> Int { events.filter { $0.hasPrefix(prefix) }.count }
}

private struct LoggingReporter: Rivulet.ProgressReporter {
    let id: String
    let log: ReportLog
    func start(position: TimeInterval) async throws { log.add("start:\(id)") }
    func progress(position: TimeInterval) async {}
    func paused(at position: TimeInterval) async {}
    func stopped(at position: TimeInterval) async { log.add("stopped:\(id)") }
}

/// A server for the stub provider: every track streams from music.test, with a report log.
private final class GaplessServer: @unchecked Sendable {
    let log = ReportLog()
    private let lock = NSLock()
    private var ids: [String] = []
    var resolveDelay: Duration = .zero
    var gainDB: Double?

    var resolved: [String] { lock.lock(); defer { lock.unlock() }; return ids }

    func install(on stub: StubMusicProvider) {
        stub.streamHandler = { [self] ref in
            lock.lock(); ids.append(ref.itemID); lock.unlock()
            try? await Task.sleep(for: resolveDelay)
            var stream = StreamInfo(
                source: MediaSource(id: "", container: nil, duration: 0, bitrate: nil, fileSize: nil, fileName: nil,
                                    videoResolution: nil, videoTracks: [], audioTracks: [], subtitleTracks: [],
                                    streamKind: .directPlay, streamURL: URL(string: "https://music.test/\(ref.itemID)")),
                playSessionID: nil, trackInfoAvailable: false)
            stream.normalizationGainDB = gainDB
            return stream
        }
        stub.reporterHandler = { [log] ref in LoggingReporter(id: ref.itemID, log: log) }
    }
}

/// Stands in for AVQueuePlayer: records what the queue loads and enqueues, and advances on command.
@MainActor
private final class FakePlayer: MusicPlayer {
    var loaded: [String] = []
    var enqueued: [String] = []
    var enqueuedGains: [Double?] = []
    var dropped = 0
    var queuedItem = false
    var onEngine = false
    /// An advance already in flight when the queue asks for the item back.
    var refusesDrop = false

    override var canEnqueue: Bool { !onEngine }
    override var hasEnqueued: Bool { queuedItem }

    override func load(url: URL, headers: [String: String], useEngine: Bool = false, gainDB: Double? = nil) {
        loaded.append(url.lastPathComponent)
        onEngine = useEngine
        queuedItem = false
        state = .playing
    }

    override func enqueueNext(url: URL, headers: [String: String], gainDB: Double?) -> Bool {
        enqueuedGains.append(gainDB)
        guard !onEngine, (gainDB ?? 0) <= 0 else { return false }
        enqueued.append(url.lastPathComponent)
        queuedItem = true
        return true
    }

    override func dropEnqueued() -> Bool {
        dropped += 1
        if refusesDrop { return false }
        queuedItem = false
        return true
    }

    override func stop() { queuedItem = false }
    override func play() {}
    override func pause() {}
    override func seek(to time: TimeInterval) {}

    /// The queue player moving onto the enqueued item.
    func advance() {
        guard queuedItem else { return }
        queuedItem = false
        onAdvance?()
    }
}

@MainActor
final class MusicGaplessTests: XCTestCase {
    private var player: FakePlayer!
    private var provider: GaplessServer!
    private var queue: MusicQueue!

    override func setUp() {
        super.setUp()
        player = FakePlayer()
        provider = GaplessServer()
        let stub = StubMusicProvider(id: "plex:x")
        provider.install(on: stub)
        let registry = MusicProviderRegistry()
        registry.register(stub)
        queue = MusicQueue(player: player)
        queue.configure(registry: registry)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: MusicAudioProcessor.loudnessLevelingKey)
        super.tearDown()
    }

    private func track(_ id: String, codec: String? = nil, duration: TimeInterval = 240) -> MusicTrack {
        MusicTrack(
            ref: MediaItemRef(providerID: "plex:x", itemID: id), title: id,
            albumRef: nil, albumTitle: nil, artistRef: nil, artistName: nil,
            trackNumber: nil, discNumber: nil, duration: duration,
            audioCodec: codec, bitrate: nil, sampleRate: nil,
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            userState: .empty)
    }

    private func until(_ condition: () -> Bool, timeout: TimeInterval = 3) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Plays `tracks` and waits for the first to load.
    private func play(_ tracks: [MusicTrack], from index: Int = 0) async {
        queue.playAlbum(tracks: tracks, startingAt: index)
        let loads = player.loaded.count + 1
        await until { self.player.loaded.count == loads && self.queue.playbackState == .playing }
        queue.duration = 240
        queue.currentTime = 0
    }

    /// Moves the clock into the lead window and waits for the next track to join the player's queue.
    private func enterLeadWindow() async {
        queue.currentTime = 240 - MusicGapless.leadTime
        await queue.prepareNextIfDue()?.value
    }

    /// Waits for the player's next load to show as playing.
    private func playingAgain(loads: Int) async {
        await until { self.player.loaded.count == loads && self.queue.playbackState == .playing }
        queue.duration = 240
    }

    // MARK: - Rules

    func test_due_inside_the_lead_window_only() {
        XCTAssertFalse(MusicGapless.isDue(currentTime: 100, duration: 240))
        XCTAssertFalse(MusicGapless.isDue(currentTime: 219.9, duration: 240))
        XCTAssertTrue(MusicGapless.isDue(currentTime: 220, duration: 240))
        XCTAssertTrue(MusicGapless.isDue(currentTime: 0, duration: 12), "a short track is due at once")
        XCTAssertFalse(MusicGapless.isDue(currentTime: 0, duration: 0), "an unknown length never is")
    }

    func test_upcoming_follows_repeat_and_queue() {
        let a = track("a"), b = track("b"), c = track("c")
        XCTAssertEqual(MusicGapless.upcoming(current: b, queue: [c], history: [a], repeatMode: .off)?.ref.itemID, "c")
        XCTAssertEqual(MusicGapless.upcoming(current: b, queue: [c], history: [a], repeatMode: .one)?.ref.itemID, "b")
        XCTAssertNil(MusicGapless.upcoming(current: c, queue: [], history: [a, b], repeatMode: .off))
        XCTAssertEqual(MusicGapless.upcoming(current: c, queue: [], history: [a, b], repeatMode: .all)?.ref.itemID, "a")
        XCTAssertEqual(MusicGapless.upcoming(current: a, queue: [], history: [], repeatMode: .all)?.ref.itemID, "a")
    }

    func test_engine_codecs_cannot_join_the_queue() {
        XCTAssertTrue(MusicGapless.canJoinQueue(track("a", codec: "flac")))
        XCTAssertTrue(MusicGapless.canJoinQueue(track("a")))
        XCTAssertFalse(MusicGapless.canJoinQueue(track("a", codec: "opus")))
        XCTAssertFalse(MusicGapless.canJoinQueue(track("a", codec: "dts-hd")))
    }

    // MARK: - Prepare timing

    func test_next_track_joins_the_queue_only_in_the_lead_window_and_once() async {
        await play([track("1"), track("2"), track("3")])

        queue.currentTime = 100
        XCTAssertNil(queue.prepareNextIfDue())
        XCTAssertEqual(provider.resolved, ["1"], "only the playing track is resolved before the window")

        await enterLeadWindow()
        XCTAssertEqual(player.enqueued, ["2"])

        queue.currentTime = 230
        XCTAssertNil(queue.prepareNextIfDue(), "one track is queued at a time")
        XCTAssertEqual(player.enqueued, ["2"])
    }

    func test_nothing_is_queued_while_loading_or_scanning() async {
        await play([track("1"), track("2")])
        queue.currentTime = 230

        queue.playbackState = .loading
        XCTAssertNil(queue.prepareNextIfDue())
        queue.playbackState = .playing
        queue.scan(forward: true)
        XCTAssertNil(queue.prepareNextIfDue())
        queue.endScan(cancelled: true)
        queue.currentTime = 230
        XCTAssertNotNil(queue.prepareNextIfDue())
    }

    // MARK: - Transition and reports

    func test_transition_reports_one_stop_and_one_start_and_moves_the_queue() async {
        await play([track("1"), track("2"), track("3")])
        await until { self.provider.log.count("start:1") == 1 }
        await enterLeadWindow()

        player.advance()

        XCTAssertEqual(queue.currentTrack?.ref.itemID, "2")
        XCTAssertEqual(queue.queue.map(\.ref.itemID), ["3"])
        XCTAssertEqual(queue.history.map(\.ref.itemID), ["1"])
        XCTAssertEqual(queue.currentTime, 0)
        XCTAssertEqual(player.loaded, ["1"], "no cold load for the hand-off")
        await until { self.provider.log.count("start:2") == 1 && self.provider.log.count("stopped:1") == 1 }
        XCTAssertEqual(provider.log.count("stopped:1"), 1)
        XCTAssertEqual(provider.log.count("start:1"), 1)
        XCTAssertEqual(provider.log.count("start:2"), 1)
        XCTAssertEqual(provider.log.count("stopped:2"), 0)
        let events = provider.log.events
        XCTAssertLessThan(events.firstIndex(of: "stopped:1")!, events.firstIndex(of: "start:2")!)
    }

    func test_the_next_transition_prepares_again_from_the_new_track() async {
        await play([track("1"), track("2"), track("3")])
        await enterLeadWindow()
        player.advance()

        queue.duration = 240
        await enterLeadWindow()
        XCTAssertEqual(player.enqueued, ["2", "3"])
    }

    func test_a_cold_end_with_nothing_queued_reports_once_and_loads_the_next() async {
        await play([track("1"), track("2")])
        await until { self.provider.log.count("start:1") == 1 }

        player.state = .ended
        await until { self.player.loaded.count == 2 }

        XCTAssertEqual(player.loaded, ["1", "2"])
        await until { self.provider.log.count("start:2") == 1 }
        XCTAssertEqual(provider.log.count("stopped:1"), 1)
        XCTAssertEqual(provider.log.count("start:2"), 1)
    }

    // MARK: - Repeat

    func test_repeat_one_queues_the_same_track_and_leaves_the_queue_alone() async {
        await play([track("1"), track("2")])
        queue.cycleRepeatMode()
        queue.cycleRepeatMode()
        XCTAssertEqual(queue.repeatMode, .one)
        await until { self.provider.log.count("start:1") == 1 }
        await enterLeadWindow()
        XCTAssertEqual(player.enqueued, ["1"])

        player.advance()

        XCTAssertEqual(queue.currentTrack?.ref.itemID, "1")
        XCTAssertEqual(queue.queue.map(\.ref.itemID), ["2"])
        XCTAssertTrue(queue.history.isEmpty)
        await until { self.provider.log.count("start:1") == 2 }
        XCTAssertEqual(provider.log.count("stopped:1"), 1)
        XCTAssertEqual(provider.log.count("start:1"), 2)
    }

    func test_changing_repeat_after_queueing_drops_the_queued_track() async {
        await play([track("1"), track("2")])
        await enterLeadWindow()
        XCTAssertEqual(player.enqueued, ["2"])

        queue.cycleRepeatMode()  // all: the next track is still "2"
        XCTAssertEqual(player.dropped, 0)
        queue.cycleRepeatMode()  // one: the queued "2" is wrong
        XCTAssertEqual(player.dropped, 1)
        XCTAssertFalse(player.queuedItem)

        queue.currentTime = 230
        await queue.prepareNextIfDue()?.value
        XCTAssertEqual(player.enqueued, ["2", "1"])
    }

    func test_repeat_all_at_the_end_queues_the_first_track() async {
        await play([track("1"), track("2")], from: 1)
        queue.cycleRepeatMode()
        await enterLeadWindow()
        XCTAssertEqual(player.enqueued, ["1"])

        player.advance()

        XCTAssertEqual(queue.currentTrack?.ref.itemID, "1")
        XCTAssertEqual(queue.queue.map(\.ref.itemID), ["2"])
        XCTAssertTrue(queue.history.isEmpty)
    }

    // MARK: - Shuffle and edits

    func test_toggling_shuffle_drops_the_queued_track_only_when_the_next_one_changes() async {
        queue.playShuffled(tracks: (1...20).map { track("\($0)") })
        await until { self.queue.playbackState == .playing }
        queue.duration = 240
        await enterLeadWindow()
        let before = queue.queue.first?.ref

        queue.toggleShuffle()

        XCTAssertEqual(player.dropped, before == queue.queue.first?.ref ? 0 : 1)
        if player.dropped == 1 {
            queue.currentTime = 230
            await queue.prepareNextIfDue()?.value
            XCTAssertEqual(player.enqueued.last, queue.queue.first?.ref.itemID)
        }
    }

    func test_play_next_replaces_the_queued_track() async {
        await play([track("1"), track("2")])
        await enterLeadWindow()

        queue.addNext(tracks: [track("x")])

        XCTAssertEqual(player.dropped, 1)
        queue.currentTime = 230
        await queue.prepareNextIfDue()?.value
        XCTAssertEqual(player.enqueued, ["2", "x"])
    }

    func test_add_to_end_leaves_the_queued_track() async {
        await play([track("1"), track("2")])
        await enterLeadWindow()

        queue.addToEnd(track: track("z"))

        XCTAssertEqual(player.dropped, 0)
    }

    // MARK: - Skip, jump, stop

    func test_skip_next_drops_the_queued_track_and_cold_loads() async {
        await play([track("1"), track("2"), track("3")])
        await enterLeadWindow()

        queue.skipToNext()

        XCTAssertGreaterThanOrEqual(player.dropped, 1)
        XCTAssertFalse(player.queuedItem)
        await until { self.player.loaded.count == 2 }
        XCTAssertEqual(player.loaded, ["1", "2"])
    }

    func test_skip_previous_and_jumps_drop_the_queued_track() async {
        await play([track("1"), track("2"), track("3"), track("4")], from: 1)
        await enterLeadWindow()
        queue.currentTime = 1
        queue.skipToPrevious()
        XCTAssertEqual(player.dropped, 1)

        await playingAgain(loads: 2)
        await enterLeadWindow()
        queue.jumpToQueueItem(at: 1)
        XCTAssertEqual(player.dropped, 2)
    }

    func test_a_seek_inside_the_track_keeps_the_queued_track() async {
        await play([track("1"), track("2")])
        await enterLeadWindow()

        queue.seek(to: 10)

        XCTAssertEqual(player.dropped, 0)
        XCTAssertTrue(player.queuedItem)
    }

    func test_stop_drops_the_queued_track() async {
        await play([track("1"), track("2")])
        await enterLeadWindow()

        queue.stop()

        XCTAssertGreaterThanOrEqual(player.dropped, 1)
        XCTAssertFalse(player.queuedItem)
    }

    func test_a_skip_while_the_next_track_resolves_queues_nothing() async {
        provider.resolveDelay = .milliseconds(150)
        await play([track("1"), track("2"), track("3")])
        queue.currentTime = 230
        let task = queue.prepareNextIfDue()
        XCTAssertNotNil(task)

        queue.skipToNext()
        await task?.value

        XCTAssertTrue(player.enqueued.isEmpty)
    }

    func test_an_advance_that_races_a_queue_edit_loads_what_should_play() async {
        await play([track("1"), track("2"), track("3")])
        await enterLeadWindow()
        player.refusesDrop = true

        queue.addNext(tracks: [track("x")])  // too late to pull "2" back
        player.queuedItem = true
        player.onAdvance?()

        await until { self.player.loaded.count == 2 }
        XCTAssertEqual(queue.currentTrack?.ref.itemID, "x")
        XCTAssertEqual(player.loaded.last, "x")
    }

    // MARK: - End of queue

    func test_the_last_track_queues_nothing_and_ends_the_queue() async {
        await play([track("1"), track("2")], from: 1)
        queue.currentTime = 230
        XCTAssertNil(queue.prepareNextIfDue())
        XCTAssertTrue(player.enqueued.isEmpty)

        player.state = .ended
        await until { self.queue.currentTrack == nil }
        XCTAssertNil(queue.currentTrack)
        XCTAssertFalse(queue.showNowPlaying)
    }

    // MARK: - Engine and AVPlayer mixed

    func test_a_next_track_on_the_engine_is_not_queued_and_loads_cold() async {
        await play([track("1", codec: "flac"), track("2", codec: "opus"), track("3", codec: "flac")])
        queue.currentTime = 230
        XCTAssertNil(queue.prepareNextIfDue())
        XCTAssertTrue(provider.resolved.filter { $0 != "1" }.isEmpty, "nothing is resolved early for an engine track")

        player.state = .ended
        await until { self.player.loaded.count == 2 }
        XCTAssertEqual(player.loaded, ["1", "2"])
        XCTAssertEqual(queue.currentTrack?.ref.itemID, "2")
    }

    func test_while_the_engine_plays_nothing_is_queued_and_the_track_after_it_loads_cold() async {
        await play([track("1", codec: "opus"), track("2", codec: "flac")])
        player.onEngine = true
        queue.currentTime = 230
        XCTAssertNil(queue.prepareNextIfDue())
        XCTAssertTrue(player.enqueued.isEmpty)

        player.state = .ended
        await until { self.player.loaded.count == 2 }
        XCTAssertEqual(player.loaded, ["1", "2"])
    }

    func test_avplayer_queue_resumes_after_an_engine_track() async {
        await play([track("1", codec: "opus"), track("2", codec: "flac"), track("3", codec: "flac")])
        player.state = .ended
        await playingAgain(loads: 2)
        await enterLeadWindow()
        XCTAssertEqual(player.enqueued, ["3"])
    }

    // MARK: - Loudness

    func test_the_queued_track_carries_its_own_gain() async {
        UserDefaults.standard.set(true, forKey: MusicAudioProcessor.loudnessLevelingKey)
        provider.gainDB = -4
        await play([track("1"), track("2")])
        await enterLeadWindow()
        XCTAssertEqual(player.enqueuedGains, [-4])
    }

    func test_a_loudness_lift_keeps_the_next_track_off_the_queue_and_loads_cold() async {
        UserDefaults.standard.set(true, forKey: MusicAudioProcessor.loudnessLevelingKey)
        provider.gainDB = 3
        await play([track("1"), track("2")])
        await enterLeadWindow()
        XCTAssertTrue(player.enqueued.isEmpty)
        queue.currentTime = 235
        XCTAssertNil(queue.prepareNextIfDue(), "it is not resolved again every tick")
    }
}
