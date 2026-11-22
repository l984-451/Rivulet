// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

extension EnvironmentValues {
    /// Opens the account sheet. The root view sets it; every tab root's avatar calls it.
    @Entry var openAccount: () -> Void = {}
    /// Shows the Downloads list. The root view sets it.
    @Entry var openDownloads: () -> Void = {}
    /// Opens Plex sign-in. The root view sets it and presents the sheet, because the prompt
    /// that asks goes away the moment a server connects and would take the sheet, with its
    /// profile picker, along with it.
    @Entry var openPlexSignIn: () -> Void = {}
    /// Per-tab namespace for the poster-to-detail zoom. The root sets one per NavigationStack.
    @Entry var plexZoomNamespace: Namespace.ID? = nil
    /// Prefix for zoom source ids, so the same item in two rows (or the hero) has distinct sources.
    @Entry var plexZoomScope = ""
}

extension View {
    /// The app-wide objects, passed into a sheet by hand: on a Mac the sheet's body
    /// is built before it inherits them from the presenter, and reading one crashes.
    func iosSessionObjects(_ plex: PlexSession) -> some View {
        environmentObject(plex)
            .environmentObject(plex.browse)
            .environmentObject(IOSDownloadCenter.shared)
    }
}

/// A detail push that remembers its source tile, so push and pop zoom from the tile tapped.
struct IOSPlexDetailRoute: Hashable {
    let item: MediaItem
    let sourceID: String

    /// `source` is the tile tapped when it shows a different item from the one the page opens (Discover's
    /// TMDB tile for your own copy), so the zoom still starts from it.
    init(item: MediaItem, scope: String, source: MediaItem? = nil) {
        self.item = item
        sourceID = Self.sourceID(source ?? item, scope: scope)
    }

    static func sourceID(_ item: MediaItem, scope: String) -> String {
        let id = "\(item.ref.providerID)|\(item.ref.itemID)"
        return scope.isEmpty ? id : "\(scope)|\(id)"
    }
}

/// The avatar every tab root puts at the trailing end of its toolbar.
struct IOSAccountButton: View {
    @Environment(\.openAccount) private var openAccount
    @EnvironmentObject private var plex: PlexSession
    /// Its libraries change on every Jellyfin or Emby sign-in and sign-out, which re-reads the name.
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var profiles = PlexUserProfileManager.shared

    var body: some View {
        Button(action: openAccount) {
            IOSPlexAccountAvatar(url: profiles.selectedUser?.avatarURL ?? plex.profileImageURL, size: 34)
        }
        .accessibilityLabel("Account")
        .accessibilityValue(accountName)
    }

    /// Same rule as the tvOS sidebar's profile row (`AccountName`).
    private var accountName: String {
        AccountName.resolve(plexProfile: profiles.selectedUser?.displayName,
                                   plexUser: plex.profileDisplayName,
                                   otherServerUsers: AccountName.otherServerUsers) ?? ""
    }
}

/// The avatar as its own trailing toolbar item. The shared glass is hidden so the
/// circle stands alone, and the spacer keeps it out of any neighbouring button group.
struct IOSAccountToolbarItem: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) { IOSAccountButton() }
            .sharedBackgroundVisibility(.hidden)
    }
}

extension View {
    /// Registers the browse routes once at the root of a tab's NavigationStack.
    func iosPlexDestinations() -> some View { modifier(IOSPlexDestinations()) }

    /// Marks a tile as the source of the zoom into its detail page.
    func plexZoomSource(_ item: MediaItem) -> some View { modifier(IOSPlexZoomSource(item: item)) }
}

private struct IOSPlexDestinations: ViewModifier {
    @Environment(\.plexZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        content
            .iosPlexActionHost()
            .navigationDestination(for: MediaItem.self) { detail($0, sourceID: IOSPlexDetailRoute.sourceID($0, scope: "")) }
            .navigationDestination(for: IOSPlexDetailRoute.self) { detail($0.item, sourceID: $0.sourceID) }
            .navigationDestination(for: MediaPerson.self) { IOSPersonView(person: $0).iosPlexActionHost() }
            .navigationDestination(for: MediaLibrary.self) { IOSLibraryPage(library: $0).iosPlexActionHost() }
            .navigationDestination(for: IOSPlexHubRoute.self) { IOSPlexHubGridView(route: $0).iosPlexActionHost() }
            .navigationDestination(for: IOSPlexPlaylistRoute.self) { IOSPlexPlaylistView(route: $0).iosPlexActionHost() }
            .iosMusicDestinations()
    }

    @ViewBuilder
    private func detail(_ item: MediaItem, sourceID: String) -> some View {
        if let album = item.musicAlbum {
            IOSAlbumPage(album: album)
        } else if let namespace {
            IOSPlexDetailView(item: item)
                .iosPlexActionHost()
                .navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            IOSPlexDetailView(item: item).iosPlexActionHost()
        }
    }
}

private struct IOSPlexZoomSource: ViewModifier {
    let item: MediaItem
    @Environment(\.plexZoomNamespace) private var namespace
    @Environment(\.plexZoomScope) private var scope

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: IOSPlexDetailRoute.sourceID(item, scope: scope), in: namespace)
        } else {
            content
        }
    }
}
