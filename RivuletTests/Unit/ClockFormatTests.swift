// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The clock in the top right corner: the locale's hour cycle, the minute's turn, the switch.

import XCTest
@testable import Rivulet

final class ClockFormatTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-01-15 21:05:30 UTC.
    private let evening = Date(timeIntervalSince1970: 1_768_511_130)

    /// ICU puts a narrow no-break space before AM/PM.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func test_24HourRegions_showHoursAndMinutes() {
        for id in ["fr_FR", "de_DE", "en_GB"] {
            XCTAssertEqual(ClockFormat.string(from: evening, locale: Locale(identifier: id), timeZone: utc), "21:05", id)
        }
    }

    func test_12HourRegions_showTheDayPeriod() {
        XCTAssertEqual(plain(ClockFormat.string(from: evening, locale: Locale(identifier: "en_US"), timeZone: utc)), "9:05 PM")
        // Greece counts 12 hours too: the region decides, not the language list.
        XCTAssertEqual(plain(ClockFormat.string(from: evening, locale: Locale(identifier: "el_GR"), timeZone: utc)), "9:05 μμ")
    }

    func test_turnsOverOnTheMinute() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        XCTAssertEqual(ClockFormat.delayToNextMinute(from: evening, calendar: calendar), 30, accuracy: 0.001)
        let onTheMinute = evening.addingTimeInterval(30)
        XCTAssertEqual(ClockFormat.delayToNextMinute(from: onTheMinute, calendar: calendar), 60, accuracy: 0.001)
    }

    func test_showClock_isOnUnlessTurnedOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ClockFormatTests"))
        defaults.removePersistentDomain(forName: "ClockFormatTests")
        XCTAssertTrue(ClockSetting.isOn(in: defaults))
        defaults.set(false, forKey: ClockSetting.key)
        XCTAssertFalse(ClockSetting.isOn(in: defaults))
        defaults.removePersistentDomain(forName: "ClockFormatTests")
    }
}
