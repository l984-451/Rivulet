// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The engine's own recent lines for one VOD session, attached to the Aether
// failure event so the next engineFailure names its arm (RIVULET-70: the muxer
// failure's cause lives in the engine's log, which the VOD path dropped).

import Foundation

/// A ring of the engine's most recent log lines for one session.
///
/// The engine calls in on its own threads, so all state sits behind a lock,
/// exactly like `LiveAVCapture`.
nonisolated final class EngineLogTail: @unchecked Sendable {
    private let lock = NSLock()
    private let maxLines: Int
    private var lines: [String] = []

    init(maxLines: Int = 40) {
        self.maxLines = maxLines
    }

    func ingest(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(String(line.prefix(300)))
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
    }

    var tail: [String] {
        lock.lock()
        defer { lock.unlock() }
        // Engine lines can carry stream URLs; scrubbed here, once, at failure time.
        return lines.map(SensitiveDataRedactor.redact)
    }
}
