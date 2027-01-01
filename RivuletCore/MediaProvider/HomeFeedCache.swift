// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// Each server's last Home on disk, so iOS and Mac launch on it while the server answers.
/// A server's token, address and id are cut out before writing and the current ones put back on
/// reading: no token reaches the disk, and a new address or token still finds its rows.
nonisolated struct HomeFeedCache: Sendable {
    struct Server: Sendable {
        /// The provider's id this session, which keys the rows in memory.
        let id: String
        /// Names the server and its user the same way on every launch.
        let key: String
        var address: String?
        var token: String?

        /// What stands in for each value on disk.
        fileprivate var swaps: [(live: String, saved: String)] {
            [(token, "{token}"), (address, "{address}"), (id, "{server}")].compactMap { live, saved in
                live.flatMap { $0.isEmpty ? nil : ($0, saved) }
            }
        }
    }

    var file = URL.cachesDirectory.appending(path: "HomeFeed.json")

    func load(_ servers: [Server]) -> [String: HomeFeed.ServerRows] {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return servers.reduce(into: [:]) { rows, server in
            guard var text = saved[server.key] else { return }
            for swap in server.swaps { text = text.replacingOccurrences(of: swap.saved, with: swap.live) }
            rows[server.id] = try? JSONDecoder().decode(HomeFeed.ServerRows.self, from: Data(text.utf8))
        }
    }

    /// Replaces the whole file, so a server or profile no longer in use leaves it.
    func save(_ rows: [String: HomeFeed.ServerRows], servers: [Server]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let saved = servers.reduce(into: [String: String]()) { saved, server in
            guard let rows = rows[server.id], let data = try? encoder.encode(rows) else { return }
            var text = String(decoding: data, as: UTF8.self)
            for swap in server.swaps { text = text.replacingOccurrences(of: swap.live, with: swap.saved) }
            // A token this server doesn't own (an account's, another profile's) keeps the rows off the disk.
            // `%3D`: an address nested inside another.
            guard text.range(of: #"(X-Plex-Token|api_?key)(=|%3D)(?!\{token\})"#,
                             options: [.regularExpression, .caseInsensitive]) == nil else { return }
            saved[server.key] = text
        }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: file, options: .atomic)
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}
