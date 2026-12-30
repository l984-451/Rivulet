// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AppKit
import SwiftUI

/// The window's content: the first-run welcome until Start Watching, then the shell. Signing out of
/// everything brings the welcome back. Parity source: TVSidebarView's setup gate.
struct MacSetupGate: View {
    let splashGone: Bool
    /// Tells the launch splash there is no Home to wait for.
    let landingIsUp: () -> Void
    // Observed so a sign-in or sign-out anywhere re-reads `hasAnySource`.
    @EnvironmentObject private var plex: PlexSession
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var liveTV = LiveTVDataStore.shared
    @AppStorage(SetupSources.completeKey) private var setupComplete = SetupSources.hasAnySource
    @AppStorage("macSelectedRow") private var storedRow = "home"
    @AppStorage("lastSeenBuild") private var lastSeenBuild = ""

    var body: some View {
        ZStack {
            if setupComplete {
                MacRootView(splashGone: splashGone)
            } else {
                MacWelcomeView(onDone: startWatching)
                    .zIndex(1)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    // Store the key, so connecting a source here can't flip the unset default.
                    // A new install sets up instead; What's New is for updates.
                    .onAppear {
                        setupComplete = false
                        lastSeenBuild = MacChangelog.currentVersion
                        landingIsUp()
                    }
            }
        }
        // Initial too: Settings can sign out while this window is closed.
        .onChange(of: SetupSources.hasAnySource, initial: true) { _, has in
            if !has { setupComplete = false }
        }
    }

    private func startWatching() {
        // Live TV alone: open on it, not on a Home with nothing to show.
        if SetupSources.opensToLiveTV { storedRow = MacSidebarItem.liveTV.storageKey }
        withAnimation(.easeInOut(duration: 0.5)) { setupComplete = true }
    }
}

/// First-run welcome: one card each for Plex, Jellyfin, Emby and Live TV, each opening the sheet the
/// Account and Live TV settings use. A finished card shows a check, and Start Watching appears once
/// anything is connected. Parity source: SetupLandingViewController.
struct MacWelcomeView: View {
    let onDone: () -> Void
    @EnvironmentObject private var plex: PlexSession
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var liveTV = LiveTVDataStore.shared
    @ObservedObject private var sync = CloudSync.shared
    @State private var flow: Flow?
    /// False while a new Mac may still be getting its sign-ins from iCloud.
    @State private var cardsShown = false
    /// Bumped when a sheet closes: Jellyfin and Emby accounts are stored, not published.
    @State private var revision = 0

    private enum Flow: Identifiable {
        case plexSignIn, plexAccount, server(OtherServerKind), liveTV

        var id: String {
            switch self {
            case .plexSignIn: "plex-sign-in"
            case .plexAccount: "plex-account"
            case .server(let server): server.id
            case .liveTV: "live-tv"
            }
        }
    }

    var body: some View {
        let _ = revision
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Welcome to Rivulet")
                .font(.largeTitle.weight(.bold))
                .padding(.top, 16)
            Text("Connect your media and Live TV to get started.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .padding(.top, 6)

            ZStack {
                cards.opacity(cardsShown ? 1 : 0)
                if !cardsShown {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking iCloud…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 40)

            // Held in place while hidden, so nothing moves when it appears.
            Button(action: onDone) {
                Text("Start Watching").frame(minWidth: 160)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .opacity(canStart ? 1 : 0)
            .disabled(!canStart)
            .accessibilityHidden(!canStart)
            .padding(.top, 40)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .animation(.easeInOut(duration: 0.3), value: canStart)
        .sheet(item: $flow, onDismiss: { revision += 1 }) { flow in
            switch flow {
            case .plexSignIn: MacPlexSignInSheet()
            case .plexAccount: MacAccountView(showsDone: true)
            case .server(let server): MacServerSignInSheet(server: server)
            case .liveTV: MacLiveAddSourceSheet()
            }
        }
        .onAppear { if sync.accountsReady || SetupSources.hasAnySource { cardsShown = true } }
        .onChange(of: sync.accountsReady) { _, ready in if ready { showCards() } }
        .task {
            try? await Task.sleep(for: SetupSources.iCloudWait)
            showCards()
        }
    }

    private var canStart: Bool { cardsShown && SetupSources.hasAnySource }

    private var cards: some View {
        HStack(spacing: 20) {
            MacWelcomeCard(title: Text(verbatim: "Plex"), symbol: "play.rectangle.fill",
                           prompt: "Sign In", detail: SetupSources.plexDetail) {
                // Connected: the account, with its servers and Sign Out (a wrong account).
                flow = plex.isSignedIn ? .plexAccount : .plexSignIn
            }
            MacWelcomeCard(title: Text(verbatim: "Jellyfin"), symbol: "server.rack",
                           prompt: "Sign In", detail: SetupSources.jellyfinDetail) {
                flow = .server(.jellyfin)
            }
            MacWelcomeCard(title: Text(verbatim: "Emby"), symbol: "play.square.stack.fill",
                           prompt: "Sign In", detail: SetupSources.embyDetail) {
                flow = .server(.emby)
            }
            // Clickable again once checked: Live TV takes more than one source.
            MacWelcomeCard(title: Text("Live TV"), symbol: "antenna.radiowaves.left.and.right",
                           prompt: "Add a Source", detail: SetupSources.liveTVDetail) {
                flow = .liveTV
            }
        }
    }

    private func showCards() {
        guard !cardsShown else { return }
        withAnimation(.easeInOut(duration: 0.3)) { cardsShown = true }
    }
}

/// One source on the welcome: its symbol and name, then "Sign In" or a check and what it connected to.
private struct MacWelcomeCard: View {
    let title: Text
    let symbol: String
    let prompt: LocalizedStringKey
    let detail: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 34))
                    .frame(height: 44)
                    .foregroundStyle(detail == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                title.font(.headline)
                Group {
                    if let detail {
                        Label { Text(verbatim: detail) } icon: { Image(systemName: "checkmark.circle.fill") }
                    } else {
                        Text(prompt)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(width: 176, height: 156)
        }
        .buttonStyle(MacWelcomeCardStyle(hovering: hovering))
        .onHover { hovering = $0 }
    }
}

private struct MacWelcomeCardStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovering || configuration.isPressed ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary),
                        in: .rect(cornerRadius: 16))
            .contentShape(.rect(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}
