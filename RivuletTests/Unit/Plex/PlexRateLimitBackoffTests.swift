// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlexRateLimitBackoffTests.swift
//  RivuletTests
//
//  The bounded 429 retry's delay rule (RIVULET-7O): Retry-After when it is
//  affordable, the fixed schedule otherwise.
//

import XCTest
@testable import Rivulet

final class PlexRateLimitBackoffTests: XCTestCase {
    private func response(_ retryAfter: String?) throws -> HTTPURLResponse {
        var request = URLRequest(url: URL(string: "https://server.example/library/metadata/1")!)
        if let retryAfter { request.addValue(retryAfter, forHTTPHeaderField: "Retry-After") }
        return try XCTUnwrap(HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: request.allHTTPHeaderFields))
    }

    func test_noRetryAfter_usesFixedSchedule() throws {
        XCTAssertEqual(PlexNetworkManager.rateLimitBackoffNs(try response(nil), attempt: 1), 500_000_000)
        XCTAssertEqual(PlexNetworkManager.rateLimitBackoffNs(try response(nil), attempt: 2), 1_500_000_000)
    }

    func test_affordableRetryAfter_isHonored() throws {
        XCTAssertEqual(PlexNetworkManager.rateLimitBackoffNs(try response("1"), attempt: 1), 1_000_000_000)
    }

    func test_longOrBogusRetryAfter_fallsBackToSchedule() throws {
        XCTAssertEqual(PlexNetworkManager.rateLimitBackoffNs(try response("30"), attempt: 1), 500_000_000)
        XCTAssertEqual(PlexNetworkManager.rateLimitBackoffNs(try response("later"), attempt: 1), 500_000_000)
        XCTAssertEqual(PlexNetworkManager.rateLimitBackoffNs(try response("0"), attempt: 1), 500_000_000)
    }
}