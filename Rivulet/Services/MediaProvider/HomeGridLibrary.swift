//
//  HomeGridLibrary.swift
//  Rivulet
//
//  The library Home can end with as one poster grid (Settings > Appearance >
//  Home > Grid). Off by default; device-wide.
//

import Foundation

enum HomeGridLibrary {

    /// Posted after a choice. Home rebuilds its grid on it.
    static let changedNotification = Notification.Name("homeGridLibraryChanged")

    private static let key = "homeGridLibrary"

    /// The chosen library's `settingsKey`, kept while its server is offline.
    static var selectedKey: String? { UserDefaults.standard.string(forKey: key) }

    static func select(_ library: MediaLibrary?) {
        if let library {
            UserDefaults.standard.set(library.settingsKey, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Libraries Home can end with: the selected Plex server's video and music
    /// libraries, then the other servers' in the sidebar.
    @MainActor static var candidates: [MediaLibrary] {
        var libraries: [MediaLibrary] = []
        if let plex = MediaProviderRegistry.shared.plexProvider {
            libraries += PlexDataStore.shared.visibleMediaLibraries.map { PlexMediaMapper.library($0, providerID: plex.id) }
        }
        libraries += ServerDataStore.shared.visibleLibraries
        return libraries.filter { [.movies, .shows, .music, .mixed].contains($0.kind) }
    }

    @MainActor static var selected: MediaLibrary? {
        selectedKey.flatMap { key in candidates.first { $0.settingsKey == key } }
    }

    /// Home's grid keeps its own sort, apart from the library page's: A to Z
    /// until another is picked.
    static func sortKey(_ library: MediaLibrary) -> String { "homeGrid:" + library.settingsKey }
}
