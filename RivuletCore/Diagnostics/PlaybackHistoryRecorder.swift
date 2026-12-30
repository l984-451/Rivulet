// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The iOS and Mac players' rows in `PlaybackHistory`, fed by their playback controllers from
// the player's state. tvOS records its own through `PlaybackDiagnostics`.

import Foundation

@MainActor
final class PlaybackHistoryRecorder {
    private var id: String?
    private var beganAt = Date()
    private var hasStarted = false
    private var stalledAt: Date?

    /// Opens a row for a new item, closing the previous one as `next_item`.
    func begin(kind: String) {
        if id != nil { end(.nextItem, position: 0) }
        var record = PlaybackSessionRecord()
        record.route = "aether"
        record.mediaType = kind
        id = record.id
        beganAt = Date()
        hasStarted = false
        stalledAt = nil
        PlaybackHistory.shared.begin(record)
    }

    /// First frame: start latency, and what the engine is presenting.
    func started(_ host: PlaybackDetails.Host) {
        guard !hasStarted else { return }
        hasStarted = true
        let ms = Int(Date().timeIntervalSince(beganAt) * 1000)
        let hdr = host.dvProfile.map { "dolby_vision p\($0)" } ?? host.hdr.map { $0.title.lowercased() } ?? "sdr"
        update { $0.startLatencyMs = ms; $0.hdr = hdr }
    }

    func stalled(_ isStalled: Bool) {
        if isStalled {
            if stalledAt == nil { stalledAt = Date() }
        } else if let start = stalledAt {
            stalledAt = nil
            let seconds = Date().timeIntervalSince(start)
            update { $0.stallCount += 1; $0.stallSeconds += seconds }
        }
    }

    func failed(_ text: String, position: TimeInterval) {
        let line = SensitiveDataRedactor.redact(String(text.prefix(160)))
        update { if $0.errors.count < 6 { $0.errors.append(line) } }
        end(.failed, position: position)
    }

    /// Closes the row once; a later end keeps the first outcome.
    func end(_ end: PlaybackSessionRecord.End, position: TimeInterval) {
        let at = Int(position)
        update {
            guard $0.end == .running else { return }
            $0.end = end
            $0.endedAt = Date()
            $0.lastPositionSec = at
        }
    }

    private func update(_ change: @escaping @Sendable (inout PlaybackSessionRecord) -> Void) {
        guard let id else { return }
        PlaybackHistory.shared.update(id, change)
    }
}
