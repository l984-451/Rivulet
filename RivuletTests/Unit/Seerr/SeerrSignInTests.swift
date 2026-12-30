// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Signing in to Seerr (Plex, Jellyfin, Quick Connect), the session cookie against the API key,
// and an expired session, against canned answers.

import XCTest
@testable import Rivulet

final class SeerrSignInTests: XCTestCase {
    private let base = URL(string: "http://seerr.lan:5055/api/v1")!

    /// Answers each request from `answer` and keeps what was sent.
    private final class FakeServer: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [URLRequest] = []
        let answer: @Sendable (URLRequest) -> (status: Int, body: String, headers: [String: String])

        init(_ answer: @escaping @Sendable (URLRequest) -> (status: Int, body: String, headers: [String: String])) {
            self.answer = answer
        }

        var requests: [URLRequest] { lock.withLock { sent } }

        var transport: SeerrClient.Transport {
            { [self] request in
                lock.withLock { sent.append(request) }
                let reply = answer(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                               httpVersion: "HTTP/1.1", headerFields: reply.headers)!
                return (Data(reply.body.utf8), response)
            }
        }
    }

    private static let cookieHeader = ["Set-Cookie": "connect.sid=s%3Aabc.def; Path=/; Expires=Wed, 01 Jan 2031 00:00:00 GMT; HttpOnly"]
    private static let user = #"{"id":3,"displayName":"Ana","email":"a@example.com"}"#

    /// A store that knows this Seerr has no CSRF protection, so no preflight call is made.
    private func csrfOff() async -> SeerrCSRFCache {
        let cache = SeerrCSRFCache()
        await cache.store(nil, for: base)
        return cache
    }

    private func body(_ request: URLRequest) -> [String: String] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: String] ?? [:]
    }

    // MARK: - Credential

    @MainActor
    func test_sessionReplacesKeyAndCannotMoveToAnotherServer() throws {
        var value = #"{"address":"seerr.lan","apiKey":"admin"}"#
        let store = SeerrSettings.Store(value: value, write: { value = $0; return true }, remove: { true })
        var draft = store.saved
        XCTAssertEqual(draft.credentials?.credential, .apiKey("admin"))
        draft.session = SeerrSession(cookie: "connect.sid=x", user: "Ana")
        XCTAssertEqual(draft.credentials?.credential, .session(cookie: "connect.sid=x"))
        try store.save(draft)
        XCTAssertFalse(value.contains("admin"))
        let reopened = SeerrSettings.Store(value: value, write: { _ in false }, remove: { false })
        XCTAssertEqual(reopened.saved.session, draft.session)
        draft = reopened.saved
        draft.address = "other.lan"
        XCTAssertNil(draft.credentials)
        XCTAssertNil(draft.session)
        draft.apiKey = "new"
        XCTAssertThrowsError(try reopened.save(draft))
        XCTAssertThrowsError(try reopened.clear())
        XCTAssertEqual(reopened.saved, store.saved)
    }

    func test_request_sendsCookieOrKey_neverBoth() throws {
        let url = base.appendingPathComponent("search")
        let session = SeerrClient(base: base, credential: .session(cookie: "connect.sid=abc")).request(url, method: "GET")
        XCTAssertEqual(session.value(forHTTPHeaderField: "Cookie"), "connect.sid=abc")
        XCTAssertNil(session.value(forHTTPHeaderField: "X-Api-Key"))

        let key = SeerrClient(base: base, apiKey: "k").request(url, method: "GET")
        XCTAssertEqual(key.value(forHTTPHeaderField: "X-Api-Key"), "k")
        XCTAssertNil(key.value(forHTTPHeaderField: "Cookie"))

        let anonymous = SeerrClient(base: base, credential: nil).request(url, method: "GET")
        XCTAssertNil(anonymous.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(anonymous.value(forHTTPHeaderField: "X-Api-Key"))
    }

    // MARK: - Sign in

    func test_plexSignIn_postsTheToken_andKeepsTheSessionCookie() async throws {
        let server = FakeServer { _ in (200, Self.user, Self.cookieHeader) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        let session = try await client.signInWithPlex(token: "plex-token")
        XCTAssertEqual(session, SeerrSession(cookie: "connect.sid=s%3Aabc.def", user: "Ana", userID: 3))
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://seerr.lan:5055/api/v1/auth/plex")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(body(request), ["authToken": "plex-token"])
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Api-Key"))
    }

    func test_jellyfinSignIn_postsUserAndPassword() async throws {
        let server = FakeServer { _ in (200, Self.user, Self.cookieHeader) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        _ = try await client.signInWithJellyfin(username: "ana", password: "pw")
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.url?.path, "/api/v1/auth/jellyfin")
        XCTAssertEqual(body(request), ["username": "ana", "password": "pw"])
    }

    func test_signIn_withoutCookie_fails() async {
        let server = FakeServer { _ in (200, Self.user, [:]) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        do {
            _ = try await client.signInWithPlex(token: "t")
            XCTFail("expected noSession")
        } catch {
            XCTAssertEqual(error as? SeerrError, .noSession)
        }
    }

    func test_signIn_refused_doesNotReportAnAPIKeyError() async {
        let server = FakeServer { _ in (401, #"{"message":"Unauthorized"}"#, [:]) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        do {
            _ = try await client.signInWithJellyfin(username: "a", password: "b")
            XCTFail("expected signInRefused")
        } catch {
            XCTAssertEqual(error as? SeerrError, .signInRefused)
        }
    }

    // MARK: - Quick Connect

    func test_signInDoesNotAcceptAnUnrelatedCookieResponse() async {
        let server = FakeServer { _ in (200, "<html/>", Self.cookieHeader) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        do {
            _ = try await client.signInWithPlex(token: "t")
            XCTFail("expected notSeerr")
        } catch {
            XCTAssertEqual(error as? SeerrError, .notSeerr)
        }
    }

    func test_restrictedProfileCannotExchangeQuickConnectSecret() async {
        let server = FakeServer { _ in (200, Self.user, Self.cookieHeader) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(),
                                 canSubmit: { false }, transport: server.transport)
        do {
            _ = try await client.waitForQuickConnect(secret: "secret")
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func test_quickConnect_decodesTheThreeAnswers() throws {
        XCTAssertEqual(try SeerrClient.quickConnect(fromInitiate: Data(#"{"code":"123456","secret":"a1b2c3d4e5f6"}"#.utf8)),
                       SeerrQuickConnect(code: "123456", secret: "a1b2c3d4e5f6"))
        XCTAssertTrue(try SeerrClient.quickConnectAuthenticated(fromCheck: Data(#"{"authenticated":true}"#.utf8)))
        XCTAssertFalse(try SeerrClient.quickConnectAuthenticated(fromCheck: Data(#"{"authenticated":false}"#.utf8)))
        XCTAssertThrowsError(try SeerrClient.quickConnect(fromInitiate: Data("<html>".utf8)))
    }

    func test_quickConnect_requests() async throws {
        let server = FakeServer { request in
            switch request.url?.path {
            case "/api/v1/auth/jellyfin/quickconnect/initiate": return (200, #"{"code":"654321","secret":"deadbeef"}"#, [:])
            case "/api/v1/auth/jellyfin/quickconnect/check": return (200, #"{"authenticated":true}"#, [:])
            default: return (200, Self.user, Self.cookieHeader)
            }
        }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        let code = try await client.quickConnectInitiate()
        XCTAssertEqual(code.code, "654321")
        let session = try await client.waitForQuickConnect(secret: code.secret, sleep: { _ in })
        XCTAssertEqual(session?.cookie, "connect.sid=s%3Aabc.def")

        let requests = server.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "GET", "POST"])
        XCTAssertEqual(requests[1].url?.absoluteString,
                       "http://seerr.lan:5055/api/v1/auth/jellyfin/quickconnect/check?secret=deadbeef")
        XCTAssertEqual(requests[2].url?.path, "/api/v1/auth/jellyfin/quickconnect/authenticate")
        XCTAssertEqual(body(requests[2]), ["secret": "deadbeef"])
    }

    func test_quickConnect_pollsUntilEntered_andGivesUpAtTheLimit() async throws {
        let server = FakeServer { _ in (200, #"{"authenticated":false}"#, [:]) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        let session = try await client.waitForQuickConnect(secret: "deadbeef", interval: .seconds(3),
                                                          limit: .seconds(300), sleep: { _ in })
        XCTAssertNil(session)
        XCTAssertEqual(server.requests.count, 100)
    }

    /// Only Seerr's refusal (403) offers the password; a Seerr without the route or an unreachable one does not.
    func test_quickConnect_onlyARefusalOffersThePassword() async {
        for (status, offers) in [(403, true), (404, false), (500, false)] {
            let server = FakeServer { _ in (status, "{}", [:]) }
            let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
            do {
                _ = try await client.quickConnectInitiate()
                XCTFail("expected an error for \(status)")
            } catch {
                XCTAssertEqual((error as? SeerrError)?.offersPasswordAfterQuickConnect, offers, "\(status)")
            }
        }
        XCTAssertFalse(SeerrError.unauthorized.offersPasswordAfterQuickConnect)
        XCTAssertFalse(SeerrError.network("offline").offersPasswordAfterQuickConnect)
    }

    func test_quickConnect_onASeerrForEmby_isUnavailable() async {
        let server = FakeServer { _ in (403, #"{"message":"Quick Connect is only supported by Jellyfin"}"#, [:]) }
        let client = SeerrClient(base: base, credential: nil, csrfCache: await csrfOff(), transport: server.transport)
        do {
            _ = try await client.quickConnectInitiate()
            XCTFail("expected quickConnectUnavailable")
        } catch {
            XCTAssertEqual(error as? SeerrError, .quickConnectUnavailable)
        }
    }

    func test_sessionCookie_isMergedWithCSRFCookies_onPost_andAloneOnGet() async throws {
        let server = FakeServer { request in
            if request.url?.path == "/api/v1/status" {
                return (200, "{}", ["Set-Cookie": "_csrf=s1; Path=/, XSRF-TOKEN=t1; Path=/"])
            }
            return (200, #"{"id":9,"status":1,"type":"movie","is4k":false,"media":{"tmdbId":1}}"#, [:])
        }
        let client = SeerrClient(base: base, credential: .session(cookie: "connect.sid=abc"),
                                 csrfCache: SeerrCSRFCache(), transport: server.transport)
        _ = try await client.data("search")
        try await client.requestMovie(1)
        let sent = server.requests.filter { $0.url?.path != "/api/v1/status" }
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Cookie"), "connect.sid=abc")
        XCTAssertEqual(sent[1].value(forHTTPHeaderField: "Cookie"), "connect.sid=abc; _csrf=s1; XSRF-TOKEN=t1")
        XCTAssertEqual(sent[1].value(forHTTPHeaderField: "X-XSRF-TOKEN"), "t1")
    }

    func test_logoutOnlyEndsTheSeerrSession() async throws {
        let server = FakeServer { _ in (200, "{}", [:]) }
        let cache = await csrfOff()
        try await SeerrClient(base: base, apiKey: "key", csrfCache: cache, transport: server.transport).logout()
        XCTAssertTrue(server.requests.isEmpty)
        try await SeerrClient(base: base, credential: .session(cookie: "connect.sid=abc"),
                              csrfCache: cache, transport: server.transport).logout()
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.url?.path, "/api/v1/auth/logout")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "connect.sid=abc")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Api-Key"))
    }

    // MARK: - Session expiry

    func test_session403_withAuthMeRefused_isExpired() async {
        let server = FakeServer { _ in (403, #"{"message":"You do not have permission"}"#, [:]) }
        let client = SeerrClient(base: base, credential: .session(cookie: "connect.sid=old"), csrfCache: await csrfOff(), transport: server.transport)
        do {
            _ = try await client.search("dune")
            XCTFail("expected sessionExpired")
        } catch {
            XCTAssertEqual(error as? SeerrError, .sessionExpired)
        }
        XCTAssertEqual(server.requests.last?.url?.path, "/api/v1/auth/me")
    }

    func test_session403_withAuthMeAccepted_isAPermission_notExpiry() async {
        let server = FakeServer { request in
            request.url?.path == "/api/v1/auth/me" ? (200, Self.user, [:]) : (403, #"{"message":"No permission"}"#, [:])
        }
        let client = SeerrClient(base: base, credential: .session(cookie: "connect.sid=ok"), csrfCache: await csrfOff(), transport: server.transport)
        do {
            try await client.requestMovie(1)
            XCTFail("expected a server error")
        } catch {
            XCTAssertEqual(error as? SeerrError, .server(status: 403, message: "No permission"))
        }
    }

    func test_session401_isExpired_butKey401_isUnauthorized() async {
        let server = FakeServer { _ in (401, "{}", [:]) }
        do {
            _ = try await SeerrClient(base: base, credential: .session(cookie: "c"), csrfCache: await csrfOff(), transport: server.transport).search("x")
            XCTFail()
        } catch {
            XCTAssertEqual(error as? SeerrError, .sessionExpired)
        }
        do {
            _ = try await SeerrClient(base: base, apiKey: "k", csrfCache: await csrfOff(), transport: server.transport).search("x")
            XCTFail()
        } catch {
            XCTAssertEqual(error as? SeerrError, .unauthorized)
        }
    }

    /// Seerr answers 403, not 401, to a key it doesn't know.
    func test_unknownKeyIsUnauthorized() async {
        let server = FakeServer { request in
            request.url?.lastPathComponent == "status" ? (200, #"{"version":"3.5.2"}"#, [:]) : (403, "{}", [:])
        }
        do {
            _ = try await SeerrClient(base: base, apiKey: "wrong", transport: server.transport).check()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? SeerrError, .unauthorized)
        }
    }

    // MARK: - Request state

    @MainActor
    func test_requestModelShowsPendingOnlyForMatchingResponse() async {
        for id in [1, 2] {
            let server = FakeServer { request in
                guard request.httpMethod == "POST" else { return (200, "{}", [:]) }
                return (201, #"{"id":9,"status":1,"type":"movie","is4k":false,"media":{"tmdbId":1}}"#, [:])
            }
            let client = SeerrClient(base: base, credential: .session(cookie: "connect.sid=abc"),
                                     csrfCache: await csrfOff(), transport: server.transport)
            let model = SeerrRequestModel(kind: .movie, tmdbID: id, clientProvider: { client }, qualityProvider: { _ in [] })
            await model.load()
            await model.request()
            XCTAssertEqual(model.pendingApproval, id == 1)
            XCTAssertEqual(model.state, id == 1 ? .requested : .requestable)
            XCTAssertEqual(model.error == nil, id == 1)
        }
    }

    func test_createdRequest_reportsItsStatus() async throws {
        let server = FakeServer { _ in (201, #"{"id":9,"status":1,"type":"tv","is4k":false,"media":{"tmdbId":42}}"#, [:]) }
        let client = SeerrClient(base: base, credential: .session(cookie: "c"), csrfCache: await csrfOff(), transport: server.transport)
        let status = try await client.requestShow(42, seasons: [1, 2])
        XCTAssertEqual(status, .pending)
        XCTAssertEqual(server.requests.first?.value(forHTTPHeaderField: "Cookie"), "c")
    }
}
