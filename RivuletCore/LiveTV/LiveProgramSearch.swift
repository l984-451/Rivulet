// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  LiveProgramSearch.swift
//  Rivulet
//
//  Search over the loaded guide: one result per program title and start
//  time, with every channel airing it then. Local only, no source is asked: what
//  the guide has not loaded yet is not found. Data only; each app draws the
//  results its own way.
//

import Foundation

/// One airing of a program: when it starts, and every channel showing it then (a simulcast).
nonisolated struct LiveSearchResult: Identifiable, Sendable, Hashable {
    struct Airing: Sendable, Hashable {
        let program: UnifiedProgram
        let channel: UnifiedChannel
    }

    /// The normalized title and the start: one result per title and start time.
    let id: String
    /// The channels airing it at that start, in channel order. Never empty.
    let airings: [Airing]

    /// The airing the result is drawn from: the first channel in the lineup.
    var featured: Airing { airings[0] }
    /// The same program at the same time on other channels.
    var otherAirings: ArraySlice<Airing> { airings.dropFirst() }

    func isOnNow(at now: Date) -> Bool {
        featured.program.startTime <= now && featured.program.endTime > now
    }

    /// Starts after `now`. Neither this nor `isOnNow` once it has ended: a page left open keeps
    /// such a result out of both rows.
    func isUpcoming(at now: Date) -> Bool { featured.program.startTime > now }

    /// The result without `channelIDs`, nil when no other channel shows it.
    func leavingOut(channelIDs: Set<String>) -> LiveSearchResult? {
        let others = airings.filter { !channelIDs.contains($0.channel.id) }
        return others.isEmpty ? nil : LiveSearchResult(id: id, airings: others)
    }

    /// The Live TV card: the channel and what is on it while the featured airing is on, else the
    /// airing's start. `moreChannels` says how many other channels show it then.
    func card(now: Date = Date()) -> LiveCardItem {
        let featured = featured
        var card = isOnNow(at: now)
            ? LiveCardItem.channel(featured.channel, program: featured.program, section: "search|\(id)")
            : LiveCardItem.upcoming(featured.program, on: featured.channel, section: "search|\(id)")
        card.moreChannels = airings.count - 1
        card.marksOnNow = true
        return card
    }
}

