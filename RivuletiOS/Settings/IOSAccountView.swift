// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import StoreKit
import SwiftUI

/// The Account sheet behind every tab's avatar: profile, server, settings pages, About.
struct IOSAccountView: View {
    @EnvironmentObject private var plex: PlexSession
    @ObservedObject private var profiles = PlexUserProfileManager.shared
    @ObservedObject private var sync = CloudSync.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showingSignIn = false
    @State private var confirmingSignOut = false
    /// Bumped when the sheet shows again, so the server rows re-read their stored accounts.
    @State private var serverRevision = 0
    /// Whether this account administers a server, which offers the Dashboard (#798).
    @State private var offersDashboard = ServerActivity.dashboardAvailable
    @State private var yearInReview: YearInReviewSession?
    @AppStorage(EasterEggs.key) private var easterEggs = true

    var body: some View {
        NavigationStack {
            Form {
                if plex.isSignedIn {
                    accountSections
                } else {
                    signedOutSection
                }

                // Server accounts are the owner's, not a restricted profile's.
                if !profiles.isRestrictedProfile {
                    serversSection
                }

                if plex.isSignedIn {
                    IOSWatchTogetherJoinSection()
                }

                Section("Settings") {
                    NavigationLink {
                        IOSHomeSettingsView()
                    } label: {
                        Label("Home", systemImage: "house")
                    }
                    NavigationLink {
                        IOSLibrarySettingsView()
                    } label: {
                        Label("Library", systemImage: "rectangle.stack")
                    }
                    NavigationLink {
                        IOSPlaybackSettingsView()
                    } label: {
                        Label("Playback", systemImage: "play.rectangle")
                    }
                    NavigationLink {
                        IOSMusicSettingsView()
                    } label: {
                        Label("Music", systemImage: "music.note")
                    }
                    NavigationLink {
                        IOSPhotoSettingsView()
                    } label: {
                        Label("Photos", systemImage: "photo.on.rectangle")
                    }
                    NavigationLink {
                        IOSDownloadSettingsView()
                    } label: {
                        Label("Downloads", systemImage: "arrow.down.circle")
                    }
                    NavigationLink {
                        IOSAppearanceSettingsView()
                    } label: {
                        Label("Appearance", systemImage: "circle.lefthalf.filled")
                    }
                    // Sources and server choice are the owner's, not a restricted profile's.
                    if !profiles.isRestrictedProfile {
                        NavigationLink {
                            IOSLiveTVSettingsView()
                        } label: {
                            Label("Live TV", systemImage: "play.tv")
                        }
                    }
                }

                // Sources and server choice are the owner's, not a restricted profile's.
                // A build signed without iCloud (a free Apple ID) cannot sync.
                if !profiles.isRestrictedProfile && SyncCatalog.cloudAvailable {
                    Section {
                        Toggle("iCloud Sync", isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) }))
                    } footer: {
                        Text(sync.status == .noAccount
                             ? "Sign in to iCloud in the Settings app to sync."
                             : sync.status == .on && sync.blockedAccountIDs.contains(PlexAuthManager.syncID)
                             ? "iCloud has a different Plex account."
                             : "Keeps your settings, servers and Live TV sources the same on your Apple TV, iPhone and iPad. Sign-ins are stored encrypted in iCloud. Watch progress comes from your servers and is not part of this.")
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: IOSChangelog.currentVersion)
                    NavigationLink("Changelog") { IOSChangelogView() }
                    // Home's Year in Review, also after it was removed from Home.
                    if easterEggs, let latest = YearInReviewStore.latest {
                        Button("Year in Review") { yearInReview = latest }
                    }
                    NavigationLink("Licenses") { IOSLicensesView() }
                    NavigationLink("Leave a Tip") { IOSTipJarView() }
                    IOSSendDiagnosticsRow()
                }

