// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

final class DownloadMusicTests: XCTestCase {
    private func ref(_ id: String) -> MediaItemRef { MediaItemRef(providerID: "plex:srv", itemID: id) }

    private func track(_ id: String, title: String, album: String? = "A1", artist: String? = "R1", number: Int = 1,
                       artwork: URL? = URL(string: "https://x/y?X-Plex-Token=secret")) -> MusicTrack {
        MusicTrack(
            ref: ref(id), title: title, albumRef: album.map(ref), albumTitle: album.map { "Album \($0)" },
            artistRef: artist.map(ref), artistName: artist.map { "Artist \($0)" }, trackNumber: number, discNumber: 1,
            duration: 100, audioCodec: "flac", bitrate: nil, sampleRate: nil,
            artwork: MediaArtwork(poster: artwork, backdrop: nil, thumbnail: nil, logo: nil), userState: .empty)
    }

    private func musicRecord(_ track: MusicTrack) -> DownloadRecord {
        DownloadRecord(
            providerID: "plex:srv", itemID: track.ref.itemID, quality: "original", state: .completed,
            item: DownloadCenter.musicItem(track, providerID: "plex:srv"),
            metadata: PlexMetadata(ratingKey: track.ref.itemID, type: "track", title: track.title),
            track: track.storedForDownload)
    }

    func test_make_groupsAlbumsAndArtistsAndSortsByTitle() {
        let tracks = [
            track("1", title: "Zed", album: "A2", artist: "R1", number: 2),
            track("2", title: "Alpha", album: "A1", artist: "R1", number: 1),
            track("3", title: "Mid", album: "A1", artist: "R2", number: 2),
            track("4", title: "Loose", album: nil, artist: nil),
        ]
        let music = DownloadedMusic.make(tracks: tracks, playlists: [])
        XCTAssertEqual(music.tracks.map(\.title), ["Alpha", "Loose", "Mid", "Zed"])
        XCTAssertEqual(music.albums.map(\.title), ["Album A1", "Album A2"])
        XCTAssertEqual(music.albums.first?.trackCount, 2)
        XCTAssertEqual(music.artists.map(\.name), ["Artist R1", "Artist R2"])
        XCTAssertEqual(DownloadedMusic.make(tracks: [], playlists: []), .empty)
    }

    func test_manifestRoundTrip_keepsTrack() throws {
        let stored = musicRecord(track("1", title: "Alpha"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("music-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try DownloadManifest(records: [stored]).save(to: url)
        let loaded = DownloadManifest.load(from: url).records
        XCTAssertEqual(loaded, [stored])
        XCTAssertEqual(loaded.first?.track?.title, "Alpha")
        XCTAssertTrue(loaded.first?.isMusic ?? false)
    }

    func test_legacyRecordWithoutTrackDecodes() throws {
        var object = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(musicRecord(track("1", title: "Alpha")))) as! [String: Any]
        object["track"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(DownloadRecord.self, from: data)
        XCTAssertNil(decoded.track)
        XCTAssertFalse(decoded.isMusic)
    }

    func test_storedRecordCarriesNoToken() throws {
        let data = try JSONEncoder().encode(musicRecord(track("1", title: "Alpha")))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("X-Plex-Token"))
        XCTAssertFalse(text.contains("secret"))
    }
}
