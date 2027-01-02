// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class AirPlayReceiverTests: XCTestCase {
    private let tv = AirPlayReceiver(id: "tv", name: "Living Room")
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func reading(external: Bool = true, output: AirPlayReceiver?, readsOutput: Bool = true, staysHere: Bool = false,
                         settled: Bool = true, wantsToPlay: Bool = true, position: TimeInterval = 0) -> AirPlayReading {
        AirPlayReading(isExternal: external, readsOutput: readsOutput, output: output, pictureStaysHere: staysHere,
                       isSettled: settled, wantsToPlay: wantsToPlay, position: position)
    }

    /// One reading a second, as the monitor takes them.
    private func run(_ tracker: inout AirPlayTracker, seconds: ClosedRange<Int>, _ read: (Int) -> AirPlayReading) {
        for second in seconds { tracker.update(read(second), now: start.addingTimeInterval(Double(second))) }
    }

    // MARK: - Starting

    func test_movingClock_isAStart() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...3) { reading(output: tv, position: Double($0)) }
        XCTAssertEqual(tracker.receiver, tv)
        XCTAssertTrue(tracker.hasStarted)
        run(&tracker, seconds: 4...60) { _ in reading(output: tv, position: 3) }
        XCTAssertFalse(tracker.isRefused, "a stall after the start is the network's")
    }

    func test_clockThatStandsStill_isARefusalAfterTheDeadline() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...14) { _ in reading(output: tv) }
        XCTAssertFalse(tracker.isRefused)
        run(&tracker, seconds: 15...15) { _ in reading(output: tv) }
        XCTAssertTrue(tracker.isRefused)
    }

    func test_conversion_getsLongerToStart() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...15) { _ in reading(output: tv) }
        tracker.streamChanged(deadline: AirPlayTracker.conversionDeadline)
        XCTAssertFalse(tracker.isRefused)
        run(&tracker, seconds: 16...60) { _ in reading(output: tv) }
        XCTAssertFalse(tracker.isRefused)
        run(&tracker, seconds: 61...61) { _ in reading(output: tv) }
        XCTAssertTrue(tracker.isRefused)
    }

    func test_pauseLoadSeekAndSuspension_saysNothingAboutTheTV() {
        let interruptions: [(String, AirPlayReading, Double)] = [
            ("pause", reading(output: tv, wantsToPlay: false), 10),
            ("load", reading(output: tv, settled: false), 10),
            ("seek", reading(output: tv, position: 600), 10),
            ("suspension", reading(output: tv), 300),
        ]
        for (name, interruption, second) in interruptions {
            var tracker = AirPlayTracker()
            run(&tracker, seconds: 0...9) { _ in reading(output: tv) }
            tracker.update(interruption, now: start.addingTimeInterval(second))
            for tick in 1...14 {
                tracker.update(reading(output: tv, position: interruption.position), now: start.addingTimeInterval(second + Double(tick)))
            }
            XCTAssertFalse(tracker.isRefused, name)
        }
    }

    func test_failure_countsOnlyWhileATVHasThePicture() {
        var tracker = AirPlayTracker()
        tracker.streamFailed()
        XCTAssertFalse(tracker.isRefused)
        run(&tracker, seconds: 0...0) { _ in reading(output: tv) }
        tracker.streamFailed()
        XCTAssertTrue(tracker.isRefused)
    }

    // MARK: - Leaving

    func test_outputGone_comesBackAtOnce() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...2) { _ in reading(output: tv) }
        run(&tracker, seconds: 3...3) { _ in reading(external: false, output: nil) }
        XCTAssertNil(tracker.receiver)
    }

    func test_itemSwap_keepsTheTV() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...2) { _ in reading(output: tv) }
        run(&tracker, seconds: 3...30) { _ in reading(external: false, output: tv, settled: false) }
        XCTAssertEqual(tracker.receiver, tv, "a load can take its time")
        run(&tracker, seconds: 31...38) { _ in reading(external: false, output: tv) }
        XCTAssertEqual(tracker.receiver, tv)
        run(&tracker, seconds: 39...39) { _ in reading(external: false, output: tv) }
        XCTAssertNil(tracker.receiver, "the same output now plays only the sound")
    }

    func test_withoutAnOutputToRead_comesBackAfterAShortGrace() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...2) { _ in reading(output: nil, readsOutput: false) }
        XCTAssertEqual(tracker.receiver, AirPlayReceiver())
        run(&tracker, seconds: 3...5) { _ in reading(external: false, output: nil, readsOutput: false) }
        XCTAssertNotNil(tracker.receiver)
        run(&tracker, seconds: 6...6) { _ in reading(external: false, output: nil, readsOutput: false) }
        XCTAssertNil(tracker.receiver)
    }

    func test_pictureTheEngineDraws_comesBackAtOnce() {
        var tracker = AirPlayTracker()
        run(&tracker, seconds: 0...2) { _ in reading(output: tv) }
        run(&tracker, seconds: 3...3) { _ in reading(external: false, output: tv, staysHere: true) }
        XCTAssertNil(tracker.receiver)
    }

    // MARK: - Memory

    func test_oneRefusal_countsForThisRunOnly_twoStay() {
        var memory = AirPlayMemory()
        memory.noteRefusal(of: "hevc", by: "tv", at: start)
        let later = start.addingTimeInterval(60)
        XCTAssertTrue(memory.refuses("hevc", on: "tv", launchedAt: start, now: later))
        XCTAssertFalse(memory.refuses("hevc", on: "tv", launchedAt: later, now: later))
        XCTAssertFalse(memory.refuses("h264", on: "tv", launchedAt: start, now: later))
        XCTAssertFalse(memory.refuses("hevc", on: "other", launchedAt: start, now: later))
        memory.noteRefusal(of: "hevc", by: "tv", at: later)
        XCTAssertTrue(memory.refuses("hevc", on: "tv", launchedAt: later.addingTimeInterval(1), now: later.addingTimeInterval(2)))
        let expired = later.addingTimeInterval(AirPlayMemory.lasts)
        XCTAssertFalse(memory.refuses("hevc", on: "tv", launchedAt: expired, now: expired))
    }

    func test_aStart_clearsTheRefusals() {
        var memory = AirPlayMemory()
        memory.noteRefusal(of: "hevc", by: "tv", at: start)
        memory.noteRefusal(of: "hevc", by: "tv", at: start)
        memory.noteStart(of: "hevc", on: "tv")
        XCTAssertFalse(memory.refuses("hevc", on: "tv", launchedAt: start, now: start))
    }

    @MainActor
    func test_receivers_rememberAcrossRuns() throws {
        let suite = "AirPlayReceiverTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AirPlayReceivers(defaults: defaults)
        XCTAssertFalse(first.isTV(tv))
        first.noteTV(tv)
        first.noteRefusal(of: "hevc", by: tv)
        first.noteRefusal(of: "hevc", by: tv)
        let second = AirPlayReceivers(defaults: defaults)
        XCTAssertTrue(second.isTV(tv))
        XCTAssertFalse(second.isTV(nil))
        XCTAssertTrue(second.refuses("hevc", on: tv))
    }

    func test_format_followsThePickedAudio() throws {
        let streams = try JSONDecoder().decode([PlexStream].self, from: Data("""
            [{"id":1,"streamType":1,"codec":"hevc","DOVIPresent":true},
             {"id":2,"streamType":2,"codec":"truehd"},{"id":3,"streamType":2,"codec":"ac3"}]
            """.utf8))
        XCTAssertEqual(AirPlayMemory.format(streams: streams, audioID: 3), "hevc/dv/ac3")
        XCTAssertEqual(AirPlayMemory.format(streams: streams, audioID: nil), "hevc/dv/truehd")
        XCTAssertEqual(AirPlayMemory.format(streams: [], audioID: nil), "?/sdr/none")
    }

    // MARK: - Title

    func test_title_namesTheTVWhenItHasAName() {
        XCTAssertEqual(tv.title, String(localized: "Playing on \("Living Room")"))
        XCTAssertEqual(AirPlayReceiver(id: "x", name: "AirPlay").title, String(localized: "Playing on TV"))
        XCTAssertEqual(AirPlayReceiver().title, String(localized: "Playing on TV"))
    }
}
