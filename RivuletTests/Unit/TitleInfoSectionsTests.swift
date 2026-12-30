// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  TitleInfoSectionsTests.swift
//  RivuletTests
//
//  The info rows the tvOS popup and the Mac and iOS info sheets share. The expected rows are the
//  ones the tvOS popup built itself before they moved here.
//

import XCTest
@testable import Rivulet

final class TitleInfoSectionsTests: XCTestCase {

    // MARK: Fixtures

    private func item(kind: MediaKind = .movie, year: Int? = 2026, progress: ChildProgress? = nil) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "jellyfin:test", itemID: "1"),
            kind: kind, title: "Summit", sortTitle: nil, overview: nil, year: year, runtime: 5820,
            parentRef: nil, grandparentRef: nil,
            episodeNumber: nil, seasonNumber: nil, childProgress: progress,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil
        )
    }

    private func detail(_ item: MediaItem, rating: String? = "FSK-12", region: String? = "United Kingdom") -> MediaItemDetail {
        var detail = MediaItemDetail(item: item, tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [],
                                     chapters: [], mediaSources: [], trailerURL: nil, contentRating: rating,
                                     nextEpisode: nil, collections: [])
        detail.regionOfOrigin = region
        return detail
    }

    private func audio(_ language: String, codec: String = "eac3", title: String? = nil) -> AudioTrack {
        AudioTrack(id: "a-\(language)-\(title ?? codec)", index: 0, codec: codec, profile: nil,
                   channels: 6, channelLayout: "5.1", language: language, title: title, extendedTitle: nil,
                   bitrate: nil, samplingRate: nil, isDefault: false, isForced: false, isSelected: false)
    }

    private func subtitle(_ language: String, sdh: Bool = false) -> SubtitleTrack {
        SubtitleTrack(id: "s-\(language)-\(sdh)", index: 0, codec: "subrip", language: language, title: nil,
                      extendedTitle: nil, isDefault: false, isForced: false, isHearingImpaired: sdh, isEmbedded: true,
                      externalURL: nil, isSelected: false)
    }

    private func source(audio: [AudioTrack] = [], subtitles: [SubtitleTrack] = []) -> MediaSource {
        let video = VideoTrack(id: "v1", codec: "hevc", profile: nil, level: nil, width: 3840, height: 2160,
                               frameRate: 24, bitrate: nil, videoRange: .sdr, isDefault: true, scanType: "progressive")
        return MediaSource(id: "1", container: "mkv", duration: 5820, bitrate: nil, fileSize: nil, fileName: nil,
                           videoResolution: "4k", videoTracks: [video], audioTracks: audio, subtitleTracks: subtitles,
                           streamKind: .directPlay, streamURL: nil)
    }

    /// Language codes as their own names, so the tests do not depend on the machine's locale.
    private func name(_ code: String?) -> String? { code.flatMap { $0.isEmpty ? nil : $0.uppercased() } }

    private func sections(_ detail: MediaItemDetail, source: MediaSource?, runtime: String? = "1 hr 37 min")
        -> [TitleInfoSections.Section] {
        TitleInfoSections.sections(detail: detail, source: source, runtimeText: runtime, languageName: name)
    }

    private func rows(_ section: TitleInfoSections.Section?) -> [String] {
        (section?.rows ?? []).map { "\($0.label): \($0.value)" }
    }

    // MARK: Tests

    func test_movieWithSource_listsAllThreeSectionsInOrder() {
        let file = source(audio: [audio("eng"), audio("eng", codec: "aac", title: "English Audio Description")],
                          subtitles: [subtitle("eng"), subtitle("eng", sdh: true)])
        let result = sections(detail(item()), source: file)

        XCTAssertEqual(result.map(\.kind), [.information, .languages, .accessibility])
        XCTAssertEqual(rows(result.first), [
            "Released: 2026", "Run Time: 1 hr 37 min", "Rated: FSK-12", "Region of Origin: United Kingdom",
            "Video: 4K · HEVC"
        ])
    }

    func test_show_listsEpisodesAndWatched_withoutRunTime() {
        let show = item(kind: .show, progress: ChildProgress(played: 3, total: 10))
        let result = sections(detail(show), source: nil, runtime: nil)

        let labels = (result.first { $0.kind == .information }?.rows ?? []).map(\.label)
        XCTAssertEqual(labels, ["Released", "Episodes", "Watched", "Rated", "Region of Origin"])
        XCTAssertEqual(result.first?.rows[1].value, "10")
        XCTAssertFalse(labels.contains("Run Time"))
    }

    func test_released_takesTheFullDateOverTheYear() {
        let rows = TitleInfoSections.information(detail: detail(item()), source: nil, released: "February 26, 2026", runtimeText: nil)

        XCTAssertEqual(rows.first?.value, "February 26, 2026")
    }

    func test_noSource_hasNoLanguagesOrAccessibility() {
        let result = sections(detail(item()), source: nil)

        XCTAssertEqual(result.map(\.kind), [.information])
    }

    func test_emptySections_areLeftOut() {
        let bare = detail(item(year: nil), rating: nil, region: nil)
        let result = sections(bare, source: nil, runtime: nil)

        XCTAssertTrue(result.isEmpty)
    }

    func test_languages_originalAudioIsTheFirstTrack_andSubtitlesAreListedOnce() {
        let file = source(audio: [audio("deu"), audio("eng")],
                          subtitles: [subtitle("eng"), subtitle("eng"), subtitle("eng", sdh: true), subtitle("fra")])
        let languages = sections(detail(item()), source: file).first { $0.kind == .languages }

        XCTAssertEqual(languages?.rows.first?.label, "Original Audio")
        XCTAssertEqual(languages?.rows.first?.value, "DEU")
        XCTAssertEqual(languages?.rows.last?.label, "Subtitles")
        XCTAssertEqual(languages?.rows.last?.value, "ENG, ENG (SDH), FRA")
    }

    func test_accessibility_listsSDHAndAD_underTheirBadges() {
        let file = source(audio: [audio("eng"), audio("eng", codec: "aac", title: "English Audio Description")],
                          subtitles: [subtitle("eng", sdh: true)])
        let accessibility = sections(detail(item()), source: file).first { $0.kind == .accessibility }

        XCTAssertEqual(accessibility?.rows.map(\.label), ["SDH", "AD"])
    }

    func test_accessibility_isLeftOut_withoutSDHOrAD() {
        let file = source(audio: [audio("eng")], subtitles: [subtitle("eng")])
        let kinds = sections(detail(item()), source: file).map(\.kind)

        XCTAssertEqual(kinds, [.information, .languages])
    }
}
