// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class SeerrAddressSuggestionTests: XCTestCase {
    private func addresses(_ urls: String...) -> [String] {
        SeerrSettings.addressSuggestions(servers: urls.map { (kind: .plex, url: $0) }).map(\.address)
    }

    func test_eachLocalServer_givesSeerrsPortOnItsHost() {
        XCTAssertEqual(addresses("http://192.168.1.5:32400", "http://nas:8096", "https://media.lan/jellyfin"),
                       ["http://192.168.1.5:5055", "http://nas:5055", "http://media.lan:5055"])
    }

    func test_plexDirect_isItsAddress_whenLocal() {
        XCTAssertEqual(addresses("https://192-168-1-5.abc123.plex.direct:32400"), ["http://192.168.1.5:5055"])
        XCTAssertEqual(addresses("https://84-12-3-4.abc123.plex.direct:32400"), [])
    }

    func test_aServerOnTheInternet_givesNone() {
        XCTAssertEqual(addresses("https://media.example.com", "http://84.12.3.4:32400", ""), [])
    }

    func test_oneMachine_isOneSuggestion_namingBothServers() {
        let found = SeerrSettings.addressSuggestions(servers: [
            (kind: .plex, url: "http://192.168.1.5:32400"), (kind: .jellyfin, url: "http://192.168.1.5:8096"),
            (kind: .plex, url: "http://192.168.1.5:32401")
        ])
        XCTAssertEqual(found, [SeerrSettings.AddressSuggestion(origin: "Plex, Jellyfin", address: "http://192.168.1.5:5055")])
    }
}
