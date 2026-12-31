// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit

/// Plays `Extras` over the key window, and reads swipes for a sequence (touch has no buttons).
@MainActor
final class IOSExtrasStage: NSObject, UIGestureRecognizerDelegate {
    private static let shared = IOSExtrasStage()
    private let watcher = SequenceWatcher(accepts: [8])
    private weak var window: UIWindow?

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
    }

    static func play(_ extra: Extra?) {
        guard let extra, !UIAccessibility.isReduceMotionEnabled, let window = keyWindow else { return }
        ExtrasShow.run(extra, on: window.layer, flipped: false, scale: window.traitCollection.displayScale)
    }

    static func search(_ query: String) { play(Extras.searched(query)) }

    static func playSeasonal() {
        install()
        play(Extras.seasonal())
    }

    /// Swipe readers on the key window, beside every other recognizer; they never claim a touch.
    static func install() {
        guard let window = keyWindow, shared.window !== window else { return }
        shared.window = window
        for direction: UISwipeGestureRecognizer.Direction in [.up, .down, .left, .right] {
            let swipe = UISwipeGestureRecognizer(target: shared, action: #selector(swiped))
            swipe.direction = direction
            swipe.cancelsTouchesInView = false
            swipe.delaysTouchesEnded = false
            swipe.delegate = shared
            window.addGestureRecognizer(swipe)
        }
    }

    @objc private func swiped(_ swipe: UISwipeGestureRecognizer) {
        let input: SequenceWatcher.Input = switch swipe.direction {
        case .up: .up
        case .down: .down
        case .left: .left
        default: .right
        }
        if watcher.note(input) { Self.play(.swim) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
