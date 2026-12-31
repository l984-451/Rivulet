// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import Foundation

/// Every signed-in server's music libraries, for the Library list, Settings and Favorite Albums.
/// These never join `BrowseStore.libraries` (which feeds Home).
@MainActor
final class MusicLibraries: ObservableObject {
    static let shared = MusicLibraries()
    @Published private(set) var libraries: [MediaLibrary] = []
    /// A reload has answered at least once, whatever it found.
    @Published private(set) var hasLoaded = false

    /// Asks the servers again; a server that does not answer is left out until the registry's next generation.
    func reload() async {
        let found = await MusicProviderRegistry.shared.allMusicLibraries()
        guard !Task.isCancelled else { return }
        if found != libraries { libraries = found }
        hasLoaded = true
    }

    func clear() { libraries = [] }
}
