// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Play and Shuffle, as every music page's header shows them.
private struct MacMusicPlayButtons: View {
    let play: () -> Void
    let shuffle: () -> Void
    var disabled = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: play) { Label("Play", systemImage: "play.fill").frame(minWidth: 70) }
                .buttonStyle(.borderedProminent)
            Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle").frame(minWidth: 70) }
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .disabled(disabled)
    }
}

/// A cover beside a title block, the head of an album or playlist page.
private struct MacMusicPageHeader<Details: View>: View {
    let artwork: URL?
    let providerID: String
    let title: String
    @ViewBuilder let details: Details

    var body: some View {
        HStack(alignment: .bottom, spacing: 20) {
            MacMusicArt(url: artwork, providerID: providerID, size: 200)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.largeTitle.bold()).lineLimit(3)
                details
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
    }
}

// MARK: - Album

struct MacMusicAlbumView: View {
    let album: MusicAlbum
    @State private var tracks: [MusicTrack] = []
    @State private var detail: MusicAlbumDetail?
    @State private var loaded = false
    @State private var error: String?

    /// The loaded album where it says more than the tile this page opened from.
    private var artistName: String? { detail?.album.artistName ?? album.artistName }
    private var year: Int? { detail?.album.year ?? album.year }
    private var genre: String? { (detail?.genres ?? album.genres).first }

    var body: some View {
        Group {
            if let error, !loaded {
                MacErrorView(title: "Couldn't Load Album", message: error) { await load() }
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MacMusicTrackList(tracks: tracks, numbered: true,
                                  onPlay: { MusicActions.play(tracks: tracks, startingAt: $0) }) {
                    MacMusicPageHeader(artwork: album.artwork.poster, providerID: album.ref.providerID, title: album.title) {
                        if let artist = artistName { Text(artist).font(.title3).foregroundStyle(Color.accentColor) }
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            MacMusicPlayButtons(play: { MusicActions.play(tracks: tracks) },
                                                shuffle: { MusicActions.play(tracks: tracks, shuffled: true) },
                                                disabled: tracks.isEmpty)
                            MacMusicDownloadButton(tracks: tracks, source: { [tracks] in tracks })
                        }
                        .padding(.top, 6)
                    }
                }
            }
        }
        .navigationTitle(album.title)
        .macPageRefresh { Task { await load() } }
        .task { await load() }
    }

    private var subtitle: String {
        let duration = tracks.reduce(0) { $0 + $1.duration }
        return [genre, year.map(String.init), String(localized: "\(tracks.count) songs"),
                duration > 0 ? MacMusicFormat.length(duration) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        // Offline, the downloaded tracks still make the page.
        let saved = DownloadCenter.shared.downloadedMusic.tracks.filter { $0.albumRef == album.ref }
            .sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
        guard let provider = MusicProviderRegistry.shared.provider(for: album.ref) else {
            if saved.isEmpty { error = MusicActions.failureMessage(MediaProviderError.unreachable) } else { (tracks, loaded) = (saved, true) }
            return
        }
        do {
            let loadedDetail = try await provider.albumDetail(for: album.ref)
            detail = loadedDetail
            tracks = loadedDetail.tracks
            loaded = true
            error = nil
        } catch where isCancellationError(error) {
        } catch {
            if saved.isEmpty { self.error = MusicActions.failureMessage(error) } else { (tracks, loaded) = (saved, true) }
        }
    }
}

// MARK: - Playlist

struct MacMusicPlaylistView: View {
    let playlist: MusicPlaylist
    @State private var tracks: [MusicTrack] = []
    @State private var total: Int?
    @State private var next: Page?
    @State private var loadingMore = false
    @State private var error: String?

