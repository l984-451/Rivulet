// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

extension PlexProvider {
    /// The show's theme: a show's `theme`, a season's `parentTheme`, an episode's `grandparentTheme`.
    func themeSong(for itemRef: MediaItemRef) async throws -> ThemeSong? {
        guard itemRef.providerID == id else { return nil }
        return try await plexCall {
            let meta = try await networkManager.getFullMetadata(serverURL: serverURL, authToken: authToken, ratingKey: itemRef.itemID)
            guard let path = meta.theme ?? meta.parentTheme ?? meta.grandparentTheme,
                  let url = URL(string: serverURL + path) else { return nil }
            let data = try await networkManager.requestData(url, headers: ["X-Plex-Token": authToken])
            return ThemeSong(id: "\(id)|\(path)", data: data)
        }
    }
}
