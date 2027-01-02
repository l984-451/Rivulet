// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import Foundation

/// The TV an AirPlay picture plays on.
nonisolated struct AirPlayReceiver: Equatable, Sendable {
    /// The audio output's id, nil on a Mac, which has none to read.
    var id: String?
    var name: String?

    /// "Playing on Living Room"; an output that only repeats the protocol has no name.
    var title: String {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name != "AirPlay" else {
            return String(localized: "Playing on TV")
        }
        return String(localized: "Playing on \(name)")
    }
}

/// What the player knows about AirPlay at one moment.
nonisolated struct AirPlayReading: Sendable {
    /// AVPlayer hands its picture to a receiver. Drops for a moment whenever the item is replaced.
    var isExternal = false
    /// Whether this platform can name the output, so that `output` nil means AirPlay ended.
    var readsOutput = false
    var output: AirPlayReceiver?
    /// The engine draws this title itself, so a receiver only gets its sound.
    var pictureStaysHere = false
    /// Playing or paused; not loading, ended or failed.
    var isSettled = false
    var wantsToPlay = false
    var position: TimeInterval = 0
}

/// Follows the picture onto a TV and back, and judges whether the TV started the stream.
/// A TV that can't play one often says nothing: the clock just stands still.
nonisolated struct AirPlayTracker: Sendable {
    /// How long a file gets to start, past the engine's own second try with a simpler playlist.
    static let fileDeadline: TimeInterval = 15
    /// A server conversion has to be made before it can start.
    static let conversionDeadline: TimeInterval = 45
    /// How long the picture may read as back here before it is. With an output to read, that says it first.
    static let grace: TimeInterval = 3
    static let graceWithOutput: TimeInterval = 8
    /// Clock movement that counts as playing, and the largest step that is not a seek.
    static let startedAfter: TimeInterval = 1
    static let largestStep: TimeInterval = 3

    private(set) var receiver: AirPlayReceiver?
    private(set) var isRefused = false
    private(set) var hasStarted = false

    private var deadline = Self.fileDeadline
    private var awaySince: Date?
    private var watch: (since: Date, lastTick: Date, position: TimeInterval, played: TimeInterval)?

    mutating func update(_ reading: AirPlayReading, now: Date) {
        if reading.isExternal {
            awaySince = nil
            receiver = reading.output ?? receiver ?? AirPlayReceiver()
        } else if hasLeft(reading, now: now) {
            self = AirPlayTracker()
        }
        judgeStart(reading, now: now)
    }

    /// Another stream goes to the same TV, with its own chance to start.
    mutating func streamChanged(deadline: TimeInterval) {
        self.deadline = deadline
        isRefused = false
        hasStarted = false
        watch = nil
        awaySince = nil
    }

    /// The player reported a failure while the TV had the picture.
    mutating func streamFailed() {
        if receiver != nil { isRefused = true }
    }

    private mutating func hasLeft(_ reading: AirPlayReading, now: Date) -> Bool {
        guard let receiver else { return false }
        if reading.pictureStaysHere { return true }
        if reading.readsOutput, reading.output?.id != receiver.id || reading.output == nil { return true }
        guard reading.isSettled else {
            awaySince = nil
            return false
        }
        let since = awaySince ?? now
        awaySince = since
        return now.timeIntervalSince(since) >= (reading.readsOutput ? Self.graceWithOutput : Self.grace)
    }

    private mutating func judgeStart(_ reading: AirPlayReading, now: Date) {
        guard receiver != nil, !isRefused, !hasStarted else { return }
        // A pause, a load or a suspended app says nothing about the TV, and a seek starts over.
        guard reading.isSettled, reading.wantsToPlay, var watch, now.timeIntervalSince(watch.lastTick) < 5,
              case let step = reading.position - watch.position, step >= 0, step <= Self.largestStep else {
            watch = (now, now, reading.position, 0)
            return
        }
        watch.lastTick = now
        watch.position = reading.position
        watch.played += step
        self.watch = watch
        if watch.played >= Self.startedAfter {
            hasStarted = true
        } else if now.timeIntervalSince(watch.since) >= deadline {
            isRefused = true
        }
    }
}