    var body: some View {
        Group {
            if let error, total == nil {
                MacErrorView(title: "Couldn't Load Playlist", message: error) { await loadFirst() }
            } else if total == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MacMusicTrackList(tracks: tracks, numbered: false, showsArtist: true,
                                  onPlay: { play(startingAt: $0) }, onAppear: { loadMoreIfNeeded(displaying: $0) }) {
                    MacMusicPageHeader(artwork: playlist.artworkURL, providerID: playlist.ref.providerID, title: playlist.title) {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            MacMusicPlayButtons(play: { play() }, shuffle: { play(shuffled: true) }, disabled: tracks.isEmpty)
                            MacMusicDownloadButton(tracks: tracks, playlist: playlist,
                                                   source: { [tracks, playlist, more = next != nil] in
                                                       more ? try await MusicActions.playlistTracks(playlist) : tracks
                                                   })
                        }
                        .padding(.top, 6)
                    }
                }
            }
        }
        .navigationTitle(playlist.title)
        .macPageRefresh { Task { await loadFirst() } }
        .task { await loadFirst() }
    }

    private var subtitle: String {
        [String(localized: "\(total ?? playlist.trackCount) songs"),
         playlist.duration > 0 ? MacMusicFormat.length(playlist.duration) : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func play(shuffled: Bool = false, startingAt index: Int = 0) {
        MusicActions.play(playlist: playlist, loaded: tracks, total: total, hasMorePages: next != nil,
                          shuffled: shuffled, startingAt: index)
    }

    private func loadFirst() async {
        guard let provider = MusicProviderRegistry.shared.provider(for: playlist.ref) else {
            error = MusicActions.failureMessage(MediaProviderError.unreachable)
            return
        }
        do {
            let page = try await provider.tracks(inPlaylist: playlist.ref, page: Page(offset: 0, limit: MusicLibraryListing.pageSize))
            (tracks, total, next, error) = (page.items, page.total, page.nextPage, nil)
        } catch where isCancellationError(error) {
        } catch {
            // Offline, the downloaded copy.
            let saved = DownloadCenter.shared.downloadedTracks(inPlaylist: playlist.ref)
            if saved.isEmpty {
                self.error = MusicActions.failureMessage(error)
            } else {
                (tracks, total, next, self.error) = (saved, saved.count, nil, nil)
            }
        }
    }

    private func loadMoreIfNeeded(displaying index: Int) {
        guard index >= tracks.count - 12, !loadingMore, let page = next,
              let provider = MusicProviderRegistry.shared.provider(for: playlist.ref) else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let result = try? await provider.tracks(inPlaylist: playlist.ref, page: page) else { return }
            tracks += result.items
            next = result.nextPage
        }
    }
}

// MARK: - Artist

struct MacMusicArtistView: View {
    let artist: MusicArtist
    @Environment(\.macOpen) private var open
    @State private var detail: MusicArtistDetail?
    @State private var error: String?
    @State private var bioExpanded = false

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 20, alignment: .top)]

    var body: some View {
        Group {
            if let detail {
                ScrollView { page(detail) }
            } else if let error {
                MacErrorView(title: "Couldn't Load Artist", message: error) { await load() }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(artist.name)
        .macPageRefresh { Task { await load() } }
        .task { await load() }
    }

    private func page(_ detail: MusicArtistDetail) -> some View {
        let entry = MusicLibraryEntry.artist(artist)
        return VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .bottom, spacing: 20) {
                MacMusicArt(url: artist.artwork.poster, providerID: artist.ref.providerID, size: 180, circular: true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(artist.name).font(.largeTitle.bold()).lineLimit(2)
                    if !detail.genres.isEmpty {
                        Text(detail.genres.prefix(3).joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    }
                    MacMusicPlayButtons(play: { MusicActions.play { try await entry.fetchTracks() } },
                                        shuffle: { MusicActions.play({ try await entry.fetchTracks() }, shuffled: true) },
                                        disabled: detail.albums.isEmpty)
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            if let bio = detail.bio, !bio.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(bio).lineLimit(bioExpanded ? nil : 4).textSelection(.enabled)
                    Button(bioExpanded ? "Less" : "More") { bioExpanded.toggle() }.buttonStyle(.link)
                }
                .frame(maxWidth: 760, alignment: .leading)
            }
            if !detail.albums.isEmpty {
                section("Albums") {
                    ForEach(detail.albums) { album in
                        MacMusicTile(title: album.title, caption: album.year.map(String.init), artwork: album.artwork.poster,
                                     providerID: album.ref.providerID) { open(.album(album)) }
                            .contextMenu { MacMusicPlayMenu(entry: .album(album)) }
                    }
                }
            }
            if !detail.similarArtists.isEmpty {
                section("Similar Artists") {
                    ForEach(detail.similarArtists) { similar in
                        MacMusicTile(title: similar.name, caption: nil, artwork: similar.artwork.poster,
                                     providerID: similar.ref.providerID, circular: true) { open(.artist(similar)) }
                    }
                }
            }
        }
        .padding(MacMetrics.pageMargin)
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            LazyVGrid(columns: columns, spacing: 24, content: content)
        }
    }

    private func load() async {
        guard let provider = MusicProviderRegistry.shared.provider(for: artist.ref) else {
            error = MusicActions.failureMessage(MediaProviderError.unreachable)
            return
        }
        do {
            detail = try await provider.artistDetail(for: artist.ref)
            error = nil
        } catch where isCancellationError(error) {
        } catch {
            self.error = MusicActions.failureMessage(error)
        }
    }
}
