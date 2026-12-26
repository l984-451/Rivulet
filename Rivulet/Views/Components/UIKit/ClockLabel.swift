// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ClockLabel.swift
//  Rivulet
//
//  The time of day in the top right corner, as Plex shows it: on Home and over the
//  paused player. 24 or 12 hours as the device's region says, turned over on the minute.
//  Settings > Appearance > Show Clock hides every one of them.
//

import Combine
import UIKit

/// Show Clock, on unless turned off.
enum ClockSetting {
    static let key = "showClock"

    static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

/// The text and timing of the clock, apart from the view so they can be tested.
enum ClockFormat {
    /// Hours and minutes in the locale's own cycle ("21:05", or "9:05 PM").
    static func string(from date: Date, locale: Locale = .autoupdatingCurrent,
                       timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: date)
    }

    /// Seconds until the next minute begins, so the clock turns over with the real one.
    static func delayToNextMinute(from date: Date, calendar: Calendar = .autoupdatingCurrent) -> TimeInterval {
        guard let next = calendar.nextDate(after: date, matching: DateComponents(second: 0),
                                           matchingPolicy: .nextTime) else { return 60 }
        return max(0.05, next.timeIntervalSince(date))
    }
}

/// The clock itself. It runs only while on screen.
final class ClockLabel: UILabel {
    /// Top and trailing insets on the 1920x1080 screen, and the type: the pause screen's clock, so the two hand over in place.
    static let top: CGFloat = 58
    static let trailing: CGFloat = MediaRowMetrics.rowTrailing

    private var timer: Timer?
    private var changes: Set<AnyCancellable> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        textColor = UIColor(white: 1, alpha: 0.9)
        textAlignment = .right
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 2)
        translatesAutoresizingMaskIntoConstraints = false
        // Every preference write posts this, so only a flip of the setting itself refreshes.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isHidden == ClockSetting.isOn() else { return }
                self.refresh()
            }
            .store(in: &changes)
        // The region or the clock itself changed. The minute timer holds the label weakly.
        for name in [NSLocale.currentLocaleDidChangeNotification,
                     UIApplication.significantTimeChangeNotification, .NSSystemClockDidChange] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &changes)
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Pins the clock to `view`'s top right corner.
    func pin(in view: UIView) {
        view.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: view.topAnchor, constant: Self.top),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.trailing)
        ])
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    /// Text and visibility now, and the next turn of the minute while on screen and on.
    private func refresh() {
        let on = ClockSetting.isOn()
        if isHidden == on { isHidden = !on }
        timer?.invalidate()
        timer = nil
        guard on, window != nil else { return }
        let now = Date()
        text = ClockFormat.string(from: now)
        let tick = Timer(timeInterval: ClockFormat.delayToNextMinute(from: now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }
}
