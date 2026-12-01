// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class DolbyVisionProfile7ModeTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "DolbyVisionProfile7ModeTests")
        defaults.removePersistentDomain(forName: "DolbyVisionProfile7ModeTests")
    }

    func testDefaultIsFoldCurves() {
        XCTAssertEqual(DolbyVisionProfile7Mode.current(defaults: defaults), .foldCurves)
        XCTAssertNil(defaults.string(forKey: DolbyVisionProfile7Mode.key))
    }

    func testStoredRawValuesAreEnglishAndRoundTrip() {
        XCTAssertEqual(DolbyVisionProfile7Mode.allCases.map(\.rawValue), ["foldCurves", "standard", "hdr10", "dualLayer"])
        for mode in DolbyVisionProfile7Mode.allCases {
            defaults.set(mode.rawValue, forKey: DolbyVisionProfile7Mode.key)
            XCTAssertEqual(DolbyVisionProfile7Mode.current(defaults: defaults), mode)
        }
    }

    func testUnknownStoredValueFallsBackToDefault() {
        defaults.set("bogus", forKey: DolbyVisionProfile7Mode.key)
        XCTAssertEqual(DolbyVisionProfile7Mode.current(defaults: defaults), .foldCurves)
    }

    func testHostValues() {
        typealias V = DolbyVisionProfile7Mode.HostValues
        XCTAssertEqual(DolbyVisionProfile7Mode.foldCurves.hostValues(dualLayerBuilt: false), V(foldsCurves: true, baseLayerOnly: false, dualLayer: false))
        XCTAssertEqual(DolbyVisionProfile7Mode.standard.hostValues(dualLayerBuilt: false), V(foldsCurves: false, baseLayerOnly: false, dualLayer: false))
        XCTAssertEqual(DolbyVisionProfile7Mode.hdr10.hostValues(dualLayerBuilt: true), V(foldsCurves: false, baseLayerOnly: true, dualLayer: false))
        XCTAssertEqual(DolbyVisionProfile7Mode.dualLayer.hostValues(dualLayerBuilt: true), V(foldsCurves: false, baseLayerOnly: false, dualLayer: true))
    }

    func testDualLayerWithoutBuildPlaysAsDefault() {
        XCTAssertEqual(DolbyVisionProfile7Mode.dualLayer.hostValues(dualLayerBuilt: false),
                       DolbyVisionProfile7Mode.foldCurves.hostValues(dualLayerBuilt: false))
    }

    func testChoicesListDualLayerOnlyOnASelfBuild() {
        XCTAssertEqual(DolbyVisionProfile7Mode.choices(dualLayerBuilt: false), [.foldCurves, .standard, .hdr10])
        XCTAssertEqual(DolbyVisionProfile7Mode.choices(dualLayerBuilt: true), [.foldCurves, .standard, .hdr10, .dualLayer])
    }

    func testLegacyFELOnMigratesToDualLayerOnce() {
        defaults.set(true, forKey: DolbyVisionProfile7Mode.legacyFELKey)
        XCTAssertEqual(DolbyVisionProfile7Mode.current(defaults: defaults), .dualLayer)
        XCTAssertNil(defaults.object(forKey: DolbyVisionProfile7Mode.legacyFELKey))
        XCTAssertEqual(defaults.string(forKey: DolbyVisionProfile7Mode.key), "dualLayer")
        // A later pick wins; the old key is gone, so nothing moves it back.
        defaults.set("standard", forKey: DolbyVisionProfile7Mode.key)
        XCTAssertEqual(DolbyVisionProfile7Mode.current(defaults: defaults), .standard)
    }

    func testLegacyFELOffKeepsDefaultAndClearsKey() {
        defaults.set(false, forKey: DolbyVisionProfile7Mode.legacyFELKey)
        XCTAssertEqual(DolbyVisionProfile7Mode.current(defaults: defaults), .foldCurves)
        XCTAssertNil(defaults.object(forKey: DolbyVisionProfile7Mode.legacyFELKey))
    }

    @MainActor func testChoiceIsNeverSynced() {
        XCTAssertFalse(SyncCatalog.exactKeys.contains(DolbyVisionProfile7Mode.key))
        XCTAssertTrue(SettingsUsageTelemetry.keys.contains(DolbyVisionProfile7Mode.key))
    }
}
