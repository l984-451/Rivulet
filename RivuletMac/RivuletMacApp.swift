// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI
import Sentry

@main
struct RivuletMacApp: App {
    @StateObject private var plex: PlexSession
    @StateObject private var playback = MacPlaybackController()
    /// One per launch, so a reopened main window finds it finished and opens straight on Home.
    @StateObject private var splashGate: LaunchSplashGate
    /// Whether the splash has played its exit. Kept here, not in the window, for the same reason.
    @State private var splashGone = !LaunchSplashAnimation.isWanted

    init() {
        #if DEBUG
        MacDebugSeed.seedSession()
        #endif
        HostPlatform.installAppKit()
        ClientHost.offline = DownloadOfflineHost()
        DownloadHost.freeSpace = {
            (try? $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        }
        // Before the session below touches `MusicQueue.shared`.
        MusicHost.installMac()
        ClientHost.loadImage = { await MacArtworkCache.shared.image(for: $0)?.cgImageRepresentation }
        // Order matters: identity and migration must land before anything
        // touches PlexAuthManager.shared (the session does) or builds a request.
        // A laptop joins other people's networks; a LAN address there may be anyone.
        PlexAuthManager.prefersSecureLocalConnections = true
        SkipLengthKeys.migrateLegacyKeys()
        CinemaExtras.migratePreRollPreference()
        // "Mac", not the computer's name: the same entry the iOS app on a Mac shows on plex.tv,
        // and a name like "Bain’s MacBook Pro" puts a non-ASCII quote in a request header.
        PlexAPI.platform = "macOS"
        PlexAPI.deviceName = "Mac"
        // The Mac library grid lists titles, as on iOS.
        MediaProviderRegistry.plexIncludesCollections = false
        // Xtream Live TV sources also offer their films and series as servers.
        XtreamVODWiring.install()
        CombinedLibraryWiring.install()
        MediaProviderRegistry.shared.populateFromCurrentAuth()
        let session = PlexSession()
        session.installProfileHooks()
        _plex = StateObject(wrappedValue: session)
        _splashGate = StateObject(wrappedValue: LaunchSplashGate(browse: session.browse))
        _ = NetworkPathMonitor.shared
        // The Live TV store re-keys old URL-named M3U favorites when it starts. That must finish
        // before the first sync pass, or a playlist URL with its login could be uploaded as a channel id.
        _ = LiveTVDataStore.shared
        // Sources that arrive from iCloud finish the welcome, so a new Mac opens on Home, as tvOS does.
        CloudSync.onAccountsChanged = { SetupSources.finishIfConnected() }
        CloudSync.shared.start()
        TipJar.start()
        // Reattaches the background session and resumes unfinished downloads.
        DownloadCenter.shared.start()
        LiveTVDataStore.shared.startBackgroundPreload()

        #if !DEBUG
        // Deferred and gated like tvOS and iOS: never in DEBUG, nothing to start without a DSN.
        Task.detached(priority: .utility) {
            guard !Secrets.sentryDSN.isEmpty else { return }
            try? await Task.sleep(for: .seconds(3))
            await SentryStartup.start(platform: .macOS)
        }
        #endif
    }

    var body: some Scene {
        Window("Rivulet", id: "main") {
            MacSetupGate(splashGone: splashGone) { [splashGate] in splashGate.landingIsUp() }
                .environmentObject(plex)
                .environmentObject(plex.browse)
                .environmentObject(playback)
                .environment(\.macLaunchHeroReady) { [splashGate] in splashGate.heroIsReady() }
                .overlay {
                    if !splashGone {
                        MacLaunchSplash(finished: splashGate.isFinished) { splashGone = true }
                            .ignoresSafeArea()
                    }
                }
                .frame(minWidth: 1000, minHeight: 640)
        }
        // One window: one player surface, and a rivulet:// link has one place to land.
        .defaultSize(width: 1280, height: 800)
        .commands {
            MacShellCommands(browse: plex.browse, plex: plex)
            MacPlaybackCommands(playback: playback)
        }

        Settings {
            MacSettingsView()
                .environmentObject(plex)
                .environmentObject(plex.browse)
                .environmentObject(playback)
        }

        Window("What's New", id: MacWhatsNewWindow.id) {
            MacWhatsNewView(versions: [MacChangelog.entries.first?.version ?? MacChangelog.currentVersion])
        }
        .windowResizability(.contentSize)
    }
}
