// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

nonisolated enum MusicDownloadState: Equatable, Sendable {
    case none
    case downloading(fraction: Double)
    case downloaded
    case failed
}

/// What is saved for offline listening, grouped the way the Music pages list it.
struct DownloadedMusic: Sendable, Equatable {
    var tracks: [MusicTrack]
    var albums: [MusicAlbum]
    var artists: [MusicArtist]
    var playlists: [MusicPlaylist]

    static let empty = DownloadedMusic(tracks: [], albums: [], artists: [], playlists: [])

    /// Albums and artists come from the tracks' own refs; a track with none is only in `tracks`.
    static func make(tracks: [MusicTrack], playlists: [MusicPlaylist]) -> DownloadedMusic {
        func sorted<T>(_ items: [T], by key: (T) -> String) -> [T] {
            items.sorted { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
        }
        let byDisc = tracks.sorted {
            ($0.discNumber ?? 0, $0.trackNumber ?? 0) < ($1.discNumber ?? 0, $1.trackNumber ?? 0)
        }
        let albums = Dictionary(grouping: byDisc.filter { $0.albumRef != nil }, by: { $0.albumRef! }).map { ref, group in
            let first = group[0]
            return MusicAlbum(
                ref: ref, title: first.albumTitle ?? "", sortTitle: nil, artistRef: first.artistRef,
                artistName: first.artistName, year: nil, artwork: first.artwork, trackCount: group.count,
                totalDuration: group.reduce(0) { $0 + $1.duration }, genres: [], userState: .empty)
        }
        let artists = Dictionary(grouping: byDisc.filter { $0.artistRef != nil }, by: { $0.artistRef! }).map { ref, group in
            MusicArtist(ref: ref, name: group[0].artistName ?? "", sortName: nil, artwork: group[0].artwork,
                        genres: [], yearRange: nil, userState: .empty)
        }
        return DownloadedMusic(
            tracks: sorted(tracks, by: \.title), albums: sorted(albums, by: \.title),
            artists: sorted(artists, by: \.name), playlists: sorted(playlists, by: \.title))
    }
}

/// A playlist downloaded as a whole: its tracks in order. Kept beside the manifest.
nonisolated struct RememberedPlaylist: Codable, Sendable, Equatable {
    var ref: MediaItemRef
    var title: String
    var profileID: String?
    var trackRefs: [MediaItemRef]
}

extension DownloadCenter {
    /// Queues every track not already downloaded; failed ones retry. A playlist is remembered for Downloaded > Playlists.
    func downloadMusic(_ tracks: [MusicTrack], playlist: MusicPlaylist? = nil) {
        guard manifestReadable else { return }
        for track in tracks {
            guard IOSDownloadGate.canDownload(track.ref),
                  let key = DownloadIdentity.providerID(for: track.ref, selectedPlexMachineID: currentServerID) else { continue }
            let isPlex = key.hasPrefix("plex:")
            let provider = registry.provider(for: track.ref.providerID)
            if isPlex {
                let machineID = DownloadIdentity.plexMachineID(of: key)
                guard (machineID.flatMap { $0 == currentServerID ? nil : otherServerConfig($0) } ?? config()) != nil else { continue }
            } else if provider == nil {
                continue
            }
            if let existing = musicRecord(for: track.ref) {
                if case .failed = existing.state { retry(recordID: existing.id) }
                continue
            }
            records.append(DownloadRecord(
                providerID: key, profileID: currentProfileID, accountID: isPlex ? nil : provider?.accountID,
                itemID: track.ref.itemID, quality: StreamingQuality.original.rawValue, state: .waitingForServer,
                item: Self.musicItem(track, providerID: key), metadata: PlexMetadata(ratingKey: track.ref.itemID, type: "track", title: track.title),
                track: track.storedForDownload))
        }
        if let playlist {
            let entry = RememberedPlaylist(ref: playlist.ref, title: playlist.title, profileID: currentProfileID, trackRefs: tracks.map(\.ref))
            musicPlaylists.removeAll { $0.ref == playlist.ref && $0.profileID == entry.profileID }
            musicPlaylists.append(entry)
            savePlaylists()
        }
        save()
        ensureTicking()
    }

    /// Removes these tracks' downloads, and the playlist entry when given.
    func removeMusicDownloads(_ refs: [MediaItemRef], playlist: MediaItemRef? = nil) {
        for ref in refs {
            if let record = musicRecord(for: ref) { delete(recordID: record.id) }
        }
        if let playlist {
            musicPlaylists.removeAll { $0.ref == playlist && ($0.profileID == nil || $0.profileID == currentProfileID) }
            savePlaylists()
        }
    }

    func musicRecord(for ref: MediaItemRef) -> DownloadRecord? {
        musicRecord(for: ref, in: visibleMusicRecords)
    }

    private func musicRecord(for ref: MediaItemRef, in music: [DownloadRecord]) -> DownloadRecord? {
        if let exact = music.first(where: { $0.track?.ref == ref }) { return exact }
        guard let key = DownloadIdentity.providerID(for: ref, selectedPlexMachineID: currentServerID) else { return nil }
        return music.first { $0.itemID == ref.itemID && DownloadIdentity.matches($0.providerID, key) }
    }

