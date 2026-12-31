// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit

/// Plays `Extras` over the key window, and watches the remote for a sequence: arrows or swipes,
/// then Play/Pause and Select. Fed by `MenuPressInterceptor`, which sees every press and touch.
@MainActor
enum ExtrasStage {
    private static let watcher = SequenceWatcher(accepts: [10])
    private static var held: Set<Int> = []
    private static var touchStart: CGPoint?
    /// How far a remote swipe moves, in its touch space, before it counts.
    private static let swipe: CGFloat = 200

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
    }

    static func play(_ extra: Extra?) {
        guard let extra, !UIAccessibility.isReduceMotionEnabled, let window = keyWindow else { return }
        ExtrasShow.run(extra, on: window.layer, flipped: false, scale: window.screen.scale)
    }

    static func search(_ query: String) { play(Extras.searched(query)) }

    /// After the launch splash; waits out the profile picker and What's New, as the Halloween bats do.
    static func playSeasonal() {
        guard let extra = Extras.seasonal() else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            while keyWindow?.rootViewController?.presentedViewController != nil {
                try? await Task.sleep(for: .seconds(0.5))
            }
            play(extra)
        }
    }

    /// True when the event should be held back: the sequence's buttons, so they don't also act.
    static func hold(_ presses: Set<UIPress>) -> Bool {
        var hold = false
        for press in presses {
            let key = press.type.rawValue
            if press.phase == .began, let input = input(press.type) {
                if watcher.continues(input) { held.insert(key); hold = true }
                if watcher.note(input) { play(.swim) }
            } else if held.contains(key) {
                hold = true
                if press.phase == .ended || press.phase == .cancelled { held.remove(key) }
            }
        }
        return hold
    }

    /// Swipes on the touch surface never arrive as arrow presses; read their direction here.
    static func note(_ touches: Set<UITouch>) {
        guard let touch = touches.first(where: { $0.type == .indirect }) else { return }
        switch touch.phase {
        case .began:
            touchStart = touch.location(in: nil)
        case .ended:
            defer { touchStart = nil }
            guard let start = touchStart else { return }
            let end = touch.location(in: nil)
            let (dx, dy) = (end.x - start.x, end.y - start.y)
            guard max(abs(dx), abs(dy)) > swipe else { return }
            let input: SequenceWatcher.Input = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
            if watcher.note(input) { play(.swim) }
        case .cancelled:
            touchStart = nil
        default:
            break
        }
    }

    private static func input(_ type: UIPress.PressType) -> SequenceWatcher.Input? {
        switch type {
        case .upArrow: .up
        case .downArrow: .down
        case .leftArrow: .left
        case .rightArrow: .right
        case .playPause: .b
        case .select: .a
        default: nil
        }
    }
}
