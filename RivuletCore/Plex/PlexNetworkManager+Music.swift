// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlexNetworkManager+Music.swift
//  Rivulet
//
//  Music-only endpoints: the genre directory, audio playlist listing and lyrics.
//

import Foundation

// MARK: - Response shapes

/// One row of `/library/sections/{id}/genre`. `key` is the id a `genre=` filter takes.
nonisolated struct PlexGenreDirectory: Decodable, Sendable {
    let key: String
    let title: String
}

nonisolated struct PlexGenreContainer: Decodable, Sendable {
    nonisolated struct Container: Decodable, Sendable {
        let Directory: [PlexGenreDirectory]?
    }
    let MediaContainer: Container
}

/// The server's parsed form of a lyric stream. Offsets are milliseconds;
/// an untimed line has no `startOffset`.
nonisolated struct PlexLyrics: Decodable, Sendable {
    nonisolated struct Line: Decodable, Sendable {
        nonisolated struct Span: Decodable, Sendable {
            let text: String?
        }
        let startOffset: Int?
        let Span: [Span]?
    }
    let Line: [Line]?
}

nonisolated struct PlexLyricsContainer: Decodable, Sendable {
    nonisolated struct Container: Decodable, Sendable {
        let Lyrics: [PlexLyrics]?
    }
    let MediaContainer: Container
}

/// One row of a music section's `/hubs/sections/{id}`.
nonisolated struct PlexMusicHub: Decodable, Sendable {
    nonisolated struct Entry: Decodable, Sendable {
        nonisolated struct Cover: Decodable, Sendable { let thumb: String? }
        let meta: PlexMetadata
        let key: String?
        /// A mix's artists; it has no picture of its own.
        let covers: [Cover]

        private enum Keys: String, CodingKey { case key, Metadata }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            meta = try PlexMetadata(from: decoder)
            key = try container.decodeIfPresent(String.self, forKey: .key)
            covers = (try? container.decodeIfPresent([Cover].self, forKey: .Metadata)) ?? []
        }
    }
    let hubIdentifier: String?
    let title: String?
    let Metadata: [Entry]?
}

nonisolated struct PlexMusicHubContainer: Decodable, Sendable {
    nonisolated struct Container: Decodable, Sendable { let Hub: [PlexMusicHub]? }
    let MediaContainer: Container
}

nonisolated struct PlexPlayQueueContainer: Decodable, Sendable {
    nonisolated struct Container: Decodable, Sendable {
        let playQueueID: Int?
        let Metadata: [PlexMetadata]?
    }
    let MediaContainer: Container
}

// MARK: - Requests

extension PlexNetworkManager {

    /// Genre directory of a section for one item type (8 artist, 9 album, 10 track).
    /// Without `type` the server answers with artist genres only.
    func getGenres(
        serverURL: String,
        authToken: String,
        sectionId: String,
        type: Int
    ) async throws -> [PlexGenreDirectory] {
        guard let url = URL(string: "\(serverURL)/library/sections/\(sectionId)/genre?type=\(type)") else {
            throw PlexAPIError.invalidURL
        }
        let container: PlexGenreContainer = try await request(url, headers: plexHeaders(authToken: authToken))
        return container.MediaContainer.Directory ?? []
    }

    /// Audio playlists that hold tracks from one section.
    func getAudioPlaylists(
        serverURL: String,
        authToken: String,
        sectionId: String,
        sort: String
    ) async throws -> [PlexPlaylist] {
        try await getPlaylists(serverURL: serverURL, authToken: authToken, type: "audio", sectionID: sectionId, sort: sort)
    }

    /// A music section's own rows. Mixes and stations come only when asked for.
    func getMusicHubs(serverURL: String, authToken: String, sectionId: String, count: Int) async throws -> [PlexMusicHub] {
        guard let url = URL(string: "\(serverURL)/hubs/sections/\(sectionId)?count=\(count)&includeMyMixes=1&includeStations=1"
            + "&includeAnniversaryReleases=1&excludeFields=summary&excludeElements=Mood,Similar,Genre,Style,Country,Media") else {
            throw PlexAPIError.invalidURL
        }
        let container: PlexMusicHubContainer = try await request(url, headers: plexHeaders(authToken: authToken))
        return container.MediaContainer.Hub ?? []
    }

