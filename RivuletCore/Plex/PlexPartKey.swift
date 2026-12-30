// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

enum PlexPartKey {
    /// Split a Part key into its path and any query items it already carries.
    ///
    /// Handles the key arriving either raw (`...mp4?fmt=4`) or already
    /// percent-encoded (`...mp4%3Ffmt=4`) — assigning the latter to
    /// `URLComponents.path` would double-encode it to `%253F`.
    static func split(_ key: String) -> (path: String, queryItems: [URLQueryItem]) {
        // Normalize an encoded delimiter so both spellings take the same path.
        // Only the FIRST %3F is the delimiter; anything after it belongs to the
        // query string and is left alone.
        var working = key
        if !key.contains("?"), let encoded = key.range(of: "%3F", options: [.caseInsensitive]) {
            working = key.replacingCharacters(in: encoded, with: "?")
        }

        guard let split = working.firstIndex(of: "?") else {
            return (working, [])
        }
        let path = String(working[working.startIndex..<split])
        let query = String(working[working.index(after: split)...])
        // Parse via URLComponents so escaping in the values is preserved.
        let items = URLComponents(string: "?" + query)?.queryItems ?? []
        return (path, items)
    }
}

enum PlexPlaySessionURL {
    /// A direct-play file URL that names its play session, so the server counts the reads
    /// under the session the timeline reports keep alive. Measured on PMS 1.43.5: without it
    /// the server opens an anonymous session per token, no report refreshes it, and about five
    /// minutes in it ends that session as paused too long and answers 503 for the file for
    /// about two and a half minutes. Playback stalls, then recovers on its own.
    static func tag(_ url: URL, session: String) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (components.queryItems ?? []).filter { $0.name != "X-Plex-Session-Identifier" }
        items.append(URLQueryItem(name: "X-Plex-Session-Identifier", value: session))
        components.queryItems = items
        return components.url ?? url
    }
}
