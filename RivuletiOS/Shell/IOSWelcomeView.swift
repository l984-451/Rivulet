// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// First-run welcome: one row each for Plex, Jellyfin, Emby and Live TV, each opening the sheet the
/// Account sheet uses. A finished row shows a check, and Start Watching appears once anything is
/// connected. Parity source: SetupLandingViewController.
struct IOSWelcomeView: View {
    let onDone: () -> Void
    @EnvironmentObject private var plex: PlexSession
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var liveTV = LiveTVDataStore.shared
    @ObservedObject private var sync = CloudSync.shared
    @State private var flow: Flow?
    /// False while a new device may still be getting its sign-ins from iCloud.
    @State private var rowsShown = false
    /// Bumped when a sheet closes: Jellyfin and Emby accounts are stored, not published.
    @State private var revision = 0

    private enum Flow: Identifiable {
        case plexSignIn, plexAccount, server(OtherServerKind), liveTV

        var id: String {
            switch self {
            case .plexSignIn: "plex-sign-in"
            case .plexAccount: "plex-account"
            case .server(let server): server.kind.displayName
            case .liveTV: "live-tv"
            }
        }
    }

    var body: some View {
        let _ = revision
        List {
            Section {
                VStack(spacing: 8) {
                    Text("Welcome to Rivulet")
                        .font(.largeTitle.weight(.bold))
                    Text("Connect your media and Live TV to get started.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                if rowsShown {
                    rows
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Checking iCloud…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .listStyle(.insetGrouped)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom) {
            // Held in place while hidden, so nothing moves when it appears.
            Button(action: onDone) {
                Text("Start Watching").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .opacity(canStart ? 1 : 0)
            .disabled(!canStart)
            .accessibilityHidden(!canStart)
        }
        .animation(.easeInOut(duration: 0.3), value: canStart)
        .sheet(item: $flow, onDismiss: { revision += 1 }) { flow in
            Group {
                switch flow {
                case .plexSignIn: IOSPlexConnectionSheet()
                case .plexAccount: IOSAccountView()
                case .server(let server): IOSServerSignInSheet(server: server)
                case .liveTV: IOSLiveAddSourceSheet()
                }
            }
            .iosSessionObjects(plex)
        }
        .onAppear { if sync.accountsReady || SetupSources.hasAnySource { rowsShown = true } }
        .onChange(of: sync.accountsReady) { _, ready in if ready { showRows() } }
        .task {
            try? await Task.sleep(for: SetupSources.iCloudWait)
            showRows()
        }
    }

    private var canStart: Bool { rowsShown && SetupSources.hasAnySource }

    @ViewBuilder private var rows: some View {
        IOSWelcomeRow(title: Text(verbatim: "Plex"), symbol: "play.rectangle.fill",
                      prompt: "Sign In", detail: SetupSources.plexDetail) {
            // Connected: the account, with its servers and Sign Out (a wrong account).
            flow = plex.isSignedIn ? .plexAccount : .plexSignIn
        }
        IOSWelcomeRow(title: Text(verbatim: "Jellyfin"), symbol: "server.rack",
                      prompt: "Sign In", detail: SetupSources.jellyfinDetail) {
            flow = .server(.jellyfin)
        }
        IOSWelcomeRow(title: Text(verbatim: "Emby"), symbol: "play.square.stack.fill",
                      prompt: "Sign In", detail: SetupSources.embyDetail) {
            flow = .server(.emby)
        }
        // Tappable again once checked: Live TV takes more than one source.
        IOSWelcomeRow(title: Text("Live TV"), symbol: "antenna.radiowaves.left.and.right",
                      prompt: "Add a Source", detail: SetupSources.liveTVDetail) {
            flow = .liveTV
        }
    }

    private func showRows() {
        guard !rowsShown else { return }
        withAnimation(.easeInOut(duration: 0.3)) { rowsShown = true }
    }
}

/// One source on the welcome: its symbol and name, then "Sign In" or a check and what it connected to.
private struct IOSWelcomeRow: View {
    let title: Text
    let symbol: String
    let prompt: LocalizedStringKey
    let detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.headline).foregroundStyle(.primary)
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
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The Account sheet's Jellyfin or Emby page, on its own with a Done button.
private struct IOSServerSignInSheet: View {
    let server: OtherServerKind
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            IOSServerSignInView(server: server)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) { dismiss() }
                    }
                }
        }
    }
}
