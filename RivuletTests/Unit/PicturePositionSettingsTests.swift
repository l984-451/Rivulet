// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// The adjustment is one value for Top and one for Bottom, for every title. Settings
/// and the player both step it, and each shows the value of the position in use.
@MainActor
final class PicturePositionSettingsTests: XCTestCase {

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

    private func adjustRow() throws -> SettingsRowItem {
        try XCTUnwrap(SettingsContent.rows(for: .playback).first { $0.id == "pictureAdjust" })
    }

    private func press(_ id: String, on page: SettingsPageViewController? = nil) throws {
        let page = page ?? SettingsPageViewController(page: .pictureAdjust)
        let row = try XCTUnwrap(SettingsContent.rows(for: .pictureAdjust).first { $0.id == id })
        guard case .action(_, let handler) = row.kind else { return XCTFail("\(id) is not an action") }
        handler(page)
    }

    func test_adjustRow_showsThePositionInUse_andRestsOnCenter() throws {
        PicturePosition.current = .top
        XCTAssertEqual(try adjustRow().valueText, "+3")
        XCTAssertTrue(try adjustRow().isFocusable)
        PicturePosition.current = .bottom
        XCTAssertEqual(try adjustRow().valueText, "-2")
        PicturePosition.current = .center
        XCTAssertFalse(try adjustRow().isFocusable)
        XCTAssertEqual(try adjustRow().valueText, "0")
    }

    func test_adjustPage_stepsOnlyThePositionInUse() throws {
        PicturePosition.current = .bottom
        try press("pictureAdjustUp")
        try press("pictureAdjustUp")
        XCTAssertEqual(PictureNudge.steps(for: .bottom), 0)
        try press("pictureAdjustDown")
        XCTAssertEqual(PictureNudge.steps(for: .bottom), -1)
        XCTAssertEqual(PictureNudge.steps(for: .top), 3)
        let info = try XCTUnwrap(SettingsContent.rows(for: .pictureAdjust).first)
        XCTAssertEqual(info.title, PicturePosition.bottom.title)
        XCTAssertEqual(info.valueText, "-1")
        XCTAssertFalse(info.isFocusable)
        try press("pictureAdjustReset")
        XCTAssertEqual(PictureNudge.steps(for: .bottom), 0)
        XCTAssertEqual(PictureNudge.steps(for: .top), 3)
    }

    func test_adjustPage_stopsAtTheLimit() throws {
        PicturePosition.current = .top
        PictureNudge.setSteps(PictureNudge.maxSteps, for: .top)
        try press("pictureAdjustUp")
        XCTAssertEqual(PictureNudge.steps(for: .top), PictureNudge.maxSteps)
    }

    /// The rows keep their value cells in step without a reload, which would drop focus.
    func test_adjustPage_refreshesItsValueInPlace() throws {
        PicturePosition.current = .top
        let page = SettingsPageViewController(page: .pictureAdjust)
        page.loadViewIfNeeded()
        page.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        page.view.layoutIfNeeded()
        let before = page.collectionView.cellForItem(at: IndexPath(item: 1, section: 0))
        XCTAssertNotNil(before)
        try press("pictureAdjustUp", on: page)
        XCTAssertEqual(PictureNudge.steps(for: .top), 4)
        XCTAssertTrue(before === page.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)))
    }

    func test_everyAdjustRow_hasADescription() {
        for row in SettingsContent.rows(for: .pictureAdjust) where row.isFocusable {
            XCTAssertNotNil(SettingsDescriptorStore.descriptor(for: row.id), row.id)
        }
        XCTAssertNotNil(SettingsDescriptorStore.descriptor(for: "pictureAdjust"))
    }

    // MARK: Player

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
