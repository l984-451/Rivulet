// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  PostVideoMountTests.swift
//  RivuletTests
//

import SwiftUI
import UIKit
import XCTest
@testable import Rivulet

/// The Up Next page mounts only with a real card: a `.loading` fetch for the
/// season's last episode must leave the screen bare (the #497 scrim flash).
@MainActor
final class PostVideoMountTests: XCTestCase {
    private let pid = "jellyfin:srv"

    private func item(_ id: String) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: pid, itemID: id), kind: .movie, title: id, sortTitle: nil,
            overview: nil, year: 2016, runtime: 100, parentRef: nil, grandparentRef: nil,
            episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil)
    }

    private func source(url: URL?) -> MediaSource {
        MediaSource(id: "src", container: "mkv", duration: 100, bitrate: nil, fileSize: nil, fileName: "x.mkv",
                    videoResolution: "1080", videoTracks: [], audioTracks: [], subtitleTracks: [],
                    streamKind: .directPlay, streamURL: url)
    }

    /// A player on the last queue entry, so the end-time fetch finds no next item.
    private func lastItemVM(_ provider: StubMediaProvider) -> UniversalPlayerViewModel {
        let items = [item("m1"), item("m2")]
        let entries = items.enumerated().map { PlaylistEntry(entryID: "pl\($0.offset)", item: $0.element) }
        let url = URL(string: "http://media.local/m2")!
        let playback = ProviderPlayback(
            provider: provider, item: items[1], detail: MediaItemDetail(
                item: items[1], tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [],
                chapters: [], mediaSources: [source(url: url)], trailerURL: nil, contentRating: nil,
                nextEpisode: nil, collections: []),
            stream: StreamInfo(source: source(url: url), playSessionID: "ps1", trackInfoAvailable: true),
            extras: PlaybackExtras())
        let vm = UniversalPlayerViewModel(providerPlayback: playback, startOffset: nil,
                                          playQueue: PlayQueue(entries: entries, startingAt: 1))
        vm.reportPlaybackState(.playing)
        return vm
    }

    private func makeContainer(_ vm: UniversalPlayerViewModel) -> PlayerContainerViewController {
        let container = PlayerContainerViewController(rootView: EmptyView(), viewModel: vm,
                                                      inputCoordinator: PlaybackInputCoordinator())
        container.loadViewIfNeeded()
        return container
    }

    /// Let the main queue run: the state sink is `receive(on: .main)`, and a
    /// suspended test lets the queue (and UIView animations) actually spin.
    private func drain(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// [cards, scrims] among the container's subviews.
    private func mounts(_ container: PlayerContainerViewController) -> [Int] {
        [container.view.subviews.compactMap { $0 as? PostVideoOverlayView }.count,
         container.view.subviews.compactMap { $0 as? SideScrimView }.count]
    }

    func test_loading_mountsNothing() async {
        let vm = lastItemVM(StubMediaProvider(id: pid, kind: .jellyfin))
        let container = makeContainer(vm)
        XCTAssertEqual(mounts(container), [0, 0])

        vm.postVideoState = .loading
        await drain(0.2)

        XCTAssertEqual(mounts(container), [0, 0], ".loading must not mount the card or scrim")
    }

    func test_showingEpisodeSummary_mountsCardAndScrim() async {
        let vm = lastItemVM(StubMediaProvider(id: pid, kind: .jellyfin))
        let container = makeContainer(vm)

        let before = container.view.subviews.count
        vm.postVideoState = .showingEpisodeSummary
        await drain(0.2)

        XCTAssertEqual(vm.postVideoState, .showingEpisodeSummary)
        XCTAssertGreaterThan(container.view.subviews.count, before, "the state sink must mount the card")
        XCTAssertEqual(mounts(container), [1, 1], "card and scrim mount together with real content")

        vm.postVideoState = .hidden
        await drain(1.0)
        XCTAssertEqual(mounts(container), [0, 0])
    }

    func test_hidden_removesCardAndScrim() async {
        let vm = lastItemVM(StubMediaProvider(id: pid, kind: .jellyfin))
        let container = makeContainer(vm)

        vm.postVideoState = .showingEpisodeSummary
        await drain(0.2)
        vm.postVideoState = .hidden
        await drain(1.0) // Long enough for the slide-out completion to remove the scrim.

        XCTAssertEqual(mounts(container), [0, 0])
    }

    /// The #497 flow: the last episode's end fetch goes through `.loading` and
    /// back to `.hidden`, and nothing is ever mounted along the way.
    func test_lastEpisode_endFetchMountsNothing() async {
        let vm = lastItemVM(StubMediaProvider(id: pid, kind: .jellyfin))
        let container = makeContainer(vm)

        await vm.finishPlayback()
        await drain(0.3)

        XCTAssertEqual(vm.postVideoState, .hidden)
        XCTAssertEqual(mounts(container), [0, 0])
    }
}