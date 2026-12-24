// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  Extras.swift
//  Rivulet
//
//  Small surprises behind Settings > Easter Eggs. What sets each one off is kept only as a
//  salted digest, so the triggers are not readable here; `ExtrasLayers` draws them.
//

import CryptoKit
import Foundation

nonisolated enum Extra: String, Sendable, CaseIterable {
    case swim, roll, tilt, flip, snow, sparks, rain, bats
}

@MainActor
enum Extras {
    private static let searches: [String: Extra] = [
        "f2873c976d0d144c05e05b45": .swim, "027d2a1f3b02a9769a1ec1e5": .swim,
        "ef5bdcf035bfa171b9fe987a": .roll, "c4b7d5f51c5281b1c5d61f64": .roll,
        "596eb016e4aa1ef7b86400ca": .tilt,
        "153c7da7d404e38219b0a66b": .flip, "664df128487c584b17322d1f": .flip,
        "f088e67c68fbff35b34d16b8": .snow,
        "b3bac3ed8d8987f68a38df16": .sparks,
        "20d8733528396455cb79a56a": .rain, "92151a3812dceb6ecba44ba9": .rain,
    ]
    private static let days: [String: Extra] = [
        "3f51a535d4383808e6e3a61e": .snow, "0f4ba50bda6a2f2725db1585": .snow,
        "0ab5a1f023a7f6ac69562d3d": .sparks, "c78fb4e6d77be1161f8b15cf": .sparks,
        "3280f8871dc0afd6bb0cff3c": .bats,
    ]
    /// The remote's and a keyboard's sequence (ending in two buttons), and the touch one (swipes only).
    nonisolated static let sequences: Set<String> = ["7ea131c86901e09cf08a6d50", "0598338dbb1aa58eed4ec34b"]
    /// A sequence's directions, and its directions plus the first button.
    nonisolated static let prefixes: Set<String> = ["0598338dbb1aa58eed4ec34b", "d1698fe80480d67a6d998a21"]

    nonisolated static func digest(_ kind: String, _ text: String) -> String {
        SHA256.hash(data: Data("rv1:\(kind):\(text)".utf8)).map { String(format: "%02x", $0) }.joined().prefix(24)
            .description
    }

    /// Lowercased letters and digits, single-spaced.
    nonisolated static func normalized(_ query: String) -> String {
        String(query.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
    }

    private static var lastSearch = ""

    /// The extra a search sets off, once per distinct query.
    static func searched(_ query: String) -> Extra? {
        let text = normalized(query)
        defer { lastSearch = text }
        guard EasterEggs.enabled, text != lastSearch else { return nil }
        return searches[digest("s", text)]
    }

    private static var shownToday: Set<String> = []

    /// Today's seasonal extra, once per launch.
    static func seasonal(on date: Date = Date(), calendar: Calendar = .current) -> Extra? {
        #if DEBUG
        // `-ExtrasPlay <name>` plays one on the first call.
        if let name = UserDefaults.standard.string(forKey: "ExtrasPlay"), shownToday.insert("debug").inserted {
            return Extra(rawValue: name)
        }
        #endif
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard EasterEggs.enabled, let month = parts.month, let day = parts.day else { return nil }
        let key = digest("d", String(format: "%02d-%02d", month, day))
        guard let extra = days[key], shownToday.insert(key).inserted else { return nil }
        return extra
    }
}

/// Watches directional input for a sequence in `Extras.sequences`: u, d, l, r, and b and a for
/// the two buttons. `accepts` is the lengths a source can enter.
@MainActor
final class SequenceWatcher {
    enum Input: Character { case up = "u", down = "d", left = "l", right = "r", b = "b", a = "a" }

    private let accepts: [Int]
    private let sequences: Set<String>
    private let prefixes: Set<String>
    private var recent = ""
    private var last = Date.distantPast

    init(accepts: [Int], sequences: Set<String> = Extras.sequences, prefixes: Set<String> = Extras.prefixes) {
        self.accepts = accepts
        self.sequences = sequences
        self.prefixes = prefixes
    }

    /// True when button `input` would carry a sequence on, so the press should not also act.
    func continues(_ input: Input, at now: Date = Date()) -> Bool {
        guard input == .b || input == .a, EasterEggs.enabled, now.timeIntervalSince(last) <= 2 else { return false }
        return (0..<recent.count).contains { prefixes.contains(Extras.digest("k", String(recent.suffix($0 + 1)))) }
    }

    /// True when `input` completes a sequence. A pause of 2 s starts over.
    func note(_ input: Input, at now: Date = Date()) -> Bool {
        if now.timeIntervalSince(last) > 2 { recent = "" }
        last = now
        recent.append(input.rawValue)
        recent = String(recent.suffix(accepts.max() ?? 0))
        guard EasterEggs.enabled,
              accepts.contains(where: { recent.count >= $0 && sequences.contains(Extras.digest("k", String(recent.suffix($0)))) })
        else { return false }
        recent = ""
        return true
    }
}
