// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  TraktTests.swift
//  RivuletTests
//
//  Trakt: the tokens a reply gives, the item each server's playback is sent
//  as, the scrobbles a player's reports turn into, the device sign-in's
//  answers, and a refresh that keeps the rotated token.
//

import Combine
import XCTest
import os
@testable import Rivulet

private final class FakeTrakt: URLProtocol {
    struct RecordedRequest {
        let line: String
        let auth: String?
        let body: [String: Any]
        let query: String?
    }

    typealias Reply = (Int, String)
    private struct State {
        var replies: [String: Reply] = [:]
        var replySequence: [String: [Reply]] = [:]
        var requests: [RecordedRequest] = []
        var onRequest: ((RecordedRequest) -> Void)?
    }

    nonisolated(unsafe) private static let lock = OSAllocatedUnfairLock<State>(initialState: State())

    static var replies: [String: Reply] {
        get { lock.withLock { $0.replies } }
        set { lock.withLock { $0.replies = newValue } }
    }
    static var replySequence: [String: [Reply]] {
        get { lock.withLock { $0.replySequence } }
        set { lock.withLock { $0.replySequence = newValue } }
    }
    static var requests: [RecordedRequest] {
        get { lock.withLock { $0.requests } }
    }
    static var onRequest: ((RecordedRequest) -> Void)? {
        get { lock.withLock { $0.onRequest } }
        set { lock.withLock { $0.onRequest = newValue } }
    }

    static func reset() { lock.withLock { $0 = State() } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let line = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
        let query = request.url?.query
        var data = Data()
        if let direct = request.httpBody {
            data = direct
        } else if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let record = RecordedRequest(line: line, auth: request.value(forHTTPHeaderField: "Authorization"),
                                     body: body, query: query)
        let handler = Self.lock.withLock { state -> ((RecordedRequest) -> Void)? in
            state.requests.append(record)
            return state.onRequest
        }
        handler?(record)

        let reply = Self.lock.withLock { state -> Reply in
            let queryKey = query.map { "\(line)?\($0)" } ?? line
            let sequenceKey = state.replySequence[queryKey] == nil ? line : queryKey
            if var queued = state.replySequence[sequenceKey], !queued.isEmpty {
                let next = queued.removeFirst()
                state.replySequence[sequenceKey] = queued
                return next
            }
            return state.replies[queryKey] ?? state.replies[line] ?? (404, "")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Tokens kept in memory, as the Keychain keeps them in the app.
private final class TokenBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<TraktTokens?>(initialState: nil)
    var tokens: TraktTokens? {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    func storeIfCurrent(_ expected: TraktTokens, _ new: TraktTokens?) -> TraktTokenUpdate {
        lock.withLock { stored in
            guard stored == expected else { return .changed(stored) }
            stored = new
            return .stored(new)
        }
    }
}

private actor TestGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        let current = waiting
        waiting = []
        current.forEach { $0.resume() }
    }
}

@MainActor
final class TraktTests: XCTestCase {
    private var box: TokenBox!

    override func setUp() {
        super.setUp()
        FakeTrakt.reset()
        box = TokenBox()
    }

