// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// The tokenizer `TitleMeaning` was trained with (BERT uncased): lowercased, accents folded,
/// punctuation on its own, and each word split into the longest pieces the vocabulary has.
nonisolated struct WordPiece: Sendable {
    private let ids: [String: Int32]
    private let unknown, start, end: Int32

    /// `vocabulary`: one piece a line, its line number the id.
    init?(vocabulary: String) {
        var ids: [String: Int32] = [:]
        for (id, piece) in vocabulary.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            ids[String(piece)] = Int32(id)
        }
        guard let unknown = ids["[UNK]"], let start = ids["[CLS]"], let end = ids["[SEP]"] else { return nil }
        (self.ids, self.unknown, self.start, self.end) = (ids, unknown, start, end)
    }

    /// The text's ids between the start and end marks, cut to `limit`.
    func encode(_ text: String, limit: Int) -> [Int32] {
        var out = [start]
        for word in Self.words(text) {
            out += pieces(of: word)
            if out.count >= limit - 1 { break }
        }
        return Array(out.prefix(limit - 1)) + [end]
    }

    private func pieces(of word: [Character]) -> [Int32] {
        guard word.count <= 100 else { return [unknown] }
        var out: [Int32] = []
        var from = 0
        while from < word.count {
            var to = word.count
            var found: Int32?
            while to > from {
                if let id = ids[(from > 0 ? "##" : "") + String(word[from..<to])] { found = id; break }
                to -= 1
            }
            guard let found else { return [unknown] }
            out.append(found)
            from = to
        }
        return out
    }

    private static func words(_ text: String) -> [[Character]] {
        let folded = text.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0.properties.generalCategory != .nonspacingMark }
        var words: [[Character]] = []
        var word: [Character] = []
        func close() { if !word.isEmpty { words.append(word); word = [] } }
        for scalar in folded {
            if scalar.properties.isWhitespace {
                close()
            } else if isPunctuation(scalar) || scalar.properties.isIdeographic {
                close()
                words.append([Character(scalar)])
            } else if scalar.properties.generalCategory != .control, scalar.properties.generalCategory != .format {
                word.append(Character(scalar))
            }
        }
        close()
        return words
    }

    /// Every ASCII symbol counts, as in the original.
    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return (33...47).contains(scalar.value) || (58...64).contains(scalar.value)
            || (91...96).contains(scalar.value) || (123...126).contains(scalar.value) }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation: return true
        default: return false
        }
    }
}
