// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class VersionRankingTests: XCTestCase {

    private func source(_ id: String, res: String? = nil, height: Int? = nil,
                        range: VideoTrack.VideoRange = .sdr, bitrate: Int? = nil,
                        name: String? = nil, is3D: Bool = false) -> MediaSource {
        let video = height.map {
            VideoTrack(id: "v\(id)", codec: "hevc", profile: nil, level: nil, width: nil, height: $0,
                       frameRate: nil, bitrate: nil, videoRange: range, isDefault: true, scanType: nil)
        }
        return MediaSource(id: id, container: "mkv", duration: 100, bitrate: bitrate, fileSize: nil,
                           fileName: name, versionName: name, videoResolution: res, is3D: is3D, videoTracks: video.map { [$0] } ?? [],
                           audioTracks: [], subtitleTracks: [], streamKind: .directPlay, streamURL: nil)
    }

    private func plexMedia(_ json: String) throws -> [PlexMedia] {
        try JSONDecoder().decode([PlexMedia].self, from: Data(json.utf8))
    }

    // Two Sweeney Todd files, listed SD first so ranking has to reorder them.
    private let sdFirst = """
    [{"id":22249,"videoResolution":"sd","height":336,"bitrate":695,
      "Part":[{"id":2,"key":"/library/parts/2/b.avi","Stream":[{"id":21,"streamType":1,"codec":"mpeg4","height":336}]}]},
     {"id":260721,"videoResolution":"1080","height":1080,"bitrate":6564,
      "Part":[{"id":1,"key":"/library/parts/1/a.mkv","Stream":[{"id":11,"streamType":1,"codec":"hevc","height":1080}]}]}]
    """

    func test_ordered_2DBeats3D_evenAtHigherBitrateOrResolution() {
        let flat = source("2d", res: "1080", height: 1080, bitrate: 34_500_000, name: "Avatar (2009)")
        let named3D = source("3d", res: "1080", height: 1080, bitrate: 37_500_000, name: "Avatar 3D (2009)")
        let flagged3D = source("uhd", res: "4k", height: 2160, bitrate: 60_000_000, is3D: true)
        XCTAssertEqual(VersionRanking.ordered([named3D, flagged3D, flat]).map(\.id), ["2d", "uhd", "3d"])
        XCTAssertEqual(VersionRanking.choose(.best, from: [named3D, flat])?.id, "2d")
        XCTAssertEqual(VersionRanking.choose(.source("3d"), from: [named3D, flat])?.id, "3d")
    }

    func test_serverRank_beatsEveryRuleOfOurs() {
        var first = source("first", height: 720, bitrate: 1), second = source("second", height: 2160, bitrate: 9)
        first.serverRank = 0
        second.serverRank = 1
        XCTAssertEqual(VersionRanking.ordered([second, first]).map(\.id), ["first", "second"])
        XCTAssertEqual(VersionRanking.choose(.best, from: [second, first])?.id, "first")
    }

    func test_is3D_name() {
        for name in ["Avatar 3D (2009)", "Movie.3D.HSBS.mkv", "Movie (SBS)", "Movie - MVC", "movie.htab.mkv"] {
            XCTAssertTrue(VersionRanking.is3D(name: name), name)
        }
        for name in ["Avatar (2009)", "Heat (Bluray)", "3Days", "Tabu", nil] {
            XCTAssertFalse(VersionRanking.is3D(name: name), name ?? "nil")
        }
    }

    func test_tier_labelBeatsHeight_andCroppedWidescreenIs1080() {
        XCTAssertEqual(VersionRanking.tier(label: "4k", height: 1600), 2160)
        XCTAssertEqual(VersionRanking.tier(label: "sd", height: nil), 480)
        XCTAssertEqual(VersionRanking.tier(label: nil, height: 800), 1080)
        XCTAssertEqual(VersionRanking.tier(label: nil, height: nil), 0)
    }

    func test_ordered_tierBeatsRange_rangeBeatsBitrate() {
        let ranked = VersionRanking.ordered([
            source("hd-sdr-fat", height: 1080, bitrate: 40_000_000),
            source("hd-dv", height: 1080, range: .dolbyVision(profile: 8), bitrate: 8_000_000),
            source("uhd-sdr", height: 2160, bitrate: 1_000_000),
        ])
        XCTAssertEqual(ranked.map(\.id), ["uhd-sdr", "hd-dv", "hd-sdr-fat"])
    }

    func test_ordered_missingBitrateCountsAsZero() {
        let ranked = VersionRanking.ordered([source("a", height: 1080), source("b", height: 1080, bitrate: 1)])
        XCTAssertEqual(ranked.map(\.id), ["b", "a"])
    }

    func test_ordered_tiesKeepServerOrder() {
        let ranked = VersionRanking.ordered([source("first"), source("second"), source("third")])
        XCTAssertEqual(ranked.map(\.id), ["first", "second", "third"])
    }

    func test_ordered_collapsesDuplicateIDs() {
        // PlexMediaMapper emits one MediaSource per Part, all with the Media id.
        let ranked = VersionRanking.ordered([source("m", height: 1080), source("m", height: 1080)])
        XCTAssertEqual(ranked.count, 1)
    }

    func test_choose_sourceAndTier_fallBackToBest() {
        let sources = [source("hd", height: 1080), source("uhd", height: 2160)]
        XCTAssertEqual(VersionRanking.choose(.best, from: sources)?.id, "uhd")
        XCTAssertEqual(VersionRanking.choose(.source("hd"), from: sources)?.id, "hd")
        XCTAssertEqual(VersionRanking.choose(.source("gone"), from: sources)?.id, "uhd")
        XCTAssertEqual(VersionRanking.choose(.matchingTier(1080), from: sources)?.id, "hd")
        XCTAssertEqual(VersionRanking.choose(.matchingTier(720), from: sources)?.id, "uhd")
        XCTAssertNil(VersionRanking.choose(.best, from: []))
    }

    func test_select_movesBestToFront_andReportsServerIndex() throws {
        let selection = VersionRanking.select(.best, in: try plexMedia(sdFirst))
        XCTAssertEqual(selection.media.map(\.id), [260721, 22249])
        XCTAssertEqual(selection.serverIndex, 1)
    }

    func test_select_source_findsTheSameVersionInAFreshServerOrder() throws {
        // A refresh hands back server order; the picked id must come out on top again.
        let selection = VersionRanking.select(.source("22249"), in: try plexMedia(sdFirst))
        XCTAssertEqual(selection.media.first?.id, 22249)
        XCTAssertEqual(selection.serverIndex, 0)
    }

    func test_select_skipsAVersionWhoseFileIsGone() throws {
        // The better file was deleted; Plex lists it until the trash is emptied (#645).
        let media = try plexMedia("""
        [{"id":1,"videoResolution":"1080","bitrate":9000,"Part":[{"id":1,"key":"/a","exists":false,"accessible":false}]},
         {"id":2,"videoResolution":"1080","bitrate":2000,"Part":[{"id":2,"key":"/b","exists":true,"accessible":true}]}]
        """)
        let selection = VersionRanking.select(.best, in: media)
        XCTAssertEqual(selection.media.first?.id, 2)
        XCTAssertEqual(selection.serverIndex, 1)
        XCTAssertEqual(VersionRanking.select(.source("1"), in: media).media.first?.id, 2)
    }

    func test_select_skipsATrashedVersionWithoutCheckFiles() throws {
        // Hub and list answers carry `deletedAt` but no `exists` (measured on PMS 1.43.5, #1037).
        let media = try plexMedia("""
        [{"id":1,"videoResolution":"4k","bitrate":9000,"deletedAt":1798464000,"Part":[{"id":1,"key":"/a"}]},
         {"id":2,"videoResolution":"1080","bitrate":2000,"Part":[{"id":2,"key":"/b"}]}]
        """)
        XCTAssertEqual(VersionRanking.select(.best, in: media).media.first?.id, 2)
        XCTAssertEqual(VersionRanking.select(.source("1"), in: media).media.first?.id, 2)
    }

    func test_select_emptyMedia_isANoOp() {
        let selection = VersionRanking.select(.best, in: [])
        XCTAssertTrue(selection.media.isEmpty)
        XCTAssertEqual(selection.serverIndex, 0)
    }

    func test_primarySource_isTheBestVersion() {
        let item = JellyfinFixtures.mediaItem("m1")
        let detail = MediaItemDetail(
            item: item, tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [],
            chapters: [], mediaSources: [source("hd", height: 1080), source("uhd", height: 2160)],
            trailerURL: nil, contentRating: nil, nextEpisode: nil, collections: [])
        XCTAssertEqual(detail.primarySource?.id, "uhd")
    }
}
