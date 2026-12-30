// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

/// Which seasons of a show are ticked in the request list. All of them start ticked, so one press on
/// Request asks for the whole show.
nonisolated struct SeerrSeasonSelection: Equatable, Sendable {
    /// The seasons that can be requested, in order.
    let selectable: [Int]
    private(set) var checked: Set<Int>

    init(selectable: [Int]) {
        self.selectable = selectable
        checked = Set(selectable)
    }

    var count: Int { checked.count }
    var allChecked: Bool { !selectable.isEmpty && checked.count == selectable.count }

    /// What a request sends: the ticked seasons, in order.
    var numbers: [Int] { selectable.filter(checked.contains) }

    func isChecked(_ number: Int) -> Bool { checked.contains(number) }

    /// Ticks or unticks a season; one that can't be requested is ignored.
    mutating func toggle(_ number: Int) {
        guard selectable.contains(number) else { return }
        if checked.contains(number) { checked.remove(number) } else { checked.insert(number) }
    }

    /// All Seasons: unticks everything when all are ticked, else ticks every season that can be requested.
    mutating func toggleAll() {
        checked = allChecked ? [] : Set(selectable)
    }
}