nonisolated enum LiveProgramSearch {
    /// Most results a query returns.
    static let resultLimit = 40
    /// Most results a page given to Live TV alone shows (a search tab or scope); everything else
    /// keeps to `resultLimit`.
    static let liveTabLimit = 100

    /// What besides the title a search looks in. The title is always searched.
    struct Fields: OptionSet, Sendable, Hashable {
        let rawValue: Int
        /// The program's episode title (XMLTV `<sub-title>`).
        static let episodeTitles = Fields(rawValue: 1 << 0)
        /// The program's description (XMLTV `<desc>`).
        static let descriptions = Fields(rawValue: 1 << 1)

        static let episodeTitlesKey = "liveTVSearchEpisodeTitles"
        static let descriptionsKey = "liveTVSearchDescriptions"

        /// The user's choice. Episode titles are on by default: they are short and rarely match by
        /// accident. Descriptions are off: a short word matches many of them.
        @MainActor static var current: Fields {
            var fields: Fields = []
            if SettingsStore.bool(episodeTitlesKey, default: true) { fields.insert(.episodeTitles) }
            if SettingsStore.bool(descriptionsKey, default: false) { fields.insert(.descriptions) }
            return fields
        }
    }

    /// Where a result matched, best first: a title match outranks any other.
    enum MatchField: Int, Comparable, Sendable {
        case title, episodeTitle, description

        static func < (a: MatchField, b: MatchField) -> Bool { a.rawValue < b.rawValue }
    }

    /// The guide grouped by title, each searched text normalized once. Rebuilt when the guide or
    /// the fields change, not per query: normalizing every program on every keystroke is what
    /// this avoids.
    struct Index: Sendable {
        fileprivate struct IndexedAiring: Sendable {
            let airing: LiveSearchResult.Airing
            /// Normalized, and only when its field is searched.
            let episodeTitle: String?
            let description: String?
        }

        fileprivate struct Entry: Sendable {
            let normalized: String
            var airings: [IndexedAiring]
        }

        fileprivate let entries: [Entry]
        let fields: Fields
    }

    @concurrent static func indexInBackground(channels: [UnifiedChannel], epg: [String: [UnifiedProgram]],
                                              fields: Fields) async -> Index {
        index(channels: channels, epg: epg, fields: fields)
    }

    /// Airings in channel order, then guide order. A channel the lineup no longer lists, a
    /// placeholder and an empty event slot are left out. Each distinct text is normalized once:
    /// repeats carry the same title, episode title and description.
    static func index(channels: [UnifiedChannel], epg: [String: [UnifiedProgram]],
                      fields: Fields = []) -> Index {
        var seenChannels = Set<String>()
        var normalizedCache: [String: String] = [:]
        func normalized(_ text: String?) -> String? {
            guard let text, !text.isEmpty else { return nil }
            if let known = normalizedCache[text] { return known.isEmpty ? nil : known }
            let value = SearchRank.normalized(text)
            normalizedCache[text] = value
            return value.isEmpty ? nil : value
        }
        var positions: [String: Int] = [:]
        var entries: [Index.Entry] = []
        for channel in channels where seenChannels.insert(channel.id).inserted {
            for program in epg[channel.id] ?? [] {
                guard !program.id.contains(":placeholder:"), !program.isEmptySlot,
                      let title = normalized(program.displayTitle) else { continue }
                // An episode title that only repeats the title adds nothing to search.
                let episodeTitle = fields.contains(.episodeTitles)
                    ? normalized(program.subtitle).flatMap { $0 == title ? nil : $0 } : nil
                let description = fields.contains(.descriptions) ? normalized(program.description) : nil
                let airing = Index.IndexedAiring(airing: LiveSearchResult.Airing(program: program, channel: channel),
                                                 episodeTitle: episodeTitle, description: description)
                if let position = positions[title] {
                    entries[position].airings.append(airing)
                } else {
                    positions[title] = entries.count
                    entries.append(Index.Entry(normalized: title, airings: [airing]))
                }
            }
        }
        return Index(entries: entries, fields: fields)
    }

    /// Titles matching `query` from the start of a word, as library search matches, then the
    /// index's other fields. A title match keeps every airing; an episode title or description
    /// match keeps only the airings that matched (the one episode, not the whole series). Each
    /// start time is its own result; channels starting it at the same moment share one. Title
    /// matches come first, then episode titles, then descriptions; within each, what is on now,
    /// then the better match, then what starts sooner. Airings that have ended are dropped, so an
    /// index built a while ago still answers for `now`.
    static func search(_ query: String, in index: Index, now: Date = Date(),
                       limit: Int = resultLimit) -> [LiveSearchResult] {
        matches(query, in: index, now: now, limit: limit).map(\.result)
    }

    @concurrent static func searchInBackground(_ query: String, in index: Index, now: Date,
                                               limit: Int) async -> [LiveSearchResult] {
        search(query, in: index, now: now, limit: limit)
    }

    /// `search`, with where each result matched.
    static func matches(_ query: String, in index: Index, now: Date = Date(),
                        limit: Int = resultLimit) -> [(result: LiveSearchResult, field: MatchField)] {
        let q = SearchRank.normalized(query)
        guard !q.isEmpty else { return [] }

        struct Scored {
            let result: LiveSearchResult
            let field: MatchField
            let rank: SearchRank
            let onNow: Bool
            let order: Int
        }
        func rank(_ text: String?) -> SearchRank {
            text.map { SearchRank.of(normalizedName: $0, normalizedQuery: q) } ?? .none
        }
        var scored: [Scored] = []
        for (order, entry) in index.entries.enumerated() {
            var field = MatchField.title
            var best = rank(entry.normalized)
            // Only what has not ended, so a past episode's match cannot hide a later airing's.
            let airings = entry.airings.filter { $0.airing.program.endTime > now }
            var matching = airings
            if best < .wordPrefix {
                // The best field any airing matches in, and only the airings matching there.
                let byEpisode = airings.map { rank($0.episodeTitle) }
                let byDescription = airings.map { rank($0.description) }
                if let top = byEpisode.max(), top >= .wordPrefix {
                    field = .episodeTitle
                    best = top
                    matching = airings.indices.filter { byEpisode[$0] >= .wordPrefix }.map { airings[$0] }
                } else if let top = byDescription.max(), top >= .wordPrefix {
                    field = .description
                    best = top
                    matching = airings.indices.filter { byDescription[$0] >= .wordPrefix }.map { airings[$0] }
                } else {
                    continue
                }
            }
            for slot in bySlot(sortedAirings(matching.map(\.airing), now: now)) {
                let start = Int(slot[0].program.startTime.timeIntervalSince1970)
                let result = LiveSearchResult(id: "\(entry.normalized)|\(start)", airings: slot)
                scored.append(Scored(result: result, field: field, rank: best, onNow: result.isOnNow(at: now),
                                     order: order))
            }
        }
        scored.sort { a, b in
            if a.field != b.field { return a.field < b.field }
            if a.onNow != b.onNow { return a.onNow }
            if a.rank != b.rank { return a.rank > b.rank }
            let aStart = a.result.featured.program.startTime
            let bStart = b.result.featured.program.startTime
            if aStart != bStart { return aStart < bStart }
            return a.order < b.order
        }
        return scored.prefix(limit).map { ($0.result, $0.field) }
    }

    /// Sorted airings split where the start time changes: each run is one simulcast.
    private static func bySlot(_ sorted: [LiveSearchResult.Airing]) -> [[LiveSearchResult.Airing]] {
        var slots: [[LiveSearchResult.Airing]] = []
        for airing in sorted {
            if let last = slots.last?.first, last.program.startTime == airing.program.startTime {
                slots[slots.count - 1].append(airing)
            } else {
                slots.append([airing])
            }
        }
        return slots
    }

    /// Not yet ended, on now first, then by start; ties keep channel order.
    static func sortedAirings(_ airings: [LiveSearchResult.Airing], now: Date) -> [LiveSearchResult.Airing] {
        airings.enumerated()
            .filter { $0.element.program.endTime > now }
            .sorted { a, b in
                let aNow = a.element.program.startTime <= now
                let bNow = b.element.program.startTime <= now
                if aNow != bNow { return aNow }
                if a.element.program.startTime != b.element.program.startTime {
                    return a.element.program.startTime < b.element.program.startTime
                }
                return a.offset < b.offset
            }
            .map(\.element)
    }
}

