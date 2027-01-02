// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// A held button on a repeating (IR) remote arrives as a train of short presses, which no
// UILongPressGestureRecognizer reads as a hold. Telling a click from the start of such a train
// means waiting after every press, so only a remote seen repeating pays for it.

import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Reads presses by their times. Pure, so it is testable without a remote.
struct HeldSelectTrain {
    /// Presses this close, this many in a row, are a remote repeating: faster than a thumb clicks.
    static let repeatInterval: TimeInterval = 0.16
    static let repeatCount = 5
    /// Silence that ends a train: above an IR repeat (about 0.11 s).
    static let trainGap: TimeInterval = 0.25
    static let holdDuration: TimeInterval = 0.6
    /// One press this long is a real hold, which a repeating remote never sends.
    static let longPress: TimeInterval = 0.3

    /// The remote in use sends a hold as repeated presses.
    private(set) var remoteRepeats: Bool
    /// A Select may still turn out to be a hold. Never true for a remote not seen repeating.
    private(set) var isUndecided = false
    private(set) var isHeld = false
    private var start: TimeInterval = 0
    private var lastBegan: TimeInterval = -1
    private var lastType: UIPress.PressType?
    private var fastPresses = 1

    init(remoteRepeats: Bool) { self.remoteRepeats = remoteRepeats }

    /// True when this press makes the train a hold.
    mutating func began(_ type: UIPress.PressType, at now: TimeInterval) -> Bool {
        let followsOn = type == lastType && now - lastBegan <= Self.repeatInterval
        fastPresses = followsOn ? fastPresses + 1 : 1
        lastBegan = now
        lastType = type
        defer { if fastPresses >= Self.repeatCount { remoteRepeats = true } }
        guard type == .select else { return false }
        // A train that starts before the remote is known acts as plain clicks to its end.
        if fastPresses == 1, !isUndecided, remoteRepeats {
            isUndecided = true
            start = now
        }
        guard isUndecided, !isHeld, now - start >= Self.holdDuration else { return false }
        isHeld = true
        return true
    }

    mutating func ended(at now: TimeInterval) {
        if now - lastBegan >= Self.longPress { remoteRepeats = false }
    }

    /// No press for `trainGap`. Returns whether the train was a hold.
    mutating func finish() -> Bool {
        defer { isUndecided = false; isHeld = false }
        return isHeld
    }
}

/// Only observes: it never begins, cancels or delays a press.
final class HeldSelectRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private static let key = "remoteRepeatsHeldButtons"

    var onHold: (() -> Void)?
    /// The train ended; `held` when `onHold` fired in it.
    var onTrainEnd: ((_ held: Bool) -> Void)?
    var isUndecided: Bool { train.isUndecided }

    private var train = HeldSelectTrain(remoteRepeats: UserDefaults.standard.bool(forKey: key))
    private var gapTimer: Timer?

    init() {
        super.init(target: nil, action: nil)
        allowedPressTypes = [UIPress.PressType.select, .upArrow, .downArrow].map { NSNumber(value: $0.rawValue) }
        allowedTouchTypes = []
        cancelsTouchesInView = false
        // Otherwise the collection view's own Select recognition fails this one first.
        delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let type = presses.first?.type else { return }
        gapTimer?.invalidate()
        let becameHold = train.began(type, at: CACurrentMediaTime())
        saveRemote()
        if becameHold { onHold?() }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) { released() }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { released() }

    private func released() {
        train.ended(at: CACurrentMediaTime())
        saveRemote()
        state = .failed
        guard train.isUndecided else { return }
        let timer = Timer(timeInterval: HeldSelectTrain.trainGap, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onTrainEnd?(self.train.finish())
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        gapTimer = timer
    }

    private func saveRemote() {
        guard UserDefaults.standard.bool(forKey: Self.key) != train.remoteRepeats else { return }
        UserDefaults.standard.set(train.remoteRepeats, forKey: Self.key)
    }
}
