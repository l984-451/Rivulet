// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import Foundation
import Testing

#if os(iOS)
@testable import Rivulet_iOS
private typealias Playback = IOSPlexPlayback
#elseif os(macOS)
@testable import Rivulet_Mac
private typealias Playback = MacPlexPlayback
#endif

@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct NativePlaybackLoadingTests {
    enum Suspension: CaseIterable { case tracks, session, engine }
    enum Interruption: CaseIterable { case exit, replacement, reusedSession }

    @MainActor
    private final class Gate {
        let entered = AsyncStream<Void>.makeStream()
        let released = AsyncStream<Void>.makeStream()
        var used = false

        func waitOnce() async {
            guard !used else { return }
            used = true
            entered.continuation.yield(())
            for await _ in released.stream { break }
        }

        func waitUntilEntered() async {
            for await _ in entered.stream { break }
        }

        func release() { released.continuation.finish() }
    }

    @Test("An online trailer's address keeps the query in its key")
    func directPlayURLKeepsKeyQuery() throws {
        let url = try #require(PlexSession.directPlayURL(
            serverURL: "http://10.0.0.2:32400", token: "t", partKey: "/services/iva/assets/1/video.mp4?fmt=4&bitrate=1500"))
        #expect(url.path == "/services/iva/assets/1/video.mp4")
        #expect(url.query()?.hasPrefix("fmt=4&bitrate=1500&X-Plex-Token=t") == true)
    }

    @Test(arguments: Suspension.allCases, Interruption.allCases)
    func interruptedLoadCannotAdvanceOrRetireTheReplacement(_ suspension: Suspension, _ interruption: Interruption) async throws {
        let original = try request(key: "first", session: "old-session")
        let replacement = try request(key: "second", session: "new-session")
        let backend = Backend(replacement: replacement)
        let gate = Gate()
        var events: [String] = []
        backend.select = { request in
            events.append("tracks:\(request.id)")
            if suspension == .tracks { await gate.waitOnce() }
        }
        backend.open = { request in
            events.append("session:\(request.id)")
            if suspension == .session { await gate.waitOnce() }
        }
        let nextEngine = AsyncStream<Void>.makeStream()
        defer { nextEngine.continuation.finish(); gate.release() }
        let playback = Playback(request: original, plex: backend,
                                queue: PlayQueue(entries: [original.item, replacement.item], startingAt: 0)) { _, request, _, _ in
            events.append("engine:\(request.id)")
            if suspension == .engine { await gate.waitOnce() }
            if request.id == replacement.id { nextEngine.continuation.yield(()) }
        }
        var idleEvents = 0
        let observation = playback.player.$state.dropFirst().sink { if $0 == .idle { idleEvents += 1 } }
        defer { observation.cancel(); playback.end() }
        let initialLoad = Task { await playback.begin() }
        await gate.waitUntilEntered()
        switch interruption {
        case .exit:
            playback.end()
        case .replacement:
            playback.playEntry(at: 1)
            for await _ in nextEngine.stream { break }
        case .reusedSession:
            await playback.begin()
        }
        let eventsBeforeRelease = events
        let stopsBeforeRelease = backend.stoppedSessions.count
        let idleBeforeRelease = idleEvents
        gate.release()
        await initialLoad.value

        #expect(events == eventsBeforeRelease, "The obsolete load must not advance to another operation")
        if interruption == .reusedSession {
            #expect(backend.stoppedSessions.count == stopsBeforeRelease)
        } else {
            #expect(backend.stoppedSessions.contains("old-session"))
            #expect(!backend.stoppedSessions.contains("new-session"))
        }
        if interruption != .exit {
            #expect(idleEvents == idleBeforeRelease, "An obsolete load must not stop the replacement player")
        } else if suspension == .engine {
            #expect(idleEvents > idleBeforeRelease, "An engine load returning after exit must be stopped")
        }
    }

    #if os(iOS)
    @Test(arguments: [false, true])
    func preRollsKeepThePreparedMovieAcrossFailureSkipAndExit(_ closesDuringClip: Bool) async throws {
        let defaults = UserDefaults.standard
        let keys = [CinemaExtras.countKey, CinemaExtras.preRollsKey]
        let previousValues = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previousValues) { defaults.set(value, forKey: key) }
        }
        defaults.set(0, forKey: CinemaExtras.countKey)
        defaults.set(true, forKey: CinemaExtras.preRollsKey)

        var movie = try request(key: "feature", session: "movie-session")
        movie.item.type = "movie"
        let backend = Backend(replacement: movie)
        let clips = try JSONDecoder().decode([PlexMetadata].self, from: Data("""
            [
              {"ratingKey":"unusable","type":"clip","title":"Unusable","Media":[{"id":1,"Part":[{"id":1,"key":"/unusable.mp4"}]}]},
              {"ratingKey":"first","type":"clip","title":"First","Media":[{"id":2,"Part":[{"id":2,"key":"/first.mp4"}]}]},
              {"ratingKey":"second","type":"clip","title":"Second","Media":[{"id":3,"Part":[{"id":3,"key":"/second.mp4"}]}]}
            ]
            """.utf8))
        let clipLoaded = AsyncStream<String>.makeStream()
        var movieLoads: [String] = []
        var movieSessions: [String] = []
        backend.open = { movieSessions.append($0.id) }
        let playback = Playback(request: movie, plex: backend) { _, request, _, _ in
            movieLoads.append(request.id)
        }
        playback.fetchCinemaClips = { request, count, playPreRolls in
            #expect(request.id == movie.id)
            #expect(count == 0)
            #expect(playPreRolls)
            return clips
        }
        playback.loadCinemaClip = { _, url, _ in
            if url.lastPathComponent == "unusable.mp4" { throw URLError(.cannotDecodeContentData) }
            clipLoaded.continuation.yield(url.lastPathComponent)
        }
        let playing = Task { await playback.begin() }
        defer {
            playback.end()
            playing.cancel()
            clipLoaded.continuation.finish()
        }

        var loaded = clipLoaded.stream.makeAsyncIterator()
        #expect(await loaded.next() == "first.mp4")
        #expect(playback.cinemaClip?.ratingKey == "first")
        #expect(movieSessions.isEmpty)
        if closesDuringClip {
            playback.end()
            await playing.value
            #expect(movieLoads.isEmpty)
            #expect(movieSessions.isEmpty)
            return
        }

        let skipFirst = try #require(playback.cinemaSkipAction)
        skipFirst.action()
        #expect(await loaded.next() == "second.mp4")
        skipFirst.action()
        await Task.yield()
        #expect(playback.cinemaClip?.ratingKey == "second")
        try #require(playback.cinemaSkipAction).action()
        await playing.value

        #expect(playback.cinemaClip == nil)
        #expect(movieLoads == [movie.id])
        #expect(movieSessions == [movie.id])
        #expect(playback.request.transcodeSessionID == movie.transcodeSessionID)
    }
    #endif

    /// The first clip never finishes opening; the second can't be prepared (Mac) or opened (iOS).
    @Test("Skip works while a clip is still opening, and a broken clip doesn't hold up the movie")
    func skipDropsAClipThatIsStillOpening() async throws {
        let defaults = UserDefaults.standard
        let keys = [CinemaExtras.countKey, CinemaExtras.preRollsKey]
        let previousValues = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previousValues) { defaults.set(value, forKey: key) }
        }
        defaults.set(0, forKey: CinemaExtras.countKey)
        defaults.set(true, forKey: CinemaExtras.preRollsKey)

        var movie = try request(key: "feature", session: "movie-session")
        movie.item.type = "movie"
        let clips = try JSONDecoder().decode([PlexMetadata].self, from: Data("""
            [{"ratingKey":"slow","type":"clip","Media":[{"id":1,"Part":[{"id":1,"key":"/slow.mp4"}]}]},
             {"ratingKey":"broken","type":"clip","Media":[{"id":2,"Part":[{"id":2,"key":"/broken.mp4"}]}]}]
            """.utf8))
        let slow = try request(key: "slow", session: "slow-session")
        let gate = Gate()
        let movieLoaded = AsyncStream<Void>.makeStream()
        let backend = Backend(replacement: movie)
        backend.prepare = { item in
            if item.ratingKey == "broken" { throw URLError(.badServerResponse) }
            return slow
        }
        var movieLoads = 0
        let playback = Playback(request: movie, plex: backend) { _, request, _, _ in
            guard request.item.ratingKey == "feature" else { return await gate.waitOnce() }
            movieLoads += 1
            movieLoaded.continuation.yield(())
        }
        playback.fetchCinemaClips = { _, count, preRolls in
            #expect(count == 0)
            #expect(preRolls)
            return clips
        }
        #if os(iOS)
        playback.loadCinemaClip = { _, url, _ in
            if url.lastPathComponent == "broken.mp4" { throw URLError(.cannotDecodeContentData) }
            await gate.waitOnce()
        }
        #endif
        let playing = Task { await playback.begin() }
        defer { gate.release(); playback.end(); playing.cancel() }

        await gate.waitUntilEntered()
        #expect(movieLoads == 0)
        #if os(iOS)
        try #require(playback.cinemaSkipAction).action()
        #else
        #expect(playback.isPlayingCinemaExtra)
        playback.advanceCinemaExtras()
        #endif
        for await _ in movieLoaded.stream { break }
        gate.release()
        await playing.value
        #expect(movieLoads == 1)
        #expect(playback.request.item.ratingKey == "feature")
    }

    private func request(key: String, session: String) throws -> PlexPlaybackRequest {
        let json = """
        {"ratingKey":"\(key)","type":"episode","title":"Test","duration":100000,
         "Media":[{"id":1,"Part":[{"id":1,"Stream":[{"id":11,"streamType":2,"codec":"aac","languageCode":"eng"}]}]}]}
        """
        let item = try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8))
        return PlexPlaybackRequest(item: item, url: URL(string: "https://media.invalid/video.m3u8")!, headers: [:],
                                   markers: [], serverURL: "https://media.invalid", token: "test", quality: .original,
                                   plan: .transcode(QualityStep(kbps: 4000, videoResolution: "1280x720")),
                                   sourceKbps: nil, mediaIndex: 0, transcodeSessionID: session)
    }

    @MainActor
    private final class Backend: PlayerBackend {
        let replacement: PlexPlaybackRequest
        var select: (PlexPlaybackRequest) async -> Void = { _ in }
        var open: (PlexPlaybackRequest) async -> Void = { _ in }
        var prepare: ((PlexMetadata) throws -> PlexPlaybackRequest)?
        var stoppedSessions: [String] = []
        init(replacement: PlexPlaybackRequest) { self.replacement = replacement }
        func upNextPlayback(for item: PlexMetadata, quality: StreamingQuality?, previous: PlexPlaybackRequest?) async throws -> PlexPlaybackRequest { try prepare?(item) ?? replacement }
        func featurePlayback(for item: PlexMetadata, version: VersionChoice, previous: PlexPlaybackRequest?) async throws -> PlexPlaybackRequest { replacement }
        func reloadedPlayback(of request: PlexPlaybackRequest, quality: StreamingQuality, plan: StreamPlan?, at time: TimeInterval, streams: TrackPicks?, forAirPlay: Bool) async throws -> PlexPlaybackRequest { replacement }
        func requestWithNewSubtitle(_ request: PlexPlaybackRequest, known: Set<Int>, at time: TimeInterval) async throws -> (request: PlexPlaybackRequest, trackID: Int)? { nil }
        func reportProgress(for request: PlexPlaybackRequest, time: TimeInterval, state: String) async -> ServerSessionChange? { nil }
        func markWatched(_ request: PlexPlaybackRequest) async {}
        func nextEpisode(after episode: PlexMetadata, in request: PlexPlaybackRequest) async -> PlexMetadata? { nil }
        func stopTranscode(_ request: PlexPlaybackRequest) async { if let id = request.transcodeSessionID { stoppedSessions.append(id) } }
        func openPlaySession(_ request: PlexPlaybackRequest) async -> ServerRefusal? { await open(request); return nil }
        func selectStream(_ picks: TrackPicks, in request: PlexPlaybackRequest) async { await select(request) }
        func artworkURL(for item: PlexMetadata, kind: PlexSession.ArtworkKind, width: Int, height: Int) -> URL? { nil }
        func imageURL(path: String?, width: Int, height: Int, serverID: String?) -> URL? { nil }
        func watchStateDidChange() async {}
    }
}
