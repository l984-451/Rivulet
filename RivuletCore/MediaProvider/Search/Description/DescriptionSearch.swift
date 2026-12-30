// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation
import NaturalLanguage

/// Finds the title someone describes instead of names ("submarine mutiny movie with Denzel
/// Washington"). The libraries' own names, genres and plots are compared on the device; servers are
/// asked only for their lists and for who is in what.
actor DescriptionSearch {
    static let shared = DescriptionSearch()

    /// A server to look in. `libraryIDs` nil is every library.
    struct Source: Sendable {
        let provider: any MediaProvider
        var libraryIDs: Set<String>?
    }

    static let resultLimit = 12
    /// Titles compared at most, shared by the servers, newest first: a guard for the memory of an Apple TV.
    private static let titleLimit = 20_000
    private static let pageSize = 500
    private static let indexLifetime: TimeInterval = 600
    /// For a list some server failed to give in full.
    private static let partialLifetime: TimeInterval = 20
    private static let nameLookupLimit = 6
    /// Measured: nonsense stays under this against 1,500 titles, a real description's best title does not.
    private static let closeEnough: Float = 0.55

    private var store: TitleVectorStore
    private let makeModel: @Sendable () -> TitleMeaningModel?
    private var model: TitleMeaningModel?
    private var index: (key: String, expires: Date, value: DescriptionIndex, isEnglish: Bool)?
    private var loading: (id: UUID, key: String, task: Task<(DescriptionIndex, isComplete: Bool), Never>)?
    /// Goes up when the search page goes away, so an answer still on its way starts no reading.
    private var pauses = 0
    private var embedding: Task<Void, Never>?
    /// The titles each phrase's people are in, nil inside for a phrase that is nobody's name.
    private var credits: [String: Set<MediaItemRef>?] = [:]

    init(store: TitleVectorStore = TitleVectorStore(),
         makeModel: @escaping @Sendable () -> TitleMeaningModel? = { TitleMeaningModel.isSupported ? TitleMeaningModel() : nil }) {
        self.store = store
        self.makeModel = makeModel
    }

    /// Three words or more, two of them saying something: "the pig that herds sheep".
    nonisolated static func isDescription(_ query: String) -> Bool {
        DescriptionIndex.plainWords(query).count > 2 && Set(DescriptionIndex.words(query)).count > 1
    }

    /// Whether guesses belong next to `titles`: not when one is named like the whole query.
    nonisolated static func isWanted(_ query: String, titles: [MediaItem]) -> Bool {
        isDescription(query) && !titles.contains {
            ($0.kind == .movie || $0.kind == .show) && SearchRank.of($0, query: query) >= .wordPrefix
        }
    }

    /// The best guesses, best first: right away by words, then once more by meaning if the titles
    /// still had to be read for that.
    @MainActor func guesses(for query: String, in sources: [Source]) -> AsyncStream<[MediaItem]> {
        // Each profile may see other titles.
        let account = PlexUserProfileManager.shared.selectedUser.map { String($0.id) } ?? ""
        return AsyncStream { continuation in
            let task = Task {
                await answer(query, in: sources, account: account) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The search page went away: stop reading titles and let the model go.
    func pause() {
        pauses += 1
        embedding?.cancel()
        embedding = nil
        model = nil
        store.save()
    }

    // MARK: - Answering

    private func answer(_ query: String, in sources: [Source], account: String,
                        yield: @Sendable ([MediaItem]) -> Void) async {
        let pausesBefore = pauses
        guard Self.isDescription(query), let (key, index, isEnglish) = await index(for: sources, account: account),
              !Task.isCancelled else { return }
        let (cast, plot) = await people(in: query, index: index, key: key, sources: sources)
        guard !Task.isCancelled else { return }
        let usesMeaning = isEnglish && pauses == pausesBefore && Self.mayBeEnglish(query)
        if let likeness = usesMeaning ? likeness(to: plot, in: index) : nil {
            return yield(byMeaning(plot, likeness, in: index, cast: cast))
        }
        yield(unique(index.best(plot, only: cast, limit: Self.resultLimit * 2)))
        guard usesMeaning, let reading = startReading(index) else { return }
        await reading.value
        guard !Task.isCancelled, pauses == pausesBefore, let likeness = likeness(to: plot, in: index) else { return }
        yield(byMeaning(plot, likeness, in: index, cast: cast))
    }

    private func byMeaning(_ query: String, _ likeness: [Float], in index: DescriptionIndex, cast: Set<Int>?) -> [MediaItem] {
        let isClose = cast != nil || likeness.contains { $0 >= Self.closeEnough }
        return unique(index.best(query, likeness: isClose ? likeness : nil, only: cast, limit: Self.resultLimit * 2))
    }

    /// One card for a title that several servers or libraries have.
    private func unique(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return Array(items.filter { seen.insert("\($0.kind)|\(SearchRank.normalized($0.title))|\($0.year ?? 0)").inserted }
            .prefix(Self.resultLimit))
    }

    // MARK: - Titles

    private func index(for sources: [Source], account: String) async -> (key: String, DescriptionIndex, isEnglish: Bool)? {
        var key = account
        for source in sources {
            key += await "|\(source.provider.id)/\(source.provider.accountID ?? "")" + (source.libraryIDs.map { ":" + $0.sorted().joined(separator: ",") } ?? "")
        }
        if let index, index.key == key, Date() < index.expires {
            return (key, index.value, index.isEnglish)
        }
        if loading?.key != key {
            loading?.task.cancel()
            loading = (UUID(), key, Task {
                let (items, isComplete) = await Self.titles(in: sources)
                return (DescriptionIndex(items), isComplete)
            })
        }
        guard let current = loading else { return nil }
        let (value, isComplete) = await current.task.value
        // The first one back stores it, unless another account or list took over meanwhile.
        if loading?.id == current.id {
            loading = nil
            index = nil
            guard !value.items.isEmpty else { return nil }
            credits = [:]
            embedding?.cancel()
            embedding = nil
            index = (key, Date() + (isComplete ? Self.indexLifetime : Self.partialLifetime), value, Self.isEnglish(value.items))
        }
        guard let index, index.key == key else { return nil }
        return (key, index.value, index.isEnglish)
    }

    /// Every movie and show with a plot. What a server fails to give is left out, and not complete.
    private static func titles(in sources: [Source]) async -> ([MediaItem], isComplete: Bool) {
        let share = titleLimit / max(1, sources.count)
        return await withTaskGroup(of: (Int, [MediaItem], Bool).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    guard let all = try? await source.provider.libraries() else { return (index, [], false) }
                    let libraries = all.filter {
                        [.movies, .shows, .mixed].contains($0.kind) && source.libraryIDs?.contains($0.id) ?? true
                    }
                    var items: [MediaItem] = []
                    var isComplete = true
                    // A page of each library in turn, so a large one leaves room for the others.
                    var pages = libraries.map { ($0, Page(offset: 0, limit: pageSize)) }
                    while !pages.isEmpty, items.count < share, !Task.isCancelled {
                        let (library, page) = pages.removeFirst()
                        guard let result = try? await source.provider.items(in: library, sort: .addedAtDesc, page: page) else {
                            isComplete = false
                            continue
                        }
                        items += result.items.filter { ($0.kind == .movie || $0.kind == .show) && !($0.overview ?? "").isEmpty }
                        if let next = result.nextPage { pages.append((library, next)) }
                    }
                    return (index, Array(items.prefix(share)), isComplete)
                }
            }
            let lists = await group.reduce(into: [Int: ([MediaItem], Bool)]()) { $0[$1.0] = ($1.1, $1.2) }
            var seen = Set<MediaItemRef>()
            return (sources.indices.flatMap { lists[$0]?.0 ?? [] }.filter { seen.insert($0.ref).inserted },
                    lists.values.allSatisfy(\.1))
        }
    }

    // MARK: - People

    /// The titles of the people `query` names, nil when it names nobody, and the query without those
    /// names: a plot set in Washington is not about Denzel. With several people, the titles they
    /// share, or all of them when they share none.
    private func people(in query: String, index: DescriptionIndex, key: String, sources: [Source]) async -> (cast: Set<Int>?, plot: String) {
        let names = Self.possibleNames(in: query, isKnown: index.knows)
        let missing = names.filter { credits[$0] == nil }
        var known = credits
        await withTaskGroup(of: (String, Set<MediaItemRef>?, Bool).self) { group in
            for name in missing {
                group.addTask {
                    let (found, isComplete) = await Self.credits(of: name, in: sources)
                    return (name, found, isComplete)
                }
            }
            for await (name, found, isComplete) in group where !Task.isCancelled {
                known[name] = .some(found)
                // An answer a server failed to give is asked again next time, and one for another
                // profile is not kept.
                if isComplete, self.index?.key == key { credits[name] = .some(found) }
            }
        }
        var found: [Set<Int>] = []
        var plot = " " + DescriptionIndex.plainWords(query).joined(separator: " ") + " "
        // The full name first: taking "bean" out alone would leave "sean".
        for name in names.sorted(by: { $0.count > $1.count }) {
            let titles = Set(((known[name] ?? nil) ?? []).compactMap(index.position))
            guard !titles.isEmpty else { continue }
            found.append(titles)
            plot = plot.replacingOccurrences(of: " \(name) ", with: " ")
        }
        guard let first = found.first else { return (nil, query) }
        let shared = found.dropFirst().reduce(first) { $0.intersection($1) }
        return (shared.isEmpty ? found.reduce(into: Set()) { $0.formUnion($1) } : shared, plot)
    }

    /// Two words side by side, and single words no title or plot has ("dicaprio").
    nonisolated static func possibleNames(in query: String, isKnown: (String) -> Bool) -> [String] {
        let words = DescriptionIndex.plainWords(query)
        let pairs = zip(words, words.dropFirst()).filter { pair in
            [pair.0, pair.1].allSatisfy { $0.count > 1 && !DescriptionIndex.isFiller($0) && $0.contains(where: \.isLetter) }
        }.map { "\($0) \($1)" }
        let single = words.filter { $0.count > 3 && !DescriptionIndex.isFiller($0) && !isKnown($0) }
        // A name tends to come last: "a movie with ...".
        return Array((single + pairs.reversed()).prefix(nameLookupLimit))
    }

    /// Who is called `name`: in full, or by last name when it is one word. Nil when nobody is.
    private static func credits(of name: String, in sources: [Source]) async -> (Set<MediaItemRef>?, isComplete: Bool) {
        await withTaskGroup(of: (Set<MediaItemRef>?, Bool).self) { group in
            for source in sources {
                group.addTask {
                    guard let all = try? await source.provider.people(named: name) else { return (nil, false) }
                    let people = all.filter {
                        let words = DescriptionIndex.plainWords($0.name)
                        return name.contains(" ") ? words.joined(separator: " ") == name : words.last == name
                    }
                    var refs = Set<MediaItemRef>()
                    var isComplete = true
                    for person in people.prefix(3) {
                        if let titles = try? await source.provider.filmography(of: person) {
                            refs.formUnion(titles.map(\.item.ref))
                        } else { isComplete = false }
                    }
                    return (people.isEmpty ? nil : refs, isComplete)
                }
            }
            return await group.reduce((nil, true)) { all, next in
                (next.0.map { (all.0 ?? []).union($0) } ?? all.0, all.1 && next.1)
            }
        }
    }

    // MARK: - Meaning

    /// How close each title is to `query`, nil until every title has been read.
    private func likeness(to query: String, in index: DescriptionIndex) -> [Float]? {
        guard let vectors = store.vectors(for: index.items.map(DescriptionIndex.meaningText)),
              let asked = loadModel()?.query(query) else { return nil }
        return vectors.map { TitleMeaningModel.likeness($0, asked) }
    }

    private func loadModel() -> TitleMeaningModel? {
        if model == nil { model = makeModel() }
        return model
    }

    /// Reads the titles that have no vector yet, one at a time in the background.
    private func startReading(_ index: DescriptionIndex) -> Task<Void, Never>? {
        if let embedding { return embedding }
        guard loadModel() != nil else { return nil }
        let task = Task(priority: .utility) {
            // A canceled reading may already have a successor.
            defer { if !Task.isCancelled { embedding = nil } }
            for (count, item) in index.items.enumerated() {
                let text = DescriptionIndex.meaningText(item)
                guard !Task.isCancelled else { return }
                guard !store.has(text) else { continue }
                guard let vector = model?.vector(text) else { return }
                store.add(vector, for: text)
                if count.isMultiple(of: 200) { store.save() }
                await Task.yield()
            }
            // Another profile's titles stay until there are too many.
            if store.count > Self.titleLimit { store.keep(only: index.items.map(DescriptionIndex.meaningText)) }
            store.save()
        }
        embedding = task
        return task
    }

    /// The model reads English; other libraries and searches go by words alone.
    private static func isEnglish(_ items: [MediaItem]) -> Bool {
        let sample = items.prefix(40).compactMap(\.overview).joined(separator: " ")
        return NLLanguageRecognizer.dominantLanguage(for: sample) == .english
    }

    /// Short texts are hard to place, so only a clear other language counts.
    private static func mayBeEnglish(_ query: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(query)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return true }
        return best.key == .english || best.value < 0.9
    }
}
