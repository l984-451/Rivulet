// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// #491: trailers and pre-rolls before a movie.
final class CinemaExtrasTests: XCTestCase {
    @MainActor
    func test_beforeMoviesGroupsIndependentPlaybackControls() throws {
        let defaults = UserDefaults.standard
        let keys = [CinemaExtras.countKey, CinemaExtras.preRollsKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.set(0, forKey: CinemaExtras.countKey)
        defaults.set(false, forKey: CinemaExtras.preRollsKey)

        let playback = SettingsContent.rows(for: .playback)
        let menu = try XCTUnwrap(playback.first { $0.id == "beforeMovies" })
        guard case .navigation(.beforeMovies) = menu.kind else { return XCTFail("Expected Before Movies submenu") }
        let rows = SettingsContent.rows(for: .beforeMovies)
        XCTAssertEqual(rows.map(\.id), ["cinemaTrailers", CinemaExtras.preRollsKey])
        XCTAssertTrue(Set(playback.map(\.id)).isDisjoint(with: rows.map(\.id)))
        let trailers = try XCTUnwrap(rows.first)
        let preRolls = try XCTUnwrap(rows.last)
        guard case .navigationValue(.cinemaTrailersPicker, _) = trailers.kind,
              case .toggle(let get, let set, _) = preRolls.kind else { return XCTFail("Unexpected controls") }

        XCTAssertTrue(preRolls.isFocusable)
        set(true)
        XCTAssertTrue(get())
        XCTAssertEqual(trailers.valueText, String(localized: "Off"))
        let options = SettingsContent.rows(for: .cinemaTrailersPicker)
        XCTAssertEqual(options.count, 6)
        let last = try XCTUnwrap(options.last)
        guard case .option(_, let select) = last.kind else { return XCTFail("Expected a trailer count") }
        select()
        XCTAssertEqual(trailers.valueText, "5")
        XCTAssertTrue(get())
        set(false)
        XCTAssertEqual(CinemaExtras.count, 5)
    }

    func test_appliesOnlyToAMovieStartedFromTheBeginning() {
        XCTAssertTrue(CinemaExtras.applies(type: "movie", startOffset: nil, inPlaylist: false, count: 2))
        XCTAssertTrue(CinemaExtras.applies(type: "movie", startOffset: 0, inPlaylist: false, count: 1))
        XCTAssertFalse(CinemaExtras.applies(type: "movie", startOffset: nil, inPlaylist: false, count: 0), "off by default")
        XCTAssertFalse(CinemaExtras.applies(type: "movie", startOffset: 90, inPlaylist: false, count: 2), "a resume goes straight in")
        XCTAssertFalse(CinemaExtras.applies(type: "movie", startOffset: nil, inPlaylist: true, count: 2))
        XCTAssertFalse(CinemaExtras.applies(type: "episode", startOffset: nil, inPlaylist: false, count: 2))
        XCTAssertFalse(CinemaExtras.applies(type: "clip", startOffset: nil, inPlaylist: false, count: 2), "a trailer has no trailers")
    }

    func test_preRollsDoNotRequireTrailersAndOnlyPlayAtTheBeginningOfMovies() {
        XCTAssertTrue(CinemaExtras.applies(type: "movie", startOffset: nil, inPlaylist: false, count: 0, playPreRolls: true))
        XCTAssertTrue(CinemaExtras.applies(type: "movie", startOffset: 0, inPlaylist: false, count: 0, playPreRolls: true))
        XCTAssertFalse(CinemaExtras.applies(type: "movie", startOffset: 12, inPlaylist: false, count: 0, playPreRolls: true))
        XCTAssertFalse(CinemaExtras.applies(type: "episode", startOffset: nil, inPlaylist: false, count: 0, playPreRolls: true))
        XCTAssertFalse(CinemaExtras.applies(type: "movie", startOffset: nil, inPlaylist: true, count: 0, playPreRolls: true))
    }

    func test_preRollPreferenceMigratesTheOldTrailerChoiceOnlyOnce() throws {
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        CinemaExtras.migratePreRollPreference(in: defaults)
        XCTAssertEqual(defaults.object(forKey: CinemaExtras.preRollsKey) as? Bool, false)
        defaults.set(2, forKey: CinemaExtras.countKey)
        CinemaExtras.migratePreRollPreference(in: defaults)
        XCTAssertFalse(defaults.bool(forKey: CinemaExtras.preRollsKey))
        defaults.removeObject(forKey: CinemaExtras.preRollsKey)
        CinemaExtras.migratePreRollPreference(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: CinemaExtras.preRollsKey))
    }

