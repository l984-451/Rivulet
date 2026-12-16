// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit

/// Grab-to-move on a focus list or grid: arrow presses and touch swipes step the held item,
/// Select drops it. The host starts it, locks focus while `isMoving` and routes Menu to `cancel()`.
@MainActor
final class GrabReorderController: NSObject {
    enum Axis: Equatable { case vertical, grid(columns: Int) }

    private(set) var isMoving = false
    /// The held item's current slot.
    private(set) var index = 0
    /// Set by the drop (and a host's grab hold) so the same Select does not also select the item.
    var swallowsNextSelect = false
    /// The Select that started the move is still held (a repeating IR remote sends a hold as a
    /// train of presses): its presses must not drop. Set and cleared by the host.
    var holdsSelect = false

    private let axis: Axis
    private let count: () -> Int
    private let canMove: (_ from: Int, _ to: Int) -> Bool
    private let onStep: (_ from: Int, _ to: Int) -> Void
    private let onDrop: (_ original: Int, _ final: Int) -> Void
    private let onCancel: ((_ original: Int) -> Void)?
    private var original = 0
    private var headings: [ObjectIdentifier: UIFocusHeading] = [:]
    private var gestures: [UIGestureRecognizer] = []
    /// Repeats a held arrow's step; IR and CEC remotes send a hold as one long press (#385).
    private var repeatTimer: Timer?
    private static let repeatInterval: TimeInterval = 0.18

    init(view: UIView, axis: Axis, count: @escaping () -> Int,
         canMove: @escaping (_ from: Int, _ to: Int) -> Bool,
         onStep: @escaping (_ from: Int, _ to: Int) -> Void,
         onDrop: @escaping (_ original: Int, _ final: Int) -> Void,
         onCancel: ((_ original: Int) -> Void)? = nil) {
        self.axis = axis
        self.count = count
        self.canMove = canMove
        self.onStep = onStep
        self.onDrop = onDrop
        self.onCancel = onCancel
        super.init()

        var moves: [(UIFocusHeading, UIPress.PressType, UISwipeGestureRecognizer.Direction)] = [
            (.up, .upArrow, .up), (.down, .downArrow, .down)
        ]
        if case .grid = axis { moves += [(.left, .leftArrow, .left), (.right, .rightArrow, .right)] }
        for (heading, press, direction) in moves {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleStep(_:)))
            tap.allowedPressTypes = [NSNumber(value: press.rawValue)]
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
            hold.allowedPressTypes = [NSNumber(value: press.rawValue)]
            hold.minimumPressDuration = InputConfig.holdThreshold
            tap.require(toFail: hold)
            // A touch-surface swipe never arrives as an arrow press (#239).
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleStep(_:)))
            swipe.direction = direction
            swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            // Otherwise a tvOS swipe also waits on a Select press, racing the drop.
            swipe.allowedPressTypes = []
            for gesture in [tap, hold, swipe] as [UIGestureRecognizer] {
                headings[ObjectIdentifier(gesture)] = heading
                gestures.append(gesture)
            }
        }
        let drop = UITapGestureRecognizer(target: self, action: #selector(handleDrop))
        drop.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        gestures.append(drop)
        // Live only while moving, so normal focus moves and swipe-to-scroll are untouched.
        gestures.forEach { $0.isEnabled = false; view.addGestureRecognizer($0) }
    }

    func begin(at index: Int) {
        guard !isMoving else { return }
        isMoving = true
        self.index = index
        original = index
        gestures.forEach { $0.isEnabled = true }
    }

    /// Drops the held item. `swallowingSelect`: a Select press is ending the move, so its
    /// trailing selection must not also select the item (false for Play/Pause).
    func drop(swallowingSelect: Bool = true) {
        guard end() else { return }
        swallowsNextSelect = swallowingSelect
        // The drop's own selection arrives within the same press, or not at all (the tap
        // recognizer can cancel it). Left set, the flag ate the next real Select.
        if swallowingSelect {
            swallowGeneration += 1
            let generation = swallowGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.swallowGeneration == generation else { return }
                self.swallowsNextSelect = false
            }
        }
        onDrop(original, index)
    }
    private var swallowGeneration = 0

    /// Menu: the host puts the original order back. No-op when the host gave no cancel handler.
    func cancel() {
        guard onCancel != nil, end() else { return }
        swallowsNextSelect = false
        onCancel?(original)
    }

    /// A hardware keyboard (and the simulator) sends key presses, never the remote's
    /// arrow or Select types, so the recognizers miss them. The host forwards its
    /// `pressesBegan` here; true when the press was the move's.
    func handleKeyPresses(_ presses: Set<UIPress>) -> Bool {
        guard isMoving, let key = presses.first?.key else { return false }
        switch key.keyCode {
        case .keyboardUpArrow: step(.up)
        case .keyboardDownArrow: step(.down)
        case .keyboardLeftArrow where axis != .vertical: step(.left)
        case .keyboardRightArrow where axis != .vertical: step(.right)
        case .keyboardReturnOrEnter: drop()
        case .keyboardEscape: cancel()
        default: return false
        }
        return true
    }

    private func step(_ heading: UIFocusHeading) {
        guard isMoving,
              let to = Self.target(from: index, direction: heading, axis: axis, count: count()),
              canMove(index, to) else { return }
        let from = index
        index = to
        onStep(from, to)
    }

    /// The slot one step away, nil at an edge. A grid's Down from the row above a short last row
    /// takes the last slot.
    static func target(from: Int, direction: UIFocusHeading, axis: Axis, count: Int) -> Int? {
        let last = count - 1
        let to: Int
        switch (direction, axis) {
        case (.up, .vertical), (.left, .grid): to = from - 1
        case (.down, .vertical), (.right, .grid): to = from + 1
        case (.up, .grid(let columns)): to = from - columns
        case (.down, .grid(let columns)):
            guard columns > 0, from / columns < last / columns else { return nil }
            to = min(from + columns, last)
        default: return nil
        }
        return to >= 0 && to <= last ? to : nil
    }

    private func end() -> Bool {
        guard isMoving else { return false }
        isMoving = false
        holdsSelect = false
        stopRepeat()
        gestures.forEach { $0.isEnabled = false }
        return true
    }

    @objc private func handleStep(_ gesture: UIGestureRecognizer) {
        if let heading = headings[ObjectIdentifier(gesture)] { step(heading) }
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        guard let heading = headings[ObjectIdentifier(gesture)] else { return }
        switch gesture.state {
        case .began:
            step(heading)
            stopRepeat()
            let timer = Timer(timeInterval: Self.repeatInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.step(heading) }
            }
            RunLoop.main.add(timer, forMode: .common)
            repeatTimer = timer
        case .ended, .cancelled, .failed: stopRepeat()
        default: break
        }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    @objc private func handleDrop() {
        guard !holdsSelect else { return }
        drop()
    }
}

extension UIView {
    /// The grabbed item's wiggle (Apple Home's reorder look).
    func setReorderWiggle(_ on: Bool) {
        guard on else { layer.removeAnimation(forKey: "reorderWiggle"); return }
        let wiggle = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        wiggle.values = [-0.022, 0.022, -0.022]
        wiggle.duration = 0.34
        wiggle.repeatCount = .infinity
        wiggle.isRemovedOnCompletion = false
        layer.add(wiggle, forKey: "reorderWiggle")
    }
}
