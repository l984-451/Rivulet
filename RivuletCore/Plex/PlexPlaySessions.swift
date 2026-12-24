// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation
import os

/// What a timeline reply asks of the player.
enum ServerSessionChange: Equatable, Sendable {
    /// The server ended the session (dashboard Stop, paused too long): stop and show its reason.
    case ended(reason: String)
    /// The server will no longer send the file: play its transcode from the playhead, or stop with the reason (#572).
    case withdrewDirectPlay(reason: String)
}

/// Direct-play sessions this app opened, so one the server re-decides or ends on its own can be
/// decided again (#572), as Plex's own apps restart playback when a timeline reply carries a new decision.
/// A user's PMS 1.43.6 logs show it re-deciding a session when a remote stream's bandwidth changes.
/// Measured on PMS 1.43.5: the same decision again under the same id makes the reads answer at once.
nonisolated final class PlexPlaySessions: Sendable {
    struct Session: Equatable, Sendable {
        let serverURL: String
        let ratingKey: String
        let mediaIndex: Int
        var reopenedAt: Date?
    }

    /// Ends someone asked for: the owner's Stop (2006) and the server's paused limit (2008), measured on PMS 1.43.5.
    static func wasAsked(code: Int?) -> Bool { code == nil || code == 2006 || code == 2008 }

    /// A session the server keeps ending is left ended.
    static let reopenGap: TimeInterval = 60

    private let sessions = OSAllocatedUnfairLock(initialState: [String: Session]())

    func opened(_ id: String, serverURL: String, ratingKey: String, mediaIndex: Int) {
        sessions.withLock {
            $0[id] = Session(serverURL: serverURL, ratingKey: ratingKey, mediaIndex: mediaIndex, reopenedAt: $0[id]?.reopenedAt)
        }
    }

    func ended(_ id: String) {
        sessions.withLock { _ = $0.removeValue(forKey: id) }
    }

    /// The session to decide again, marked as reopened now; nil when this app didn't open it or reopened it within `reopenGap`.
    func claimReopen(_ id: String, now: Date = Date()) -> Session? {
        sessions.withLock { all in
            guard var session = all[id] else { return nil }
            if let last = session.reopenedAt, now.timeIntervalSince(last) < Self.reopenGap { return nil }
            session.reopenedAt = now
            all[id] = session
            return session
        }
    }
}
