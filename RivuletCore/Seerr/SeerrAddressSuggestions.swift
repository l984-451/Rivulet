// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Seerr usually runs on the media server's machine: its default port on each signed-in server's host,
// offered when the address is typed.

import Foundation

extension SeerrSettings {
    nonisolated struct AddressSuggestion: Equatable, Sendable {
        /// "Plex", or "Plex, Jellyfin" for two servers on one machine.
        let origin: String
        let address: String
    }

    /// One address per machine. A server reached over the internet gives none: Seerr would be behind
    /// another name there, and its sign-in must not travel over plain http.
    nonisolated static func addressSuggestions(servers: [(kind: MediaProviderKind, url: String)]) -> [AddressSuggestion] {
        var found: [(address: String, origins: [String])] = []
        for server in servers {
            guard let host = localHost(of: server.url) else { continue }
            let address = "http://\(host):5055", name = server.kind.displayName
            if let index = found.firstIndex(where: { $0.address == address }) {
                if !found[index].origins.contains(name) { found[index].origins.append(name) }
            } else {
                found.append((address, [name]))
            }
        }
        return found.map { AddressSuggestion(origin: $0.origins.joined(separator: ", "), address: $0.address) }
    }

    /// The host when it is on the home network, a plex.direct name as the address it stands for.
    nonisolated private static func localHost(of serverURL: String) -> String? {
        guard let name = URLComponents(string: serverURL)?.host, !name.isEmpty else { return nil }
        let address = ServerLocation.plexDirectAddress(name) ?? name
        let host = address.contains(":") && !address.hasPrefix("[") ? "[\(address)]" : address
        // With no scheme typed, only a local host gets http.
        guard apiBase(from: host)?.scheme == "http" else { return nil }
        return host
    }
}
