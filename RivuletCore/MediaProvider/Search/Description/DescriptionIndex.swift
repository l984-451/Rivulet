// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// The titles a description is compared with, by the words of their name, genres and plot.
nonisolated struct DescriptionIndex: Sendable {
    let items: [MediaItem]
    private let postings: [String: [(title: Int, count: Float)]]
    private let lengths: [Float]
    private let averageLength: Float
    private let positions: [MediaItemRef: Int]

    init(_ items: [MediaItem]) {
        var postings: [String: [(title: Int, count: Float)]] = [:]
        var lengths: [Float] = []
        for (index, item) in items.enumerated() {
            // The name and the genres say more than a word of the plot.
            let genres = (item.genres ?? []).joined(separator: " ")
            let words = Self.words("\(item.title) \(item.title) \(genres) \(genres) \(item.overview ?? "")")
            for (word, count) in Dictionary(words.map { ($0, 1) }, uniquingKeysWith: +) {
                postings[word, default: []].append((index, Float(count)))
            }
            lengths.append(Float(words.count))
        }
        self.items = items
        self.postings = postings
        self.lengths = lengths
        averageLength = max(1, lengths.reduce(0, +) / Float(max(1, lengths.count)))
        positions = Dictionary(items.enumerated().map { ($1.ref, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// What `TitleMeaningModel` reads for a title.
    static func meaningText(_ item: MediaItem) -> String {
        "\(item.title). \((item.genres ?? []).joined(separator: ", ")). \(item.overview ?? "")"
    }

    func position(of ref: MediaItemRef) -> Int? { positions[ref] }

    func knows(_ word: String) -> Bool { postings[Self.stem(word)] != nil }

    /// The best titles for `query`, best first: by shared words, and by meaning when `likeness`
    /// (one value a title) is there. `only` limits them to these titles.
    func best(_ query: String, likeness: [Float]? = nil, only: Set<Int>? = nil, limit: Int) -> [MediaItem] {
        let words = Set(Self.words(query))
        var scores: [Int: Float] = [:]
        var shared: [Int: Int] = [:]
        for word in words {
            guard let found = postings[word] else { continue }
            // BM25: a rare word counts more, and so does a word in a short text.
            let holders = Float(found.count) + 0.5
            let rarity: Float = log(1 + (Float(items.count) - holders + 1) / holders)
            for (title, count) in found {
                let length: Float = 0.25 + 0.75 * lengths[title] / averageLength
                scores[title, default: 0] += rarity * count * 2.2 / (count + 1.2 * length)
                shared[title, default: 0] += 1
            }
        }
        // One word in common says little on its own.
        if likeness == nil, only == nil { scores = scores.filter { shared[$0.key, default: 0] > 1 } }

        // Two rankings joined by place, since their scores do not compare.
        var joined: [Int: Float] = [:]
        func add(_ ranking: [Int], weight: Float) {
            for (place, title) in ranking.enumerated() { joined[title, default: 0] += weight / Float(20 + place) }
        }
        add(scores.keys.sorted { (scores[$0]!, $1) > (scores[$1]!, $0) }, weight: 1)
        if let likeness { add(likeness.indices.sorted { (likeness[$0], $1) > (likeness[$1], $0) }, weight: 1.5) }
        for title in only ?? [] where joined[title] == nil { joined[title] = 0 }
        return joined.filter { only?.contains($0.key) ?? true }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(limit).map { items[$0.key] }
    }

    // MARK: - Words

    /// Words that say nothing about a title, "movie" and "show" among them.
    private static let filler: Set<String> = [
        "a", "an", "the", "of", "in", "on", "at", "to", "and", "or", "with", "where", "who", "whose", "that", "this",
        "is", "are", "was", "be", "by", "for", "from", "into", "one", "movie", "film", "show", "they", "them", "their",
        "it", "its", "he", "his", "she", "her", "up", "out", "about", "something", "plays", "like", "starring", "when"
    ]

    /// The words that carry meaning, lowercased, without endings such as -ing and -s.
    static func words(_ text: String) -> [String] {
        plainWords(text).filter { !filler.contains($0) }.map(stem)
    }

    static func isFiller(_ word: String) -> Bool { filler.contains(word) }

    /// Every word, lowercased and accents folded; "santa's" is "santa".
    static func plainWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'s\\b", with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let endings = [("sses", "ss"), ("ies", "y"), ("ing", ""), ("ers", "er"), ("ed", ""), ("es", "e"), ("s", "")]

    /// Close enough to put "fights", "fighting" and "fight" together.
    static func stem(_ word: String) -> String {
        var word = word
        for (ending, replacement) in endings
        where word.hasSuffix(ending) && word.count - ending.count >= 3 && !word.hasSuffix("ss") {
            word = word.dropLast(ending.count) + replacement
            break
        }
        if word.count > 4, let last = word.last, word.dropLast().last == last, last != "l", last != "s" { word.removeLast() }
        return word.count > 4 && word.hasSuffix("e") ? String(word.dropLast()) : word
    }
}
