// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2027 Bain Gurley

import Foundation

/// The stretch of time a Most Played row counts plays in.
nonisolated enum MusicPeriod: Hashable, Sendable, RawRepresentable {
    case last30Days, last3Months, last6Months, last12Months, allTime
    case month(year: Int, month: Int)

    static let spans: [MusicPeriod] = [.last30Days, .last3Months, .last6Months, .last12Months, .allTime]

    /// The twelve calendar months before this one, newest first.
    static func months(before now: Date = Date(), calendar: Calendar = .current) -> [MusicPeriod] {
        guard let start = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        return (1...12).compactMap { back in
            calendar.date(byAdding: .month, value: -back, to: start).map {
                .month(year: calendar.component(.year, from: $0), month: calendar.component(.month, from: $0))
            }
        }
    }

    /// Nil for all time.
    func interval(now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        func back(_ unit: Calendar.Component, _ count: Int) -> DateInterval? {
            calendar.date(byAdding: unit, value: -count, to: now).map { DateInterval(start: $0, end: now) }
        }
        return switch self {
        case .last30Days: back(.day, 30)
        case .last3Months: back(.month, 3)
        case .last6Months: back(.month, 6)
        case .last12Months: back(.month, 12)
        case .allTime: nil
        case .month(let year, let month):
            calendar.date(from: DateComponents(year: year, month: month)).flatMap { calendar.dateInterval(of: .month, for: $0) }
        }
    }

    var title: String {
        switch self {
        case .last30Days: String(localized: "Last 30 Days")
        case .last3Months: String(localized: "Last 3 Months")
        case .last6Months: String(localized: "Last 6 Months")
        case .last12Months: String(localized: "Last 12 Months")
        case .allTime: String(localized: "All Time")
        case .month: interval()?.start.formatted(.dateTime.month(.wide).year()) ?? ""
        }
    }

    // MARK: - Saved choice

    var rawValue: String {
        switch self {
        case .last30Days: "30d"
        case .last3Months: "3m"
        case .last6Months: "6m"
        case .last12Months: "12m"
        case .allTime: "all"
        case .month(let year, let month): "\(year)-\(month)"
        }
    }

    init?(rawValue: String) {
        if let span = Self.spans.first(where: { $0.rawValue == rawValue }) { self = span; return }
        let parts = rawValue.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
        self = .month(year: parts[0], month: parts[1])
    }
}
