// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ProviderPlayback+Stack.swift
//  Rivulet
//
//  A Jellyfin or Emby title split into files (pt1, pt2) plays back to back on one
//  timeline, as a Plex stack does.
//

import Foundation

/// Where a split title's time sits on its first file. The server keeps one resume point for the
/// title and marks it played at 90% of the first file, whatever the later files add.
struct SplitTitleClock: Sendable {
    let first: TimeInterval
    let total: TimeInterval

    /// Title time against server time. True time up to 80% of the first file, so other apps agree
    /// there; the rest of the title fits before the end, its own 90% on the server's.
    private var points: [(title: TimeInterval, server: TimeInterval)] {
        [(0, 0), (0.8 * first, 0.8 * first), (0.9 * total, 0.9 * first), (total, first)]
    }

    func serverTime(_ title: TimeInterval) -> TimeInterval { map(title, from: \.title, to: \.server) }
    func titleTime(_ server: TimeInterval) -> TimeInterval { map(server, from: \.server, to: \.title) }

    private typealias Point = (title: TimeInterval, server: TimeInterval)

    private func map(_ time: TimeInterval, from: KeyPath<Point, TimeInterval>, to: KeyPath<Point, TimeInterval>) -> TimeInterval {
        let points = points
        guard let end = points.firstIndex(where: { time < $0[keyPath: from] }) else { return points[3][keyPath: to] }
        guard end > 0 else { return 0 }
        let (low, high) = (points[end - 1], points[end])
        let share = (time - low[keyPath: from]) / (high[keyPath: from] - low[keyPath: from])
        return low[keyPath: to] + share * (high[keyPath: to] - low[keyPath: to])
    }
}

extension ProviderPlayback {
    /// Every file of a split title, nil for one file or when any part will not direct play.
    static func splitStack(of detail: MediaItemDetail, first: StreamInfo, provider: any MediaProvider)
        async -> StackedParts<StackedPartFile>? {
        guard first.source.streamKind == .directPlay else { return nil }
        var parts = [(file: StackedPartFile, duration: TimeInterval?)]()
        var streams = [first]
        for ref in await provider.additionalParts(of: detail, source: first.source) {
            guard let stream = try? await provider.resolveStream(for: ref, sourceID: nil) else { return nil }
            streams.append(stream)
        }
        for stream in streams {
            guard let url = stream.source.streamURL, stream.source.streamKind == .directPlay else { return nil }
            parts.append((StackedPartFile(url: url, sidecars: stream.source.sidecarSubtitles), stream.source.duration))
        }
        return StackedParts(parts)
    }

    /// Puts the title's length, resume point and markers on the stack's timeline.
    mutating func adopt(_ stack: StackedParts<StackedPartFile>) {
        let clock = SplitTitleClock(first: stack.starts[1], total: stack.duration)
        self.stack = stack
        splitClock = clock
        stream.source.duration = stack.duration
        detail.item.runtime = stack.duration
        detail.item.userState.viewOffset = clock.titleTime(detail.item.userState.viewOffset)
        extras = playable(extras)
    }

    /// The server's markers are the first file's, whose credits are not the title's.
    func playable(_ extras: PlaybackExtras) -> PlaybackExtras {
        guard stack != nil else { return extras }
        return PlaybackExtras(markers: extras.markers.filter { $0.kind != .credits })
    }

    /// A server offset (a list item's resume point, a link's) on the title's timeline.
    func titleTime(_ serverTime: TimeInterval) -> TimeInterval { splitClock?.titleTime(serverTime) ?? serverTime }

    func progressReporter() -> any ProgressReporter {
        let base = provider.progressReporter(for: item.ref, sourceID: stream.source.id,
                                             playSessionID: stream.playSessionID)
        return splitClock.map { SplitTitleReporter(base: base, clock: $0) } ?? base
    }
}

/// Reports title time to the server on the first file's clock.
private struct SplitTitleReporter: ProgressReporter {
    let base: any ProgressReporter
    let clock: SplitTitleClock

    func start(position: TimeInterval) async throws { try await base.start(position: clock.serverTime(position)) }
    func progress(position: TimeInterval) async { await base.progress(position: clock.serverTime(position)) }
    func paused(at position: TimeInterval) async { await base.paused(at: clock.serverTime(position)) }
    func stopped(at position: TimeInterval) async { await base.stopped(at: clock.serverTime(position)) }
}

extension MediaSource {
    /// External subtitle files, registered with the engine at load.
    var sidecarSubtitles: [SubtitleSidecar] {
        subtitleTracks.filter { !$0.isEmbedded }.compactMap { track in
            guard let url = track.externalURL else { return nil }
            return SubtitleSidecar(
                url: url, name: track.extendedTitle ?? track.title, language: track.language,
                isForced: track.isForced, isHearingImpaired: track.isHearingImpaired,
                isDefault: track.isDefault, formatHint: track.codec)
        }
    }
}
