// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI
import UIKit
import Sentry

@main
struct RivuletiOSApp: App {
    @UIApplicationDelegateAdaptor(IOSAppDelegate.self) private var appDelegate
    @AppStorage(IOSAppTheme.storageKey) private var appTheme: IOSAppTheme = .system
    @StateObject private var plex: PlexSession
    /// One for the app, so a window opened after launch finds it finished and opens on Home.
    @StateObject private var splashGate: LaunchSplashGate

    init() {
        HostPlatform.installUIKit()
        AudioRouteCache.start()
        AetherPlayer.discardsKeptCacheInBackground()
        // Before PlexSession.init touches MusicQueue.
        MusicHost.installIOS()
        ClientHost.offline = DownloadOfflineHost()
        DownloadHost.backgroundEventsFinished = { IOSAppDelegate.backgroundEventsFinished() }
        DownloadHost.freeSpace = {
            (try? $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        }
        ClientHost.loadImage = { await IOSArtworkCache.shared.image(for: $0)?.cgImage }
        #if DEBUG
        ClientHost.transformHome = { IOSScreenshotMode.isOn ? IOSScreenshotMode.demo($0) : $0 }
        #endif
        // Order matters: identity and migration must land before anything
        // touches PlexAuthManager.shared (the session does) or builds a request.
        // The manager reads Keychain and UserDefaults in its init, and PlexAPI
        // values are baked into every header.
        // A phone joins other people's networks; a LAN address there may be anyone.
        PlexAuthManager.prefersSecureLocalConnections = true
        Self.migrateLegacyIOSSession()
        SkipLengthKeys.migrateLegacyKeys()
        #if DEBUG
        IOSScreenshotMode.seedSession()
        #endif
        // Designed for iPad on a Mac is this same binary, so without the check
        // plex.tv lists a Mac as an iPad. Shared code never asks; the host does.
        let isMac = ProcessInfo.processInfo.isiOSAppOnMac
        PlexAPI.platform = isMac ? "macOS" : "iOS"
        PlexAPI.deviceName = isMac ? "Mac" : UIDevice.current.model   // "iPhone" / "iPad"
        // The iOS library grid lists titles; tvOS also lists a library's collections.
        MediaProviderRegistry.plexIncludesCollections = false
        // Xtream Live TV sources also offer their films and series as servers.
        XtreamVODWiring.install()
        CombinedLibraryWiring.install()
        // The signed-in Jellyfin and Emby servers, rebuilt from their stored accounts.
        MediaProviderRegistry.shared.populateFromCurrentAuth()
        let session = PlexSession()
        session.installProfileHooks()
        IOSPlaybackController.shared.plex = session
        IOSWatchTogether.install(controller: .shared, plex: session)
        _plex = StateObject(wrappedValue: session)
        _splashGate = StateObject(wrappedValue: LaunchSplashGate(browse: session.browse))
        // Start the path monitor now; its first reading arrives after a delay.
        _ = NetworkPathMonitor.shared
        // The Live TV store re-keys old URL-named M3U favorites when it starts. That must finish before the
        // first sync pass, or a playlist URL with its login could be uploaded as a channel id.
        _ = LiveTVDataStore.shared
        // The iOS views read their synced keys live (@AppStorage), so no reload hook is needed.
        // Sources that arrive from iCloud finish the welcome, so a new device opens on Home, as tvOS does.
        CloudSync.onAccountsChanged = { SetupSources.finishIfConnected() }
        CloudSync.shared.start()
        TipJar.start()
        // Recreates the background session and resumes unfinished downloads.
        DownloadCenter.shared.start()
        IOSDownloadActivity.shared.start()
        // Folds the old single-source settings into the shared store, then
        // warms the guide so the Live TV tab opens with data.
        Task {
            await LiveTVDataStore.shared.migrateLegacyIOSSource(defaults: .standard)
            LiveTVDataStore.shared.startBackgroundPreload()
        }

        #if !DEBUG
        // Deferred and gated exactly like tvOS: the SDK is never started in
        // DEBUG, an empty DSN means Secrets.swift was never filled in locally
        // so there is nothing to start, and the 3s wait keeps the SDK's
        // swizzling and session-tracking cost off the launch path. Trade-off is
        // the same too: a crash inside the first ~3s is not captured.
        Task.detached(priority: .utility) {
            guard !Secrets.sentryDSN.isEmpty else { return }
            try? await Task.sleep(for: .seconds(3))
            await SentryStartup.start(platform: isMac ? .macOS : .iOS) { options in
                // Partial stalls were a third of all hang events and never led to a fix.
                options.enableReportNonFullyBlockingAppHangs = false
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            IOSRootView(splashGate: splashGate)
                .environmentObject(plex)
                .environmentObject(plex.browse)
                .environmentObject(DownloadCenter.shared)
                .background(IOSWindowAppearance(style: appTheme.interfaceStyle).allowsHitTesting(false))
        }
    }

    /// One-time migration from the POC's own session keys to the shared
    /// PlexAuthManager keys, so TestFlight users signed in before the
    /// duplicate Plex client was deleted stay signed in.
    ///
    /// Must run before `PlexAuthManager.shared` is first touched: its init
    /// reads these exact keys, and its fresh-install detection CLEARS Keychain
    /// tokens that arrive without the `plexHasPersistedSession` sentinel.
    private static func migrateLegacyIOSSession() {
        let defaults = UserDefaults.standard
        guard let legacyToken = KeychainHelper.get("iosPlexAuthToken"),
              KeychainHelper.get("plexAuthToken") == nil else {
            return
        }
        KeychainHelper.set(legacyToken, forKey: "plexAuthToken")
        if let serverToken = KeychainHelper.get("iosPlexServerToken") {
            KeychainHelper.set(serverToken, forKey: "selectedServerToken")
        }
        if let url = defaults.string(forKey: "iosPlexServerURL") {
            defaults.set(url, forKey: "selectedServerURL")
        }
        if let name = defaults.string(forKey: "iosPlexServerName") {
            defaults.set(name, forKey: "selectedServerName")
        }
        defaults.set(true, forKey: "plexHasPersistedSession")
        KeychainHelper.delete("iosPlexAuthToken")
        KeychainHelper.delete("iosPlexServerToken")
        defaults.removeObject(forKey: "iosPlexServerURL")
        defaults.removeObject(forKey: "iosPlexServerName")
    }
}

/// Set the style on the window so its open sheets inherit it too.
private struct IOSWindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> AppearanceView {
        AppearanceView()
    }

    func updateUIView(_ view: AppearanceView, context: Context) {
        view.style = style
        view.applyStyle()
    }

    final class AppearanceView: UIView {
        var style: UIUserInterfaceStyle = .unspecified

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
        }

        func applyStyle() {
            // Let SwiftUI finish updating before changing the window's traits.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, window.overrideUserInterfaceStyle != style else { return }
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