/// What earlier plays showed about each receiver, so a TV is asked only once.
nonisolated struct AirPlayMemory: Codable, Equatable, Sendable {
    struct Refusal: Codable, Equatable, Sendable {
        var count: Int
        var at: Date
    }

    /// A single refusal may be a slow start, so only the second one outlives the app's run.
    static let lasts: TimeInterval = 90 * 24 * 3600

    private(set) var tvs: Set<String> = []
    private(set) var refusals: [String: Refusal] = [:]

    mutating func noteTV(_ id: String) { tvs.insert(id) }

    mutating func noteRefusal(of format: String, by id: String, at now: Date) {
        refusals = refusals.filter { now.timeIntervalSince($0.value.at) < Self.lasts }
        let key = Self.key(format, id)
        refusals[key] = Refusal(count: (refusals[key]?.count ?? 0) + 1, at: now)
    }

    mutating func noteStart(of format: String, on id: String) {
        refusals[Self.key(format, id)] = nil
    }

    func refuses(_ format: String, on id: String, launchedAt: Date, now: Date) -> Bool {
        guard let refusal = refusals[Self.key(format, id)], now.timeIntervalSince(refusal.at) < Self.lasts else { return false }
        return refusal.count > 1 || refusal.at >= launchedAt
    }

    private static func key(_ format: String, _ id: String) -> String { "\(id)|\(format)" }

    /// The video and audio a TV has to decode, as the server names them.
    static func format(streams: [PlexStream], audioID: Int?) -> String {
        let video = streams.first { $0.isVideo }
        let audio = streams.first { $0.isAudio && $0.id == audioID } ?? streams.first { $0.isAudio }
        let range = video?.DOVIPresent == true ? "dv" : video?.colorTrc ?? "sdr"
        return [video?.codec ?? "?", range, audio?.codec ?? "none"].joined(separator: "/").lowercased()
    }
}

/// `AirPlayMemory`, saved on this device.
@MainActor
final class AirPlayReceivers {
    static let shared = AirPlayReceivers(defaults: .standard)
    private static let key = "airPlayReceivers"

    private let defaults: UserDefaults
    private let launchedAt = Date()
    private var memory: AirPlayMemory {
        didSet {
            guard memory != oldValue, let data = try? JSONEncoder().encode(memory) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        memory = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AirPlayMemory.self, from: $0) } ?? AirPlayMemory()
    }

    /// A Mac cannot tell its receivers apart, so what one refused is kept under one name.
    private func id(_ receiver: AirPlayReceiver) -> String { receiver.id ?? "" }

    func isTV(_ output: AirPlayReceiver?) -> Bool { output.map { memory.tvs.contains(id($0)) } ?? false }
    func noteTV(_ receiver: AirPlayReceiver) { memory.noteTV(id(receiver)) }
    func noteRefusal(of format: String, by receiver: AirPlayReceiver) { memory.noteRefusal(of: format, by: id(receiver), at: Date()) }
    func noteStart(of format: String, on receiver: AirPlayReceiver) { memory.noteStart(of: format, on: id(receiver)) }
    func refuses(_ format: String, on receiver: AirPlayReceiver) -> Bool {
        memory.refuses(format, on: id(receiver), launchedAt: launchedAt, now: Date())
    }
}

/// Runs an `AirPlayTracker` for one player and publishes what it finds.
@MainActor
final class AirPlayMonitor: ObservableObject {
    /// The TV that has the picture, nil while it is on this device.
    @Published private(set) var receiver: AirPlayReceiver?
    /// The TV did not start this stream, or failed it.
    @Published private(set) var isRefused = false
    @Published private(set) var hasStarted = false

    private var tracker = AirPlayTracker()
    private var timer: AnyCancellable?
    private let read: () -> AirPlayReading

    init(read: @escaping () -> AirPlayReading) {
        self.read = read
    }

    /// Call on any change to the output or to external playback; it ticks by itself while a TV has the picture.
    func update(now: Date = .now) {
        tracker.update(read(), now: now)
        publish()
    }

    func streamChanged(isConversion: Bool) {
        tracker.streamChanged(deadline: isConversion ? AirPlayTracker.conversionDeadline : AirPlayTracker.fileDeadline)
        publish()
    }

    func streamFailed() {
        tracker.streamFailed()
        publish()
    }

    func stop() {
        tracker = AirPlayTracker()
        publish()
    }

    private func publish() {
        if receiver != tracker.receiver { receiver = tracker.receiver }
        if isRefused != tracker.isRefused { isRefused = tracker.isRefused }
        if hasStarted != tracker.hasStarted { hasStarted = tracker.hasStarted }
        if receiver == nil {
            timer = nil
        } else if timer == nil {
            timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] in self?.update(now: $0) }
        }
    }
}

extension PlaybackNotice {
    /// The TV refused the file, or is known to, and the server's conversion plays instead.
    static var convertingForTV: PlaybackNotice {
        PlaybackNotice(title: String(localized: "Converting for Your TV"),
                       detail: String(localized: "This TV can't play the original file, so your server is converting it."),
                       symbol: "tv")
    }

    /// Nothing left to send the TV.
    static var tvCannotPlay: PlaybackNotice {
        PlaybackNotice(title: String(localized: "This TV Can't Play It"),
                       detail: String(localized: "Choose another device from the AirPlay menu, or use Screen Mirroring."),
                       symbol: "tv.slash")
    }
}
