// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  LiveChannelSearch.swift
//  Rivulet
//
//  Looking up a channel by name, call sign or number. Case, accents and the
//  separators providers put in names ("| NL |") are ignored. What a channel
//  airs is `LiveProgramSearch`'s. Data only; each app draws the results its own way.
//

import Foundation

nonisolated enum LiveChannelSearch {
    /// Most channels a page lists before Show All.
    static let shownLimit = 6

    /// The lineup prepared once for searching: a large IPTV lineup has tens of thousands of
    /// channels, and every keystroke searches it.
    struct Index: Sendable {
        fileprivate struct Entry: Sendable {
            let channel: UnifiedChannel
            let name: String
            let words: [Substring]
            let callSign: String
            let number: String?
        }
        fileprivate let entries: [Entry]

        init(_ channels: [UnifiedChannel]) {
            var seen = Set<String>()
            entries = channels.filter { seen.insert($0.id).inserted }.map { channel in
                let name = LiveChannelSearch.normalized(channel.name)
                return Entry(channel: channel, name: name, words: name.split(separator: " "),
                             callSign: channel.callSign.map(LiveChannelSearch.normalized) ?? "",
                             number: channel.channelNumber.map { LiveChannelSearch.normalized(String($0)) })
            }
        }
    }

    @concurrent static func indexInBackground(_ channels: [UnifiedChannel]) async -> Index { Index(channels) }

    @concurrent static func searchInBackground(_ query: String, in index: Index) async -> [UnifiedChannel] {
        search(query, in: index)
    }

    /// Lowercased, accents folded, every run of anything but letters and
    /// digits made one space.
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = ""
        out.reserveCapacity(folded.count)
        var pendingSpace = false
        for character in folded {
            if character.isLetter || character.isNumber {
                if pendingSpace && !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(character)
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    /// Channels for `query`, best first. Every word of the query must match; an empty query finds nothing.
    static func search(_ query: String, in index: Index, limit: Int = .max) -> [UnifiedChannel] {
        let query = normalized(query)
        let tokens = query.split(separator: " ")
        guard !tokens.isEmpty else { return [] }

        // Lower ranks first: the number or call sign itself, the whole name, a name starting with
        // the query, every word starting a word. Not the middle of a word, as library search.
        func rank(_ entry: Index.Entry) -> Int? {
            if entry.number == query || entry.callSign == query { return 0 }
            if entry.name == query { return 1 }
            if entry.name.hasPrefix(query) { return 2 }
            if tokens.allSatisfy({ token in entry.words.contains { $0.hasPrefix(token) } }) { return 3 }
            return nil
        }
        var ranked: [(rank: Int, position: Int, channel: UnifiedChannel)] = []
        for (position, entry) in index.entries.enumerated() {
            if let rank = rank(entry) { ranked.append((rank, position, entry.channel)) }
        }
        ranked.sort { ($0.rank, $0.position) < ($1.rank, $1.position) }
        return ranked.prefix(limit).map(\.channel)
    }
}
