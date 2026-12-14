// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AppKit
import SwiftUI

/// The window: a sidebar of Home, Discover, Search, Live TV, Favorites, then each server's libraries and
/// playlists, over a detail column with one NavigationStack per sidebar row.
struct MacRootView: View {
    /// The launch splash has left; What's New waits for it.
    let splashGone: Bool
    @EnvironmentObject private var plex: PlexSession
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var playback: MacPlaybackController
    @ObservedObject private var profiles = PlexUserProfileManager.shared
    @State private var selection: MacSidebarItem? = .home
    /// Each row's pushed pages, so switching rows and back keeps them.
    @State private var paths: [MacSidebarItem: [MacRoute]] = [:]
    /// Pages popped by Back or the back button, for Forward. A new push clears them.
    @State private var forwardPaths: [MacSidebarItem: [MacRoute]] = [:]
    @AppStorage("macSelectedRow") private var storedRow = "home"
    @State private var restoredRow = false
    @State private var pendingLink: RivuletLink?
    /// Why a title link (tmdb= / imdb=) opened nothing.
    @State private var linkAlert: MacLinkAlert?
    @State private var showingAccount = false
    @State private var shellBox = MacShellBox()
    @FocusedValue(\.macPageRefresh) private var pageRefresh: MacPageRefresh?
    @Environment(\.macLaunchHeroReady) private var launchHeroReady
    @State private var showingWhatsNew = false
    @State private var whatsNewVersions: [String] = []
    @State private var choosingProfile = false
    /// Every signed-in server's music libraries; the sidebar's Music section is empty without one.
    @ObservedObject private var musicStore = MusicLibraries.shared
    /// Music libraries whose disclosure group the user closed; the rest are open.
    @State private var collapsedMusic: Set<MediaLibrary> = []
    @State private var backgroundedAt: Date?
    @AppStorage("lastSeenBuild") private var lastSeenBuild = ""
    @AppStorage(MacSettingsKeys.showPlaylists) private var showPlaylists = true
    @AppStorage(MacSettingsKeys.showFavorites) private var showFavorites = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            detailStack
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { MacMusicBarHost() }
        .environment(\.macOpen) { push($0) }
        .environment(\.macSelect) { selection = $0 }
        .environment(\.macOpenAccount) { showingAccount = true }
        .focusedSceneValue(\.macSelection, $selection)
        .focusedSceneValue(\.macHistory, history)
        .focusedSceneValue(\.macAccountMenu, MacAccountMenuActions(canSwitchProfile: profiles.hasMultipleProfiles, box: shellBox))
        .onOpenURL { if let link = RivuletLink(url: $0) { pendingLink = link } }
        .task(id: linkDeliveryKey) { await deliverLink() }
        .onChange(of: selection) { _, row in
            restoredRow = true
            storedRow = row?.storageKey ?? "home"
        }
        .sheet(isPresented: $showingAccount) { MacAccountView(showsDone: true) }
        .sheet(isPresented: $showingWhatsNew) { MacWhatsNewView(versions: whatsNewVersions, showsContinue: true) }
        .sheet(isPresented: $choosingProfile) { MacProfilePickerSheet() }
        .alert(linkAlert?.title ?? "", isPresented: Binding(get: { linkAlert != nil }, set: { if !$0 { linkAlert = nil } }),
               presenting: linkAlert) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: $0.message) }
        // Large loads (a large channel list or guide); before the playback host, so the player covers it.
        .overlay(alignment: .top) { LoadingPill() }
        .macPlaybackHost(playback)
        .task(id: musicKey) { await loadMusicLibraries() }
        .onChange(of: musicLibraries) { _, libraries in
            restoreRow()
            if case .music(let library, _) = selection, !libraries.contains(library) { selection = .home }
        }
        // Content is withheld until a profile is entered, and nothing of the locked profile's keeps playing.
        .onChange(of: profiles.needsProfileSelection, initial: true) { _, needed in
            if needed { playback.close() }
            choosingProfile = needed
        }
        .task {
            MacExtrasStage.install()
            HostPlatform.applySavedIcon()
            showWhatsNewIfUpdated()
        }
        // Only Home's hero is worth waiting for; on any other row the splash has none.
        .onChange(of: current == .home, initial: true) { _, home in
            if !home { launchHeroReady() }
        }
        .onChange(of: splashGone) { _, gone in
            if gone { showWhatsNewIfUpdated() }
        }
        .onChange(of: splashGone, initial: true) { _, gone in if gone { MacExtrasStage.playSeasonal() } }
        .task {
            await plex.verifyConnection()
            // A launch that first had to enter the saved profile is signed in only now.
            showWhatsNewIfUpdated()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            backgroundedAt = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The one foreground trigger: re-test a connection left for a while, then refetch stale content.
            let longAway = backgroundedAt.map { Date.now.timeIntervalSince($0) > 5 * 60 } ?? false
            Task {
                if longAway {
                    await plex.verifyConnection()
                    if profiles.needsProfileSelection, profiles.hasLoadedProfiles { choosingProfile = true }
                }
                await browse.refreshIfStale()
            }
            if profiles.needsProfileSelection, profiles.hasLoadedProfiles { choosingProfile = true }
            backgroundedAt = nil
        }
        // A server or profile switch drops every open page: they hold the old one's items.
        .onChange(of: browse.sessionGeneration) {
            // The playing title belongs to the old server or profile: its reports and Up Next would use the new one.
            playback.close()
            paths = [:]
            forwardPaths = [:]
            selection = .home
        }
        // Signing out of the last server ends the title it was playing and leaves nothing open.
        .onChange(of: browse.hasServers) { old, new in
            if old, !new {
                if playback.plexSession != nil { playback.close() }
                paths = [:]
                forwardPaths = [:]
                selection = .home
            }
        }
        // Signing out of one server drops its pages and rows, and the title it was playing.
        .onChange(of: browse.providerOrder) { old, new in
            let removed = Set(old).subtracting(new)
            guard !removed.isEmpty else { return }
            if playback.plexSession?.plays(from: removed) == true { playback.close() }
            for key in Array(paths.keys) { paths[key] = paths[key]?.filter { !removed.contains($0.providerID) } }
            for key in Array(forwardPaths.keys) { forwardPaths[key] = forwardPaths[key]?.filter { !removed.contains($0.providerID) } }
            if let id = selection?.providerID, removed.contains(id) { selection = .home }
        }
        // Signing out of Plex takes the Discover row and its pages away: Home takes its place.
        .onChange(of: plex.showsDiscover) { _, shows in
            guard !shows else { return }
            paths[.discover] = nil
            forwardPaths[.discover] = nil
            if selection == .discover { selection = .home }
        }
        .onChange(of: showFavorites) { _, shown in
            if !shown, selection == .favorites { selection = .home }
        }
        .onChange(of: showPlaylists) { _, shown in
            if !shown, case .playlists = selection { selection = .home }
        }
        .onChange(of: browse.playlists) {
            if case .playlists(let id) = selection, browse.playlists[id] == nil, !browse.isLoadingContent { selection = .home }
        }
        .onChange(of: browse.hiddenSidebarLibraries) {
            if case .library(let library) = selection, !browse.isSidebarLibraryShown(library) { selection = .home }
        }
        .onChange(of: browse.isLoadingOtherServers) { restoreRow() }
        .onChange(of: browse.libraries + browse.photoLibraries, initial: true) { _, libraries in
            restoreRow()
            guard case .library(let library) = selection, !libraries.isEmpty, !browse.isLoadingOtherServers else { return }
            // Match by id: a renamed or re-pinned library is the same row.
            if let fresh = libraries.first(where: { $0.id == library.id && $0.providerID == library.providerID }) {
                guard fresh != library else { return }
                paths[.library(fresh)] = paths.removeValue(forKey: .library(library))
                forwardPaths[.library(fresh)] = forwardPaths.removeValue(forKey: .library(library))
                selection = .library(fresh)
            } else {
                selection = .home
            }
        }
    }

    private var current: MacSidebarItem { selection ?? .home }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                Label("Home", systemImage: "house").tag(MacSidebarItem.home)
                if plex.showsDiscover {
                    Label("Discover", systemImage: "sparkles").tag(MacSidebarItem.discover)
                }
                Label("Search", systemImage: "magnifyingglass").tag(MacSidebarItem.search)
                Label("Live TV", systemImage: "play.tv").tag(MacSidebarItem.liveTV)
                if showFavorites, browse.offersFavorites {
                    Label("Favorites", systemImage: "heart").tag(MacSidebarItem.favorites)
                }
            }
            ForEach(serverGroups, id: \.providerID) { group in
                Section(group.name ?? String(localized: "Library")) {
                    ForEach(group.libraries) { library in
                        Label(library.title, systemImage: library.kind == .photos ? "photo.on.rectangle" : library.icon).tag(MacSidebarItem.library(library))
                    }
                    if showPlaylists, !browse.playlists(providerID: group.providerID).isEmpty {
                        Label("Playlists", systemImage: "list.and.film")
                            .tag(MacSidebarItem.playlists(providerID: group.providerID))
                    }
                }
            }
            if !musicLibraries.isEmpty { musicSection }
            ForEach(browse.failedServers) { failure in
                Section { MacServerFailureBanner(failure: failure).listRowInsets(EdgeInsets()) }
            }
        }
        .listStyle(.sidebar)
    }

    /// One library's categories sit straight under "Music"; several get a disclosure group each, named for the server.
    private var musicSection: some View {
        Section("Music") {
            if musicLibraries.count == 1, let library = musicLibraries.first {
                musicRows(library)
            } else {
                ForEach(musicLibraries, id: \.self) { library in
                    DisclosureGroup(isExpanded: Binding(
                        get: { !collapsedMusic.contains(library) },
                        set: { if $0 { collapsedMusic.remove(library) } else { collapsedMusic.insert(library) } }
                    )) {
                        musicRows(library)
                    } label: {
                        Text(browse.labels.badge(providerID: library.providerID) ?? library.title)
                    }
                }
            }
        }
    }

    private func musicRows(_ library: MediaLibrary) -> some View {
        ForEach(MusicLibraryDestination.categories, id: \.self) { destination in
            Label(destination.title, systemImage: destination.symbol ?? "music.note").tag(MacSidebarItem.music(library, destination))
        }
    }

    /// One section per server, under its name once there are several.
    private var serverGroups: [(providerID: String, name: String?, libraries: [MediaLibrary])] {
        let libraries = browse.sidebarAllLibraries.sidebarOrder(servers: browse.providerOrder)
        var ids: [String] = []
        for library in libraries where !ids.contains(library.providerID) { ids.append(library.providerID) }
        return ids.map { id in
            (id, ids.count > 1 ? browse.labels.badge(providerID: id) : nil, libraries.filter { $0.providerID == id })
        }
    }

    // MARK: Detail

    private var detailStack: some View {
        NavigationStack(path: Binding(get: { paths[current] ?? [] }, set: setPath)) {
            root
                .navigationDestination(for: MacRoute.self) { route in
                    // Pushed pages do not see the stack's actions, so each carries its own host.
                    Group {
                        switch route {
                        case .detail(let item):
                            if let album = item.musicAlbum { MacMusicAlbumView(album: album) } else { MacDetailView(item: item) }
                        case .hub(let hub): MacHubGridView(hub: hub)
                        case .playlist(let playlist): MacPlaylistView(playlist: playlist)
                        case .library(let library): libraryPage(library)
                        case .photos(let library, let folder, let title):
                            MacPhotoLibraryView(library: library, folder: folder, title: title)
                        case .folder(let library, let folder, let title):
                            MacFolderListView(library: library, folder: folder, title: title)
                        case .photoMemory(let library, let memory):
                            MacPhotoLibraryView(library: library, memory: memory, title: memory.title)
                        case .photoMap(let library):
                            if let (provider, library) = PhotoListing.source(for: library)() {
                                MacPhotoMapView(provider: provider, library: library)
                            }
                        case .person(let person, let providerID): MacPersonView(person: person, providerID: providerID)
                        case .liveRecordings: MacLiveRecordingsView()
                        case .album(let album): MacMusicAlbumView(album: album)
                        case .artist(let artist): MacMusicArtistView(artist: artist)
                        case .musicPlaylist(let playlist): MacMusicPlaylistView(playlist: playlist)
                        }
                    }
                    .macActionHost()
                }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { if let pageRefresh { pageRefresh() } else { Task { await browse.refresh() } } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh")
                    .disabled(browse.isLoadingContent)
                MacAccountButton()
            }
        }
        .macActionHost()
        .overlay { MacNowPlayingOverlay() }
        // A new row or a server switch is a new stack: pages keep their items in view state.
        .id("\(current.hashValue)|\(browse.sessionGeneration)")
    }

    @ViewBuilder
    private func libraryPage(_ library: MediaLibrary) -> some View {
        if library.kind == .photos {
            MacPhotoLibraryView(library: library, title: browse.labels.title(library.title, providerID: library.providerID))
        } else {
            MacLibraryView(library: library)
        }
    }

    @ViewBuilder
    private var root: some View {
        switch current {
        case .liveTV:
            MacLiveTVView()
        case _ where !browse.hasServers:
            MacSignInLanding()
        case .home: MacHomeView()
        case .discover: MacDiscoverView()
        case .search: MacSearchView()
        case .favorites: MacFavoritesView()
        case .library(let library): libraryPage(library)
        case .playlists(let providerID): MacPlaylistsView(providerID: providerID)
        case .music(let library, let destination): MacMusicListView(library: library, destination: destination)
        }
    }

    // MARK: History

    private var history: MacHistory {
        let canBack = paths[current]?.isEmpty == false
        let canForward = forwardPaths[current]?.isEmpty == false
        shellBox.back = { goBack() }
        shellBox.forward = { goForward() }
        shellBox.openAccount = { showingAccount = true }
        shellBox.switchProfile = { choosingProfile = true }
        return MacHistory(canBack: canBack, canForward: canForward, box: shellBox)
    }

    private func push(_ route: MacRoute) {
        paths[current, default: []].append(route)
        forwardPaths[current] = nil
    }

    /// The back button and swipe pop through here; what they drop becomes Forward.
    private func setPath(_ new: [MacRoute]) {
        let old = paths[current] ?? []
        if new.count < old.count {
            forwardPaths[current, default: []].append(contentsOf: old[new.count...].reversed())
        } else if new.count > old.count {
            forwardPaths[current] = nil
        }
        paths[current] = new
    }

    private func goBack() {
        guard let last = paths[current]?.popLast() else { return }
        forwardPaths[current, default: []].append(last)
    }

    private func goForward() {
        guard let next = forwardPaths[current]?.popLast() else { return }
        paths[current, default: []].append(next)
    }

    // MARK: Window restoration

    /// Reopens the row this window had. A library row waits for the libraries to load.
    private func restoreRow() {
        guard !restoredRow else { return }
        if storedRow.hasPrefix("music:") {
            guard !musicLibraries.isEmpty else { return }
        } else if !["home", "discover", "search", "live-tv"].contains(storedRow) {
            guard !(browse.libraries + browse.photoLibraries).isEmpty, !browse.isLoadingOtherServers else { return }
        }
        restoredRow = true
        guard let row = MacSidebarItem.restore(storedRow, libraries: browse.libraries + browse.photoLibraries,
                                               musicLibraries: musicLibraries) else { return }
        switch row {
        case .discover where !plex.showsDiscover: return
        case .favorites where !(showFavorites && browse.offersFavorites): return
        case .playlists(let id) where !showPlaylists || browse.playlists[id] == nil: return
        default: selection = row
        }
    }

    // MARK: Music

    /// Music libraries Settings > Library has not hidden.
    private var musicLibraries: [MediaLibrary] { browse.shownMusic(musicStore.libraries) }

    /// Changes when a sign-in, sign-out or server switch may have changed the libraries.
    private var musicKey: String {
        "\(MusicProviderRegistry.shared.generation)|\(browse.sessionGeneration)|\(browse.hasServers)"
    }

    private func loadMusicLibraries() async {
        guard browse.hasServers else { return musicStore.clear() }
        await musicStore.reload()
        guard !Task.isCancelled else { return }
        await MusicActions.loadPlaylists()
    }

    // MARK: Links

    /// Changes when a link arrives or something it waits on (profile, servers) does.
    private var linkDeliveryKey: String {
        "\(pendingLink?.url?.absoluteString ?? "")|\(profiles.needsProfileSelection)|\(browse.hasServers)|\(browse.sessionGeneration)"
    }

    /// Opens or plays a held link once a profile is entered and a server is there to ask.
    private func deliverLink() async {
        guard let link = pendingLink, !profiles.needsProfileSelection else { return }
        guard !browse.allProviders.isEmpty else {
            // Signed out there is nothing to wait for: holding it would fire at the next sign-in.
            if !plex.isConfigured { pendingLink = nil }
            return
        }
        if let title = link.title {
            return await deliverTitleLink(link, title: title)
        }
        var item = await RivuletLinkResolver.item(for: link, in: browse)
        if item == nil {
            // A saved server address that stopped answering (cold launch): reconnect, retry once.
            await plex.verifyConnection()
            item = await RivuletLinkResolver.item(for: link, in: browse)
        }
        // The key changed while fetching (profile prompt, switch): the new task fetches again.
        guard !Task.isCancelled else { return }
        pendingLink = nil
        guard let item else {
            DiagLog.error(.deepLink, "Could not resolve \(link.ratingKey)")
            return
        }
        open(item, for: link)
    }

    /// A title link opens only when exactly one server has the title, or the one its `server=` names.
    private func deliverTitleLink(_ link: RivuletLink, title: RivuletLink.Title) async {
        var outcome = await RivuletLinkResolver.outcome(for: title, server: link.server, in: browse)
        if outcome == .notFound {
            // A saved server address that stopped answering (cold launch): reconnect, retry once.
            await plex.verifyConnection()
            outcome = await RivuletLinkResolver.outcome(for: title, server: link.server, in: browse)
        }
        guard !Task.isCancelled else { return }
        pendingLink = nil
        switch outcome {
        case .found(let item):
            open(item, for: link)
        case .notFound:
            DiagLog.notice(.deepLink, "Title link found nothing")
            linkAlert = MacLinkAlert(title: String(localized: "Not in Your Libraries"),
                                     message: String(localized: "None of your servers has this title."))
        case .ambiguous(let name, let servers):
            DiagLog.notice(.deepLink, "Title link on \(servers.count) servers")
            let choices = servers.map { "\($0.name): server=\($0.id)" }.joined(separator: "\n")
            linkAlert = MacLinkAlert(
                title: String(localized: "On More Than One Server"),
                message: String(localized: "“\(name)” is on more than one server. Add one of these to the link:")
                    + "\n\n" + choices)
        case .unknownServer(let id):
            DiagLog.notice(.deepLink, "Title link names a server not signed in")
            linkAlert = MacLinkAlert(title: String(localized: "Server Not Found"),
                                     message: String(localized: "No signed-in server has the id \(id)."))
        }
    }

    private func open(_ item: MediaItem, for link: RivuletLink) {
        switch link.action {
        case .play: playback.play(item, startOffset: link.startOffset)
        case .detail:
            playback.close()
            push(.detail(item))
        }
    }

    /// Once per build, at launch and only when signed in, so it never stacks on the sign-in sheet.
    /// It waits for the launch splash to leave.
    private func showWhatsNewIfUpdated() {
        let current = MacChangelog.currentVersion
        guard splashGone, plex.isConfigured, current != lastSeenBuild else { return }
        whatsNewVersions = WhatsNewRange.versions(MacChangelog.entries.map(\.version), current: current, lastSeen: lastSeenBuild)
        lastSeenBuild = current
        showingWhatsNew = !whatsNewVersions.isEmpty
    }
}

/// What the window says about a title link that opened nothing.
struct MacLinkAlert: Equatable {
    let title: String
    let message: String
}
