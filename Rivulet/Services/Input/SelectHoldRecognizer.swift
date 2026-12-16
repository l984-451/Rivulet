// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Hold-Select detection for every remote type. A Siri Remote delivers a held
// Select as one long press (which tvOS 26 cancels at about +0.4 s); a repeating
// IR remote delivers it as a train of short began/ended presses, each far under
// any `minimumPressDuration`, so a `UILongPressGestureRecognizer` resets on every
// release and never begins. This recognizer reads the train instead: presses
// that follow each other within `repeatGap` are one hold.
// It only observes: it never begins, cancels or delays a press.

import UIKit
import UIKit.UIGestureRecognizerSubclass

@MainActor
final class SelectHoldRecognizer: UIGestureRecognizer {
    /// Longest silence between two presses of one held button. Above an IR
    /// repeat interval (about 110 ms), below a deliberate second click.
    static let repeatGap: TimeInterval = 0.25

    /// Time from the first press of a train to the hold.
    var minimumHoldDuration: TimeInterval
    /// The train lasted `minimumHoldDuration`: the button is held.
    var onHold: (() -> Void)?
    /// The train ended (no press for `repeatGap`). `held`: `onHold` fired in it.
    var onTrainEnd: ((_ held: Bool) -> Void)?

    /// A press train is in progress (a press is down, or ended under `repeatGap` ago).
    private(set) var isTrainActive = false
    private var didHold = false
    private var isDown = false
    private var trainStart: TimeInterval = 0
    private var lastBegan: TimeInterval = 0
    private var holdTimer: Timer?
    private var gapTimer: Timer?

    private final class Simultaneous: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
    private static let simultaneous = Simultaneous()

    init(minimumHoldDuration: TimeInterval) {
        self.minimumHoldDuration = minimumHoldDuration
        super.init(target: nil, action: nil)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        allowedTouchTypes = []
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        // Otherwise the collection view's own Select recognition fails this one
        // before the hold is read (see `TileLongPress`).
        delegate = Self.simultaneous
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == .select }) else { return }
        let now = CACurrentMediaTime()
        gapTimer?.invalidate()
        gapTimer = nil
        isDown = true
        lastBegan = now
        if !isTrainActive {
            isTrainActive = true
            didHold = false
            trainStart = now
            let timer = Timer(timeInterval: minimumHoldDuration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHold() }
            }
            RunLoop.main.add(timer, forMode: .common)
            holdTimer = timer
        } else {
            checkHold()
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == .select }) else { return }
        released()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == .select }) else { return }
        // tvOS 26 cancels a held Select at about +0.4 s; only a press that long
        // gets cancelled, so it is a hold.
        if isTrainActive, !didHold,
           CACurrentMediaTime() - trainStart >= InputConfig.holdThreshold - 0.05 {
            fireHold()
        }
        released()
    }

    override func reset() {
        super.reset()
        // The train outlives one press sequence on purpose: nothing to clear.
    }

    private func released() {
        isDown = false
        state = .failed
        gapTimer?.invalidate()
        let timer = Timer(timeInterval: Self.repeatGap, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endTrain() }
        }
        RunLoop.main.add(timer, forMode: .common)
        gapTimer = timer
    }

    /// A hold needs the train to have run long enough AND still be fed: two
    /// quick separate clicks are not a hold.
    private func checkHold() {
        guard isTrainActive, !didHold else { return }
        let now = CACurrentMediaTime()
        guard now - trainStart >= minimumHoldDuration - 0.01,
              isDown || now - lastBegan < Self.repeatGap else { return }
        fireHold()
    }

    private func fireHold() {
        didHold = true
        holdTimer?.invalidate()
        holdTimer = nil
        onHold?()
    }

    private func endTrain() {
        holdTimer?.invalidate()
        holdTimer = nil
        gapTimer = nil
        guard isTrainActive else { return }
        isTrainActive = false
        let held = didHold
        didHold = false
        onTrainEnd?(held)
    }
}
