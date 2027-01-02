// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import os
import XCTest
@testable import Rivulet

final class ContinueWatchingCardStoreTests: XCTestCase {
    private typealias Store = ContinueWatchingCardStore

    private func image(_ width: Int, _ height: Int) -> CGImage {
        ContinueWatchingCardCompositor.bitmap(width: width, height: height, alpha: .premultipliedLast)!.makeImage()!
    }

    func test_card_isBuiltOnce_andReadBackFromDisk() async {
        let key = UUID().uuidString, builds = OSAllocatedUnfairLock(initialState: 0)
        let card = Store.Card(art: image(80, 62), logo: image(30, 10), titleRect: CGRect(x: 1, y: 2, width: 30, height: 10),
                              isTrailing: true, hidesTitle: false, logoID: "logo")
        let build: @Sendable () async -> (card: Store.Card, complete: Bool)? = { builds.withLock { $0 += 1 }; return (card, true) }
        _ = await Store.card(key, build: build)
        Store.clearMemory()
        XCTAssertNil(Store.cached(key))
        let read = await Store.card(key, build: build)
        XCTAssertEqual(builds.withLock { $0 }, 1)
        XCTAssertEqual(read?.titleRect, card.titleRect)
        XCTAssertEqual(read?.logo?.width, 30)
        XCTAssertEqual(read?.logoID, "logo")
        XCTAssertEqual(read?.isTrailing, true)
        _ = await Store.card(key, rebuilding: true, build: build)
        XCTAssertEqual(builds.withLock { $0 }, 2)
    }

    func test_incompleteCard_isNotKept() async {
        let key = UUID().uuidString
        let card = Store.Card(art: image(8, 6), logo: nil, titleRect: .zero, isTrailing: false, hidesTitle: false, logoID: "logo")
        let shown = await Store.card(key) { (card, false) }
        XCTAssertNotNil(shown)
        let again = await Store.card(key) { nil }
        XCTAssertNil(again)
    }

    func test_stableID_ignoresServerAndToken_notTheImageVersion() {
        func id(_ text: String) -> String { SavedArtworkFolder.stableID(URL(string: text)!) }
        XCTAssertEqual(id("http://10.0.0.2:32400/library/metadata/1/art/5?X-Plex-Token=a"),
                       id("https://x.plex.direct:32400/library/metadata/1/art/5?X-Plex-Token=b"))
        XCTAssertNotEqual(id("http://a/library/metadata/1/art/5"), id("http://a/library/metadata/1/art/6"))
        XCTAssertNotEqual(id("http://a/Items/1/Images/Backdrop?tag=x"), id("http://a/Items/1/Images/Backdrop?tag=y"))
    }

    func test_titleLogo_isShrunk_andReadBackFromDisk() async {
        let key = UUID().uuidString
        let saved = await TitleLogoStore.save(image(4320, 1080), id: "a", key)
        XCTAssertEqual(saved?.image.width, 1200)
        TitleLogoStore.clearMemory()
        let read = await TitleLogoStore.saved(key)
        XCTAssertEqual(read?.image.width, 1200)
        XCTAssertEqual(read?.id, "a")
    }
}
