// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// What a Music page's Play, Shuffle, queue and playlist controls do, on every app. The menus
/// and buttons that call it are each app's own.
@MainActor
enum MusicActions {
    typealias TrackSource = @MainActor () async throws -> [MusicTrack]

    /// Shows a failed request; each app sets it at launch (`MusicHost` installs it).
    static var onFailure: (Error) -> Void = { _ in }

    private static var registry: MusicProviderRegistry { .shared }

    /// What the user reads when a Music request did not come back.
    static func failureMessage(_ error: Error) -> String {
        switch error as? MediaProviderError {
        case .unreachable: String(localized: "Couldn't reach the server.")
        case .unauthorized: String(localized: "The server didn't accept your sign-in.")
        case .notFound: String(localized: "The server no longer has this item.")
        default: String(localized: "The server didn't answer as expected.")
        }
    }

    // MARK: - Play

    /// The Play or Shuffle still fetching its tracks. A newer one replaces it and a
    /// closing page cancels it, so Now Playing never opens over where the user went next.
    private static var pendingPlay: Task<Void, Never>?

    /// Every Play and Shuffle on a Music page, button or menu row. `tracks` is fetched first, so a
    /// slow server never blocks the tap.
    static func play(_ tracks: @escaping TrackSource, shuffled: Bool = false, startingAt index: Int = 0) {
        pendingPlay?.cancel()
        pendingPlay = run(tracks) { tracks in
            if shuffled {
                MusicQueue.shared.playShuffled(tracks: tracks)
            } else {
                MusicQueue.shared.playAlbum(tracks: tracks, startingAt: index)
            }
        }
    }

    static func cancelPendingPlay() { pendingPlay?.cancel() }

    /// An album's or artist's tracks from the server; when it can't answer, the ones downloaded.
    static func tracks(under ref: MediaItemRef, artist: Bool = false) async throws -> [MusicTrack] {
        var failure: Error?
        do {
            if let provider = registry.provider(for: ref) {
                let found = artist ? try await provider.allTracks(for: ref) : try await provider.tracks(for: ref)
                if !found.isEmpty { return found }
            }
        } catch {
            failure = error
        }
        let saved = MusicHost.downloadedMusic().tracks.filter { (artist ? $0.artistRef : $0.albumRef) == ref }
        if saved.isEmpty, let failure { throw failure }
        return saved.sorted {
            ($0.albumTitle ?? "", $0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.albumTitle ?? "", $1.discNumber ?? 1, $1.trackNumber ?? 0)
        }
    }

    /// Play, Shuffle and a row tap on a page of `loaded` tracks (an album, or a playlist with every page in).
    static func play(tracks loaded: [MusicTrack], shuffled: Bool = false, startingAt index: Int = 0) {
        play({ loaded }, shuffled: shuffled, startingAt: index)
    }

    /// The same for a playlist page. While pages are still to come it plays from the server's list,
    /// not from the rows scrolled into view. `total` is the server's count once a page has arrived.
    static func play(playlist: MusicPlaylist, loaded: [MusicTrack], total: Int?, hasMorePages: Bool,
                     shuffled: Bool = false, startingAt index: Int = 0) {
        guard hasMorePages else { return play(tracks: loaded, shuffled: shuffled, startingAt: index) }
        // Longer than a queue holds: Shuffle draws a random window, a row tap one that starts at the row.
        let count = total ?? playlist.trackCount
        let offset = shuffled ? shuffleOffset(count: count) : (count > playlistCap ? index : 0)
        play({ try await playlistTracks(playlist, from: offset) }, shuffled: shuffled, startingAt: index - offset)
    }

    // MARK: - Queue

    /// With nothing playing there is no queue to add to, so both start the tracks.
    static func playNext(_ tracks: @escaping TrackSource) {
        let queue = MusicQueue.shared
        run(tracks) { queue.isActive ? queue.addNext(tracks: $0) : queue.playAlbum(tracks: $0) }
    }

