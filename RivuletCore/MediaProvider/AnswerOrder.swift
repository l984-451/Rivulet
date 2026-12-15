// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// Orders a store's answers by when they were asked for. Fetches overlap and answer out of
/// order: the row asked for last stands, whichever answers last. An answer is still taken
/// while a newer question is out, because that question may never be answered.
nonisolated struct AnswerOrder<Key: Hashable> {
    private var last = 0
    private var held: [Key: Int] = [:]

    func acceptedTicket(for key: Key) -> Int? { held[key] }

    /// A ticket for a question about to be asked.
    mutating func ask() -> Int {
        last += 1
        return last
    }

    /// Whether the answer to `ticket` may replace what `key` holds; notes it when it may.
    mutating func takes(_ ticket: Int, for key: Key) -> Bool {
        if let current = held[key], current > ticket { return false }
        held[key] = ticket
        return true
    }
}
