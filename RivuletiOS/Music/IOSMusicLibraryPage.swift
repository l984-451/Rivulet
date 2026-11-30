// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// Every signed-in server's music libraries, for the Library list. Music has no tab of its own.
@MainActor
final class IOSMusicLibraries: ObservableObject {
    static let shared = IOSMusicLibraries()
    @Published private(set) var libraries: [MediaLibrary] = []

    /// Asks the servers again; a server that does not answer is left out until the registry's next generation.
    func reload() async {
        let found = await MusicProviderRegistry.shared.allMusicLibraries()
        if !Task.isCancelled, found != libraries { libraries = found }
    }

    func clear() { libraries = [] }
}

/// Apple Music's Library page: a Recently Added shelf over Playlists, Artists, Albums, Songs and Genres.
struct IOSMusicLibraryPage: View {
    let library: MediaLibrary
    /// Only a tab root shows the avatar; a page pushed from the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    @StateObject private var recent: MusicListingModel

    init(library: MediaLibrary, showsAccount: Bool = false) {
        self.library = library
        self.showsAccount = showsAccount
        _recent = StateObject(wrappedValue: MusicListingModel(
            listing: MusicLibraryListing(libraryKey: library.id, libraryTitle: library.title, providerID: library.providerID),
            destination: .recentlyAdded))
    }

    var body: some View {
        List {
            if !recent.entries.isEmpty {
                Section {
                    shelf
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } header: {
                    NavigationLink(value: IOSMusicRoute.destination(library, .recentlyAdded)) {
                        HStack(spacing: 4) {
                            Text("Recently Added").font(.title3.weight(.bold))
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                    }
                    .textCase(nil)
                }
            }
            Section {
                ForEach(MusicLibraryDestination.categories.filter { $0 != .recentlyAdded }, id: \.self) { destination in
                    NavigationLink(value: IOSMusicRoute.destination(library, destination)) {
                        Label(destination.title, systemImage: destination.symbol ?? "music.note")
                    }
                }
                NavigationLink(value: IOSMusicRoute.genres(library)) {
                    Label("Genres", systemImage: "guitars")
                }
            }
        }
        .overlay {
            if recent.entries.isEmpty {
                IOSMusicStatus(isLoading: recent.isLoading, failed: recent.failed, isEmpty: false) { recent.refresh() }
            }
        }
        .navigationTitle(browse.labels.title(library.title, providerID: library.providerID))
        .toolbar { if showsAccount { IOSAccountToolbarItem() } }
        .refreshable { recent.refresh() }
        .onChange(of: MusicProviderRegistry.shared.generation) { recent.refresh() }
    }

    private var shelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(recent.entries.prefix(24), id: \.ref) { entry in
                    if case .album(let album) = entry {
                        NavigationLink(value: IOSMusicRoute.album(album)) {
                            IOSMusicTile(url: album.artwork.poster, title: album.title, subtitle: album.artistName)
                                .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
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
    /// The mini player above the tab bar, only while a song is loaded. `isEnabled` needs iOS 26.1; 26.0 has none.
    @ViewBuilder
    func musicMiniPlayer(isEnabled: Bool, open: @escaping () -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled) { IOSMiniPlayer(open: open) }
        } else {
            self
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
    @ObservedObject private var session = IOSMusicSession.shared
    @ObservedObject private var now = IOSMusicNowState.shared
    @State private var playlistName = ""

    func body(content: Content) -> some View {
        content
            // Lyrics are fetched only while Now Playing is up.
            .onChange(of: showingNowPlaying) { _, shown in MusicQueue.shared.showNowPlaying = shown }
            .onChange(of: now.track == nil) { _, none in if none { showingNowPlaying = false } }
            // A film starting needs the screen: the sheet would block its cover.
            .onReceive(NotificationCenter.default.publisher(for: .plexPlaybackStarted)) { _ in showingNowPlaying = false }
            .alert("Couldn't Play", isPresented: Binding(get: { session.failure != nil }, set: { if !$0 { session.failure = nil } }),
                   actions: { Button("OK") {} }, message: { Text(session.failure ?? "") })
            .alert("New Playlist", isPresented: Binding(get: { session.newPlaylist != nil }, set: { if !$0 { session.newPlaylist = nil } })) {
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
            .task(id: "\(MusicProviderRegistry.shared.generation)|\(browse.sessionGeneration)|\(browse.hasServers)") {
                if browse.hasServers {
                    await IOSMusicLibraries.shared.reload()
                    await MusicActions.loadPlaylists()
                } else {
                    IOSMusicLibraries.shared.clear()
                }
            }
    }
}
