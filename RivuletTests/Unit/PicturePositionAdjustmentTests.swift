// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// The adjustment is one value for Top and one for Bottom, for every title, and the
/// player steps the one of the position in use.
@MainActor
final class PicturePositionAdjustmentTests: XCTestCase {

    private let keys = [PicturePosition.key, PictureNudge.topKey, PictureNudge.bottomKey]
    private var previous: [Any?] = []

    override func setUp() async throws {
        try await super.setUp()
        previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        PictureNudge.setSteps(3, for: .top)
        PictureNudge.setSteps(-2, for: .bottom)
    }

    override func tearDown() async throws {
        for (key, value) in zip(keys, previous) { UserDefaults.standard.set(value, forKey: key) }
        try await super.tearDown()
    }

    private func player() throws -> UniversalPlayerViewModel {
        let movie = try JSONDecoder().decode(PlexMetadata.self, from: Data("""
        {"ratingKey":"100","type":"movie","duration":100000,
         "Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/100/video.mkv"}]}]}
        """.utf8))
        let reporter = PlexProgressReporter(countedPlay: { _, _, _ in false }, openSession: { _, _, _, _ in false },
                                            request: { _, _ in Data() })
        return UniversalPlayerViewModel(metadata: movie, serverURL: "https://plex.invalid", authToken: "test",
                                        plexProgressReporter: reporter)
    }

    func test_player_takesTheValueOfItsPosition() throws {
        PicturePosition.current = .top
        let vm = try player()
        defer { vm.stopPlayback() }
        XCTAssertEqual(vm.pictureNudge, 3)
        vm.setPicturePosition(.bottom)
        XCTAssertEqual(vm.pictureNudge, -2)
        vm.adjustPictureNudge(bySteps: 1)
        XCTAssertEqual(vm.pictureNudge, -1)
        XCTAssertEqual(PictureNudge.steps(for: .bottom), -1)
        XCTAssertEqual(PictureNudge.steps(for: .top), 3)
        vm.adjustPictureNudge(bySteps: 500)
        XCTAssertEqual(PictureNudge.steps(for: .bottom), PictureNudge.maxSteps)
    }

    func test_player_resetsOnlyThePositionInUse() throws {
        PicturePosition.current = .bottom
        let vm = try player()
        defer { vm.stopPlayback() }
        vm.adjustPictureNudge(bySteps: -vm.pictureNudge)
        XCTAssertEqual(vm.pictureNudge, 0)
        XCTAssertEqual(PictureNudge.steps(for: .bottom), 0)
        XCTAssertEqual(PictureNudge.steps(for: .top), 3)
    }

    func test_player_hasNoAdjustmentOnCenter() throws {
        PicturePosition.current = .top
        let vm = try player()
        defer { vm.stopPlayback() }
        vm.setPicturePosition(.center)
        XCTAssertEqual(vm.pictureNudge, 0)
        vm.adjustPictureNudge(bySteps: 4)
        XCTAssertEqual(vm.pictureNudge, 0)
        XCTAssertEqual(PictureNudge.steps(for: .top), 3)
        XCTAssertEqual(PictureNudge.steps(for: .bottom), -2)
        XCTAssertFalse(vm.canAdjustPicture(in: CGSize(width: 1920, height: 1080)))
    }
}
