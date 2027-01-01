// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import Rivulet

/// The dashboard's reading of each server's sessions (#798).
final class ServerActivityTests: XCTestCase {

    func test_embySession_readsUserDevicePositionAndTranscodeRate() throws {
        let json = """
        [{"Id": "s1", "UserName": "Viewer", "Client": "Emby Web", "DeviceName": "Chrome",
          "NowPlayingItem": {"Id": "42", "Name": "Pilot", "Type": "Episode", "Bitrate": 9000000},
          "PlayState": {"PositionTicks": 600000000, "IsPaused": true, "PlayMethod": "Transcode"},
          "TranscodingInfo": {"Bitrate": 4000000}},
         {"Id": "idle", "UserName": "Viewer", "Client": "Emby Web"}]
        """
        let sessions = try EmbyJSON.decoder().decode([EmbySessionDTO].self, from: Data(json.utf8))
        XCTAssertEqual(sessions.count, 2)
        let playing = sessions[0]
        XCTAssertEqual(playing.nowPlayingItem?.id.value, "42")
        XCTAssertEqual(playing.playState?.isPaused, true)
        XCTAssertEqual(ServerActivity.ticks(playing.playState?.positionTicks), 60)
        XCTAssertEqual(ServerActivity.method(playing.playState?.playMethod), .transcode)
        // A transcode's output rate wins over the file's.
        XCTAssertEqual(playing.bitrate, 4_000_000)
        XCTAssertEqual(ServerActivity.device(playing.deviceName, playing.client), "Chrome · Emby Web")
        // A session with nothing playing has no item, and is left out of the dashboard.
        XCTAssertNil(sessions[1].nowPlayingItem)
    }

    func test_streamRate_addsStreamsWhenTheItemHasNoRate() throws {
        let json = #"{"MediaStreams": [{"BitRate": 3000000}, {"BitRate": 640000}, {}]}"#
        let rate = try EmbyJSON.decoder().decode(ProviderStreamRate.self, from: Data(json.utf8))
        XCTAssertEqual(rate.total, 3_640_000)
    }

    func test_plexSession_readsPlayerStateBandwidthAndDecision() throws {
        let json = """
        {"MediaContainer": {"Metadata": [
          {"ratingKey": "7", "title": "Pilot", "type": "episode", "viewOffset": 90000, "duration": 1800000,
           "User": {"title": "Viewer"}, "Player": {"title": "Living Room", "product": "Plex for Apple TV", "state": "paused"},
           "Session": {"id": "abc", "bandwidth": 8000},
           "TranscodeSession": {"videoDecision": "copy", "audioDecision": "transcode"}},
          {"ratingKey": "8", "title": "Film", "type": "movie",
           "Player": {"state": "playing"}, "Session": {"id": "def"}}
        ]}}
        """
        let entries = try JSONDecoder().decode(PlexSessionsResponse.self, from: Data(json.utf8)).MediaContainer.Metadata ?? []
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].user?.title, "Viewer")
        XCTAssertEqual(entries[0].player?.state, "paused")
        XCTAssertEqual(entries[0].session?.bandwidth, 8000)
        XCTAssertEqual(entries[0].method, .transcode)
        // No transcode session: the file plays as it is.
        XCTAssertEqual(entries[1].method, .directPlay)
    }

    func test_text() {
        XCTAssertEqual(ServerDashboardModel.clock(65), "1:05")
        XCTAssertEqual(ServerDashboardModel.clock(3725), "1:02:05")
        XCTAssertEqual(ServerDashboardModel.percent(7.6), "8 %")
        XCTAssertNil(ServerActivity.method("Unknown"))
    }
}