                if plex.isSignedIn, !profiles.isRestrictedProfile {
                    Section {
                        Button("Sign Out", role: .destructive) { confirmingSignOut = true }
                            .confirmationDialog("Sign out of Plex?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                                if sync.isSynced(accountID: PlexAuthManager.syncID) {
                                    Button("This Device Only") { plex.signOut(scope: .thisDevice) }
                                    Button("All Devices", role: .destructive) { plex.signOut(scope: .everywhere) }
                                } else {
                                    Button("Sign Out", role: .destructive) { plex.signOut() }
                                }
                            } message: {
                                Text(sync.isSynced(accountID: PlexAuthManager.syncID)
                                     ? "Your Plex sign-in is shared through iCloud. Sign out of this device only, or of every device?"
                                     : "You can sign back in at any time.")
                            }
                    }
                }
            }
            .onAppear { serverRevision += 1 }
            .task(id: serverRevision) {
                _ = await ServerActivity.checkAccess(plex.browse.allProviders)
                offersDashboard = ServerActivity.dashboardAvailable
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showingSignIn) { IOSPlexConnectionSheet().iosSessionObjects(plex) }
        .fullScreenCover(item: $yearInReview) { session in
            YearInReviewPages(session: session) { IOSPlexImage(url: $0) }
        }
    }

    @ViewBuilder
    private var accountSections: some View {
        Section {
            HStack(spacing: 14) {
                IOSPlexAccountAvatar(url: profiles.selectedUser?.avatarURL ?? plex.profileImageURL, size: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profiles.selectedUser?.displayName ?? plex.profileDisplayName ?? "Plex")
                        .font(.title3.weight(.semibold))
                    if let server = plex.selectedServerName {
                        Text(server).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }

        Section {
            if profiles.hasMultipleProfiles {
                NavigationLink {
                    IOSProfilePicker().navigationTitle("Switch Profile")
                } label: {
                    Label("Switch Profile", systemImage: "person.2")
                }
            }
            if !profiles.isRestrictedProfile {
                NavigationLink {
                    IOSServerPicker()
                } label: {
                    LabeledContent {
                        Text(plex.serversSummary ?? "")
                    } label: {
                        Label("Servers", systemImage: "server.rack")
                    }
                }
            }
        }
    }

    private var serversSection: some View {
        Section("Servers") {
            let _ = serverRevision
            ForEach(OtherServerKind.all, id: \.kind) { server in
                NavigationLink {
                    IOSServerSignInView(server: server)
                } label: {
                    LabeledContent {
                        Text(server.account()?.name ?? "")
                    } label: {
                        Label("\(server.kind.displayName) Server", systemImage: "server.rack")
                    }
                }
            }
            if offersDashboard {
                NavigationLink {
                    ServerDashboardView(providers: { plex.browse.allProviders }) { IOSPlexImage(url: $0) }
                } label: {
                    Label("Dashboard", systemImage: "play.tv")
                }
            }
            NavigationLink {
                IOSSeerrSettingsView()
            } label: {
                LabeledContent {
                    Text(verbatim: SeerrSettings.isConfigured ? SeerrSettings.displayHost : "")
                } label: {
                    Label("Seerr", systemImage: "tray.and.arrow.down")
                }
            }
        }
    }

    private var signedOutSection: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 56))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Sign in to watch your Plex libraries.")
                    .multilineTextAlignment(.center)
                Button("Sign In to Plex") { showingSignIn = true }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

/// Every server on the account; the ones checked show their content. A click turns one on or off.
private struct IOSServerPicker: View {
    @EnvironmentObject private var plex: PlexSession
    @State private var servers: [PlexDevice]?
    @State private var loadError: String?
    @State private var connectingID: String?
    @State private var notice: ServerNotice?
    /// Bumped after a toggle so the checkmarks re-read.
    @State private var revision = 0

    var body: some View {
        List(servers ?? []) { server in
            Button { toggle(server) } label: {
                let _ = revision
                IOSServerRow(
                    server: server,
                    isCurrent: connectingID == nil && plex.isServerEnabled(server),
                    isConnecting: connectingID == server.id
                )
            }
            .disabled(connectingID != nil)
        }
        .overlay {
            if let loadError {
                ContentUnavailableView("Couldn’t Load Servers", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else if servers == nil {
                ProgressView()
            }
        }
        .navigationTitle("Servers")
        .task { await load() }
        .refreshable { await load() }
        .alert(notice?.title ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notice?.message ?? "")
        }
    }

    private func load() async {
        do {
            servers = try await plex.accountServers()
            loadError = nil
        } catch let error where isCancellationError(error) {
        } catch {
            if servers == nil { loadError = error.localizedDescription }
        }
    }

    private func toggle(_ server: PlexDevice) {
        connectingID = server.id
        Task {
            switch await plex.toggleServer(server, among: servers ?? []) {
            case .changed: break
            case .onlyServer: notice = .onlyServer
            case .unreachable: notice = .unreachable(server.name)
            }
            connectingID = nil
            revision += 1
        }
    }
}

/// Account > Leave a Tip: one-time tips that unlock nothing.
private struct IOSTipJarView: View {
    @State private var products: [Product]?
    @State private var thanked = false

    var body: some View {
        List {
            Section {
                if let products, !products.isEmpty {
                    ForEach(products, id: \.id) { product in
                        Button {
                            Task { thanked = await TipJar.purchase(product) }
                        } label: {
                            LabeledContent(product.displayName, value: product.displayPrice)
                        }
                    }
                } else if products != nil {
                    Text("The App Store couldn't be reached. Try again later.").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            } footer: {
                Text("Rivulet is free and open source. A tip helps keep it going.")
            }
        }
        .navigationTitle("Leave a Tip")
        .task { products = await TipJar.products() }
        .alert("Thank You", isPresented: $thanked) {
            Button("OK") {}
        } message: {
            Text("Your tip helps keep Rivulet going.")
        }
    }
}