    /// Albums by plays inside `interval` (nil: ever), most first. Without `accountID` an owner's token counts every user.
    func getTopAlbums(serverURL: String, authToken: String, sectionId: String, interval: DateInterval?,
                      accountID: Int?, limit: Int) async throws -> [PlexMetadata] {
        var query = [URLQueryItem(name: "type", value: "9"),
                     URLQueryItem(name: "librarySectionID", value: sectionId),
                     URLQueryItem(name: "limit", value: String(limit))]
        if let interval {
            // "viewedAt>" plus "=" is ">=".
            query.append(URLQueryItem(name: "viewedAt>", value: String(Int(interval.start.timeIntervalSince1970))))
            query.append(URLQueryItem(name: "viewedAt<", value: String(Int(interval.end.timeIntervalSince1970))))
        }
        if let accountID { query.append(URLQueryItem(name: "accountID", value: String(accountID))) }
        guard var components = URLComponents(string: "\(serverURL)/library/all/top") else { throw PlexAPIError.invalidURL }
        components.queryItems = query
        guard let url = components.url else { throw PlexAPIError.invalidURL }
        let container: PlexMediaContainerWrapper = try await request(url, headers: plexHeaders(authToken: authToken))
        return container.MediaContainer.Metadata ?? []
    }

    /// One page of a mix's songs. `path` is the filter query the hub gave; type 10 turns its artists into songs.
    func getMixTracks(serverURL: String, authToken: String, path: String, start: Int, size: Int)
        async throws -> (items: [PlexMetadata], totalSize: Int?) {
        guard let url = URL(string: "\(serverURL)\(path)\(path.contains("?") ? "&" : "?")type=10"
            + "&X-Plex-Container-Start=\(start)&X-Plex-Container-Size=\(size)") else { throw PlexAPIError.invalidURL }
        let container: PlexMediaContainerWrapper = try await request(url, headers: plexHeaders(authToken: authToken))
        return (container.MediaContainer.Metadata ?? [], container.MediaContainer.totalSize)
    }

    /// The songs a station starts with. Creating the queue answers only 21 of them, whatever window it is
    /// asked for; reading it back gives the rest. No watch state changes, so recent reads stay.
    func getStationTracks(serverURL: String, authToken: String, machineIdentifier: String, path: String) async throws -> [PlexMetadata] {
        guard var components = URLComponents(string: "\(serverURL)/playQueues") else { throw PlexAPIError.invalidURL }
        components.queryItems = [
            URLQueryItem(name: "type", value: "audio"),
            URLQueryItem(name: "uri", value: "server://\(machineIdentifier)/com.plexapp.plugins.library\(path)")]
        guard let url = components.url else { throw PlexAPIError.invalidURL }
        let headers = plexHeaders(authToken: authToken)
        let created: PlexPlayQueueContainer = try await request(url, method: "POST", headers: headers)
        let first = created.MediaContainer.Metadata ?? []
        guard let id = created.MediaContainer.playQueueID,
              let window = URL(string: "\(serverURL)/playQueues/\(id)?window=200"),
              let whole: PlexPlayQueueContainer = try? await request(window, headers: headers),
              let tracks = whole.MediaContainer.Metadata, tracks.count > first.count else { return first }
        return tracks
    }

    /// A lyric stream as parsed lines, or nil when the server has no content for it.
    func getLyrics(serverURL: String, authToken: String, streamKey: String) async throws -> PlexLyrics? {
        guard let url = URL(string: "\(serverURL)\(streamKey)") else { throw PlexAPIError.invalidURL }
        var headers = plexHeaders(authToken: authToken)
        // Without it the server sends the raw file, and LyricFind streams send nothing.
        headers["Accept"] = "application/json"
        // requestData, not request: most LyricFind streams 404 and that is not worth a log line each.
        let data = try await requestData(url, headers: headers)
        return try Self.decodeRepairingUTF8(PlexLyricsContainer.self, from: data).MediaContainer.Lyrics?.first
    }
}
