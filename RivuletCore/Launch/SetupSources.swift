// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// What the first-run landing reads on every app: whether anything is connected yet, and the
/// line each card shows (a server's name once signed in). The landing stays until Start Watching
/// sets `completeKey`, or until iCloud brings a sign-in (`finishIfConnected`); signing out of
/// everything clears it and brings the landing back.
@MainActor
enum SetupSources {
    /// Per device, never synced itself.
    static let completeKey = "setupComplete"
    /// How long the landing waits for iCloud's sign-ins before showing the cards.
    static let iCloudWait: Duration = .seconds(6)

    /// Plex, Jellyfin, Emby, or a Live TV source the user added (not one that follows a server).
    static var hasAnySource: Bool {
        hasAnySource(hasMediaServer: hasMediaServer, liveTVSources: LiveTVDataStore.shared.sources)
    }

    static var hasMediaServer: Bool {
        PlexAuthManager.shared.hasCredentials || JellyfinSession.account != nil || EmbySession.account != nil
    }

    /// Only Live TV is set up: the app opens on Live TV, not an empty Home.
    static var opensToLiveTV: Bool {
        opensToLiveTV(hasMediaServer: hasMediaServer, liveTVSources: LiveTVDataStore.shared.sources)
    }

    static var addedLiveTVSources: [LiveTVDataStore.LiveTVSourceInfo] {
        added(LiveTVDataStore.shared.sources)
    }

    /// Sources that arrive from iCloud finish the landing, so a new device opens on Home.
    /// Each app sets this as `CloudSync.onAccountsChanged` before the sync starts.
    static func finishIfConnected() {
        if hasAnySource { UserDefaults.standard.set(true, forKey: completeKey) }
    }

    // MARK: Rules

    /// A server's own Live TV comes and goes with the server, so it is not a source of its own.
    nonisolated static func added(_ sources: [LiveTVDataStore.LiveTVSourceInfo]) -> [LiveTVDataStore.LiveTVSourceInfo] {
        sources.filter { !$0.sourceType.followsServer }
    }

    nonisolated static func hasAnySource(hasMediaServer: Bool, liveTVSources: [LiveTVDataStore.LiveTVSourceInfo]) -> Bool {
        hasMediaServer || !added(liveTVSources).isEmpty
    }

    nonisolated static func opensToLiveTV(hasMediaServer: Bool, liveTVSources: [LiveTVDataStore.LiveTVSourceInfo]) -> Bool {
        !hasMediaServer && !added(liveTVSources).isEmpty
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