    func test_queueFiltersTrailersAndPreRollsIndependentlyAndKeepsTheirOrder() throws {
        let response = try JSONDecoder().decode(PlexMediaContainerWrapper.self, from: Data("""
        {"MediaContainer":{"size":6,"Metadata":[
          {"ratingKey":"22","type":"clip","subtype":"trailer"},
          {"ratingKey":"23","type":"clip","extraType":1},
          {"ratingKey":"238","type":"clip","Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/file.mp4"}]}]},
          {"ratingKey":"39","type":"clip"},
          {"ratingKey":"3","type":"movie"},
          {"ratingKey":"40","type":"clip"}
        ]}}
        """.utf8))
        let queue = try XCTUnwrap(response.MediaContainer.Metadata)
        let preRolls = PlexNetworkManager.cinemaClips(in: queue, before: "3", trailerCount: 0, includePreRolls: true)
        XCTAssertEqual(preRolls.map(\.ratingKey), ["238", "39"])
        XCTAssertEqual(preRolls.first?.Media?.first?.Part?.first?.key, "/library/parts/1/file.mp4")
        XCTAssertTrue(PlexNetworkManager.cinemaClips(in: queue, before: "3", trailerCount: 0,
                                                    includePreRolls: false).isEmpty)
        XCTAssertEqual(PlexNetworkManager.cinemaClips(in: queue, before: "3", trailerCount: 2, includePreRolls: false)
            .map(\.ratingKey), ["22", "23"])
        XCTAssertEqual(PlexNetworkManager.cinemaClips(in: queue, before: "3", trailerCount: 2, includePreRolls: true)
            .map(\.ratingKey), ["22", "23", "238", "39"])
        XCTAssertTrue(PlexNetworkManager.cinemaClips(in: Array(queue.suffix(2)), before: "3", trailerCount: 0,
                                                    includePreRolls: true).isEmpty)
        XCTAssertTrue(PlexNetworkManager.cinemaClips(in: queue, before: "missing", trailerCount: 0,
                                                    includePreRolls: true).isEmpty)
    }

    /// A clip that can't start moves on, and the movie comes back with its timeline duties.
    @MainActor
    func test_failedClip_handsOverToTheMovie() async throws {
        let defaults = UserDefaults.standard
        let count = defaults.object(forKey: CinemaExtras.countKey)
        let preRolls = defaults.object(forKey: CinemaExtras.preRollsKey)
        defer {
            defaults.set(count, forKey: CinemaExtras.countKey)
            defaults.set(preRolls, forKey: CinemaExtras.preRollsKey)
        }
        defaults.set(0, forKey: CinemaExtras.countKey)
        defaults.set(true, forKey: CinemaExtras.preRollsKey)
        var movie = PlexMetadata()
        movie.ratingKey = "3"
        movie.type = "movie"
        var clip = PlexMetadata()
        clip.ratingKey = "22"
        clip.type = "clip"
        let vm = UniversalPlayerViewModel(metadata: movie, serverURL: "http://127.0.0.1:9", authToken: "t")
        var asked = 0
        vm.plexCinemaExtras = { _, _, key, count, includePreRolls in
            asked += 1
            XCTAssertEqual(key, "3")
            XCTAssertEqual(count, 0)
            XCTAssertTrue(includePreRolls)
            return [clip]
        }
        vm.plexMetadataFetch = { _, _, key in key == "22" ? clip : movie }
        vm.plexTranscodeStop = { _, _, _ in }
        vm.playbackRouteStart = { _, _, _ in throw URLError(.cannotOpenFile) }
        await vm.startPlayback()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(vm.metadata.ratingKey, "3")
        XCTAssertFalse(vm.isPlayingCinemaExtra)
    }

    /// Closing the player during a clip must not start the movie behind it.
    @MainActor
    func test_stoppedPlayer_neverAdvances() async {
        UserDefaults.standard.set(1, forKey: CinemaExtras.countKey)
        defer { UserDefaults.standard.removeObject(forKey: CinemaExtras.countKey) }
        var movie = PlexMetadata()
        movie.ratingKey = "3"
        movie.type = "movie"
        var clip = PlexMetadata()
        clip.ratingKey = "22"
        clip.type = "clip"
        let vm = UniversalPlayerViewModel(metadata: movie, serverURL: "http://127.0.0.1:9", authToken: "t")
        vm.plexCinemaExtras = { [weak vm] _, _, _, _, _ in
            await MainActor.run { vm?.stopPlayback() }
            return [clip]
        }
        await vm.startPlayback()
        XCTAssertEqual(vm.metadata.ratingKey, "3", "stopped during the request, so no clip took over")
        XCTAssertFalse(vm.isPlayingCinemaExtra)
    }
}
