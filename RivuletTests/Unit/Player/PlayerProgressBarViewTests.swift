// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Testing
import UIKit
@testable import Rivulet

@Suite("PlayerProgressBarView marker coloring")
struct PlayerProgressBarViewTests {
    private func color(_ type: String) -> UIColor {
        PlayerProgressBarView.color(for: PlexMarker(type: type, startTimeOffset: 0, endTimeOffset: 30000))
    }

    @Test("intro, credits and ads each get their own tint")
    func markerKindsAreDistinct() {
        let colors = ["intro", "credits", "commercial"].map(color)
        #expect(Set(colors).count == 3)
    }

    @Test("marker tints are translucent, not solid system colors")
    func markerTintsAreSoft() {
        for type in ["intro", "credits", "commercial"] {
            var alpha: CGFloat = 0
            color(type).getRed(nil, green: nil, blue: nil, alpha: &alpha)
            #expect(alpha < 1)
        }
    }

    private func chapters(_ seconds: [Double]) -> [PlexChapter] {
        seconds.map { PlexChapter(id: nil, tag: nil, index: nil, startTimeOffset: Int($0 * 1000), endTimeOffset: nil, thumb: nil) }
    }

    @Test("chapter starts cut the bar; the title's own ends and near duplicates don't")
    func chapterCuts() {
        #expect(chapters([0, 600, 1800, 3000]).scrubBarCuts(duration: 3600) == [600, 1800, 3000])
        #expect(chapters([0, 5, 600, 605, 3595, 4000]).scrubBarCuts(duration: 3600) == [600])
        #expect(chapters([0, 600]).scrubBarCuts(duration: 0).isEmpty)
        #expect(chapters([]).scrubBarCuts(duration: 3600).isEmpty)
    }

    @Test("a VOD bar with chapters is cut, and the next title starts uncut")
    @MainActor func chaptersMaskTheTrack() {
        let bar = PlayerProgressBarView(frame: CGRect(x: 0, y: 0, width: 1760, height: 120))
        func masked() -> Bool { bar.subviews.contains { $0.layer.mask != nil } }
        func show(_ chapters: [PlexChapter]) {
            bar.update(currentTime: 900, duration: 3600, isScrubbing: false, scrubTime: 0,
                       scrubThumbnail: nil, markers: [], chapters: chapters)
        }
        show(chapters([0, 600, 1800]))
        #expect(masked())
        bar.resetFilmstrip()
        #expect(!masked())
        show([])
        #expect(!masked())
    }
}