    private func client(accountGeneration: @escaping @Sendable () async -> Int = { 0 }) -> TraktClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeTrakt.self]
        let box = box!
        return TraktClient(session: URLSession(configuration: configuration), clientID: { "id" }, clientSecret: { "secret" },
                           load: { box.tokens }, save: { box.tokens = $0 },
                           compareAndSave: { expected, fresh in box.storeIfCurrent(expected, fresh) },
                           accountGeneration: accountGeneration)
    }

    private func fresh(_ access: String = "a1", refresh: String = "r1") -> TraktTokens {
        TraktTokens(access: access, refresh: refresh, expiresAt: Date().addingTimeInterval(86400))
    }

    private func movieList(_ title: String) -> String {
        """
        [{"movie":{"title":"\(title)","year":1995,"ids":{"tmdb":949}}}]
        """
    }

    // MARK: - Tokens

    func test_tokens_fromAReply_expireAfterTheirLifetime() throws {
        let tokens = try XCTUnwrap(TraktTokens.from(["access_token": "a", "refresh_token": "r", "expires_in": 86400,
                                                      "created_at": 1_000_000]))
        XCTAssertEqual(tokens.expiresAt, Date(timeIntervalSince1970: 1_086_400))
        XCTAssertTrue(tokens.needsRefresh(now: Date(timeIntervalSince1970: 1_083_000)))
        XCTAssertFalse(tokens.needsRefresh(now: Date(timeIntervalSince1970: 1_000_000)))
        XCTAssertEqual(TraktTokens.decode(tokens.encoded), tokens)
    }

    // MARK: - Items

    private func metadata(_ json: String) -> PlexMetadata {
        try! JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8))
    }

    private func mediaItem(_ id: String, providerID: String, kind: MediaKind = .movie, title: String = "Heat",
                           ids: [String: String], grandparentRef: MediaItemRef? = nil,
                           seasonNumber: Int? = nil, episodeNumber: Int? = nil) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: providerID, itemID: id), kind: kind, title: title,
            sortTitle: nil, overview: nil, year: 1995, runtime: 1000,
            parentRef: nil, grandparentRef: grandparentRef, episodeNumber: episodeNumber,
            seasonNumber: seasonNumber, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil, externalIDs: ids)
    }

    private func downloadRequest(_ metadata: PlexMetadata, providerID: String, item: MediaItem) -> PlexPlaybackRequest {
        var request = PlexPlaybackRequest(
            item: metadata, url: URL(string: "file:///tmp/download.mp4")!, headers: [:], markers: [],
            serverURL: "", token: "", quality: .original, plan: .original, sourceKbps: nil,
            mediaIndex: 0, transcodeSessionID: nil, measuredKbps: nil, measuredAt: nil, startTime: nil)
        request.downloadProviderID = providerID
        request.downloadItem = item
        return request
    }

    func test_movie_goesByItsIDs_andNotWithout() async {
        let movie = metadata(#"{"ratingKey":"1","type":"movie","title":"Heat","year":1995,"Guid":[{"id":"imdb://tt0113277"},{"id":"tmdb://949"}]}"#)
        let item = await TraktScrobbleItem.make(for: movie) { [:] }
        XCTAssertEqual(item?.kind, .movie(ids: ["imdb": "tt0113277", "tmdb": "949"]))
        let body = item?.body["movie"] as? [String: any Sendable]
        XCTAssertEqual((body?["ids"] as? [String: any Sendable])?["tmdb"] as? Int, 949)
        XCTAssertEqual(body?["title"] as? String, "Heat")

        let bare = metadata(#"{"ratingKey":"2","type":"movie","title":"Home Video"}"#)
        let none = await TraktScrobbleItem.make(for: bare) { [:] }
        XCTAssertNil(none)
    }

    func test_episode_ownIDsFirst_elseTheShowsWithSeasonAndNumber() async {
        let withIDs = metadata(#"{"ratingKey":"3","type":"episode","parentIndex":1,"index":2,"Guid":[{"id":"tvdb://349232"}]}"#)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let own = await TraktScrobbleItem.make(for: withIDs) { asked.withLock { $0 += 1 }; return ["tmdb": "1"] }
        XCTAssertEqual(own?.kind, .episode(ids: ["tvdb": "349232"]))
        XCTAssertEqual(asked.withLock { $0 }, 0)

        let xtream = metadata(#"{"ratingKey":"e|70|702","type":"episode","parentIndex":1,"index":2,"grandparentTitle":"The Wire"}"#)
        let byShow = await TraktScrobbleItem.make(for: xtream) { ["TMDB": "1438", "Zap2it": "x"] }
        XCTAssertEqual(byShow?.kind, .showEpisode(showIDs: ["tmdb": "1438"], season: 1, number: 2))
        let body = byShow?.body
        XCTAssertEqual((body?["episode"] as? [String: any Sendable])?["number"] as? Int, 2)
        XCTAssertEqual((body?["show"] as? [String: any Sendable])?["title"] as? String, "The Wire")
    }

    // MARK: - Scrobbles

    private let episode = #"{"ratingKey":"9","type":"episode","duration":1000000,"Guid":[{"id":"tvdb://5"}]}"#

    func test_reports_becomeStartAndStop_onlyOnChanges() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in true })
        let item = metadata(episode)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 100)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 110)
        scrobbler.report(item, server: .jellyfin, state: .buffering, at: 120)
        scrobbler.report(item, server: .jellyfin, state: .paused, at: 500)
        scrobbler.report(item, server: .jellyfin, state: .paused, at: 500)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 500)
        scrobbler.report(item, server: .jellyfin, state: .stopped, at: 900)
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start", "POST /scrobble/stop",
                                                        "POST /scrobble/start", "POST /scrobble/stop"])
        XCTAssertEqual(FakeTrakt.requests.map { $0.body["progress"] as? Double }, [10, 50, 50, 90])
        XCTAssertEqual(FakeTrakt.requests.first?.auth, "Bearer a1")
    }

    func test_nothingIsSent_signedOut_switchedOff_orForATrailer() async {
        box.tokens = fresh()
        let off = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { $0 != .plex })
        off.report(metadata(episode), server: .plex, state: .playing, at: 100)
        let signedOut = TraktScrobbler(client: client(), isSignedIn: { false }, isOn: { _ in true })
        signedOut.report(metadata(episode), server: .emby, state: .playing, at: 100)
        let trailer = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in true })
        trailer.report(metadata(#"{"ratingKey":"t","type":"clip","duration":90000}"#), server: .plex, state: .playing, at: 1)
        await off.drain(); await signedOut.drain(); await trailer.drain()
        XCTAssertTrue(FakeTrakt.requests.isEmpty)
    }

    func test_theNextItem_stopsTheOneBefore() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in true })
        scrobbler.report(metadata(episode), server: .plex, state: .playing, at: 950)
        let next = #"{"ratingKey":"10","type":"episode","duration":1000000,"Guid":[{"id":"tvdb://6"}]}"#
        scrobbler.report(metadata(next), server: .plex, state: .playing, at: 0)
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start", "POST /scrobble/stop", "POST /scrobble/start"])
        XCTAssertEqual(FakeTrakt.requests.map { $0.body["progress"] as? Double }, [95, 95, 0])
        let ids = FakeTrakt.requests.map { (($0.body["episode"] as? [String: Any])?["ids"] as? [String: Any])?["tvdb"] as? Int }
        XCTAssertEqual(ids, [5, 5, 6])
    }

    func test_stopBelowOnePercent_stillClosesAStartedSession() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in true })
        let item = metadata(episode)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 0)
        scrobbler.report(item, server: .jellyfin, state: .stopped, at: 1)
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start", "POST /scrobble/stop"])
        XCTAssertEqual(FakeTrakt.requests.map { $0.body["progress"] as? Double }, [0, 0.1])
    }

    func test_optOutWhileShowIDsLoad_skipsOldStartAndAllowsANewOne() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}")]
        let gate = TestGate()
        let enabled = OSAllocatedUnfairLock(initialState: true)
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in
            enabled.withLock { $0 }
        })
        let item = metadata(#"{"ratingKey":"e","type":"episode","duration":1000000,"parentIndex":1,"index":2}"#)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 100) {
            await gate.wait()
            return ["tvdb": "5"]
        }
        scrobbler.report(item, server: .jellyfin, state: .buffering, at: 105)
        enabled.withLock { $0 = false }
        await gate.open()
        await scrobbler.drain()
        XCTAssertTrue(FakeTrakt.requests.isEmpty)

        enabled.withLock { $0 = true }
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 110) {
            await gate.wait()
            return ["tvdb": "5"]
        }
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start"])
    }

    func test_stopRestart_sameItem_oldStartCannotInvalidateNewSession() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let gate = TestGate()
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in
            checks.withLock {
                $0 += 1
                return $0 <= 4 || $0 >= 7 // Reject only the old start and stop at checks 5 and 6.
            }
        })
        let item = metadata(#"{"ratingKey":"e","type":"episode","duration":1000000,"parentIndex":1,"index":2}"#)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 100) {
            await gate.wait()
            return ["tvdb": "5"]
        }
        scrobbler.report(item, server: .jellyfin, state: .stopped, at: 110)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 120) { ["tvdb": "5"] }
        await gate.open()
        for _ in 0..<100 where checks.withLock({ $0 }) < 6 { await Task.yield() }
        XCTAssertGreaterThanOrEqual(checks.withLock { $0 }, 6)

        scrobbler.report(item, server: .jellyfin, state: .playing, at: 130) { ["tvdb": "5"] }
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start"])
    }

    func test_accountChangeWhileShowIDsLoad_neverSendsTheOldItemWithNewTokens() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let gate = TestGate()
        let account = OSAllocatedUnfairLock(initialState: 1)
        let client = client(accountGeneration: { account.withLock { $0 } })
        let scrobbler = TraktScrobbler(client: client, isSignedIn: { true }, isOn: { _ in true }, account: {
            account.withLock { $0 }
        })
        let item = metadata(#"{"ratingKey":"e","type":"episode","duration":1000000,"parentIndex":1,"index":2}"#)
        scrobbler.report(item, server: .jellyfin, state: .playing, at: 100) {
            await gate.wait()
            return ["tvdb": "5"]
        }
        account.withLock { $0 = 2 }
        box.tokens = fresh("a2", refresh: "r2")
        await gate.open()
        await scrobbler.drain()
        XCTAssertTrue(FakeTrakt.requests.isEmpty)

        scrobbler.report(item, server: .jellyfin, state: .playing, at: 110) {
            await gate.wait()
            return ["tvdb": "5"]
        }
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start"])
        XCTAssertEqual(FakeTrakt.requests.first?.auth, "Bearer a2")
    }

    func test_sameOfflineRatingKeyOnJellyfinAndEmby_keepsProviderIdentity() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let jellyfin = StubMediaProvider(id: "jellyfin:a", kind: .jellyfin)
        let emby = StubMediaProvider(id: "emby:b", kind: .emby)
        let providers: [String: any MediaProvider] = [jellyfin.id: jellyfin, emby.id: emby]
        let seenKinds = OSAllocatedUnfairLock<[MediaProviderKind]>(initialState: [])
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { kind in
            seenKinds.withLock { $0.append(kind) }
            return true
        }, providerForID: { providers[$0] })
        let metadata = metadata(#"{"ratingKey":"9","type":"movie","duration":1000000,"title":"Heat"}"#)
        let firstItem = mediaItem("9", providerID: jellyfin.id, ids: ["tmdb": "949"])
        let secondItem = mediaItem("9", providerID: emby.id, title: "Other", ids: ["tmdb": "950"])
        let first = downloadRequest(metadata, providerID: jellyfin.id, item: firstItem)
        let second = downloadRequest(metadata, providerID: emby.id, item: secondItem)

        scrobbler.report(first, state: .playing, at: 100)
        scrobbler.report(second, state: .playing, at: 100)
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start", "POST /scrobble/stop",
                                                        "POST /scrobble/start"])
        let ids = FakeTrakt.requests.map {
            (($0.body["movie"] as? [String: Any])?["ids"] as? [String: Any])?["tmdb"] as? Int
        }
        XCTAssertEqual(ids, [949, 949, 950])
        let kinds = seenKinds.withLock { $0 }
        XCTAssertTrue(kinds.contains(.jellyfin) && kinds.contains(.emby))
        XCTAssertTrue(kinds.allSatisfy { $0 != .plex })

        let plexOnly = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { $0 == .plex },
                                      providerForID: { providers[$0] })
        plexOnly.report(first, state: .playing, at: 100)
        await plexOnly.drain()
        XCTAssertEqual(FakeTrakt.requests.count, 3)
    }

    func test_offlineEpisodeWithoutResolvableShowIDs_isSkipped() async {
        box.tokens = fresh()
        let provider = StubMediaProvider(id: "jellyfin:a", kind: .jellyfin)
        let seenKinds = OSAllocatedUnfairLock<[MediaProviderKind]>(initialState: [])
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { kind in
            seenKinds.withLock { $0.append(kind) }
            return true
        }, providerForID: { $0 == provider.id ? provider : nil })
        let show = MediaItemRef(providerID: provider.id, itemID: "show")
        let item = mediaItem("e", providerID: provider.id, kind: .episode, title: "Episode", ids: [:],
                             grandparentRef: show, seasonNumber: 1, episodeNumber: 2)
        let metadata = metadata(#"{"ratingKey":"e","type":"episode","duration":1000000}"#)
        let request = downloadRequest(metadata, providerID: provider.id, item: item)
        scrobbler.report(request, state: .playing, at: 100)
        await scrobbler.drain()
        XCTAssertTrue(FakeTrakt.requests.isEmpty)
        XCTAssertEqual(provider.playbackCalls, ["detail(show)"])
        let kinds = seenKinds.withLock { $0 }
        XCTAssertFalse(kinds.isEmpty)
        XCTAssertTrue(kinds.allSatisfy { $0 == .jellyfin })
    }

    // MARK: - Sign-in and refresh

    func test_devicePoll_readsTraktsAnswers_andSavesTheTokens() async {
        let code = TraktDeviceCode(deviceCode: "d", userCode: "ABCD1234", verificationURL: URL(string: "https://trakt.tv/activate")!,
                                   expiresIn: 600, interval: 5)
        XCTAssertEqual(code.activationURL.absoluteString, "https://trakt.tv/activate/ABCD1234")
        let client = client()
        FakeTrakt.replies["POST /oauth/device/token"] = (400, "")
        let pending = await client.poll(code)
        FakeTrakt.replies["POST /oauth/device/token"] = (429, "")
        let slow = await client.poll(code)
        FakeTrakt.replies["POST /oauth/device/token"] = (418, "")
        let denied = await client.poll(code)
        FakeTrakt.replies["POST /oauth/device/token"] = (200, #"{"access_token":"a","refresh_token":"r","expires_in":86400}"#)
        let done = await client.poll(code)
        XCTAssertEqual(pending, .pending)
        XCTAssertEqual(slow, .slowDown)
        XCTAssertEqual(denied, .failed)
        guard case .signedIn(let tokens) = done else { return XCTFail("not signed in") }
        XCTAssertEqual(box.tokens, tokens)
        XCTAssertEqual(FakeTrakt.requests.last?.body["client_secret"] as? String, "secret")
    }

    func test_anExpiredToken_isRefreshedFirst_andTheRotatedOneKept() async {
        box.tokens = TraktTokens(access: "old", refresh: "r1", expiresAt: Date().addingTimeInterval(60))
        FakeTrakt.replies = [
            "POST /oauth/token": (200, #"{"access_token":"new","refresh_token":"r2","expires_in":86400}"#),
            "GET /users/settings": (200, #"{"user":{"username":"viewer"}}"#),
        ]
        let name = await client().username()
        XCTAssertEqual(name, "viewer")
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /oauth/token", "GET /users/settings"])
        XCTAssertEqual(FakeTrakt.requests.first?.body["refresh_token"] as? String, "r1")
        XCTAssertEqual(FakeTrakt.requests.last?.auth, "Bearer new")
        XCTAssertEqual(box.tokens?.refresh, "r2")
    }

    func test_aRefusedRefresh_signsOut_butTokensBeingCheckedAreNeverRefreshed() async {
        box.tokens = TraktTokens(access: "old", refresh: "r1", expiresAt: Date().addingTimeInterval(60))
        FakeTrakt.replies = ["POST /oauth/token": (401, #"{"error":"invalid_grant"}"#), "GET /users/settings": (401, "")]
        let checked = await client().username(with: TraktTokens(access: "x", refresh: "y", expiresAt: Date()))
        XCTAssertNil(checked)
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["GET /users/settings"])
        _ = await client().username()
        XCTAssertNil(box.tokens)
    }

    func test_failedPreflightRefresh_stopsBeforeTheProtectedRequest() async {
        box.tokens = TraktTokens(access: "old", refresh: "r1", expiresAt: Date().addingTimeInterval(60))
        FakeTrakt.replies = [
            "POST /oauth/token": (401, #"{"error":"invalid_grant"}"#),
            "GET /users/settings": (200, #"{"user":{"username":"viewer"}}"#),
        ]
        let name = await client().username()
        XCTAssertEqual(name, "")
        XCTAssertNil(box.tokens)
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /oauth/token"])
    }

    func test_refreshFinishingAfterSignOut_doesNotRestoreTokensOrContinue() async {
        box.tokens = TraktTokens(access: "old", refresh: "r1", expiresAt: Date().addingTimeInterval(60))
        FakeTrakt.replies = [
            "POST /oauth/token": (200, #"{"access_token":"new","refresh_token":"r2","expires_in":86400}"#),
            "GET /users/settings": (200, #"{"user":{"username":"viewer"}}"#),
        ]
        let box = box!
        FakeTrakt.onRequest = { request in
            if request.line == "POST /oauth/token" { box.tokens = nil }
        }
        let name = await client().username()
        XCTAssertEqual(name, "")
        XCTAssertNil(box.tokens)
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /oauth/token"])
    }

    func test_refreshFinishingAfterNewerLogin_abortsTheOldRequest() async {
        box.tokens = TraktTokens(access: "old", refresh: "r1", expiresAt: Date().addingTimeInterval(60))
        let newer = fresh("new-login", refresh: "new-refresh")
        FakeTrakt.replies = [
            "POST /oauth/token": (200, #"{"access_token":"new","refresh_token":"r2","expires_in":86400}"#),
            "GET /users/settings": (200, #"{"user":{"username":"viewer"}}"#),
        ]
        let box = box!
        FakeTrakt.onRequest = { request in
            if request.line == "POST /oauth/token" { box.tokens = newer }
        }
        let name = await client().username()
        XCTAssertEqual(name, "")
        XCTAssertEqual(box.tokens, newer)
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /oauth/token"])
    }

    func test_401Refresh_retriesOnceWithTheRotatedTokenAndRecordsDirectBodies() async {
        box.tokens = fresh()
        FakeTrakt.replies = [
            "POST /oauth/token": (200, #"{"access_token":"new","refresh_token":"r2","expires_in":86400}"#),
        ]
        FakeTrakt.replySequence = [
            "GET /users/settings": [(401, ""), (200, #"{"user":{"username":"viewer"}}"#)],
        ]
        let name = await client().username()
        XCTAssertEqual(name, "viewer")
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["GET /users/settings", "POST /oauth/token", "GET /users/settings"])
        XCTAssertEqual(FakeTrakt.requests.map(\.auth), ["Bearer a1", nil, "Bearer new"])
        XCTAssertEqual(FakeTrakt.requests[1].body["refresh_token"] as? String, "r1")
        XCTAssertEqual(FakeTrakt.requests[1].body["client_secret"] as? String, "secret")
        XCTAssertEqual(box.tokens?.access, "new")
    }

    func test_accountChangeBeforeTokenLoad_abortsTheOldScrobble() async {
        let account = OSAllocatedUnfairLock(initialState: 1)
        let client = client(accountGeneration: { account.withLock { $0 } })
        box.tokens = fresh()
        account.withLock { $0 = 2 }
        box.tokens = fresh("a2", refresh: "r2")
        let body: [String: any Sendable] = ["movie": ["ids": ["tmdb": 949]]]
        let sent = await client.scrobble(.start, body: body, progress: 0, accountGeneration: 1)
        XCTAssertFalse(sent)
        XCTAssertTrue(FakeTrakt.requests.isEmpty)
    }

    func test_accountChangeAfterRefresh_beforeProtectedSendAborts() async {
        let account = OSAllocatedUnfairLock(initialState: 1)
        let client = client(accountGeneration: { account.withLock { $0 } })
        box.tokens = TraktTokens(access: "old", refresh: "r1", expiresAt: Date().addingTimeInterval(60))
        FakeTrakt.replies = [
            "POST /oauth/token": (200, #"{"access_token":"new","refresh_token":"r2","expires_in":86400}"#),
            "GET /users/settings": (200, #"{"user":{"username":"viewer"}}"#),
        ]
        FakeTrakt.onRequest = { request in
            if request.line == "POST /oauth/token" { account.withLock { $0 = 2 } }
        }
        let name = await client.username(accountGeneration: 1)
        XCTAssertEqual(name, "")
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /oauth/token"])
        XCTAssertEqual(box.tokens?.access, "new")
    }

    func test_devicePoll_whenAccountRejectsStorage_doesNotSaveTokens() async {
        let code = TraktDeviceCode(deviceCode: "d", userCode: "ABCD1234",
                                   verificationURL: URL(string: "https://trakt.tv/activate")!,
                                   expiresIn: 600, interval: 5)
        FakeTrakt.replies["POST /oauth/device/token"] =
            (200, #"{"access_token":"a","refresh_token":"r","expires_in":86400}"#)
        let result = await client().poll(code, store: { _ in false })
        guard case .failed = result else { return XCTFail("expected rejected sign-in") }
        XCTAssertNil(box.tokens)
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /oauth/device/token"])
    }

    func test_recommendations_readTheIDs() {
        let titles = TraktClient.titles([
            ["title": "Blackfish", "year": 2013, "ids": ["trakt": 58, "imdb": "tt2545118", "tmdb": 158999]],
            ["show": ["title": "The Wire", "year": 2002, "ids": ["tvdb": 79126]]],
        ])
        XCTAssertEqual(titles, [TraktTitle(title: "Blackfish", year: 2013, tmdb: 158999, imdb: "tt2545118", tvdb: nil),
                                TraktTitle(title: "The Wire", year: 2002, tmdb: nil, imdb: nil, tvdb: 79126)])
    }

    func test_watchlist_readsBothRealEndpoints_andWrappedIDs() async {
        box.tokens = fresh()
        FakeTrakt.replies = [
            "GET /sync/watchlist/movies": (200, #"[{"movie":{"title":"Heat","year":1995,"ids":{"tmdb":949,"imdb":"tt0113277"}}}]"#),
            "GET /sync/watchlist/shows": (200, #"[{"show":{"title":"The Wire","year":2002,"ids":{"tvdb":79126}}}]"#),
        ]
        let entries = await client().watchlist()
        XCTAssertEqual(entries.map(\.kind), [.movie, .show])
        XCTAssertEqual(entries.map { $0.title.title }, ["Heat", "The Wire"])
        XCTAssertEqual(entries[0].match.externalIDs["tmdb"], "949")
        XCTAssertEqual(entries[1].match.externalIDs["tvdb"], "79126")
        XCTAssertEqual(Set(FakeTrakt.requests.map(\.line)),
                       ["GET /sync/watchlist/movies", "GET /sync/watchlist/shows"])
        XCTAssertTrue(FakeTrakt.requests.allSatisfy { $0.auth == "Bearer a1" })
    }

    func test_watchlistCache_isAccountScoped_andForceBypassesIt() async {
        box.tokens = fresh()
        let client = client()
        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        let first = await client.watchlist()
        XCTAssertEqual(first.map { $0.title.title }, ["Heat"])
        XCTAssertEqual(FakeTrakt.requests.count, 2)

        let cached = await client.watchlist()
        XCTAssertEqual(cached.map { $0.title.title }, ["Heat"])
        XCTAssertEqual(FakeTrakt.requests.count, 2)

        box.tokens = fresh("a2", refresh: "r2")
        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat 2")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        let secondAccount = await client.watchlist()
        XCTAssertEqual(secondAccount.map { $0.title.title }, ["Heat 2"])
        XCTAssertEqual(FakeTrakt.requests.count, 4)
        XCTAssertTrue(FakeTrakt.requests.allSatisfy { $0.query == "extended=full" })

        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Updated")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        let stillCached = await client.watchlist()
        XCTAssertEqual(stillCached.map { $0.title.title }, ["Heat 2"])
        XCTAssertEqual(FakeTrakt.requests.count, 4)
        let forced = await client.watchlist(force: true)
        XCTAssertEqual(forced.map { $0.title.title }, ["Updated"])
        XCTAssertEqual(FakeTrakt.requests.count, 6)
    }

    func test_accountChangeAndSignOutDuringLoad_neverLeaveStaleTiles() async {
        let account = OSAllocatedUnfairLock(initialState: 1)
        let available = OSAllocatedUnfairLock(initialState: true)
        let watchlist = TraktWatchlist(isAvailable: { available.withLock { $0 } }, accountKey: {
            account.withLock { $0 }
        }, generationPublisher: nil, observesSharedAccount: false)
        let client = client(accountGeneration: { account.withLock { $0 } })
        box.tokens = fresh()
        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        await watchlist.load(providers: [], client: client)
        XCTAssertEqual(watchlist.items.map { $0.title }, ["Heat"])

        let box = box!
        let secondTokens = fresh("a2", refresh: "r2")
        FakeTrakt.onRequest = { request in
            guard request.line == "GET /sync/watchlist/movies" else { return }
            account.withLock { $0 = 2 }
            box.tokens = secondTokens
        }
        await watchlist.load(providers: [], client: client, force: true)
        FakeTrakt.onRequest = nil
        XCTAssertTrue(watchlist.items.isEmpty)
        XCTAssertFalse(watchlist.isLoading)

        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat 2")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        await watchlist.load(providers: [], client: client, force: true)
        XCTAssertEqual(watchlist.items.map { $0.title }, ["Heat 2"])

        FakeTrakt.onRequest = { request in
            guard request.line == "GET /sync/watchlist/movies" else { return }
            available.withLock { $0 = false }
            box.tokens = nil
        }
        await watchlist.load(providers: [], client: client, force: true)
        XCTAssertTrue(watchlist.items.isEmpty)
        XCTAssertFalse(watchlist.isLoading)
    }

    func test_generationPublisher_clearsAndReloadsDiscoverWatchlist() async {
        let account = OSAllocatedUnfairLock(initialState: 1)
        let available = OSAllocatedUnfairLock(initialState: true)
        let subject = PassthroughSubject<Int, Never>()
        let client = client(accountGeneration: { account.withLock { $0 } })
        let watchlist = TraktWatchlist(isAvailable: { available.withLock { $0 } }, accountKey: {
            account.withLock { $0 }
        }, generationPublisher: subject.eraseToAnyPublisher())
        subject.send(1) // Consume dropFirst, as @Published's initial value would.
        box.tokens = fresh()
        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        await watchlist.load(providers: [], client: client)
        XCTAssertEqual(watchlist.items.map { $0.title }, ["Heat"])

        let reloaded = expectation(description: "new account watchlist loaded")
        let cleared = expectation(description: "signed-out watchlist cleared")
        cleared.assertForOverFulfill = false
        let observer = NotificationCenter.default.addObserver(
            forName: TraktWatchlist.didChangeNotification, object: watchlist, queue: .main
        ) { notification in
            MainActor.assumeIsolated {
                guard let watchlist = notification.object as? TraktWatchlist else { return }
                if watchlist.items.map { $0.title } == ["Heat 2"] { reloaded.fulfill() }
                if !available.withLock({ $0 }), watchlist.items.isEmpty { cleared.fulfill() }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        account.withLock { $0 = 2 }
        box.tokens = fresh("a2", refresh: "r2")
        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat 2")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        subject.send(2)
        await fulfillment(of: [reloaded], timeout: 2)
        XCTAssertEqual(watchlist.items.map { $0.title }, ["Heat 2"])

        available.withLock { $0 = false }
        box.tokens = nil
        subject.send(3)
        await fulfillment(of: [cleared], timeout: 2)
        XCTAssertTrue(watchlist.items.isEmpty)
    }

    func test_providerUserSwitchWithSameID_reloadsOwnedCopies() async {
        let provider = StubMediaProvider(id: "jellyfin:a", kind: .jellyfin)
        provider.accountIDValue = "user-one"
        provider.ownedItemsResult = [mediaItem("owned-one", providerID: provider.id, ids: ["tmdb": "949"])]
        let watchlist = TraktWatchlist(isAvailable: { true }, accountKey: { 0 },
                                       generationPublisher: nil, observesSharedAccount: false)
        let client = client()
        box.tokens = fresh()
        FakeTrakt.replies = ["GET /sync/watchlist/movies": (200, movieList("Heat")),
                             "GET /sync/watchlist/shows": (200, "[]")]
        await watchlist.load(providers: [provider], client: client)
        XCTAssertEqual(watchlist.items.map { $0.ref.itemID }, ["owned-one"])

        provider.accountIDValue = "user-two"
        provider.ownedItemsResult = [mediaItem("owned-two", providerID: provider.id, ids: ["tmdb": "949"])]
        await watchlist.load(providers: [provider], client: client)
        XCTAssertEqual(watchlist.items.map { $0.ref.itemID }, ["owned-two"])
        XCTAssertEqual(provider.ownedRequests.count, 2)
    }

    func test_sameRatingKeyOnAnotherServer_isAnotherScrobbleSession() async {
        box.tokens = fresh()
        FakeTrakt.replies = ["POST /scrobble/start": (201, "{}"), "POST /scrobble/stop": (201, "{}")]
        let scrobbler = TraktScrobbler(client: client(), isSignedIn: { true }, isOn: { _ in true })
        let item = metadata(episode)
        scrobbler.report(item, server: .plex, providerID: "server-a", state: .playing, at: 100)
        scrobbler.report(item, server: .plex, providerID: "server-b", state: .playing, at: 100)
        await scrobbler.drain()
        XCTAssertEqual(FakeTrakt.requests.map(\.line), ["POST /scrobble/start", "POST /scrobble/stop", "POST /scrobble/start"])
    }
}