    static func playAfter(_ tracks: @escaping TrackSource) {
        let queue = MusicQueue.shared
        run(tracks) { queue.isActive ? queue.addToEnd(tracks: $0) : queue.playAlbum(tracks: $0) }
    }

    // MARK: - Playlists

    /// A new playlist on the tracks' own server, seeded with them.
    static func createPlaylist(named name: String, seededWith tracks: @escaping TrackSource, on providerID: String) {
        run(tracks) { tracks in
            Task {
                do {
                    guard let created = try await registry.provider(for: providerID)?
                        .createPlaylist(title: name, seededWith: tracks.map(\.ref)) else { return }
                    if loaded?.generation == registry.generation { loaded?.playlists.append(created) }
                } catch {
                    onFailure(error)
                }
            }
        }
    }

    static func add(_ tracks: @escaping TrackSource, to playlist: MusicPlaylist) {
        run(tracks) { tracks in
            Task {
                do {
                    try await registry.provider(for: playlist.ref)?.addToPlaylist(playlist.ref, tracks: tracks.map(\.ref))
                } catch {
                    onFailure(error)
                }
            }
        }
    }

    private static var loaded: (generation: Int, playlists: [MusicPlaylist], complete: Bool)?

    /// Regular playlists for an "Add to Playlist" list. Smart ones reject tracks.
    /// Empty again after a sign-out or a server or profile switch: they belong to the account.
    static var playlists: [MusicPlaylist] {
        loaded?.generation == registry.generation ? loaded?.playlists ?? [] : []
    }

    /// Fills `playlists` once per account; callers rebuild their menu when it returns.
    static func loadPlaylists() async {
        let generation = registry.generation
        guard loaded?.generation != generation || loaded?.complete == false else { return }
        var found: [MusicPlaylist] = []
        var complete = true
        // Signed-in servers only: an entry kept for an old address would fail the lot or list twice.
        for provider in registry.signedInProviders {
            do {
                for library in try await provider.musicLibraries() {
                    // The same playlist can come back for more than one library.
                    for playlist in try await provider.playlists(in: library, sort: .title)
                    where !playlist.isSmart && !found.contains(playlist) {
                        found.append(playlist)
                    }
                }
            } catch {
                // A failed server is not "no playlists": the next page asks again.
                complete = false
            }
        }
        guard !Task.isCancelled else { return }
        loaded = (generation, found, complete)
    }

    // ponytail: a queue takes at most 2000 playlist tracks (four requests), so a longer
    // playlist plays a window of itself. Page the queue itself if that ever matters.
    static let playlistCap = 2000

    /// A playlist's tracks for Play, Shuffle and the queue rows, from `offset` on.
    static func playlistTracks(_ playlist: MusicPlaylist, from offset: Int = 0) async throws -> [MusicTrack] {
        guard let provider = registry.provider(for: playlist.ref) else { return [] }
        var tracks: [MusicTrack] = []
        var page: Page? = Page(offset: offset, limit: 500)
        while let next = page, tracks.count < playlistCap {
            let result = try await provider.tracks(inPlaylist: playlist.ref, page: next)
            tracks += result.items
            page = result.nextPage
        }
        return tracks
    }

    /// Where a shuffle starts reading a playlist longer than the cap: anywhere, not always the top.
    static func shuffleOffset(count: Int) -> Int {
        Int.random(in: 0...max(0, count - playlistCap))
    }

    // MARK: - Private

    @discardableResult
    private static func run(_ tracks: @escaping TrackSource,
                            _ then: @escaping @MainActor ([MusicTrack]) -> Void) -> Task<Void, Never> {
        Task {
            do {
                let tracks = try await tracks()
                guard !Task.isCancelled, !tracks.isEmpty else { return }
                then(tracks)
            } catch {
                if !Task.isCancelled { onFailure(error) }
            }
        }
    }
}
