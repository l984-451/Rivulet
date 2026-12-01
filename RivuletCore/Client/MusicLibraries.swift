// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import Foundation

/// Every signed-in server's music libraries, for the Library list, Settings and Favorite Albums.
/// Music has no tab of its own, and these never join `BrowseStore.libraries` (which feeds Home).
@MainActor
final class MusicLibraries: ObservableObject {
    static let shared = MusicLibraries()
    @Published private(set) var libraries: [MediaLibrary] = []

    /// Asks the servers again; a server that does not answer is left out until the registry's next generation.
    func reload() async {
        let found = await MusicProviderRegistry.shared.allMusicLibraries()
        if !Task.isCancelled, found != libraries { libraries = found }
    }

    func clear() { libraries = [] }
}
