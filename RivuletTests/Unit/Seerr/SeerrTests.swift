// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Seerr parsing, status rules and address handling.

import XCTest
@testable import Rivulet

final class SeerrTests: XCTestCase {

    // MARK: - Status

    func test_availability_mapsSeerrMediaStatus() {
        XCTAssertEqual(SeerrAvailability(mediaStatus: nil), .requestable)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .unknown), .requestable)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .deleted), .requestable)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .pending), .requested)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .processing), .processing)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .partiallyAvailable), .partiallyAvailable)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .available), .available)
        XCTAssertEqual(SeerrAvailability(mediaStatus: .blocklisted), .blocklisted)
    }

    /// The server code's numbering, not the published spec's (which stops at 6 = Deleted).
    func test_mediaStatus_followsServerNumbering() {
        XCTAssertEqual(SeerrMediaStatus(rawValue: 6), .blocklisted)
        XCTAssertEqual(SeerrMediaStatus(rawValue: 7), .deleted)
    }

    func test_requestableBadge_isNil_othersNamed() {
        XCTAssertNil(SeerrAvailability.requestable.badge)
        XCTAssertNotNil(SeerrAvailability.requested.badge)
        XCTAssertNotNil(SeerrAvailability.partiallyAvailable.badge)
    }

    // MARK: - Search

    func test_search_parsesMoviesAndShows_skipsPeople_andDropsAvailable() throws {
        let json = """
        {"page":1,"totalPages":1,"totalResults":4,"results":[
          {"id":438631,"mediaType":"movie","title":"Dune","releaseDate":"2021-09-15","posterPath":"/d5NXSklXo0qyIYkgV94XAgMIckC.jpg","overview":"x"},
          {"id":90228,"mediaType":"tv","name":"Dune: Prophecy","firstAirDate":"2024-11-17","mediaInfo":{"status":3}},
          {"id":841,"mediaType":"movie","title":"Dune","releaseDate":"1984-12-14","mediaInfo":{"status":5}},
          {"id":1,"mediaType":"person","name":"Frank Herbert","knownFor":[]}
        ]}
        """
        let titles = try SeerrClient.titles(fromSearch: Data(json.utf8))
        XCTAssertEqual(titles.map(\.tmdbID), [438631, 90228, 841])
        XCTAssertEqual(titles[0].kind, .movie)
        XCTAssertEqual(titles[0].releaseDate, "2021-09-15")
        XCTAssertEqual(titles[0].availability, .requestable)
        XCTAssertEqual(titles[1].kind, .tv)
        XCTAssertEqual(titles[1].title, "Dune: Prophecy")
        XCTAssertEqual(titles[1].releaseDate, "2024-11-17")
        XCTAssertEqual(titles[1].availability, .processing)

        XCTAssertEqual(SeerrTitle.requestable(titles).map(\.tmdbID), [438631, 90228])
    }

    func test_search_rejectsNonSeerrBody() {
        XCTAssertThrowsError(try SeerrClient.titles(fromSearch: Data("<html>Login</html>".utf8))) { error in
            XCTAssertEqual(error as? SeerrError, .notSeerr)
        }
    }

    // MARK: - Seasons

    func test_seasons_mergeMediaStatusAndLiveRequests_skipSpecials() throws {
        let json = """
        {"id":1399,"name":"Show",
         "seasons":[{"seasonNumber":0,"name":"Specials","episodeCount":3},
                    {"seasonNumber":1,"name":"Season 1","episodeCount":10},
                    {"seasonNumber":2,"name":"Season 2","episodeCount":10},
                    {"seasonNumber":3,"name":"Season 3","episodeCount":10},
                    {"seasonNumber":4,"name":"Season 4","episodeCount":10}],
         "mediaInfo":{"status":4,
           "seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":3}],
           "requests":[{"status":2,"seasons":[{"seasonNumber":3,"status":2}]},
                       {"status":3,"seasons":[{"seasonNumber":4,"status":3}]}]}}
        """
        let show = try SeerrClient.show(fromDetails: Data(json.utf8))
        XCTAssertEqual(show.seasons.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(show.seasons.map(\.status.standard), [.available, .processing, .requested, .requestable])
        XCTAssertEqual(show.open(nil, is4K: false), [4])
        XCTAssertEqual(show.open(nil, is4K: true), [1, 2, 3, 4])
    }

    func test_seasons_withoutMediaInfo_areAllRequestable() throws {
        let json = #"{"seasons":[{"seasonNumber":2,"name":"Season 2"},{"seasonNumber":1,"name":"Season 1"}]}"#
        let show = try SeerrClient.show(fromDetails: Data(json.utf8))
        XCTAssertEqual(show.seasons.map(\.number), [1, 2])
        XCTAssertEqual(show.open(nil, is4K: false), [1, 2])
    }

    func test_showAvailability_afterRequest() {
        let seasons = [1, 2].map { SeerrSeason(number: $0, name: "", episodeCount: nil, status: SeerrStatus(.requestable)) }
        let show = SeerrShow(status: SeerrStatus(.requestable), seasons: seasons)
        // One of two seasons asked for: the show can still be requested.
        XCTAssertEqual(show.requested([1], is4K: false).shown(for: [false]), .requestable)
        XCTAssertEqual(show.requested([1, 2], is4K: false).shown(for: [false]), .requested)
        XCTAssertEqual(show.requested([1, 2], is4K: false).shown(for: [false, true]), .requestable)
        // A partly available show keeps saying so.
        let partly = SeerrShow(status: SeerrStatus(.partiallyAvailable), seasons: seasons)
        XCTAssertEqual(partly.requested([1, 2], is4K: false).shown(for: [false]), .partiallyAvailable)
    }

    // MARK: - Address and URLs

    func test_apiBase_normalizesWhatPeopleType() {
        XCTAssertEqual(SeerrSettings.apiBase(from: "10.0.0.5:5055")?.absoluteString, "http://10.0.0.5:5055/api/v1")
        XCTAssertEqual(SeerrSettings.apiBase(from: " http://seerr.lan:5055/ ")?.absoluteString, "http://seerr.lan:5055/api/v1")
        XCTAssertEqual(SeerrSettings.apiBase(from: "https://seerr.example.com/api/v1/")?.absoluteString, "https://seerr.example.com/api/v1")
        XCTAssertEqual(SeerrSettings.apiBase(from: "https://example.com/seerr")?.absoluteString, "https://example.com/seerr/api/v1")
        XCTAssertNil(SeerrSettings.apiBase(from: ""))
        // No scheme: plain http stays on the local network.
        for local in ["seerr:5055", "seerr.lan", "nas.local:5055", "100.100.1.2:5055", "[fd00::1]:5055"] {
            XCTAssertEqual(SeerrSettings.apiBase(from: local)?.scheme, "http", local)
        }
        for remote in ["seerr.example.com", "seerr.example.com:5055/seerr", "8.8.8.8:5055"] {
            XCTAssertEqual(SeerrSettings.apiBase(from: remote)?.scheme, "https", remote)
        }
        XCTAssertEqual(SeerrSettings.apiBase(from: "http://seerr.example.com")?.scheme, "http")
        XCTAssertNil(SeerrSettings.apiBase(from: "ftp://seerr.lan"))
        XCTAssertNil(SeerrSettings.apiBase(from: "http://"))
    }

    func test_searchURL_encodesReservedCharacters() {
        let client = SeerrClient(base: URL(string: "http://seerr.lan:5055/api/v1")!, apiKey: "k")
        let url = client.url("search", query: [("query", "Ocean's Eleven (2001)!"), ("page", "1")])
        XCTAssertEqual(url.absoluteString,
                       "http://seerr.lan:5055/api/v1/search?query=Ocean%27s%20Eleven%20%282001%29%21&page=1")
    }

    func test_errorMessage_neverEmpty() {
        let errors: [SeerrError] = [.notConfigured, .unauthorized, .notSeerr,
                                    .server(status: 500, message: nil), .server(status: 409, message: "Request exists")]
        for error in errors { XCTAssertFalse((error.errorDescription ?? "").isEmpty) }
        XCTAssertEqual(SeerrError.server(status: 409, message: "Request exists").errorDescription, "Request exists")
    }

    // MARK: - Detail status

    func test_movieStatus_readsMediaInfo() throws {
        XCTAssertEqual(try SeerrClient.movieStatus(fromDetails: Data(#"{"id":1,"mediaInfo":{"status":2}}"#.utf8)), SeerrStatus(.requested))
        XCTAssertEqual(try SeerrClient.movieStatus(fromDetails: Data(#"{"id":1}"#.utf8)), SeerrStatus(.requestable))
    }

    func test_showPillState_requestUntilNothingLeft() throws {
        let partly = """
        {"seasons":[{"seasonNumber":1,"name":"S1"},{"seasonNumber":2,"name":"S2"}],
         "mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}]}}
        """
        let show = try SeerrClient.show(fromDetails: Data(partly.utf8))
        XCTAssertEqual(show.status.standard, .partiallyAvailable)
        XCTAssertEqual(show.shown(for: [false]), .requestable)

        let done = """
        {"seasons":[{"seasonNumber":1,"name":"S1"}],"mediaInfo":{"status":3,"seasons":[{"seasonNumber":1,"status":3}]}}
        """
        XCTAssertEqual(try SeerrClient.show(fromDetails: Data(done.utf8)).shown(for: [false]), .processing)
    }

    // MARK: - Quality

    func test_qualityOptions_eachDefaultFirst_4KLast() {
        let servers: [SeerrQualityOption.Server] = [
            .init(id: 1, is4K: true, isDefault: true, activeProfileID: 7),
            .init(id: 0, is4K: false, isDefault: true, activeProfileID: 4),
        ]
        let profiles: [Int: [(id: Int, name: String)]] = [
            0: [(1, "SD"), (4, "HD-1080p"), (6, "HD-720p")],
            1: [(7, "Ultra-HD")],
        ]
        let options = SeerrQualityOption.options(servers: servers, profiles: profiles, user: Self.admin, kind: .movie)
        XCTAssertEqual(options.map(\.name), ["HD-1080p", "HD-720p", "SD", "Ultra-HD"])
        XCTAssertEqual(options.map(\.isDefault), [true, false, false, true])
        XCTAssertEqual(options.last?.is4K, true)
        XCTAssertEqual(options.last?.serverID, 1)
        XCTAssertTrue(options[0].title.contains("HD-1080p"))
        XCTAssertNotEqual(options[0].title, "HD-1080p")   // marked as the default
        XCTAssertNotEqual(options.last?.title, "Ultra-HD") // marked as 4K
    }

    func test_qualityOptions_skipServersWithoutProfiles() {
        let servers: [SeerrQualityOption.Server] = [.init(id: 0, is4K: false, isDefault: true, activeProfileID: 1),
                                                    .init(id: 2, is4K: false, isDefault: false, activeProfileID: nil)]
        XCTAssertEqual(SeerrQualityOption.options(servers: servers, profiles: [0: [(1, "Any")]], user: Self.admin, kind: .tv).count, 1)
    }

    /// Seerr ignores a profile from a plain user and refuses 4K without the right to it.
    func test_qualityOptions_followTheUsersPermissions() {
        let servers: [SeerrQualityOption.Server] = [
            .init(id: 0, is4K: false, isDefault: true, activeProfileID: 4),
            .init(id: 1, is4K: true, isDefault: true, activeProfileID: 7),
        ]
        let profiles: [Int: [(id: Int, name: String)]] = [0: [(4, "HD"), (5, "SD")], 1: [(7, "UHD"), (8, "Remux")]]
        func names(_ permissions: Int, _ kind: SeerrTitle.Kind) -> [String] {
            SeerrQualityOption.options(servers: servers, profiles: profiles,
                                       user: SeerrUser(id: 2, name: "", permissions: permissions), kind: kind).map(\.name)
        }
        XCTAssertEqual(names(32, .movie), ["HD"])
        XCTAssertEqual(names(32 | 1024, .movie), ["HD", "UHD"])
        XCTAssertEqual(names(32 | 2048, .tv), ["HD"])
        XCTAssertEqual(names(32 | 4096, .tv), ["HD", "UHD"])
        XCTAssertEqual(names(32 | 8192, .movie), ["HD", "SD"])
        XCTAssertEqual(names(1024, .movie), ["UHD"])
        XCTAssertEqual(names(262_144, .movie), ["HD"])
        XCTAssertEqual(names(262_144, .tv), [])
        XCTAssertEqual(names(2, .tv), ["HD", "SD", "UHD", "Remux"])
    }

    func test_qualityOptions_nameTheServerOnlyWhenProfilesShareAName() {
        let servers: [SeerrQualityOption.Server] = [
            .init(id: 0, name: "Radarr", is4K: false, isDefault: true, activeProfileID: 4),
            .init(id: 1, name: "Kids", is4K: false, isDefault: false, activeProfileID: 4),
        ]
        let options = SeerrQualityOption.options(servers: servers, profiles: [0: [(4, "HD"), (5, "SD")], 1: [(4, "HD")]],
                                                 user: Self.admin, kind: .movie)
        XCTAssertTrue(options.contains { $0.title == "HD · Kids" })
        XCTAssertTrue(options.contains { $0.title == "SD" })
    }

    // MARK: - Plex Discover detail

    func test_discoverMatches_readsFirstRatingKey() throws {
        let json = #"{"MediaContainer":{"Metadata":[{"ratingKey":"abc"},{"ratingKey":"def"}]}}"#
        XCTAssertEqual(try DiscoverDetailSource.ratingKey(fromMatches: Data(json.utf8)), "abc")
    }

    // MARK: - Seerr detail (installs without Plex)

    @MainActor
    func test_seerrMovieDetail_fillsTheDetailPage() throws {
        let json = """
        {"id":438631,"title":"Dune","overview":"Paul Atreides...","tagline":"Beyond fear, destiny awaits.",
         "releaseDate":"2021-09-15","runtime":155,"voteAverage":7.8,"imdbId":"tt1160419",
         "genres":[{"id":878,"name":"Science Fiction"},{"id":12,"name":"Adventure"}],
         "productionCompanies":[{"id":923,"name":"Legendary Pictures"}],
         "credits":{"cast":[{"id":1190668,"name":"Timothée Chalamet","character":"Paul Atreides","profilePath":"/x.jpg"}],
                    "crew":[{"id":137427,"name":"Denis Villeneuve","job":"Director","department":"Directing"},
                            {"id":2,"name":"Jon Spaihts","job":"Screenplay","department":"Writing"},
                            {"id":137427,"name":"Denis Villeneuve","job":"Screenplay","department":"Writing"}]},
         "releases":{"results":[{"iso_3166_1":"GB","release_dates":[{"certification":"12A","type":3}]},
                                {"iso_3166_1":"US","release_dates":[{"certification":"","type":1},{"certification":"PG-13","type":3}]}]}}
        """
        let scores = #"{"rt":{"criticsScore":83,"audienceScore":90},"imdb":{"criticsScore":8.0}}"#
        let ratings = SeerrClient.ratings(from: Data(scores.utf8), kind: .movie)
        let detail = try SeerrClient.detail(from: Data(json.utf8), kind: .movie, ratings: ratings)

        XCTAssertEqual(detail.item.ref.providerID, TMDBMediaMapper.providerID)
        XCTAssertTrue(detail.item.isMetadataOnly)
        XCTAssertEqual(detail.contentRating, "PG-13")
        XCTAssertEqual(detail.item.runtime, 155 * 60)
        XCTAssertEqual(detail.tagline, "Beyond fear, destiny awaits.")
        XCTAssertEqual(detail.genres, ["Science Fiction", "Adventure"])
        XCTAssertEqual(detail.studios, ["Legendary Pictures"])
        XCTAssertEqual(detail.cast.first?.name, "Timothée Chalamet")
        XCTAssertEqual(detail.cast.first?.imageURL?.absoluteString, "https://image.tmdb.org/t/p/w185/x.jpg")
        XCTAssertEqual(detail.directors.map(\.name), ["Denis Villeneuve"])
        XCTAssertEqual(detail.writers.map(\.name), ["Jon Spaihts", "Denis Villeneuve"])
        XCTAssertEqual(detail.externalIDs["imdb"], "tt1160419")
        let sources = detail.ratings.map(\.source)
        XCTAssertTrue(sources.contains(.rottenTomatoes))
        XCTAssertTrue(sources.contains(.rottenTomatoesAudience))
        XCTAssertTrue(sources.contains(.imdb))
        XCTAssertEqual(detail.ratings.first { $0.source == .rottenTomatoes }?.value ?? 0, 8.3, accuracy: 0.001)
        XCTAssertTrue(detail.mediaSources.isEmpty)
    }

    @MainActor
    func test_seerrShowDetail_usesCreatorsNetworksAndUSRating() throws {
        let json = """
        {"id":1399,"name":"Show","firstAirDate":"2011-04-17","episodeRunTime":[60],
         "networks":[{"name":"HBO"}],"createdBy":[{"id":9813,"name":"David Benioff"}],
         "contentRatings":{"results":[{"iso_3166_1":"DE","rating":"16"},{"iso_3166_1":"US","rating":"TV-MA"}]},
         "credits":{"cast":[],"crew":[]}}
        """
        let detail = try SeerrClient.detail(from: Data(json.utf8), kind: .tv, ratings: [])
        XCTAssertEqual(detail.item.kind, .show)
        XCTAssertEqual(detail.contentRating, "TV-MA")
        XCTAssertEqual(detail.studios, ["HBO"])
        XCTAssertEqual(detail.writers.map(\.name), ["David Benioff"])
        XCTAssertEqual(detail.item.runtime, 3600)
    }

    // MARK: - CSRF

    func test_csrfTokens_parse_readsBothCookiesAndIgnoresAttributes() {
        let header = "_csrf=sec_123; Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly; Secure, " +
                     "XSRF-TOKEN=tok%2B456%3D; Path=/; SameSite=Lax; Secure"
        let tokens = SeerrCSRFTokens.parse(setCookie: header)
        XCTAssertEqual(tokens, SeerrCSRFTokens(secret: "sec_123", token: "tok%2B456%3D"))
    }

    func test_csrfTokens_parse_returnsNilWhenIncompleteOrAbsent() {
        XCTAssertNil(SeerrCSRFTokens.parse(setCookie: "connect.sid=abc; Path=/; HttpOnly"))
        XCTAssertNil(SeerrCSRFTokens.parse(setCookie: "_csrf=only_secret; Path=/"))
        XCTAssertNil(SeerrCSRFTokens.parse(setCookie: "XSRF-TOKEN=only_token; Path=/"))
        XCTAssertNil(SeerrCSRFTokens.parse(setCookie: "_csrf=; XSRF-TOKEN=tok"))
    }

    func test_csrfTokens_apply_setsHeadersAndPreservesExistingCookies() {
        let tokens = SeerrCSRFTokens(secret: "sec1", token: "a%2Bb%3D")
        var req = URLRequest(url: URL(string: "http://seerr.lan:5055/api/v1/request")!)
        req.setValue("connect.sid=xyz", forHTTPHeaderField: "Cookie")

        let signed = tokens.apply(to: req)
        XCTAssertEqual(signed.value(forHTTPHeaderField: "Cookie"), "connect.sid=xyz; _csrf=sec1; XSRF-TOKEN=a%2Bb%3D")
        XCTAssertEqual(signed.value(forHTTPHeaderField: "X-XSRF-TOKEN"), "a+b=")
    }

    func test_post_fetchesAndCachesCSRFTokensAcrossRequests() async throws {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let recorder = RequestRecorder()
        let cache = SeerrCSRFCache()
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: cache, canSubmit: { true }) { request in
            await recorder.record(request)
            if request.url?.path.hasSuffix("/status") == true {
                return (Data(#"{"version":"2.0"}"#.utf8),
                        Self.httpResponse(request.url!, status: 200, headers: [
                            "Set-Cookie": "_csrf=s1; Path=/; Secure, XSRF-TOKEN=t1; Path=/; Secure"
                        ]))
            }
            return try Self.created(request)
        }

        try await client.requestMovie(438631)
        try await client.requestMovie(90228)

        let requests = await recorder.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")" },
                       ["GET status", "POST request", "POST request"])
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Cookie"), "_csrf=s1; XSRF-TOKEN=t1")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "X-XSRF-TOKEN"), "t1")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "X-XSRF-TOKEN"), "t1")
    }

    func test_post_whenCSRFOff_sendsNoExtraHeadersAndCachesAbsence() async throws {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let recorder = RequestRecorder()
        let cache = SeerrCSRFCache()
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: cache, canSubmit: { true }) { request in
            await recorder.record(request)
            if request.httpMethod == "POST" { return try Self.created(request) }
            return (Data("{}".utf8), Self.httpResponse(request.url!, status: 200))
        }

        try await client.requestMovie(1)
        try await client.requestMovie(2)

        let requests = await recorder.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")" },
                       ["GET status", "POST request", "POST request"])
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "X-XSRF-TOKEN"))
    }

    /// Radarr turning a title down fails the request at once; the address is not to blame.
    func test_requestThatRadarrTurnedDownSaysSo() async throws {
        let client = SeerrClient(base: URL(string: "http://seerr.lan:5055/api/v1")!, apiKey: "k",
                                 csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            (Data(#"{"id":2,"type":"movie","status":4,"is4k":false,"media":{"tmdbId":605}}"#.utf8),
             Self.httpResponse(request.url!, status: request.httpMethod == "POST" ? 201 : 200))
        }
        do {
            try await client.requestMovie(605)
            XCTFail("No error")
        } catch {
            XCTAssertEqual(error as? SeerrError, .requestFailed)
        }
    }

    func test_post_retriesOnceWithFreshTokensOn403() async throws {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let recorder = RequestRecorder()
        let cache = SeerrCSRFCache()
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: cache, canSubmit: { true }) { request in
            let index = await recorder.record(request)
            if request.url?.path.hasSuffix("/status") == true {
                let gen = index == 0 ? "1" : "2"
                return (Data(#"{"version":"2.0"}"#.utf8),
                        Self.httpResponse(request.url!, status: 200, headers: [
                            "Set-Cookie": "_csrf=s\(gen); Path=/; Secure, XSRF-TOKEN=t\(gen); Path=/; Secure"
                        ]))
            }
            if request.value(forHTTPHeaderField: "X-XSRF-TOKEN") == "t2" {
                return try Self.created(request)
            }
            return (Data(#"{"message":"invalid csrf token"}"#.utf8),
                    Self.httpResponse(request.url!, status: 403))
        }

        try await client.requestMovie(438631)

        let requests = await recorder.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")" },
                       ["GET status", "POST request", "GET status", "POST request"])
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "X-XSRF-TOKEN"), "t1")
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "X-XSRF-TOKEN"), "t2")
    }

    func test_post_doesNotRetry403WhenTokensUnchanged() async {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let recorder = RequestRecorder()
        let cache = SeerrCSRFCache()
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: cache, canSubmit: { true }) { request in
            await recorder.record(request)
            if request.url?.path.hasSuffix("/status") == true {
                return (Data(#"{"version":"2.0"}"#.utf8), Self.httpResponse(request.url!, status: 200))
            }
            return (Data(#"{"message":"Forbidden"}"#.utf8), Self.httpResponse(request.url!, status: 403))
        }

        do {
            try await client.requestMovie(438631)
            XCTFail("Expected 403 error")
        } catch {
            XCTAssertEqual(error as? SeerrError, .server(status: 403, message: "Forbidden"))
        }

        let requests = await recorder.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")" },
                       ["GET status", "POST request", "GET status"])
    }

    func test_get_doesNotFetchCSRFTokens() async throws {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let recorder = RequestRecorder()
        let cache = SeerrCSRFCache()
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: cache, canSubmit: { true }) { request in
            await recorder.record(request)
            return (Data(#"{"results":[]}"#.utf8), Self.httpResponse(request.url!, status: 200))
        }

        _ = try await client.search("Dune")

        let requests = await recorder.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].httpMethod, "GET")
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "X-XSRF-TOKEN"))
    }

    // MARK: - Edge cases & regressions

    func test_apiBase_rejectsFragmentAndNormalizesDoubleSlash() {
        XCTAssertNil(SeerrSettings.apiBase(from: "http://seerr.lan:5055#frag"))
        XCTAssertNil(SeerrSettings.apiBase(from: "http://seerr.lan:5055?x=1"))
        XCTAssertEqual(SeerrSettings.apiBase(from: "http://seerr.lan:5055//api/v1")?.absoluteString,
                       "http://seerr.lan:5055/api/v1")
    }

    func test_pillState_unreleasedShowWithNoSeasonsStaysRequestable() {
        XCTAssertEqual(SeerrShow(status: SeerrStatus(.requestable), seasons: []).shown(for: [false]), .requestable)
        XCTAssertEqual(SeerrShow(status: SeerrStatus(.blocklisted), seasons: []).shown(for: [false, true]), .blocklisted)
    }

    func test_4KOnItsWayLeavesHDRequestable() throws {
        let movie = try SeerrClient.movieStatus(fromDetails: Data(#"{"mediaInfo":{"status":1,"status4k":2}}"#.utf8))
        XCTAssertEqual(movie, SeerrStatus(.requestable, fourK: .requested))
        XCTAssertEqual(movie.shown(for: [false, true]), .requestable)
        XCTAssertEqual(movie.shown(for: [true]), .requested)

        // A title here in 4K only is in the library, so search leaves it out.
        let searchJSON = Data(#"{"results":[{"id":1,"mediaType":"movie","title":"4K Hit","mediaInfo":{"status":1,"status4k":5}}]}"#.utf8)
        XCTAssertTrue(SeerrTitle.requestable(try SeerrClient.titles(fromSearch: searchJSON)).isEmpty)

        let tvJSON = Data("""
        {"seasons":[{"seasonNumber":1},{"seasonNumber":2}],
         "mediaInfo":{"status":1,"status4k":4,"seasons":[{"seasonNumber":1,"status":1,"status4k":5}],
           "requests":[{"status":2,"is4k":true,"seasons":[{"seasonNumber":2,"status":2}]}]}}
        """.utf8)
        let show = try SeerrClient.show(fromDetails: tvJSON)
        XCTAssertEqual(show.open(nil, is4K: false), [1, 2])
        XCTAssertEqual(show.open(nil, is4K: true), [])
    }

    func test_check_skipsEmptyDisplayName() async throws {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            if request.url?.path.hasSuffix("/status") == true {
                return (Data(#"{"version":"2.3.0"}"#.utf8), Self.httpResponse(request.url!, status: 200))
            }
            return (Data(#"{"id":1,"displayName":"","username":"   ","plexUsername":"tony"}"#.utf8),
                    Self.httpResponse(request.url!, status: 200))
        }
        let info = try await client.check()
        XCTAssertEqual(info, SeerrServerInfo(version: "2.3.0", user: "tony"))
    }

    func test_errorPayload_readsErrorFieldAndPreservesCancellation() async {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let errorClient = SeerrClient(base: base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            (Data(#"{"error":"Quota exceeded"}"#.utf8), Self.httpResponse(request.url!, status: 403))
        }
        do {
            _ = try await errorClient.search("Dune")
            XCTFail("Expected server error")
        } catch {
            XCTAssertEqual(error as? SeerrError, .server(status: 403, message: "Quota exceeded"))
        }

        let cancelClient = SeerrClient(base: base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { _ in
            throw URLError(.cancelled)
        }
        do {
            _ = try await cancelClient.search("Dune")
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func test_qualityOptions_throwsWhenAllServersFail() async {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            if request.url?.path.hasSuffix("/service/radarr") == true {
                return (Data(#"[{"id":1,"is4k":false,"isDefault":true,"activeProfileId":4}]"#.utf8),
                        Self.httpResponse(request.url!, status: 200))
            }
            if request.url?.lastPathComponent == "me" {
                return (Data(Self.adminJSON.utf8), Self.httpResponse(request.url!, status: 200))
            }
            return (Data(#"{"message":"Radarr offline"}"#.utf8), Self.httpResponse(request.url!, status: 500))
        }
        do {
            _ = try await client.qualityOptions(.movie)
            XCTFail("Expected error when every Radarr server fails")
        } catch {
            XCTAssertEqual(error as? SeerrError, .server(status: 500, message: "Radarr offline"))
        }
    }

    @MainActor
    func test_requestModel_partiallyAvailableShowKeepsStatusAfterRequestingRemainingSeasons() async {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let tvJSON = Data("""
        {
          "seasons": [
            {"seasonNumber": 1, "name": "Season 1", "episodeCount": 8},
            {"seasonNumber": 2, "name": "Season 2", "episodeCount": 8}
          ],
          "mediaInfo": {
            "status": 4,
            "seasons": [
              {"seasonNumber": 1, "status": 5},
              {"seasonNumber": 2, "status": 1}
            ]
          }
        }
        """.utf8)
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            if request.url?.path.hasSuffix("/status") == true {
                return (Data(#"{"version":"2.0"}"#.utf8), Self.httpResponse(request.url!, status: 200))
            }
            if request.httpMethod == "POST" {
                return try Self.created(request)
            }
            return (tvJSON, Self.httpResponse(request.url!, status: 200))
        }
        let model = SeerrRequestModel(kind: .tv, tmdbID: 100, clientProvider: { client }, qualityProvider: { _ in [] })
        await model.load()
        XCTAssertEqual(model.state, .requestable)
        XCTAssertEqual(model.requestableSeasons, [2])

        await model.request(seasons: [2])
        XCTAssertEqual(model.state, .partiallyAvailable)
        XCTAssertEqual(model.requestableSeasons, [])
    }

    @MainActor
    func test_requestModel_loadFailureAllowsRetryAndDoesNotSendEmptySeasons() async {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let recorder = RequestRecorder()
        let client = SeerrClient(base: base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            await recorder.record(request)
            return (Data(#"{"message":"Server unavailable"}"#.utf8), Self.httpResponse(request.url!, status: 503))
        }
        let model = SeerrRequestModel(kind: .tv, tmdbID: 200, clientProvider: { client }, qualityProvider: { _ in [] })
        await model.load()
        XCTAssertTrue(model.isLoaded)
        XCTAssertTrue(model.loadFailed)
        XCTAssertTrue(model.canRequest)

        await model.request()
        let requests = await recorder.requests
        // Retried GET tv/200 rather than POSTing empty seasons: []
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
        XCTAssertEqual(model.error, "Server unavailable")
    }

    func test_csrfCache_clearRemovesCachedEntries() async {
        let base = URL(string: "http://seerr.lan:5055/api/v1")!
        let cache = SeerrCSRFCache()
        await cache.store(SeerrCSRFTokens(secret: "s", token: "t"), for: base)
        let before = await cache.cached(for: base)
        XCTAssertTrue(before != nil)

        await cache.clear()
        let after = await cache.cached(for: base)
        XCTAssertTrue(after == nil)
    }

    @MainActor
    func test_settingsChangeRequiresNewKeyAndFailedWritesKeepSavedPair() throws {
        var record: String?
        var writable = false
        let store = SeerrSettings.Store(value: #"{"address":"https://first.test","apiKey":"old"}"#,
                                        write: { if writable { record = $0 }; return writable },
                                        remove: { writable })
        let original = store.saved
        var edit = original
        edit.address = "https://first.test/api/v1/"
        XCTAssertEqual(edit.apiKey, "old")
        edit.address = "https://second.test"
        XCTAssertTrue(edit.apiKey.isEmpty)
        XCTAssertNil(edit.credentials)
        XCTAssertThrowsError(try store.save(edit))
        edit.apiKey = "new"
        XCTAssertThrowsError(try store.save(edit)) { XCTAssertEqual($0 as? SeerrError, .storage) }
        XCTAssertThrowsError(try store.clear())
        XCTAssertEqual(store.saved, original)
        writable = true
        try store.save(edit)
        let reopened = SeerrSettings.Store(value: record,
                                           write: { _ in false }, remove: { true })
        XCTAssertEqual(reopened.saved, edit)
        try reopened.clear()
        XCTAssertNil(reopened.saved.credentials)
    }

    @MainActor
    func test_blocklistOverridesMissingSeasonsAndOtherQuality() async throws {
        let data = Data(#"{"mediaInfo":{"status":6,"status4k":3},"seasons":[{"seasonNumber":1}]}"#.utf8)
        let show = try SeerrClient.show(fromDetails: data)
        XCTAssertEqual(show.shown(for: [false, true]), .blocklisted)
        XCTAssertTrue(show.open(nil, is4K: false).isEmpty)
        XCTAssertTrue(show.open(nil, is4K: true).isEmpty)
        let client = SeerrClient(base: Self.base, apiKey: "k", canSubmit: { true }) { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return (data, Self.httpResponse(request.url!, status: 200))
        }
        let model = SeerrRequestModel(kind: .tv, tmdbID: 12, clientProvider: { client }, qualityProvider: { _ in [] })
        await model.load()
        XCTAssertFalse(model.canRequest)
        await model.request(seasons: [1])
        XCTAssertEqual(model.state, .blocklisted)
    }

    func test_partialShowStaysActionableUntilLastMissingSeason() throws {
        let data = Data(#"{"mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}]},"seasons":[{"seasonNumber":1},{"seasonNumber":2},{"seasonNumber":3}]}"#.utf8)
        let show = try SeerrClient.show(fromDetails: data)
        XCTAssertEqual(show.requested([2], is4K: false).shown(for: [false]), .requestable)
        XCTAssertEqual(show.requested([2, 3], is4K: false).shown(for: [false]), .partiallyAvailable)
    }

    @MainActor
    func test_only4KServerIsAskedIn4KWithoutNamingItsDefault() async throws {
        for kind in [SeerrTitle.Kind.movie, .tv] {
            let service = kind == .movie ? "radarr" : "sonarr"
            let recorder = RequestRecorder()
            let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
                await recorder.record(request)
                let url = request.url!
                if request.httpMethod == "POST" { return try Self.created(request) }
                let json: String
                switch url.lastPathComponent {
                case service: json = #"[{"id":47,"is4k":true,"isDefault":true,"activeProfileId":803}]"#
                case "47": json = #"{"profiles":[{"id":803,"name":"Custom Cinema"}]}"#
                case "me": json = Self.adminJSON
                default: json = #"{"seasons":[{"seasonNumber":2}]}"#
                }
                return (Data(json.utf8), Self.httpResponse(url, status: 200))
            }
            let model = SeerrRequestModel(kind: kind, tmdbID: 9, clientProvider: { client },
                                          qualityProvider: { (try? await client.qualityOptions($0)) ?? [] })
            await model.load()
            XCTAssertNil(model.choices())
            XCTAssertEqual(model.qualities.first?.name, "Custom Cinema")
            await model.request()
            XCTAssertEqual(model.state, .requested)
            let requests = await recorder.requests
            let post = try XCTUnwrap(requests.first { $0.httpMethod == "POST" })
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(post.httpBody)) as? [String: Any])
            XCTAssertNil(json["serverId"])
            XCTAssertNil(json["profileId"])
            XCTAssertEqual(json["is4k"] as? Bool, true)
            if kind == .tv { XCTAssertEqual(json["seasons"] as? [Int], [2]) }
        }
    }

    @MainActor
    func test_multipleProfilesRequireSelectionAndSendSelectedServerValues() async throws {
        let recorder = RequestRecorder()
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            await recorder.record(request)
            if request.httpMethod == "POST" { return try Self.created(request) }
            let json: String
            switch request.url!.lastPathComponent {
            case "radarr": json = #"[{"id":93,"is4k":true},{"id":5,"isDefault":true,"activeProfileId":16}]"#
            case "5": json = #"{"profiles":[{"id":13,"name":"Compact"},{"id":16,"name":"Family"}]}"#
            case "93": json = #"{"profiles":[{"id":13,"name":"Projector"}]}"#
            case "me": json = Self.adminJSON
            default: json = "{}"
            }
            return (Data(json.utf8), Self.httpResponse(request.url!, status: 200))
        }
        let model = SeerrRequestModel(kind: .movie, tmdbID: 21, clientProvider: { client },
                                      qualityProvider: { (try? await client.qualityOptions($0)) ?? [] })
        await model.load()
        let choices = try XCTUnwrap(model.choices())
        XCTAssertEqual(choices.map(\.name), ["Family", "Compact", "Projector"])
        await model.request()
        XCTAssertEqual(model.state, .requestable)
        await model.request(quality: choices.last)
        // 4K is on its way; HD can still be asked for.
        XCTAssertEqual(model.state, .requestable)
        XCTAssertEqual(model.choices()?.map(\.name), ["Family", "Compact"])
        let posts = await recorder.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 1)
        let data = try XCTUnwrap(posts.first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["serverId"] as? Int, 93)
        XCTAssertEqual(json["profileId"] as? Int, 13)
        XCTAssertEqual(json["is4k"] as? Bool, true)
    }

    func test_restrictedProfileCannotSubmitEvenAfterStatusSucceeds() async {
        let recorder = RequestRecorder()
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { false }) { request in
            await recorder.record(request)
            return (Data("{}".utf8), Self.httpResponse(request.url!, status: 200))
        }
        do {
            try await client.requestMovie(3)
            XCTFail("Restricted request")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let requests = await recorder.requests
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })
    }

    /// A movie in a library Seerr doesn't scan: nothing to request, but its 4K version still can be.
    @MainActor
    func test_aMovieInALibraryIsAvailable_evenWhenSeerrDoesNotKnow() async {
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            (Data("{}".utf8), Self.httpResponse(request.url!, status: 200))
        }
        let uhd = SeerrQualityOption(serverID: 2, profileID: 1, name: "UHD", is4K: true, isDefault: true)
        let hd = SeerrQualityOption(serverID: 1, profileID: 1, name: "HD", is4K: false, isDefault: true)
        func model(_ kind: SeerrTitle.Kind, _ qualities: [SeerrQualityOption]) async -> SeerrRequestModel {
            let model = SeerrRequestModel(kind: kind, tmdbID: 6, clientProvider: { client }, qualityProvider: { _ in qualities },
                                          isMovieOwned: { $0 == 6 })
            await model.load()
            return model
        }
        let owned = await model(.movie, [hd])
        XCTAssertEqual(owned.state, .available)
        XCTAssertFalse(owned.canRequest)
        let in4K = await model(.movie, [hd, uhd])
        XCTAssertTrue(in4K.canRequest)
        XCTAssertEqual(in4K.options().map(\.name), ["UHD"])
        let show = await model(.tv, [hd])
        XCTAssertNotEqual(show.state, .available, "it can still miss seasons")
    }

    @MainActor
    func test_isMovieOwned_asksEveryServer_andDoesNotWaitForASlowOne() async {
        let without = StubMediaProvider(id: "a"), with = StubMediaProvider(id: "b"), slow = StubMediaProvider(id: "c")
        with.ownedItemsResult = [JellyfinFixtures.mediaItem("m")]
        slow.ownedItemsGate = { try? await Task.sleep(for: .seconds(20)) }
        let found = await SeerrCatalog.isMovieOwned(6, on: [without, with, slow])
        XCTAssertTrue(found)
        XCTAssertEqual(with.ownedRequests.first?.first?.externalIDs, ["tmdb": "6"])
        let start = ContinuousClock.now
        let missing = await SeerrCatalog.isMovieOwned(6, on: [without, slow], limit: .milliseconds(200))
        XCTAssertFalse(missing)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
    }

    @MainActor
    func test_unexpectedSuccessResponseDoesNotMarkMovieRequested() async {
        for json in ["<html>Login</html>", "{}", #"{"id":8,"type":"movie","status":2,"is4k":false,"media":{"tmdbId":999}}"#] {
            let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
                let body = request.httpMethod == "POST" ? json : "{}"
                return (Data(body.utf8), Self.httpResponse(request.url!, status: 200))
            }
            let model = SeerrRequestModel(kind: .movie, tmdbID: 6, clientProvider: { client }, qualityProvider: { _ in [] })
            await model.load()
            await model.request()
            XCTAssertEqual(model.state, .requestable)
            XCTAssertEqual(model.error, SeerrError.notSeerr.localizedDescription)
        }
    }

    func test_permissionRecheckedAfterCSRFRefresh() async {
        let recorder = RequestRecorder()
        let permission = await MainActor.run { SubmissionPermission() }
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(),
                                 canSubmit: { permission.allowed }) { request in
            let index = await recorder.record(request)
            if index == 2 { await MainActor.run { permission.allowed = false } }
            let status = request.httpMethod == "POST" ? 403 : 200
            let headers = ["Set-Cookie": "_csrf=s\(index); Path=/, XSRF-TOKEN=t\(index); Path=/"]
            return (Data("{}".utf8), Self.httpResponse(request.url!, status: status, headers: headers))
        }
        do {
            try await client.requestMovie(1)
            XCTFail("Restricted retry")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let requests = await recorder.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "POST", "GET"])
        XCTAssertEqual(requests.first { $0.httpMethod == "POST" }?.value(forHTTPHeaderField: "X-XSRF-TOKEN"), "t0")
    }

    @MainActor
    func test_searchKeepsSeerrMatchesDuringLibraryOutage() throws {
        let data = Data(#"{"results":[{"id":3,"mediaType":"movie","title":"Test"}]}"#.utf8)
        let titles = try SeerrClient.titles(fromSearch: data)
        XCTAssertNil(SeerrCatalog.searchError("offline", titles: titles))
        XCTAssertEqual(SeerrCatalog.searchError("offline", titles: []), "offline")
        XCTAssertNil(SeerrCatalog.searchError(nil, titles: []))
    }

    @MainActor
    func test_tmdbFallbackUsesGenresAndExcludesSeedAndDuplicates() async throws {
        let source = DiscoverDetailSource(fallback: TMDBMetadataSource(service: TestCatalog()))
        let results = try await source.recommendations(for: MediaItemRef(providerID: "tmdb", itemID: "tv:10"))
        XCTAssertEqual(results.map(\.ref.itemID), ["tv:11"])
    }

    @MainActor
    func test_defaultQualityNamesNoServerOrProfile() async throws {
        let recorder = RequestRecorder()
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            await recorder.record(request)
            guard request.httpMethod == "POST" else { return (Data("{}".utf8), Self.httpResponse(request.url!, status: 200)) }
            return try Self.created(request)
        }
        let option = SeerrQualityOption(serverID: 5, profileID: 16, name: "Family", is4K: false, isDefault: true)
        try await client.requestMovie(3, quality: option)
        let requests = await recorder.requests
        let body = try XCTUnwrap(requests.last?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(json["serverId"])
        XCTAssertNil(json["profileId"])
        XCTAssertEqual(json["is4k"] as? Bool, false)
    }

    /// A reply for the last server or profile must not mark titles for the one now in use.
    @MainActor
    func test_replyAfterASettingsChangeIsDropped() async {
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            guard request.httpMethod == "POST" else { return (Data("{}".utf8), Self.httpResponse(request.url!, status: 200)) }
            await MainActor.run { try? SeerrSettings.clear(scope: .syncedRemoval) }
            return try Self.created(request)
        }
        let model = SeerrRequestModel(kind: .movie, tmdbID: 6, clientProvider: { client }, qualityProvider: { _ in [] })
        await model.load()
        await model.request()
        XCTAssertEqual(model.state, .requestable)
        XCTAssertNil(model.error)
    }

    func test_redirectIsNamed() async {
        let client = SeerrClient(base: Self.base, apiKey: "k", csrfCache: SeerrCSRFCache(), canSubmit: { true }) { request in
            (Data(), Self.httpResponse(request.url!, status: 301))
        }
        do {
            _ = try await client.check()
            XCTFail("Expected a redirect error")
        } catch {
            XCTAssertEqual(error as? SeerrError, .redirected)
        }
    }

    func test_quickConnectSecretIsRedacted() {
        let line = SensitiveDataRedactor.redact("GET http://seerr.lan/api/v1/auth/jellyfin/quickconnect/check?secret=abc123&x=1")
        XCTAssertFalse(line.contains("abc123"))
    }

    /// The page's first answer is the catalog's own, and never waits for Plex or Seerr.
    @MainActor
    func test_itemDetailIsTheCatalogsOwn() async throws {
        let source = DiscoverDetailSource(fallback: TMDBMetadataSource(service: TestCatalog()))
        let ref = MediaItemRef(providerID: "tmdb", itemID: "tv:10")
        let quick = try await source.itemDetail(ref)
        XCTAssertEqual(quick.item.title, "Seed")
        // With no Plex account and no Seerr the full answer is the same one.
        var full: [String] = []
        for await detail in source.fullDetails(ref) { full.append(detail.item.title) }
        XCTAssertEqual(full, ["Seed"])
    }

    /// The slow sources of a page never hold back the ones that answered.
    @MainActor
    func test_pageShowsEachAnswerAsItComes() async throws {
        let source = StepSource(), related = AsyncStream<[MediaItem]>.makeStream()
        let title = StepSource.detail("Seed").item
        var pages = CatalogTitlePage.updates(for: title, from: CatalogTitlePage(), source: source,
                                             related: { related.stream }).makeAsyncIterator()
        // Neither the quick answer nor the fuller one has come.
        related.continuation.yield([title])
        var page = await pages.next()
        XCTAssertNil(page?.detail)
        XCTAssertEqual(page?.related.count, 1)
        // The fuller one comes first, and the late quick one doesn't replace it.
        source.full.continuation.yield(StepSource.detail("Seerr"))
        page = await pages.next()
        XCTAssertEqual(page?.detail?.item.title, "Seerr")
        source.quick.continuation.yield(StepSource.detail("Quick"))
        source.quick.continuation.finish()
        source.full.continuation.yield(StepSource.detail("Plex"))
        page = await pages.next()
        XCTAssertEqual(page?.detail?.item.title, "Plex")
        source.full.continuation.finish()
        related.continuation.finish()
        page = await pages.next()
        XCTAssertNil(page)
    }

    @MainActor
    func test_relatedTakesTheFirstAnswerThenSeerrs() async {
        let ours = [StepSource.detail("Ours").item], theirs = [StepSource.detail("Theirs").item]
        func shown(_ catalog: [MediaItem], after catalogDelay: Int, _ seerr: [MediaItem], after seerrDelay: Int) async -> [String] {
            var titles: [String] = []
            for await items in SeerrCatalog.relatedUpdates(
                catalog: { try? await Task.sleep(for: .milliseconds(catalogDelay)); return catalog },
                seerr: { try? await Task.sleep(for: .milliseconds(seerrDelay)); return seerr }) { titles.append(items[0].title) }
            return titles
        }
        let catalogFirst = await shown(ours, after: 0, theirs, after: 200)
        XCTAssertEqual(catalogFirst, ["Ours", "Theirs"])
        let seerrFirst = await shown(ours, after: 200, theirs, after: 0)
        XCTAssertEqual(seerrFirst, ["Theirs"])
        let seerrDown = await shown(ours, after: 0, [], after: 0)
        XCTAssertEqual(seerrDown, ["Ours"])
    }

    private static let base = URL(string: "https://seerr.test/api/v1")!
    private static let admin = SeerrUser(id: 1, name: "Admin", permissions: 2)
    private static let adminJSON = #"{"id":1,"displayName":"Admin","permissions":2}"#

    private static func created(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: [
            "id": 81, "type": try XCTUnwrap(body["mediaType"]), "status": 2,
            "media": ["tmdbId": try XCTUnwrap(body["mediaId"])], "is4k": body["is4k"] ?? false
        ])
        return (data, httpResponse(request.url!, status: 201))
    }

    private static func httpResponse(_ url: URL, status: Int, headers: [String: String]? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }
}

private actor RequestRecorder {
    private(set) var requests: [URLRequest] = []

    @discardableResult
    func record(_ request: URLRequest) -> Int {
        let index = requests.count
        requests.append(request)
        return index
    }
}

@MainActor private final class SubmissionPermission {
    var allowed = true
}

/// A source whose quick and fuller answers come when the test says so.
@MainActor private final class StepSource: MetadataSource {
    let quick = AsyncStream<MediaItemDetail>.makeStream()
    let full = AsyncStream<MediaItemDetail>.makeStream()

    static func detail(_ title: String) -> MediaItemDetail {
        let json = #"{"id":10,"title":"\#(title)"}"#
        return try! SeerrClient.detail(from: Data(json.utf8), kind: .movie, ratings: [])
    }

    func curatedSection(_ section: CuratedSection) async throws -> [MediaItem] { [] }
    func search(_ query: String) async throws -> [MediaItem] { [] }
    func recommendations(for ref: MediaItemRef) async throws -> [MediaItem] { [] }
    func fullDetails(_ ref: MediaItemRef) -> AsyncStream<MediaItemDetail> { full.stream }
    func itemDetail(_ ref: MediaItemRef) async throws -> MediaItemDetail {
        for await detail in quick.stream { return detail }
        throw MediaProviderError.notFound
    }
}

private struct TestCatalog: TMDBCatalogFetching {
    func fetchSection(_ section: TMDBDiscoverSection) async -> [TMDBListItem] { [] }

    func fetchDetail(tmdbId: Int, type: TMDBMediaType) async -> TMDBItemDetail? {
        TMDBItemDetail(id: tmdbId, title: "Seed", overview: nil, posterPath: nil, backdropPath: nil,
                       releaseDate: nil, runtime: nil, genres: [.init(id: 17, name: "Genre")],
                       voteAverage: nil, cast: [], mediaType: type)
    }

    func discover(type: TMDBMediaType, withGenres: [Int], withKeywords: [Int]) async -> [TMDBListItem] {
        XCTAssertEqual(type, .tv)
        XCTAssertEqual(withGenres, [17])
        return [10, 11, 11].map {
            TMDBListItem(id: $0, title: "Title", overview: nil, posterPath: nil, backdropPath: nil,
                         releaseDate: nil, voteAverage: nil, mediaType: type)
        }
    }
}
