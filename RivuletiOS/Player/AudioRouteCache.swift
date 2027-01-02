// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import AVFoundation

/// Last known audio route. AVAudioSession reads can block for seconds, so they
/// happen off main (launch, route changes, session activation); callers read
/// this. Until the first read lands the route counts as not AirPlay.
nonisolated enum AudioRouteCache {
    nonisolated struct Snapshot: Sendable {
        var outputs: [AVAudioSession.Port] = []
        var outputLatency: TimeInterval = 0
        /// The AirPlay output, a TV or a speaker: nothing says which.
        var airPlay: AirPlayReceiver?
        var isAirPlay: Bool { outputs.contains(.airPlay) }
    }

    /// Posted off main when the outputs change.
    static let changedNotification = Notification.Name("rivulet.audioRouteCacheChanged")

    private static let state = NSLock()
    nonisolated(unsafe) private static var stored = Snapshot()
    private static let queue = DispatchQueue(label: "rivulet.audioRouteCache", qos: .utility)

    private static let started: Void = {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
        ) { _ in refresh() }
        refresh()
    }()

    static var current: Snapshot {
        _ = started
        state.lock(); defer { state.unlock() }
        return stored
    }

    /// Starts the cache; call once at launch so the first read is queued early.
    static func start() { _ = started }

    /// Re-reads the route. An AirPlay latency settles after the change, so it
    /// reads once more a second later.
    static func refresh(again: Bool = true) {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            let outputs = session.currentRoute.outputs
            let snap = Snapshot(outputs: outputs.map(\.portType), outputLatency: session.outputLatency,
                                airPlay: outputs.first { $0.portType == .airPlay }
                                    .map { AirPlayReceiver(id: $0.uid, name: $0.portName) })
            state.lock(); let changed = stored.airPlay != snap.airPlay; stored = snap; state.unlock()
            if changed { NotificationCenter.default.post(name: changedNotification, object: nil) }
            if again, snap.isAirPlay {
                queue.asyncAfter(deadline: .now() + 1) { refresh(again: false) }
            }
        }
    }
}
