// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// Library shortcuts stay available while the recent albums load.
struct IOSMusicLibraryPage: View {
    let library: MediaLibrary
    /// Only a tab root shows the avatar; a page pushed from the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    @StateObject private var recent: MusicListingModel
    @State private var editing = false
    @AppStorage("iosMusicShortcuts") private var shortcuts = MusicShortcut.allCases.map(\.rawValue).joined(separator: ",")

    private var visible: [MusicShortcut] {
        shortcuts.split(separator: ",").compactMap { MusicShortcut(rawValue: String($0)) }
    }

    init(library: MediaLibrary, showsAccount: Bool = false) {
        self.library = library
        self.showsAccount = showsAccount
        _recent = StateObject(wrappedValue: MusicListingModel(
            listing: MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID),
            destination: .recentlyAdded))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible, id: \.self) { item in
                    shortcut(item.title, symbol: item.symbol, route: item.route(in: library))
                }

                NavigationLink(value: IOSMusicRoute.destination(library, .recentlyAdded)) {
                    HStack(spacing: 6) {
                        Text("Recently Added").font(.title2.bold())
                        Image(systemName: "chevron.right").font(.body.bold()).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 26)
                .padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)

                if recent.entries.isEmpty {
                    IOSMusicStatus(isLoading: recent.isLoading, failed: recent.failed, isEmpty: true) { recent.refresh() }
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    LazyVGrid(columns: IOSMusicTile.columns, spacing: 18) {
                        ForEach(recent.entries.prefix(24), id: \.ref) { entry in
                            if case .album(let album) = entry {
                                IOSAlbumLink(album: album, subtitle: album.artistName)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .navigationBarTitleDisplayMode(.large)
        .navigationTitle(browse.labels.title(library.title, providerID: library.providerID))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }
            }
            if showsAccount { IOSAccountToolbarItem() }
        }
        .sheet(isPresented: $editing) {
            MusicShortcutEditor(visible: visible) { shortcuts = $0.map(\.rawValue).joined(separator: ",") }
        }
        .refreshable { recent.refresh() }
        .onChange(of: MusicProviderRegistry.shared.generation) { recent.refresh() }
    }

    private func shortcut(_ title: String, symbol: String, route: IOSMusicRoute) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.pink).frame(width: 30)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .font(.title3)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Color.secondary.opacity(0.25).frame(height: 0.5).padding(.leading, 42) }
        }
        .buttonStyle(.plain)
    }
}

/// Stable keys keep the user's choice independent of the current language and server.
private enum MusicShortcut: String, CaseIterable {
    case playlists, artists, albums, songs, genres

    var destination: MusicLibraryDestination? {
        switch self {
        case .playlists: .playlists
        case .artists: .artists
        case .albums: .albums
        case .songs: .songs
        case .genres: nil
        }
    }

    var title: String { destination?.title ?? String(localized: "Genres") }
    var symbol: String { destination?.symbol ?? "guitars" }

    func route(in library: MediaLibrary) -> IOSMusicRoute {
        destination.map { .destination(library, $0) } ?? .genres(library)
    }
}

private struct MusicShortcutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var order: [MusicShortcut]
    @State private var selected: Set<MusicShortcut>
    let save: ([MusicShortcut]) -> Void

    init(visible: [MusicShortcut], save: @escaping ([MusicShortcut]) -> Void) {
        _order = State(initialValue: visible + MusicShortcut.allCases.filter { !visible.contains($0) })
        _selected = State(initialValue: Set(visible))
        self.save = save
    }

    var body: some View {
        NavigationStack {
            List(selection: $selected) {
                ForEach(order, id: \.self) { item in
                    Label(item.title, systemImage: item.symbol)
                }
                .onMove { order.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save(order.filter(selected.contains))
                        dismiss()
                    }
                }
            }
        }
        .tint(.pink)
        .presentationDetents([.medium, .large])
    }
}

/// A library's genres, each opening its albums.
struct IOSMusicGenresView: View {
    let library: MediaLibrary
    @State private var genres: [MusicGenre]?
    @State private var failed = false