/// One search page's view of the guide: keeps the index until the guide, the lineup or the chosen
/// fields change, so a query costs a pass over distinct titles, not the whole guide. Only what is
/// loaded is searched.
@MainActor
final class LiveProgramSearcher {
    /// What an index was built from.
    private struct IndexKey: Equatable {
        let guide: LiveTVDataStore.ProgramSearchToken
        let fields: LiveProgramSearch.Fields
    }

    private let store: LiveTVDataStore
    private var channelIndex: (key: LiveTVDataStore.ProgramSearchToken, value: LiveChannelSearch.Index)?
    private var index: (key: IndexKey, value: LiveProgramSearch.Index)?
    /// The build in flight. Searches that arrive meanwhile wait for it instead of starting their
    /// own, and an older build finishing late never replaces a newer index.
    private var building: (key: IndexKey, task: Task<LiveProgramSearch.Index, Never>)?

    init() {
        store = .shared
    }

    /// The guide holds something to search.
    private var hasGuide: Bool { !store.channels.isEmpty && !store.epg.isEmpty }

    /// Searches the fields the user chose in Settings; a change there rebuilds the index.
    func search(_ query: String, now: Date = Date(),
                limit: Int = LiveProgramSearch.resultLimit) async -> [LiveSearchResult] {
        guard hasGuide else { return [] }
        let key = IndexKey(guide: store.programSearchToken, fields: LiveProgramSearch.Fields.current)
        return await LiveProgramSearch.searchInBackground(query, in: await index(for: key), now: now, limit: limit)
    }

    /// Channels whose name, call sign or number matches, best first.
    func channels(_ query: String) async -> [UnifiedChannel] {
        guard !store.channels.isEmpty else { return [] }
        let key = store.programSearchToken
        if channelIndex?.key != key {
            let built = await LiveChannelSearch.indexInBackground(store.channels)
            channelIndex = (key, built)
        }
        guard let index = channelIndex?.value else { return [] }
        return await LiveChannelSearch.searchInBackground(query, in: index)
    }

    private func index(for key: IndexKey) async -> LiveProgramSearch.Index {
        if let index, index.key == key { return index.value }
        if let building, building.key == key { return await building.task.value }
        let (channels, epg) = (store.channels, store.epg)
        let task = Task { await LiveProgramSearch.indexInBackground(channels: channels, epg: epg, fields: key.fields) }
        building = (key, task)
        let built = await task.value
        if building?.key == key {
            index = (key, built)
            building = nil
        }
        return built
    }
}

extension LiveTVDataStore {
    /// Changes whenever the guide or lineup does, to know when a cached `LiveProgramSearch.Index`
    /// is stale. The lineup is compared by size and ends: a reload that keeps both also replaces
    /// the guide, which moves `epgGeneration`.
    struct ProgramSearchToken: Equatable, Sendable {
        let epgGeneration: Int
        let channelCount: Int
        let firstChannelID: String?
        let lastChannelID: String?
    }

    var programSearchToken: ProgramSearchToken {
        ProgramSearchToken(epgGeneration: epgGeneration, channelCount: channels.count,
                           firstChannelID: channels.first?.id, lastChannelID: channels.last?.id)
    }
}