    /// A completed track's file.
    func localMusicFile(for ref: MediaItemRef) -> URL? {
        guard let record = musicRecord(for: ref), record.state == .completed, let name = record.fileName else { return nil }
        let url = Self.directory.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Combined state for an album's or playlist's tracks: downloaded only when all are complete; failed when any failed and none is running.
    func musicDownloadState(for refs: [MediaItemRef]) -> MusicDownloadState {
        guard !refs.isEmpty else { return .none }
        let music = visibleMusicRecords
        let found = refs.map { musicRecord(for: $0, in: music) }
        if found.allSatisfy({ $0?.state == .completed }) { return .downloaded }
        let running = found.compactMap { $0 }.filter { !$0.state.isFailedOrDone }
        if !running.isEmpty {
            let done = found.reduce(0.0) { sum, record in
                guard let record else { return sum }
                return sum + (record.state == .completed ? 1 : record.state.isFailedOrDone ? 0 : record.progress ?? 0)
            }
            return .downloading(fraction: done / Double(refs.count))
        }
        return found.contains { if case .failed? = $0?.state { true } else { false } } ? .failed : .none
    }

    var downloadedMusic: DownloadedMusic {
        let tracks: [MusicTrack] = visibleMusicRecords.compactMap { record in
            guard record.state == .completed, var track = record.track else { return nil }
            track.artwork = MediaArtwork(
                poster: record.posterFileName.map { Self.directory.appending(path: $0) },
                backdrop: nil, thumbnail: nil, logo: nil)
            return track
        }
        let byRef = Dictionary(tracks.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        let playlists = musicPlaylists.compactMap { entry -> MusicPlaylist? in
            guard entry.profileID == nil || entry.profileID == currentProfileID else { return nil }
            let have = entry.trackRefs.compactMap { byRef[$0] }
            guard !have.isEmpty else { return nil }
            return MusicPlaylist(ref: entry.ref, title: entry.title, artworkURL: have.first?.artwork.poster,
                                 trackCount: have.count, duration: have.reduce(0) { $0 + $1.duration }, isSmart: false)
        }
        return DownloadedMusic.make(tracks: tracks, playlists: playlists)
    }

    /// A downloaded playlist's tracks in its order, offline.
    func downloadedTracks(inPlaylist ref: MediaItemRef) -> [MusicTrack] {
        guard let entry = musicPlaylists.first(where: { $0.ref == ref && ($0.profileID == nil || $0.profileID == currentProfileID) })
        else { return [] }
        let byRef = Dictionary(downloadedMusic.tracks.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        return entry.trackRefs.compactMap { byRef[$0] }
    }

    // MARK: - Work loop

    /// Plex: the track's file is its first part, always Original. Saves the album cover on first contact.
    func advancePlexMusic(_ id: String, serverURL: String, token: String) async throws {
        guard let record = record(id) else { return }
        let meta = try await network.getMetadata(serverURL: serverURL, authToken: token, ratingKey: record.itemID)
        guard let media = meta.Media?.first, let part = media.Part?.first, let key = part.key,
              let request = network.partDownloadRequest(serverURL: serverURL, authToken: token, partKey: key)
        else { return fail(id, DownloadRules.noFileReason) }
        guard self.record(id) != nil else { return }
        if record.posterFileName == nil, let path = meta.parentThumb ?? meta.thumb,
           let url = network.buildThumbnailURL(serverURL: serverURL, authToken: token, thumbPath: path, width: 600, height: 600),
           let data = await fetch(url, token: token), self.record(id) != nil {
            try? data.write(to: Self.directory.appending(path: "\(id).poster.jpg"), options: .atomic)
            update(id) { $0.posterFileName = "\(id).poster.jpg" }
        }
        update(id) {
            $0.sourceID = String(media.id)
            $0.partID = part.id
        }
        try await startTransfer(id, request: request, fallbackSize: part.size.map(Int64.init))
    }

    /// Jellyfin and Emby: the item's own file, so only the policy and the cover need planning.
    func planProviderMusic(_ id: String, provider: any MediaProvider) async throws {
        guard let record = record(id) else { return }
        guard try await provider.canDownloadMedia() else { return fail(id, DownloadRules.notAllowedReason) }
        var poster: String?
        if let art = record.item.artwork.poster, let data = await fetchPlain(provider.imageURL(art, width: 600, height: 600)) {
            poster = "\(id).poster.jpg"
            try? data.write(to: Self.directory.appending(path: "\(id).poster.jpg"), options: .atomic)
        }
        guard self.record(id) != nil else { return removeFiles(id) }
        update(id) {
            $0.sourceID = record.itemID
            $0.posterFileName = poster
        }
    }

    // MARK: - Helpers

    /// The list item a music record carries: the title, and the cover URL for a server that keeps its
    /// key out of the URL (Plex's is fetched from the track's metadata instead).
    nonisolated static func musicItem(_ track: MusicTrack, providerID: String) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: providerID, itemID: track.ref.itemID), kind: .unknown, title: track.title,
            sortTitle: nil, overview: nil, year: nil, runtime: track.duration, isMusic: true, parentRef: nil,
            grandparentRef: nil, episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: track.artwork, parentArtwork: nil, grandparentArtwork: nil
        ).storedForDownload(providerID: providerID)
    }

    private func savePlaylists() {
        try? DownloadsJSONFile.save(musicPlaylists, to: Self.playlistsURL)
    }
}

extension MusicTrack {
    /// The copy a download stores: no artwork, since a Plex URL can carry the token. The saved cover replaces it.
    nonisolated var storedForDownload: MusicTrack {
        var copy = self
        copy.artwork = MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil)
        return copy
    }
}

private extension DownloadState {
    /// Finished or failed: nothing more is coming for this track.
    nonisolated var isFailedOrDone: Bool {
        if case .failed = self { return true }
        return self == .completed
    }
}