    var body: some View {
        List(genres ?? [], id: \.self) { genre in
            NavigationLink(genre.title, value: IOSMusicRoute.destination(library, .genre(genre)))
        }
        .overlay { IOSMusicStatus(isLoading: genres == nil, failed: failed, isEmpty: genres?.isEmpty == true) { Task { await load() } } }
        .navigationTitle("Genres")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        failed = false
        guard let provider = MusicProviderRegistry.shared.provider(for: library.providerID),
              let found = try? await provider.genres(in: library) else {
            failed = true
            return
        }
        genres = found
    }
}

extension View {
    /// The mini player above the tab bar, only while a song is loaded. `isEnabled` needs iOS 26.1; 26.0 uses an inset to keep the same tab hierarchy.
    @ViewBuilder
    func musicMiniPlayer(isEnabled: Bool, namespace: Namespace.ID, open: @escaping () -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled) {
                IOSMiniPlayer(open: open)
                    .matchedTransitionSource(id: "nowPlaying", in: namespace)
            }
        } else {
            safeAreaInset(edge: .bottom) {
                if isEnabled {
                    IOSMiniPlayer(open: open)
                        .frame(height: 54)
                        .glassEffect()
                        .matchedTransitionSource(id: "nowPlaying", in: namespace)
                        .padding(.horizontal, 12)
                }
            }
        }
    }

    /// The root's music plumbing: the libraries the Library list shows, the Now Playing sheet's state, failures.
    func musicHost(showingNowPlaying: Binding<Bool>) -> some View {
        modifier(IOSMusicHost(showingNowPlaying: showingNowPlaying))
    }

    /// Registers the pages a music link pushes.
    func iosMusicDestinations() -> some View {
        navigationDestination(for: IOSMusicRoute.self) { route in
            switch route {
            case .destination(let library, let destination): IOSMusicListView(library: library, destination: destination)
            case .genres(let library): IOSMusicGenresView(library: library)
            case .album(let album): IOSAlbumPage(album: album)
            case .artist(let artist): IOSArtistPage(artist: artist)
            case .playlist(let playlist): IOSPlaylistPage(playlist: playlist)
            }
        }
    }
}

private struct IOSMusicHost: ViewModifier {
    @Binding var showingNowPlaying: Bool
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var now = IOSMusicNowState.shared

    func body(content: Content) -> some View {
        content
            // Lyrics are fetched only while Now Playing is up.
            .onChange(of: showingNowPlaying) { _, shown in MusicQueue.shared.showNowPlaying = shown }
            .onChange(of: now.track == nil) { _, none in if none { showingNowPlaying = false } }
            // A film starting needs the screen: the sheet would block its cover.
            .onReceive(NotificationCenter.default.publisher(for: .plexPlaybackStarted)) { _ in showingNowPlaying = false }
            .modifier(IOSMusicAlerts(enabled: !showingNowPlaying))
            .task(id: "\(MusicProviderRegistry.shared.generation)|\(browse.sessionGeneration)|\(browse.hasServers)") {
                if browse.hasServers {
                    await MusicLibraries.shared.reload()
                    await MusicActions.loadPlaylists()
                } else {
                    MusicLibraries.shared.clear()
                }
            }
    }
}

/// Present from whichever surface is frontmost, including the player sheet.
struct IOSMusicAlerts: ViewModifier {
    var enabled = true
    @ObservedObject private var session = IOSMusicSession.shared
    @State private var playlistName = ""

    func body(content: Content) -> some View {
        content
            .alert("Couldn't Play", isPresented: Binding(get: { enabled && session.failure != nil }, set: { if enabled && !$0 { session.failure = nil } }),
                   actions: { Button("OK") {} }, message: { Text(session.failure ?? "") })
            .alert("New Playlist", isPresented: Binding(get: { enabled && session.newPlaylist != nil }, set: { if enabled && !$0 { session.newPlaylist = nil } })) {
                TextField("Name", text: $playlistName)
                Button("Create") {
                    let name = playlistName.trimmingCharacters(in: .whitespaces)
                    if let request = session.newPlaylist, !name.isEmpty {
                        MusicActions.createPlaylist(named: name, seededWith: request.tracks, on: request.providerID)
                    }
                    playlistName = ""
                }
                Button("Cancel", role: .cancel) { playlistName = "" }
            }
    }
}
