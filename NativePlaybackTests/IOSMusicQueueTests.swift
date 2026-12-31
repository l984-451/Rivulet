// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

#if os(iOS)
import Testing
@testable import Rivulet_iOS

@Suite(.serialized)
@MainActor
struct IOSMusicQueueTests {
    private func track(_ id: String) -> MusicTrack {
        MusicTrack(ref: MediaItemRef(providerID: "test", itemID: id), title: id,
                   albumRef: nil, albumTitle: nil, artistRef: nil, artistName: nil,
                   trackNumber: nil, discNumber: nil, duration: 180, audioCodec: nil, bitrate: nil, sampleRate: nil,
                   artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil), userState: .empty)
    }

    @Test func manualOrderSurvivesShuffleAndRemovalOfOneDuplicate() {
        let player = MusicQueue.shared
        player.clear()
        defer { player.clear() }
        player.currentTrack = track("current")
        let a = track("a"), b = track("b")
        player.addToEnd(tracks: [a, a, b])
        player.editUpcoming(player.queue) { $0.swapAt(0, 2) }
        player.toggleShuffle()
        player.editUpcoming(player.queue) { items in
            if let index = items.firstIndex(of: a) { items.remove(at: index) }
        }
        player.toggleShuffle()
        #expect(player.queue == [b, a])
    }

    @Test func lateGestureCannotEditTheFollowingQueue() {
        let player = MusicQueue.shared
        player.clear()
        defer { player.clear() }
        player.currentTrack = track("current")
        let displayed = [track("a"), track("b")]
        player.queue = displayed
        player.currentTrack = player.queue.removeFirst()
        player.editUpcoming(displayed) { $0.removeAll() }
        #expect(player.queue == [track("b")])
    }
}
#endif
