// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class SeerrDestinationMenuTests: XCTestCase {
    private func server(_ id: Int, _ name: String, is4K: Bool = false, isDefault: Bool = false, profile: Int? = 4) -> SeerrDestination {
        SeerrDestination(id: id, name: name, is4K: is4K, isDefault: isDefault, activeProfileID: profile)
    }

    private func option(_ server: Int, _ profile: Int, _ name: String, is4K: Bool = false, isDefault: Bool = false) -> SeerrQualityOption {
        SeerrQualityOption(serverID: server, profileID: profile, name: name, is4K: is4K, isDefault: isDefault)
    }

    func test_serversOrder_HDFirst_defaultFirst_elseSeerrs() throws {
        let servers = [server(1, "UHD", is4K: true, isDefault: true), server(2, "B"), server(3, "A", isDefault: true), server(4, "C")]
        let menu = try XCTUnwrap(SeerrDestinationMenu(destinations: servers, options: servers.map { option($0.id, 4, "HD", is4K: $0.is4K) }))
        XCTAssertEqual(menu.servers.map(\.name), ["A", "B", "C", "UHD"])
        XCTAssertTrue(SeerrDestinationMenu.title(of: menu.servers[0]).contains("(Default)"))
        XCTAssertFalse(SeerrDestinationMenu.title(of: menu.servers[1]).contains("(Default)"))
        XCTAssertTrue(SeerrDestinationMenu.title(of: menu.servers[3]).contains("4K"))
    }

    /// HD already on its way leaves only the 4K qualities: the HD server has nothing left to offer.
    func test_aServerWithNothingLeftToAskFor_isNotListed() throws {
        let hd = server(1, "HD"), uhd = server(2, "UHD", is4K: true)
        let menu = try XCTUnwrap(SeerrDestinationMenu(destinations: [hd, uhd], options: [option(2, 4, "Ultra", is4K: true)]))
        XCTAssertEqual(menu.servers, [uhd])
        XCTAssertNil(SeerrDestinationMenu(destinations: [hd], options: [option(9, 4, "HD")]))
    }

    func test_rows_serversThenAdvanced_theOnlyServerIsRequest() throws {
        let a = server(1, "A", isDefault: true), b = server(2, "B")
        let both = try XCTUnwrap(SeerrDestinationMenu(destinations: [a, b], options: [option(1, 4, "HD"), option(1, 5, "Any"), option(2, 4, "HD")]))
        XCTAssertEqual(both.rows, [.server(a), .server(b), .advanced])
        let one = try XCTUnwrap(SeerrDestinationMenu(destinations: [a], options: [option(1, 4, "HD"), option(1, 5, "Any")]))
        XCTAssertEqual(one.rows, [.request(a), .advanced])
    }

    /// Someone who may not choose only gets each server's default: Advanced would list nothing more.
    func test_rows_noAdvancedWithoutAProfileToChoose() throws {
        let hd = server(1, "HD", isDefault: true), uhd = server(2, "UHD", is4K: true, isDefault: true)
        let menu = try XCTUnwrap(SeerrDestinationMenu(destinations: [hd, uhd],
                                                      options: [option(1, 4, "HD", isDefault: true), option(2, 4, "4K", is4K: true, isDefault: true)]))
        XCTAssertEqual(menu.rows, [.server(hd), .server(uhd)])
    }

    func test_profiles_theServersActiveOneFirst_andIsWhatTheServerRowAsksFor() throws {
        let a = server(1, "A", isDefault: true, profile: 5), b = server(2, "B", profile: 99)
        let options = [option(1, 4, "HD"), option(1, 5, "UHD", isDefault: true), option(2, 4, "HD"), option(2, 7, "Any")]
        let menu = try XCTUnwrap(SeerrDestinationMenu(destinations: [a, b], options: options))
        XCTAssertEqual(menu.profiles(on: a).map(\.name), ["UHD", "HD"])
        XCTAssertEqual(menu.choice(for: a), options[1], "Seerr's default, sent without naming a server")
        XCTAssertEqual(menu.profiles(on: b).map(\.name), ["HD", "Any"], "an unknown active profile keeps the order")
        XCTAssertNotEqual(SeerrDestinationMenu.title(of: options[1], on: a), "UHD")
        XCTAssertEqual(SeerrDestinationMenu.title(of: options[0], on: a), "HD")
    }

    func test_destinations_parse() throws {
        let body = #"[{"id":1,"name":"Radarr","is4k":false,"isDefault":true,"activeProfileId":4},{"id":2}]"#
        XCTAssertEqual(try SeerrClient.destinations(from: Data(body.utf8)),
                       [server(1, "Radarr", isDefault: true), server(2, "#2", profile: nil)])
        XCTAssertThrowsError(try SeerrClient.destinations(from: Data("<html>".utf8)))
    }
}
