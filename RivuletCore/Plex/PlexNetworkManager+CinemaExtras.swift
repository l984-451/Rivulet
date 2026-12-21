// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

extension PlexNetworkManager {
    /// `extrasPrefixCount` counts trailers. Passing zero still asks Plex for its configured pre-rolls.
    /// Callers without a separate pre-roll preference use the server's legacy clip list.
    func cinemaExtras(serverURL: String, authToken: String, ratingKey: String, count: Int,
                      includePreRolls: Bool? = nil) async throws -> [PlexMetadata] {
        let machineIdentifier = try await getMachineIdentifier(serverURL: serverURL, authToken: authToken,
                                                               timeout: includePreRolls == nil ? nil : 3)
        guard var components = URLComponents(string: "\(serverURL)/playQueues") else { throw PlexAPIError.invalidURL }
        components.queryItems = [
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "uri", value: Self.libraryURI(machineIdentifier: machineIdentifier, ratingKeys: [ratingKey])),
            URLQueryItem(name: "extrasPrefixCount", value: "\(count)"),
            URLQueryItem(name: "repeat", value: "0")
        ]
        guard let url = components.url else { throw PlexAPIError.invalidURL }
        let container: PlexMediaContainerWrapper = try await request(
            url, method: "POST", headers: plexHeaders(authToken: authToken), timeout: 5)
        let queue = container.MediaContainer.Metadata ?? []
        guard let includePreRolls else { return queue.filter { $0.type == "clip" } }
        return Self.cinemaClips(in: queue, before: ratingKey, trailerCount: count, includePreRolls: includePreRolls)
    }

    nonisolated static func cinemaClips(in queue: [PlexMetadata], before ratingKey: String, trailerCount: Int,
                                       includePreRolls: Bool) -> [PlexMetadata] {
        guard let movie = queue.firstIndex(where: { $0.type == "movie" && $0.ratingKey == ratingKey }) else { return [] }
        return queue[..<movie].filter { item in
            guard item.type == "clip" || item.type == "trailer" else { return false }
            return item.isCinemaTrailer ? trailerCount > 0 : includePreRolls
        }
    }
}
