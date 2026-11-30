// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// The rules for handing one track to the next with no gap, apart from AVFoundation so they test alone.
/// `MusicQueue` resolves and enqueues the next track near the end of the current one, and the queue
/// player moves onto it by itself.
enum MusicGapless {
    /// How long before a track ends the next one is resolved and queued. Enough for a slow server
    /// to answer and AVQueuePlayer to buffer the head of the file.
    static let leadTime: TimeInterval = 20

    static func isDue(currentTime: TimeInterval, duration: TimeInterval) -> Bool {
        duration > 0 && duration - currentTime <= leadTime
    }

    /// The track that plays when `current` ends on its own: itself under Repeat One, else the head of
    /// the queue, else (Repeat All) the first track played. Nil at the end of the queue.
    static func upcoming(current: MusicTrack?, queue: [MusicTrack], history: [MusicTrack], repeatMode: MusicRepeatMode) -> MusicTrack? {
        guard let current else { return nil }
        if repeatMode == .one { return current }
        if let first = queue.first { return first }
        return repeatMode == .all ? (history + [current]).first : nil
    }

    /// Engine-path codecs have no queue to join: they load cold, as before.
    static func canJoinQueue(_ track: MusicTrack) -> Bool {
        !MusicCodecPolicy.needsEngine(codec: track.audioCodec)
    }
}
