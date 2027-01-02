// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation
import Observation

/// The big letter over a title-sorted Music list: the one under the finger on the A to Z strip,
/// or the one going by while the list scrolls fast.
@MainActor @Observable
final class MusicScrollLetter {
    /// Set by the strip while it is touched.
    var picked: String?
    private(set) var passing: String?
    var shown: String? { picked ?? passing }

    /// The rows on screen, kept by their appear and disappear.
    @ObservationIgnored var visible = Set<Int>()
    @ObservationIgnored private var last: (offset: Double, time: TimeInterval)?
    @ObservationIgnored private var fastSamples = 0
    @ObservationIgnored private var hide: Task<Void, Never>?

    /// Points per second. Shown from `fast`, then kept until the list slows past `slow`.
    private static let fast = 1800.0, slow = 500.0

    /// Call on every change of the scroll offset. A single jump is not a scroll, so it takes a few fast samples.
    func scrolled(to offset: Double, at time: TimeInterval, in index: LibraryAlphabetIndex?) {
        defer { last = (offset, time) }
        guard let index, let last, time > last.time else { return }
        let speed = abs(offset - last.offset) / (time - last.time)
        fastSamples = speed >= Self.fast ? fastSamples + 1 : 0
        guard fastSamples >= 3 || (passing != nil && speed >= Self.slow) else { return }
        guard !visible.isEmpty, let entry = index.entryIndex(containing: visible.sorted()[visible.count / 2]) else { return }
        let title = index.entries[entry].title
        if passing != title { passing = title }
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.passing = nil }
        }
    }
}
