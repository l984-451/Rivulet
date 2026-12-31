// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

/// Which of the app's windows opens the player, by scene id.
nonisolated enum PlaybackWindow {
    /// The window touched last, because that touch pressed Play. A link or CarPlay can start
    /// playback without one: then a window on screen, or any. nil with no window at all.
    static func pick(touched: String?, onScreen: [String], connected: [String]) -> String? {
        if let touched, onScreen.contains(touched) { return touched }
        if let first = onScreen.first { return first }
        if let touched, connected.contains(touched) { return touched }
        return connected.first
    }
}
