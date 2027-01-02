// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class XtreamVODSourcesTests: XCTestCase {
    func test_newSourceIsOn_andTheSwitchPersists() {
        let suite = "XtreamVODSourcesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            XtreamVODSources.onChanged = nil
            defaults.removePersistentDomain(forName: suite)
        }
        let source = "xtream:panel"
        var changes = 0
        XtreamVODSources.onChanged = { changes += 1 }

        XCTAssertTrue(XtreamVODSources.isEnabled(source, defaults: defaults))
        XtreamVODSources.setEnabled(false, for: source, defaults: defaults)
        XCTAssertFalse(XtreamVODSources.isEnabled(source, defaults: defaults))
        XCTAssertEqual(changes, 1)

        XtreamVODSources.setEnabled(true, for: source, defaults: defaults)
        XCTAssertTrue(XtreamVODSources.isEnabled(source, defaults: defaults))
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(defaults.stringArray(forKey: XtreamVODSources.disabledKey), [])
    }

    func test_contentLanguagesAreCentral_andPersist() {
        let suite = "XtreamVODSourcesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            XtreamVODSources.onChanged = nil
            defaults.removePersistentDomain(forName: suite)
        }
        var changes = 0
        XtreamVODSources.onChanged = { changes += 1 }
        let chosen = XtreamVODLanguages(origins: ["MULTI", "NL", "GB"])
        XtreamVODSources.setLanguages(chosen, defaults: defaults)
        XCTAssertEqual(XtreamVODSources.languages(defaults: defaults), chosen)
        XCTAssertEqual(XtreamVODSources.shownLanguages(defaults: defaults), chosen)
        XCTAssertEqual(changes, 1)
        XtreamVODSources.setLanguages(.everything, defaults: defaults)
        XCTAssertTrue(XtreamVODSources.languages(defaults: defaults).showsEverything)
        XCTAssertEqual(changes, 2)
    }
}
