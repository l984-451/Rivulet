import Testing
import UIKit
@testable import Rivulet

@MainActor
struct HeroCreditsViewTests {
    @Test func creditsReflowWhenButtonsLeaveLessSpace() throws {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let credits = HeroCreditsView(frame: .zero)
        host.addSubview(credits)
        let narrow = credits.leadingAnchor.constraint(equalTo: host.trailingAnchor, constant: -220)
        NSLayoutConstraint.activate([
            credits.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -80),
            credits.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -115)
        ])
        credits.setCredits(cast: [person("Sam Neill")], directors: [person("Jane Campion")])
        host.layoutIfNeeded()
        let cast = try #require(visibleLabels(in: credits).first { $0.text?.contains("Sam Neill") == true })
        let director = try #require(visibleLabels(in: credits).first { $0.text?.contains("Jane Campion") == true })
        let line = director.bounds.height
        #expect(line > 0)
        #expect(cast.bounds.width == 410)
        #expect(director.bounds.width == 410)

        narrow.isActive = true
        host.setNeedsLayout()
        host.layoutIfNeeded()
        #expect(director.bounds.width == 140)
        #expect(director.bounds.height > line)
        #expect(cast.bounds.height > line)
        #expect(cast.lineBreakMode == .byTruncatingTail)
        #expect(credits.frame.maxY == host.bounds.height - 115)

        narrow.isActive = false
        host.setNeedsLayout()
        host.layoutIfNeeded()
        #expect(director.bounds.width == 410)
        #expect(director.bounds.height == line)
    }

    @Test func blankDirectorNamesAreOmitted() throws {
        let credits = HeroCreditsView(frame: .zero)
        credits.setCredits(directors: [
            person(""), person(" John Francis Daley "), person(" \t\n"), person("Jonathan Goldstein")
        ])
        let director = try #require(visibleLabels(in: credits).first)
        #expect(director.text == String(localized: "Director") + " John Francis Daley, Jonathan Goldstein")

        credits.setCredits(directors: [person(""), person(" \t\n")])
        #expect(director.isHidden)
        #expect(director.text == nil)
    }

    @Test(arguments: [MediaKind.movie, .episode, .show, .season])
    func sharedHeroCredits(kind: MediaKind) async throws {
        let provider = StubMediaProvider(id: UUID().uuidString)
        let credited = try detail(provider, kind, id: "credited", directors: [person("Jane Campion")])
        let next = try detail(provider, kind, id: "next", directors: [])
        provider.detailResultFor = { [ref = credited.item.ref] in $0 == ref ? credited : next }
        MediaProviderRegistry.shared.register(provider)
        defer { MediaProviderRegistry.shared.unregister(providerID: provider.id) }

        let chrome = MediaDetailChromeView()
        chrome.item = credited.item
        try await waitUntil { chrome.isContentReady }
        let credits = try #require(descendants(of: chrome).compactMap { $0 as? HeroCreditsView }.first)
        let starring = String(localized: "Starring ") + "Sam Neill"
        let director = String(localized: "Director") + " Jane Campion"
        let expected = kind == .movie || kind == .episode ? [starring, director] : [starring]
        #expect(Set(visibleLabels(in: credits).compactMap(\.text)) == Set(expected))

        chrome.item = next.item
        #expect(visibleLabels(in: credits).isEmpty)
        try await waitUntil { chrome.isContentReady }
        #expect(visibleLabels(in: credits).compactMap(\.text) == [starring])
    }

    @Test func episodePageKeepsLongDirectorCreditClearOfActions() async throws {
        let provider = StubMediaProvider(id: UUID().uuidString)
        let directors = (1...12).map { person("Alexandra Montgomery \($0)") }
        let episode = try detail(provider, .episode, id: "episode", directors: directors)
        provider.detailResult = episode
        MediaProviderRegistry.shared.register(provider)
        defer { MediaProviderRegistry.shared.unregister(providerID: provider.id) }

        let page = MediaItemDetailPageViewController(item: episode.item, seriesTitle: nil, onPlay: { _, _ in })
        let view = try #require(page.view)
        view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let credits = try #require(descendants(of: view).compactMap { $0 as? HeroCreditsView }.first)
        try await waitUntil { !visibleLabels(in: credits).isEmpty }
        view.layoutIfNeeded()

        let director = try #require(visibleLabels(in: credits).first)
        #expect(director.text == String(localized: "Director") + " " + directors.map(\.name).joined(separator: ", "))
        #expect(director.numberOfLines == 2)
        #expect(director.lineBreakMode == .byTruncatingTail)
        let frame = director.convert(director.bounds, to: view)
        #expect(view.bounds.contains(frame))
        #expect(frame.width > 0)
        #expect(abs(frame.height - 65) <= 1)
        let buttons = descendants(of: view).compactMap { $0 as? FocusableActionButton }
        try #require(!buttons.isEmpty)
        for button in buttons {
            let action = button.convert(button.bounds, to: view)
            #expect(!action.isEmpty)
            #expect(action.maxX + 10 <= frame.minX || frame.maxX + 10 <= action.minX)
        }
    }

    private func detail(_ provider: StubMediaProvider, _ kind: MediaKind, id: String,
                        directors: [MediaPerson]) throws -> MediaItemDetail {
        let item = MediaItem(
            ref: MediaItemRef(providerID: provider.id, itemID: id), kind: kind, title: id,
            sortTitle: nil, overview: nil, year: nil, runtime: nil,
            parentRef: nil, grandparentRef: nil, episodeNumber: 1, seasonNumber: 1, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil)
        let rating = try #require(MediaRating(8, source: MediaRating.detailSource))
        return MediaItemDetail(
            item: item, tagline: nil, genres: [], studios: [], cast: [person("Sam Neill")], directors: directors, writers: [],
            chapters: [], mediaSources: [], trailerURL: nil, contentRating: nil, ratings: [rating],
            nextEpisode: nil, collections: [])
    }

    private func visibleLabels(in credits: HeroCreditsView) -> [UILabel] {
        descendants(of: credits).compactMap { $0 as? UILabel }.filter { !$0.isHidden }
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private func person(_ name: String) -> MediaPerson {
        MediaPerson(id: name, name: name, role: nil, imageURL: nil)
    }
}
