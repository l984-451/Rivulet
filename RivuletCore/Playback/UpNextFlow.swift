// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import Foundation

/// What the player knows about the end of a title at one moment.
nonisolated struct UpNextReading: Sendable {
    var time: TimeInterval = 0
    var duration: TimeInterval = 0
    /// Where the end credits start, when they are marked.
    var creditsStart: TimeInterval?
    /// The card comes with the credits; otherwise one countdown before the end.
    var opensAtCredits = true
    /// The Countdown setting in seconds, 0 when off.
    var countdown = 5
    /// False past the Autoplay Limit: the card waits for the viewer.
    var autoplays = true
    /// Something follows, and this device may start it.
    var hasNext = false
    /// The app is on screen with the player in it, so the viewer can answer the card.
    var isVisible = true
    /// Not paused.
    var isPlaying = true
    var hasEnded = false

    /// nil: only once the file has ended.
    var opensAt: TimeInterval? {
        if opensAtCredits, let creditsStart { return creditsStart }
        return duration > 60 ? max(duration - TimeInterval(countdown), duration * 0.85) : nil
    }
}

/// The Up Next card: when it opens, its countdown, and the button it folds into.
nonisolated struct UpNextState: Equatable, Sendable {
    enum Stage: Sendable { case hidden, card, folded }

    /// Rewinding this far before the opening point arms it again.
    static let rearm: TimeInterval = 5

    private(set) var stage = Stage.hidden
    /// Seconds until the next title starts by itself, nil without a countdown.
    private(set) var remaining: Int?
    private(set) var total = 0
    /// The credits were reached, so the title counts as watched.
    private(set) var hasOpened = false
    private var hasEnded = false

    mutating func update(_ reading: UpNextReading) {
        guard reading.hasNext else {
            self = UpNextState()
            return
        }
        if reading.hasEnded {
            // The end opens it once more, also after it was folded away.
            guard !hasEnded else { return }
            hasEnded = true
            if stage != .card { open(reading) }
            return
        }
        hasEnded = false
        guard let opensAt = reading.opensAt else { return }
        if reading.time < opensAt - Self.rearm {
            self = UpNextState()
        } else if reading.time >= opensAt, !hasOpened, reading.isVisible {
            open(reading)
        }
    }

    private mutating func open(_ reading: UpNextReading) {
        stage = .card
        hasOpened = true
        total = reading.countdown
        remaining = reading.autoplays && reading.countdown > 0 ? reading.countdown : nil
    }

    /// One second of the countdown; true when the next title should start. It waits while the
    /// viewer paused or can't see the card, except after the end, where nothing is cut short.
    mutating func countDown(_ reading: UpNextReading) -> Bool {
        guard stage == .card, let left = remaining else { return false }
        guard reading.hasEnded || reading.isPlaying && reading.isVisible else { return false }
        remaining = left > 1 ? left - 1 : nil
        return left <= 1
    }

    /// Stops the countdown and folds the card into the Up Next button.
    mutating func dismiss() {
        guard stage == .card else { return }
        stage = .folded
        remaining = nil
    }

    /// The Up Next button, or a next title that failed to start: the card, waiting for the viewer.
    mutating func reopen() {
        stage = .card
        hasOpened = true
        remaining = nil
    }
}

/// Runs an `UpNextState` for one player and publishes it.
@MainActor
final class UpNextFlow: ObservableObject {
    @Published private(set) var state = UpNextState()

    private let read: () -> UpNextReading
    private let autoplay: () -> Void
    private var timer: AnyCancellable?

    init(read: @escaping () -> UpNextReading, autoplay: @escaping () -> Void) {
        self.read = read
        self.autoplay = autoplay
    }

    /// Call on every clock tick and when the file ends.
    func update() { change { $0.update(read()) } }
    func dismiss() { change { $0.dismiss() } }
    func reopen() { change { $0.reopen() } }
    func reset() { change { $0 = UpNextState() } }

    private func change(_ body: (inout UpNextState) -> Void) {
        var next = state
        body(&next)
        if next != state { state = next }
        if state.remaining == nil {
            timer = nil
        } else if timer == nil {
            timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.countDown() }
        }
    }

    private func countDown() {
        var fires = false
        change { fires = $0.countDown(read()) }
        if fires { autoplay() }
    }
}

/// What the card says about the next title.
nonisolated struct UpNextCaption: Equatable, Sendable {
    let show: String?
    /// "S01E02", or a movie's year.
    let number: String?
    let title: String
    let summary: String?
    let minutes: Int?

    init(_ item: PlexMetadata) {
        let isEpisode = item.type == "episode"
        show = item.grandparentTitle?.isEmpty == false ? item.grandparentTitle : nil
        number = isEpisode ? String(format: "S%02dE%02d", item.parentIndex ?? 0, item.index ?? 0) : item.year.map(String.init)
        title = item.title ?? String(localized: "Episode")
        summary = item.summary?.isEmpty == false ? item.summary : nil
        minutes = item.duration.map { $0 / 60000 }
    }
}
