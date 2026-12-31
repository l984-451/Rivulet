// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class DescriptionSearchTests: XCTestCase {
    private func title(_ name: String, _ plot: String?, genres: [String] = [], kind: MediaKind = .movie,
                       provider: String = "stub", year: Int? = nil) -> MediaItem {
        MediaItem(ref: MediaItemRef(providerID: provider, itemID: name), kind: kind, title: name, sortTitle: nil,
                  overview: plot, year: year, runtime: nil, parentRef: nil, grandparentRef: nil, episodeNumber: nil,
                  seasonNumber: nil, childProgress: nil,
                  userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
                  artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
                  parentArtwork: nil, grandparentArtwork: nil, genres: genres)
    }

    private lazy var movies = [
        title("Babe", "A pig raised by sheepdogs learns to herd sheep.", genres: ["Family"]),
        title("Crimson Tide", "On a submarine, a young officer stages a mutiny.", genres: ["Thriller"]),
        title("The Hunt for Red October", "A Soviet submarine captain defects.", genres: ["Thriller"]),
        title("Jingle All the Way", "A father looks for a toy on Christmas Eve.", genres: ["Comedy"]),
        title("Troy", "The siege of Troy by the Greeks.", genres: ["Action"]),
        title("Black Beauty", "The life of a horse in England.", genres: ["Drama"])
    ]

    private func provider(_ items: [MediaItem], id: String = "stub") -> StubMediaProvider {
        let provider = StubMediaProvider(id: id)
        provider.libraryList = [MediaLibrary(id: "1", providerID: id, title: "Movies", kind: .movies)]
        provider.itemsByLibrary = ["1": items]
        return provider
    }

    /// By words alone, so the answer does not hang on the model.
    private func search(model: @escaping @Sendable () -> TitleMeaningModel? = { nil }) -> DescriptionSearch {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).bin")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return DescriptionSearch(store: TitleVectorStore(file: file), makeModel: model)
    }

    private func answers(_ query: String, _ search: DescriptionSearch, _ providers: [StubMediaProvider],
                         libraryIDs: Set<String>? = nil) async -> [[String]] {
        var out: [[String]] = []
        for await items in search.guesses(for: query, in: providers.map { .init(provider: $0, libraryIDs: libraryIDs) }) {
            out.append(items.map(\.title))
        }
        return out
    }

    func test_isWanted_forDescriptions_notForNamesOrShortQueries() {
        XCTAssertTrue(DescriptionSearch.isWanted("the pig that herds sheep", titles: []))
        XCTAssertFalse(DescriptionSearch.isWanted("troy", titles: []))
        XCTAssertFalse(DescriptionSearch.isWanted("the movie about", titles: []))
        XCTAssertFalse(DescriptionSearch.isWanted("hunt for red", titles: movies), "a title is named like it")
    }

    func test_findsATitleByItsPlot() async {
        let found = await answers("the pig that herds sheep", search(), [provider(movies)])
        XCTAssertEqual(found.first?.first, "Babe")
    }

    func test_oneSharedWordIsNoGuess() async {
        let found = await answers("purple submarine dinosaur karaoke", search(), [provider(movies)])
        XCTAssertEqual(found, [[]])
    }

    func test_aPersonLimitsTheGuessesToTheirTitles() async {
        let plex = provider(movies)
        plex.filmographies = ["Sean Bean": [movies[4], movies[5]], "Denzel Washington": [movies[1]]]
        let search = search()
        let christmas = await answers("that christmas movie with sean bean", search, [plex])
        XCTAssertEqual(christmas.first.map(Set.init), ["Troy", "Black Beauty"])
        let horse = await answers("the horse movie with sean bean", search, [plex])
        XCTAssertEqual(horse.first, ["Black Beauty", "Troy"])
        let surname = await answers("submarine mutiny with washington", search, [plex])
        XCTAssertEqual(surname.first, ["Crimson Tide"])
    }

    func test_aPersonsNameIsNotLookedForInPlots() async {
        let equalizer = title("The Equalizer 2", "A Washington driver avenges Denzel.")
        let plex = provider(movies + [equalizer])
        plex.filmographies = ["Denzel Washington": [equalizer, movies[1]]]
        let found = await answers("mutiny movie with denzel washington", search(), [plex])
        XCTAssertEqual(found.first, ["Crimson Tide", "The Equalizer 2"])
    }

    func test_aLastNameNoPlotHas_doesNotLeaveTheFirstNameBehind() async {
        let sean = title("Sean Sean", "A horse called Sean.")
        let plex = provider([sean, title("Black Beauty", "The life of a beautiful horse in England.")])
        plex.filmographies = ["Sean Bean": plex.itemsByLibrary["1"]!]
        let found = await answers("england horse movie with sean bean", search(), [plex])
        XCTAssertEqual(found.first, ["Black Beauty", "Sean Sean"])
    }

    func test_aNameIsLookedUpOnce() async {
        let plex = provider(movies)
        let search = search()
        _ = await answers("christmas movie with sean bean", search, [plex])
        _ = await answers("christmas movie with sean bean", search, [plex])
        XCTAssertEqual(plex.peopleRequests.filter { $0 == "sean bean" }.count, 1)
        XCTAssertEqual(plex.itemsRequests.count, 1)
    }

    func test_hiddenLibrariesStayOut() async {
        let found = await answers("the pig that herds sheep", search(), [provider(movies)], libraryIDs: ["other"])
        XCTAssertEqual(found, [])
    }

    func test_aTitleOnTwoServersIsOneGuess_andAFailedServerIsLeftOut() async {
        let down = provider([], id: "down")
        down.librariesError = URLError(.timedOut)
        let second = provider([title("Babe", "A pig learns to herd sheep.", provider: "second")], id: "second")
        let found = await answers("the pig that herds sheep", search(), [down, provider(movies), second])
        XCTAssertEqual(found.first, ["Babe"])
    }

    func test_aFailedNameLookup_isAskedAgain() async {
        let plex = provider(movies)
        plex.filmographies = ["Sean Bean": [movies[5]]]
        plex.peopleError = URLError(.timedOut)
        let search = search()
        let failed = await answers("sheep movie with sean bean", search, [plex])
        XCTAssertNotEqual(failed.first, ["Black Beauty"])
        plex.peopleError = nil
        let found = await answers("sheep movie with sean bean", search, [plex])
        XCTAssertEqual(found.first, ["Black Beauty"])
    }

    func test_leavingSearchMidway_readsNoTitles() async {
        let asked = expectation(description: "the model is loaded")
        asked.isInverted = true
        let search = search(model: { asked.fulfill(); return nil })
        let plex = provider(movies)
        plex.onItems = { await search.pause() }
        _ = await answers("the pig that herds sheep", search, [plex])
        await fulfillment(of: [asked], timeout: 0.2)
    }

    func test_possibleNames() {
        let known: Set = ["christmas", "toy", "con", "man"]
        XCTAssertEqual(DescriptionSearch.possibleNames(in: "Christmas movie with Sean Bean", isKnown: known.contains),
                       ["sean", "bean", "sean bean"])
        XCTAssertEqual(DescriptionSearch.possibleNames(in: "dicaprio plays a con man", isKnown: known.contains),
                       ["dicaprio", "con man"])
    }

    func test_stem_putsFormsOfAWordTogether() {
        XCTAssertEqual(Set(["fight", "fights", "fighting"].map(DescriptionIndex.stem)).count, 1)
        XCTAssertEqual(DescriptionIndex.words("Santa’s clumsy sons"), ["santa", "clumsy", "son"])
    }

    // MARK: - The model

    func test_tokenizer_matchesTheOriginal() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "TitleMeaningVocab", withExtension: "txt"))
        let tokenizer = try XCTUnwrap(WordPiece(vocabulary: String(contentsOf: url, encoding: .utf8)))
        XCTAssertEqual(tokenizer.encode("Amélie's don't-stop “café” 東京 WALL·E 3:10!", limit: 128),
                       [101, 25285, 1005, 1055, 2123, 1005, 1056, 1011, 2644, 1523, 7668, 1524, 1879, 1755, 2813, 1087,
                        1041, 1017, 1024, 2184, 999, 102])
        XCTAssertEqual(tokenizer.encode("one two three", limit: 3).count, 3)
    }

    func test_model_putsTheRightTitleFirst_withoutSharedWords_andKeepsWhatItRead() async throws {
        let model = try XCTUnwrap(TitleMeaningModel())
        let plots = movies.compactMap { model.vector(DescriptionIndex.meaningText($0)) }
        let asked = try XCTUnwrap(model.query("undersea warship crew rebels against its captain"))
        let likeness = plots.map { TitleMeaningModel.likeness($0, asked) }
        XCTAssertEqual(likeness.firstIndex(of: likeness.max()!), 1)

        let found = await answers("farm animal does a dog's job", search(model: { TitleMeaningModel() }), [provider(movies)])
        XCTAssertEqual(found.count, 2, "by words at once, then by meaning")
        XCTAssertEqual(found.last?.first, "Babe")
    }

    func test_store_readsBackWhatItSaved() {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        let vector = (0..<TitleMeaningModel.width).map { Int8($0 % 200 - 100) }
        var store = TitleVectorStore(file: file)
        store.add(vector, for: "a")
        store.add(vector, for: "b")
        store.keep(only: ["a"])
        store.save()
        var again = TitleVectorStore(file: file)
        XCTAssertEqual(again.vectors(for: ["a"]), [vector])
        XCTAssertNil(again.vectors(for: ["a", "b"]))
    }
}
