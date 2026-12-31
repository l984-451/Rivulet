// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  JellyfinMediaMapperTests.swift
//  RivuletTests
//

import XCTest
@testable import Rivulet

@MainActor
final class JellyfinMediaMapperTests: XCTestCase {
    private let base = JellyfinFixtures.baseURL
    private let pid = "jellyfin:srv"

    private func item(_ json: String) -> MediaItem {
        JellyfinMediaMapper.item(JellyfinFixtures.decode(json), providerID: pid, baseURL: base)
    }

    // MARK: - Items

    func test_item_versionCount_fromMediaSourceCount() {
        XCTAssertEqual(item(#"{"Id":"m1","Name":"Heat","Type":"Movie","MediaSourceCount":2}"#).versionCount, 2)
    }

    func test_episode_hierarchyAndNumbers() {
        let ep = item(JellyfinFixtures.episode)
        XCTAssertEqual(ep.ref, MediaItemRef(providerID: pid, itemID: "ep1"))
        XCTAssertEqual(ep.kind, .episode)
        XCTAssertEqual(ep.parentRef?.itemID, "season1")
        XCTAssertEqual(ep.grandparentRef?.itemID, "show1")
        XCTAssertEqual(ep.episodeNumber, 1)
        XCTAssertEqual(ep.seasonNumber, 1)
        XCTAssertEqual(ep.runtime, 3456)
        XCTAssertEqual(ep.releaseDate, "2008-01-20")
    }

    func test_episode_userState_fromTicksAndSevenDigitDates() throws {
        let state = item(JellyfinFixtures.episode).userState
        XCTAssertEqual(state.viewOffset, 600)
        XCTAssertTrue(state.isFavorite)
        XCTAssertFalse(state.isPlayed)
        let viewed = try XCTUnwrap(state.lastViewedAt)
        XCTAssertEqual(viewed.timeIntervalSince1970, 1_788_293_730.123, accuracy: 0.001)
    }

    func test_episode_artwork_fallsBackToShow() {
        let ep = item(JellyfinFixtures.episode)
        XCTAssertEqual(ep.artwork.poster?.absoluteString, "http://jf.local:8096/Items/ep1/Images/Primary?tag=epPrim")
        XCTAssertEqual(ep.artwork.backdrop?.absoluteString, "http://jf.local:8096/Items/show1/Images/Backdrop?tag=showBack")
        XCTAssertEqual(ep.artwork.logo?.absoluteString, "http://jf.local:8096/Items/show1/Images/Logo?tag=showLogo")
        XCTAssertEqual(ep.parentArtwork?.poster?.absoluteString, "http://jf.local:8096/Items/season1/Images/Primary?tag=seasonPrim")
        XCTAssertEqual(ep.grandparentArtwork?.poster?.absoluteString, "http://jf.local:8096/Items/show1/Images/Primary?tag=showPrim")
    }

    func test_playlist_cardArt_isPrimaryFilledTo16x9() {
        let list = item(#"{"Id":"pl1","Name":"Road Trip","Type":"Playlist","ImageTags":{"Primary":"pp"}}"#)
        XCTAssertEqual(list.artwork.backdrop?.absoluteString,
                       "http://jf.local:8096/Items/pl1/Images/Primary?tag=pp&fillWidth=1280&fillHeight=720")
    }

    func test_artwork_carriesNoToken() {
        XCTAssertFalse(item(JellyfinFixtures.episode).artwork.poster!.absoluteString.contains("ApiKey"))
    }

    func test_series_childProgress_fromUnplayedCount() {
        let show = item(JellyfinFixtures.series)
        XCTAssertEqual(show.kind, .show)
        XCTAssertEqual(show.childProgress, ChildProgress(played: 12, total: 62))
    }

    func test_libraryFolderIsNeverAParent() {
        XCTAssertNil(item(JellyfinFixtures.series).parentRef)
        XCTAssertNil(item(JellyfinFixtures.movie).parentRef)
    }

    func test_bareMovie_mapsWithoutOptionalFields() {
        let movie = item(JellyfinFixtures.movie)
        XCTAssertEqual(movie.kind, .movie)
        XCTAssertNil(movie.artwork.poster)
        XCTAssertEqual(movie.userState.viewOffset, 0)
    }

    // MARK: - Libraries

    func test_libraries_keepRenderableKindsOnly() {
        let views: JFQueryResult = JellyfinFixtures.decode(JellyfinFixtures.userViews)
        let libs = views.items!.compactMap { JellyfinMediaMapper.library($0, providerID: pid) }
        XCTAssertEqual(libs.map(\.kind), [.movies, .shows, .mixed])
        XCTAssertEqual(libs.map(\.id), ["a", "b", "c"])
    }

    /// #507: a Music Videos library browses by folder and its videos list; Books stay out.
    func test_musicVideos_browseAsVideoFolders() throws {
        let view = { (type: String) -> JFItem in
            JellyfinFixtures.decode(#"{"Id":"v","Name":"Clips","CollectionType":"\#(type)"}"#)
        }
        let library = try XCTUnwrap(JellyfinMediaMapper.library(view("musicvideos"), providerID: pid))
        XCTAssertEqual(library.kind, .mixed)
        XCTAssertTrue(library.browsesByFolder)
        XCTAssertNil(JellyfinMediaMapper.library(view("books"), providerID: pid))

        let clip: JFItem = JellyfinFixtures.decode(#"{"Id":"c","Name":"Song","Type":"MusicVideo"}"#)
        let entry = JellyfinFolderMapper.entry(clip, providerID: pid, baseURL: URL(string: "http://jf")!)
        guard case .video(let item) = entry?.content else { return XCTFail("a music video lists as a video") }
        XCTAssertEqual(item.kind, .movie, "so Search lists it and Play starts it")
    }

    // MARK: - Media source

    private func source() -> MediaSource {
        let info: JFPlaybackInfoResponse = JellyfinFixtures.decode(JellyfinFixtures.playbackInfo)
        return JellyfinMediaMapper.mediaSource(
            info.mediaSources![0], itemID: "ep1", playSessionID: "psid-1", baseURL: base, token: "tok"
        )
    }

    func test_source_streamURL_isStaticFileWithApiKey() {
        XCTAssertEqual(source().streamURL?.absoluteString,
                       "http://jf.local:8096/Videos/ep1/stream?static=true&mediaSourceId=src-4k&playSessionId=psid-1&ApiKey=tok")
    }

    func test_source_fields() {
        let src = source()
        XCTAssertEqual(src.id, "src-4k")
        XCTAssertEqual(src.container, "mkv")
        XCTAssertEqual(src.duration, 3456)
        XCTAssertEqual(src.fileSize, 60_000_000_000)
        XCTAssertEqual(src.streamKind, .directPlay)
    }

    func test_video_dolbyVisionProfile() {
        let video = source().videoTracks.first
        XCTAssertEqual(video?.videoRange, .dolbyVision(profile: 8))
        XCTAssertEqual(video?.scanType, "progressive")
    }

    func test_audio_badgesMatchPlex() {
        let audio = source().audioTracks
        XCTAssertEqual(audio.map(\.index), [1, 2])
        XCTAssertEqual(audio[0].qualityLabel, "TrueHD 7.1 Atmos")
        XCTAssertEqual(audio[1].qualityLabel, "DTS-HD MA 5.1")
    }

    func test_audio_serverDefaultIsSelected() {
        let audio = source().audioTracks
        XCTAssertFalse(audio[0].isSelected)
        XCTAssertTrue(audio[1].isSelected)
    }

    func test_subtitles_externalTextGetsSidecarURL_externalImageDropped() {
        let subs = source().subtitleTracks
        XCTAssertEqual(subs.count, 3)
        XCTAssertEqual(subs[0].externalURL?.absoluteString,
                       "http://jf.local:8096/Videos/ep1/src-4k/Subtitles/0/Stream.srt?ApiKey=tok")
        XCTAssertEqual(subs[1].externalURL?.absoluteString,
                       "http://jf.local:8096/Videos/ep1/src-4k/Subtitles/1/Stream.ass?ApiKey=tok")
        XCTAssertTrue(subs[0].isForced)
        XCTAssertTrue(subs[0].isSelected)
        XCTAssertTrue(subs[2].isEmbedded)
        XCTAssertNil(subs[2].externalURL)
    }

    /// The engine joins tracks to this metadata on the CONTAINER stream index.
    /// Jellyfin numbers its external files first, so its Index runs ahead of
    /// the container by the number of external streams.
    func test_embeddedStreams_carryContainerIndex_notJellyfinIndex() {
        let src = source()
        XCTAssertEqual(src.audioTracks.map(\.index), [1, 2])
        XCTAssertEqual(src.subtitleTracks[2].index, 3)
    }

    /// AIOStreams speaks Jellyfin's API but numbers external files after the
    /// embedded streams, so nothing is subtracted there (#831).
    func test_externalsNumberedLast_leaveEmbeddedIndexesAlone() {
        let raw: JFMediaSource = JellyfinFixtures.decode(#"""
        {"Id":"s","MediaStreams":[
         {"Index":0,"Type":"Video","Codec":"hevc"},
         {"Index":1,"Type":"Audio","Codec":"eac3","IsExternal":false},
         {"Index":2,"Type":"Subtitle","Codec":"subrip","Language":"tur","IsExternal":false,"IsTextSubtitleStream":true},
         {"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"vie","IsExternal":false,"IsTextSubtitleStream":true},
         {"Index":4,"Type":"Subtitle","Codec":"srt","Language":"eng","IsExternal":true,"IsTextSubtitleStream":true}]}
        """#)
        let src = JellyfinMediaMapper.mediaSource(
            raw, itemID: "i", playSessionID: nil, baseURL: URL(string: "http://aio.local")!, token: "tok")
        XCTAssertEqual(src.audioTracks.map(\.index), [1])
        XCTAssertEqual(src.subtitleTracks.map(\.index), [2, 3, 4])
    }

    /// The server's own Index stays the track id: playback reports and
    /// track selection speak Jellyfin's numbering.
    func test_trackIDs_keepJellyfinIndex() {
        let src = source()
        XCTAssertEqual(src.audioTracks.map(\.id), ["4", "5"])
        XCTAssertEqual(src.subtitleTracks.map(\.id), ["0", "1", "6"])
    }

    // MARK: - Video range

    private func range(_ type: String, transfer: String?) -> VideoTrack.VideoRange? {
        let stream: JFMediaStream = JellyfinFixtures.decode(JellyfinFixtures.videoStream(rangeType: type, transfer: transfer))
        return JellyfinMediaMapper.videoTrack(stream)?.videoRange
    }

    func test_dolbyVisionWithHDR10Plus_keepsHDR10PlusFlag() {
        let stream: JFMediaStream = JellyfinFixtures.decode(JellyfinFixtures.videoStream(rangeType: "DOVIWithHDR10Plus", transfer: "smpte2084"))
        let track = JellyfinMediaMapper.videoTrack(stream)
        XCTAssertEqual(track?.videoRange, .dolbyVision(profile: 0))
        XCTAssertEqual(track?.hasHDR10Plus, true)
    }

    func test_dolbyVisionVariants_mapToDolbyVision() {
        XCTAssertEqual(range("DOVI", transfer: "smpte2084"), .dolbyVision(profile: 0))
        XCTAssertEqual(range("DOVIWithHDR10", transfer: "smpte2084"), .dolbyVision(profile: 0))
    }

    /// Out-of-spec Dolby Vision: the server keeps the base layer's range, so
    /// the badge must too.
    func test_dolbyVisionInvalid_fallsBackToBaseLayerRange() {
        XCTAssertEqual(range("DOVIInvalid", transfer: "smpte2084"), .hdr10)
        XCTAssertEqual(range("DOVIInvalid", transfer: "arib-std-b67"), .hlg)
        XCTAssertEqual(range("DOVIInvalid", transfer: "bt709"), .sdr)
        XCTAssertEqual(range("DOVIInvalid", transfer: nil), .sdr)
    }

    /// The frame size decides; the server's AspectRatio only when the pixels aren't square.
    func test_video_aspectRatio() throws {
        func aspect(_ fields: String) -> Double? {
            let stream: JFMediaStream = JellyfinFixtures.decode(#"{"Index":0,"Type":"Video","Codec":"hevc",\#(fields)}"#)
            return JellyfinMediaMapper.videoTrack(stream)?.aspectRatio
        }
        XCTAssertEqual(try XCTUnwrap(aspect(#""Width":1920,"Height":804,"AspectRatio":"2.40:1","IsAnamorphic":false"#)),
                       2.388, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(aspect(#""Width":720,"Height":480,"AspectRatio":"16:9","IsAnamorphic":true"#)),
                       16.0 / 9, accuracy: 0.001)
        XCTAssertNil(aspect(#""AspectRatio":"16:9""#))
    }

    // MARK: - Detail

    private func detail() -> MediaItemDetail {
        JellyfinMediaMapper.detail(
            JellyfinFixtures.decode(JellyfinFixtures.series),
            nextEpisode: JellyfinFixtures.decode(JellyfinFixtures.episode),
            providerID: pid, baseURL: base, token: "tok"
        )
    }

    func test_detail_peopleByKind() {
        let d = detail()
        XCTAssertEqual(d.cast.map(\.name), ["Bryan Cranston", "Guest"])
        XCTAssertEqual(d.directors.map(\.name), ["Vince Gilligan"])
        XCTAssertEqual(d.writers.map(\.name), ["Some Writer"])
        XCTAssertEqual(d.cast[0].imageURL?.absoluteString, "http://jf.local:8096/Items/p1/Images/Primary?tag=pt")
        XCTAssertNil(d.cast[1].imageURL)
        XCTAssertEqual(d.cast[0].titleTmdbId, 1396)
        XCTAssertFalse(d.cast[0].titleIsMovie)
    }

    func test_detail_text() {
        let d = detail()
        XCTAssertEqual(d.tagline, "Remember my name")
        XCTAssertEqual(d.genres, ["Drama"])
        XCTAssertEqual(d.studios, ["AMC"])
        XCTAssertEqual(d.ratings, [MediaRating(8.9, source: .unknown)])
        XCTAssertEqual(d.regionOfOrigin, "United States of America")
        XCTAssertEqual(d.nextEpisode?.ref.itemID, "ep1")
    }

    func test_detail_chapters_endAtNextStart() {
        let chapters = detail().chapters
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].end, 300)
        XCTAssertNil(chapters[1].end)
        XCTAssertEqual(chapters[0].thumbnailURL?.absoluteString,
                       "http://jf.local:8096/Items/show1/Images/Chapter/0?tag=c0")
    }

    func test_seriesName_becomesSeriesTitle_forEpisodesAndSeasons() {
        XCTAssertEqual(item(#"{"Id":"e","Type":"Episode","SeriesName":"Abbott Elementary"}"#).seriesTitle,
                       "Abbott Elementary")
        XCTAssertEqual(item(#"{"Id":"s","Type":"Season","SeriesName":"Abbott Elementary"}"#).seriesTitle,
                       "Abbott Elementary")
        XCTAssertNil(item(JellyfinFixtures.movie).seriesTitle)
    }

    func test_detail_extras_trailersAndSpecialFeatures() {
        let trailer: JFItem = JellyfinFixtures.decode(#"{"Id":"t1","Name":"Trailer","RunTimeTicks":1200000000}"#)
        let feature: JFItem = JellyfinFixtures.decode(
            #"{"Id":"f1","Name":"Making Of","ExtraType":"BehindTheScenes","ImageTags":{"Primary":"ft"}}"#)
        let extras = JellyfinMediaMapper.detail(
            JellyfinFixtures.decode(JellyfinFixtures.movie), nextEpisode: nil,
            trailers: [trailer], specialFeatures: [feature], providerID: pid, baseURL: base, token: "tok"
        ).extras
        XCTAssertEqual(extras.map(\.subtype), [.trailer, .behindTheScenes])
        XCTAssertEqual(extras.map(\.playbackKey), ["t1", "f1"])
        XCTAssertEqual(extras.map(\.providerID), [pid, pid])
        XCTAssertEqual(extras[0].duration, 120)
        XCTAssertEqual(extras[1].thumbnailURL?.absoluteString, "http://jf.local:8096/Items/f1/Images/Primary?tag=ft")
    }

    func test_detail_providerIds_becomeLowercaseExternalIDs() {
        XCTAssertEqual(detail().externalIDs, ["tmdb": "1396", "imdb": "tt0903747"])
    }

    // MARK: - AIOStreams

    private func versions(_ sources: String) -> MediaItemDetail {
        JellyfinMediaMapper.detail(
            JellyfinFixtures.decode(#"{"Id":"m1","Name":"Heat","Type":"Movie","MediaSources":[\#(sources)]}"#),
            nextEpisode: nil, providerID: pid, baseURL: base, token: "tok")
    }

    func test_aiostreamsVersions_keepTheirOrder_andOthersDoNot() {
        let detail = versions(#"{"Id":"m1","Name":"A","aiostreams":{"id":"x"}},{"Id":"b","Name":"B","aiostreams":{"id":"b"}}"#)
        XCTAssertEqual(detail.mediaSources.map(\.serverRank), [0, 1])
        XCTAssertNil(detail.versionLoader)
        XCTAssertEqual(versions(#"{"Id":"m1","Name":"A"}"#).mediaSources.map(\.serverRank), [nil])
    }

    /// What it sends when it doesn't search on open: neither entry is a file.
    func test_aiostreamsPlaceholders_areALoaderNotVersions() {
        let detail = versions(#"{"Id":"m1","Name":"Streams resolve on play","Type":"Placeholder"},"#
            + #"{"Id":"marker","Name":"Load versions","Type":"Placeholder"}"#)
        XCTAssertTrue(detail.mediaSources.isEmpty)
        XCTAssertEqual(detail.versionLoader, MediaItemRef(providerID: pid, itemID: "marker"))
    }
}
