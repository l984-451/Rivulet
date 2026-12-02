// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import AppKit

/// Plays `Extras` over the key window, and reads the keyboard for a sequence: arrows, then B and A.
@MainActor
enum MacExtrasStage {
    private static let watcher = SequenceWatcher(accepts: [10])
    private static var monitor: Any?

    static func play(_ extra: Extra?) {
        guard let extra, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let window = NSApp.keyWindow, let layer = window.contentView?.layer else { return }
        ExtrasShow.run(extra, on: layer, flipped: !layer.contentsAreFlipped(), scale: window.backingScaleFactor)
    }

    static func search(_ query: String) { play(Extras.searched(query)) }

    static func playSeasonal() { play(Extras.seasonal()) }

    /// Watches key presses without taking them.
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let input: SequenceWatcher.Input? = switch event.keyCode {
            case 126: .up
            case 125: .down
            case 123: .left
            case 124: .right
            default: event.charactersIgnoringModifiers?.lowercased() == "b" ? .b
                : event.charactersIgnoringModifiers?.lowercased() == "a" ? .a : nil
            }
            if let input, watcher.note(input) { play(.swim) }
            return event
        }
    }
}
