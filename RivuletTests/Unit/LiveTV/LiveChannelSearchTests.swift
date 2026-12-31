// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  LiveChannelSearchTests.swift
//  RivuletTests
//
//  Looking up a channel by name, number or call sign.
//

import XCTest
@testable import Rivulet

@MainActor
final class LiveChannelSearchTests: XCTestCase {
    private func ch(_ id: String, _ name: String, number: Int? = nil, callSign: String? = nil) -> UnifiedChannel {
        UnifiedChannel(id: id, sourceType: .xtream, sourceId: "x", channelNumber: number.map { ChannelNumber(major: $0) },
                       name: name, callSign: callSign)
    }

    private func names(_ query: String, _ channels: [UnifiedChannel]) -> [String] {
        LiveChannelSearch.search(query, in: .init(channels)).map(\.name)
    }

    func test_normalized_foldsCaseAccentsAndSeparators() {
        XCTAssertEqual(LiveChannelSearch.normalized("| NL |  NPO 1 FHD"), "nl npo 1 fhd")
        XCTAssertEqual(LiveChannelSearch.normalized("Télé-Québec"), "tele quebec")
        XCTAssertEqual(LiveChannelSearch.normalized(" ||| "), "")
    }

    func test_matchesIgnoringSeparatorsAndCase() {
        let channels = [ch("1", "| NL | NPO 1 FHD 50FPS"), ch("2", "| NL | RTL 4 FHD"), ch("3", "| BE | VRT 1")]
        XCTAssertEqual(names("npo 1", channels), ["| NL | NPO 1 FHD 50FPS"])
        XCTAssertEqual(names("RTL", channels), ["| NL | RTL 4 FHD"])
        XCTAssertEqual(names("nl", channels).count, 2)
    }

    func test_everyWordMustMatch() {
        let channels = [ch("1", "Ziggo Sport 2"), ch("2", "Ziggo Sport Golf")]
        XCTAssertEqual(names("ziggo golf", channels), ["Ziggo Sport Golf"])
    }

    func test_ranking_numberThenNameThenPrefixThenWords_notInsideAWord() {
        let channels = [ch("a", "Discovery 24"), ch("b", "24 Kitchen"), ch("c", "NPO 24"), ch("d", "Channel", number: 24),
                        ch("e", "Mix24x7"), ch("f", "24")]
        XCTAssertEqual(names("24", channels), ["Channel", "24", "24 Kitchen", "Discovery 24", "NPO 24"])
    }

    func test_callSign_matches() {
        XCTAssertEqual(names("wnbc", [ch("1", "NBC 4 New York", callSign: "WNBC")]), ["NBC 4 New York"])
    }

    func test_subchannelNumber_matches() {
        let channel = UnifiedChannel(id: "1", sourceType: .xtream, sourceId: "x",
                                     channelNumber: ChannelNumber(major: 5, minor: 1), name: "WXYZ")
        XCTAssertEqual(names("5.1", [channel]), ["WXYZ"])
    }

    func test_emptyOrSeparatorOnlyQuery_findsNothing() {
        let index = LiveChannelSearch.Index([ch("1", "NPO 1")])
        XCTAssertTrue(LiveChannelSearch.search("  ", in: index).isEmpty)
        XCTAssertTrue(LiveChannelSearch.search("|", in: index).isEmpty)
    }

    func test_duplicateChannels_listedOnce() {
        XCTAssertEqual(names("npo", [ch("1", "NPO 1"), ch("1", "NPO 1")]), ["NPO 1"])
    }

    func test_limits() {
        let channels = (0..<300).map { ch("\($0)", "Sport \($0)") }
        XCTAssertEqual(LiveChannelSearch.search("sport", in: .init(channels), limit: 100).count, 100)
        XCTAssertEqual(LiveChannelSearch.search("sport", in: .init(channels)).count, 300)
    }
}
