// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// What the first-run landing reads on every app: whether anything is connected yet, and the
/// line each card shows (a server's name once signed in). The landing stays until Start Watching
/// sets `completeKey`; signing out of everything clears it and brings the landing back.
@MainActor
enum SetupSources {
    /// Per device, never synced: a new device shows the landing even when iCloud brings the sign-ins.
    static let completeKey = "setupComplete"
    /// How long the landing waits for iCloud's sign-ins before showing the cards.
    static let iCloudWait: Duration = .seconds(6)

    /// Plex, Jellyfin, Emby, or a Live TV source the user added (not one that follows a server).
    static var hasAnySource: Bool {
        hasMediaServer || !addedLiveTVSources.isEmpty
    }

    static var hasMediaServer: Bool {
        PlexAuthManager.shared.hasCredentials || JellyfinSession.account != nil || EmbySession.account != nil
    }

    /// Only Live TV is set up: the app opens on Live TV, not an empty Home.
    static var opensToLiveTV: Bool {
        !hasMediaServer && !addedLiveTVSources.isEmpty
    }

    static var addedLiveTVSources: [LiveTVDataStore.LiveTVSourceInfo] {
        LiveTVDataStore.shared.sources.filter { !$0.sourceType.followsServer }
    }

    /// The server's name, or how many servers, once signed in; nil before.
    static var plexDetail: String? {
        let auth = PlexAuthManager.shared
        guard auth.isAuthenticated else { return nil }
        let servers = 1 + PlexExtraServers.shared.current.count
        return servers > 1 ? String(localized: "\(servers) Servers") : auth.savedServerName ?? String(localized: "Connected")
    }

    static var jellyfinDetail: String? { JellyfinSession.account?.serverName }

    static var embyDetail: String? { EmbySession.account?.serverName }

    static var liveTVDetail: String? {
        let added = addedLiveTVSources
        if added.isEmpty { return nil }
        return added.count == 1 ? added[0].displayName : String(localized: "\(added.count) Sources")
    }
}
