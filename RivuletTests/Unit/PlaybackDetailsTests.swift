// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class PlaybackDetailsTests: XCTestCase {

    private func movie(video: String, audioStreams: Bool = true) throws -> PlexMetadata {
        let audio = [#"{"id":2,"streamType":2,"codec":"truehd","profile":"dolby truehd + dolby atmos","channels":8,"audioChannelLayout":"7.1","language":"English","bitrate":4500}"#,
                     #"{"id":3,"streamType":2,"codec":"ac3","channels":6,"language":"German","bitrate":640}"#]
        let streams = ([video] + (audioStreams ? audio : [])).joined(separator: ",")
        let json = """
        {"ratingKey":"1","type":"movie","title":"T","duration":7200000,
         "Media":[{"id":1,"duration":7200000,"bitrate":60000,"width":3840,"height":2160,"videoCodec":"hevc",
          "videoResolution":"4k","container":"mkv","videoFrameRate":"24p",
          "Part":[{"id":1,"file":"/m/Movie.mkv","size":50000000000,"container":"mkv","duration":7200000,
                   "Stream":[\(streams)]}]}]}
        """
        return try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8))
    }

    private let modes = StreamingModeInfo(video: .directPlay, audio: .directStream, subtitles: .directPlay)

    private func dump(_ sections: [PlaybackDetails.Section]) -> String {
        sections.map { section in
            ([section.title] + section.rows.map { "  \($0.label ?? "-"): \($0.value)" }).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private func build(_ metadata: PlexMetadata, full: Bool = false, engine: PlaybackDetails.Host = .init()) -> String {
        var host = engine
        if full {
            host.dolbyVision = .convertedTo81
            host.enhancementLayer = .full
            host.profile7Mode = .foldCurves
            host.enhanceDialogue = "Low"
            host.upscale = "720p → 1080p (ML)"
            host.picture = "Fit"
        }
        return dump(PlaybackDetails.mediaSections(metadata: metadata, modes: modes, host: host))
    }

    // The four goldens were captured from PlayerDetailsPaneView.mediaSections before the builder
    // moved to RivuletCore: tvOS output for a Plex item must not change.

    func testGoldenDolbyVisionProfile7() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc","displayTitle":"4K (HEVC Main 10 HDR)","DOVIPresent":true,"DOVIProfile":7,"DOVIBLCompatID":6,"bitDepth":10,"colorSpace":"bt2020nc"}"#)
        XCTAssertEqual(build(m, full: true), """
        VIDEO
          Mode: Direct Play
          Format: 4K (HEVC Main 10 HDR)
          Dolby Vision: Profile 7 (CompatID 6)
          Enhancement Layer: Full (FEL)
          Playing As: Profile 8.1 (converted)
          Profile 7 Mode: FEL Curves
          Color: 10-bit · bt2020nc
          Dimensions: 3840 × 2160
          Picture: Fit
          Frame Rate: 24p
          Upscaling: 720p → 1080p (ML)
          Bitrate: 60.0 Mbps
        AUDIO
          Mode: Direct Stream
          Enhance Dialogue: Low
          English: TrueHD 7.1 Atmos · 4.5 Mbps
          German: AC3 5.1 · 640 kbps
        FILE
          Name: Movie.mkv
          Container: MKV
          Size: 50 GB
          Duration: 2:00:00
        """)
    }

    func testGoldenDolbyVisionWithoutHostValues() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc","displayTitle":"4K (HEVC Main 10 HDR)","DOVIPresent":true,"DOVIProfile":8,"DOVIBLCompatID":1,"bitDepth":10,"colorSpace":"bt2020nc"}"#)
        XCTAssertEqual(build(m), """
        VIDEO
          Mode: Direct Play
          Format: 4K (HEVC Main 10 HDR)
          Dolby Vision: Profile 8 (CompatID 1)
          Color: 10-bit · bt2020nc
          Dimensions: 3840 × 2160
          Frame Rate: 24p
          Bitrate: 60.0 Mbps
        AUDIO
          Mode: Direct Stream
          English: TrueHD 7.1 Atmos · 4.5 Mbps
          German: AC3 5.1 · 640 kbps
        FILE
          Name: Movie.mkv
          Container: MKV
          Size: 50 GB
          Duration: 2:00:00
        """)
    }

    func testGoldenHDR10() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc","extendedDisplayTitle":"4K HDR10","colorTrc":"smpte2084","bitDepth":10,"colorSpace":"bt2020nc"}"#)
        XCTAssertEqual(build(m, full: true), """
        VIDEO
          Mode: Direct Play
          Format: 4K HDR10
          HDR: HDR10
          Color: 10-bit · bt2020nc
          Dimensions: 3840 × 2160
          Picture: Fit
          Frame Rate: 24p
          Upscaling: 720p → 1080p (ML)
          Bitrate: 60.0 Mbps
        AUDIO
          Mode: Direct Stream
          Enhance Dialogue: Low
          English: TrueHD 7.1 Atmos · 4.5 Mbps
          German: AC3 5.1 · 640 kbps
        FILE
          Name: Movie.mkv
          Container: MKV
          Size: 50 GB
          Duration: 2:00:00
        """)
    }

    func testGoldenSDR() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"h264","displayTitle":"1080p (H.264)","bitDepth":8,"colorSpace":"bt709"}"#)
        XCTAssertEqual(build(m), """
        VIDEO
          Mode: Direct Play
          Format: 1080p (H.264)
          Color: 8-bit · bt709
          Dimensions: 3840 × 2160
          Frame Rate: 24p
          Bitrate: 60.0 Mbps
        AUDIO
          Mode: Direct Stream
          English: TrueHD 7.1 Atmos · 4.5 Mbps
          German: AC3 5.1 · 640 kbps
        FILE
          Name: Movie.mkv
          Container: MKV
          Size: 50 GB
          Duration: 2:00:00
        """)
    }

    // MARK: Engine values

    /// A Jellyfin or Emby item: no display title, no Dolby Vision record, no color fields.
    func testEngineFactsFillWhatAProviderOmits() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc","profile":"Main 10","frameRate":23.976}"#, audioStreams: false)
        var host = PlaybackDetails.Host()
        host.dvProfile = 8
        host.dvBLCompatID = 1
        host.dolbyVision = .dolbyVision
        host.bitDepth = 10
        host.colorMatrix = "bt2020nc"
        let rows = PlaybackDetails.mediaSections(metadata: m, modes: modes, host: host)[0].rows
        XCTAssertEqual(rows.map(\.label), ["Mode", "Format", "Dolby Vision", "Playing As", "Color", "Dimensions", "Frame Rate", "Bitrate"])
        XCTAssertEqual(rows[1].value, "HEVC Main 10")
        XCTAssertEqual(rows[2].value, "Profile 8 (CompatID 1)")
        XCTAssertEqual(rows[4].value, "10-bit · bt2020nc")
    }

    func testServerNumbersWinOverTheEngine() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc","displayTitle":"X","DOVIPresent":true,"DOVIProfile":5,"DOVIBLCompatID":0}"#)
        var host = PlaybackDetails.Host()
        host.dvProfile = 8
        host.dvBLCompatID = 1
        let rows = PlaybackDetails.mediaSections(metadata: m, modes: modes, host: host)[0].rows
        XCTAssertEqual(rows.first { $0.label == "Dolby Vision" }?.value, "Profile 5 (CompatID 0)")
    }

    func testHDRKindFollowsTheEngine() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc","displayTitle":"X","colorTrc":"arib-std-b67"}"#)
        func label(_ hdr: PlaybackDetails.HDRFormat?) -> String? {
            var host = PlaybackDetails.Host()
            host.hdr = hdr
            return PlaybackDetails.mediaSections(metadata: m, modes: modes, host: host)[0].rows.first { $0.label == "HDR" }?.value
        }
        XCTAssertEqual(label(nil), "HDR10", "the server's reading when the engine has none")
        XCTAssertEqual(label(.hlg), "HLG")
        XCTAssertEqual(label(.hdr10Plus), "HDR10+")
    }

    func testSDRSourceShowsNoHDRRow() throws {
        let m = try movie(video: #"{"id":1,"streamType":1,"codec":"h264","displayTitle":"X"}"#)
        XCTAssertNil(PlaybackDetails.mediaSections(metadata: m, modes: modes)[0].rows.first { $0.label == "HDR" })
    }

    // MARK: Arrangement and modes

    func testArrangedPutsStatsAfterAudioAndFileThenEngineLast() {
        func section(_ title: String) -> PlaybackDetails.Section { .init(title: title, rows: []) }
        let media = ["VIDEO", "AUDIO", PlaybackDetails.fileTitle].map(section)
        let stats = ["DECODE / STREAM", PlaybackDetails.engineTitle].map(section)
        XCTAssertEqual(PlaybackDetails.arranged(media: media, stats: stats).map(\.title),
                       ["VIDEO", "AUDIO", "DECODE / STREAM", PlaybackDetails.fileTitle, PlaybackDetails.engineTitle])
    }

    func testModesForAFileAndATranscode() throws {
        let truehd = try movie(video: #"{"id":1,"streamType":1,"codec":"hevc"}"#)
        let file = PlaybackDetails.modes(transcoding: false, metadata: truehd)
        XCTAssertEqual(file.video, .directPlay)
        XCTAssertEqual(file.audio, .directStream, "TrueHD is re-encoded on device")
        let transcode = PlaybackDetails.modes(transcoding: true, metadata: truehd)
        XCTAssertEqual(transcode.video, .transcode)
        XCTAssertEqual(transcode.audio, .transcode)
    }

    func testFrameRateLabel() {
        XCTAssertEqual(PlaybackDetails.frameRateLabel(23.976), "23.976 fps")
        XCTAssertEqual(PlaybackDetails.frameRateLabel(25), "25 fps")
    }
}
