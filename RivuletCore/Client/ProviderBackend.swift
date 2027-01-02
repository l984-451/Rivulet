// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// The iOS player's server calls for one provider (Jellyfin, Emby, or any `MediaProvider`),
/// all through the seam. The player reads a Plex-shaped display shim of the item
/// (`ProviderPlaybackMetadata`) while the real stream, session and reports stay here.
@MainActor
final class ProviderBackend: PlayerBackend {
    let provider: any MediaProvider
    private let onWatchStateChange: @MainActor () async -> Void
    /// Titles the player can be asked about again (Up Next, playlist entries), by item id.
    private var items: [String: MediaItem] = [:]
    private let ledger = ProviderReportLedger()
    private let reportTimeout: Duration

    init(provider: any MediaProvider, reportTimeout: Duration = PlaybackReportTimeout.duration,
         onWatchStateChange: @escaping @MainActor () async -> Void = {}) {
        self.provider = provider
        self.reportTimeout = reportTimeout
        self.onWatchStateChange = onWatchStateChange
    }

    func register(_ items: [MediaItem]) {
        for item in items { self.items[item.ref.itemID] = item }
    }

    // MARK: - Starting

    /// `item` as a request: the stream and extras from its provider, the quality decision, the resume point.
    func firstPlayback(of item: MediaItem, fromBeginning: Bool, sourceID: String? = nil,
                       quality: StreamingQuality? = nil,
                       throughput: (kbps: Int, at: Date)? = nil,
                       startOffset: TimeInterval? = nil, startIsTitleTime: Bool = false) async throws -> PlexPlaybackRequest {
        register([item])
        let playback = try await ProviderPlayback.prepare(
            item: item, provider: provider, version: sourceID.map(VersionChoice.source) ?? .best,
            quality: quality, throughput: throughput, fromBeginning: fromBeginning, explicitStartOffset: startOffset)
        let start = startOffset.map { startIsTitleTime ? $0 : playback.titleTime($0) }
            ?? ProviderPlayback.startOffset(detailOffset: playback.detail.item.userState.viewOffset, fromBeginning: fromBeginning)
        return try await request(from: playback, startTime: start, picks: nil)
    }

    func upNextPlayback(for item: PlexMetadata, quality: StreamingQuality?,
                        previous: PlexPlaybackRequest?) async throws -> PlexPlaybackRequest {
        guard let key = item.ratingKey else { throw MediaProviderError.notFound }
        // A downloaded episode plays its file, online or not.
        if let known = items[key], let local = ClientHost.offline.localPlayback(for: known) { return local }
        let target: MediaItem
        if let known = items[key] {
            target = known
        } else {
            target = try await provider.fullDetail(for: MediaItemRef(providerID: provider.id, itemID: key)).item
        }
        let measured = previous?.freshMeasurement.flatMap { m in m.kbps.map { ($0, m.at) } }
        return try await firstPlayback(of: target, fromBeginning: false, quality: quality, throughput: measured)
    }

    func featurePlayback(for item: PlexMetadata, version: VersionChoice,
                         previous: PlexPlaybackRequest?) async throws -> PlexPlaybackRequest {
        try await upNextPlayback(for: item, quality: nil, previous: previous)
    }

    func reloadedPlayback(of request: PlexPlaybackRequest, quality: StreamingQuality, plan: StreamPlan?,
                          at time: TimeInterval, streams: TrackPicks?, forAirPlay: Bool) async throws -> PlexPlaybackRequest {
        guard let playback = request.providerPlayback else { throw MediaProviderError.notFound }
        let next = try await playback.reloaded(quality: quality, plan: plan, at: time, tracks: streams, forAirPlay: forAirPlay)
        return try await self.request(from: next, startTime: time > 1 ? time : nil, picks: streams, forAirPlay: forAirPlay)
    }

    func requestWithNewSubtitle(_ request: PlexPlaybackRequest, known: Set<Int>,
                                at time: TimeInterval) async throws -> (request: PlexPlaybackRequest, trackID: Int)? {
        guard var playback = request.providerPlayback,
              let search = request.subtitleSearch as? ProviderSubtitleSearch,
              let (detail, trackID) = try await search.detailWithNewSubtitle(sourceID: playback.stream.source.id, known: known)
        else { return nil }
        playback.detail = detail
        let picks = TrackPicks(audio: nil, subtitle: .track(trackID))
        let next = try await playback.reloaded(quality: request.quality, plan: request.plan, at: time, tracks: picks)
        return (try await self.request(from: next, startTime: time > 1 ? time : nil, picks: picks), trackID)
    }

    /// The player's request for `playback`. A transcode starts on the tracks the saved intents pick
    /// (`picks` when the player made a choice), since a provider burns or selects them at session start.
    private func request(from playback: ProviderPlayback, startTime: TimeInterval?,
                         picks: TrackPicks?, forAirPlay: Bool = false) async throws -> PlexPlaybackRequest {
        var playback = playback
        var source = playback.stream.source
        var picks = picks
        let plan = playback.effectivePlan
        if plan != .original {
            if picks == nil {
                let shim = ProviderPlaybackMetadata.make(detail: playback.detail, source: source, extras: playback.extras)
                let streams = shim.Media?.first?.Part?.first?.Stream ?? []
                let wanted = TrackIntentResolver.startingPlexSelection(streams: streams)
                let audio = streams.first { $0.isAudio && $0.selected == true }?.id
                let subtitle = SubtitlePick(streams.first { $0.isSubtitle && $0.selected == true }?.id)
                if wanted.audio != audio || wanted.subtitle != subtitle {
                    playback = try await playback.reloaded(quality: playback.quality.choice, plan: plan,
                                                           at: startTime ?? 0, tracks: wanted, forAirPlay: forAirPlay)
                    source = playback.stream.source
                    picks = wanted
                }
            }
            if let picks { source = ProviderPlaybackMetadata.applying(picks, to: source) }
        }
        guard let url = source.streamURL else { throw MediaProviderError.notPlayable }
        register([playback.detail.item])
        let shim = ProviderPlaybackMetadata.make(detail: playback.detail, source: source, extras: playback.extras)
        let isTranscode = playback.stream.source.streamKind != .directPlay
        let sessionID = playback.stream.playSessionID
        let file = playback.detail.mediaSources.first { $0.id == source.id } ?? source
        return PlexPlaybackRequest(
            item: shim,
            url: url,
            headers: playback.stream.headers,
            markers: shim.Marker ?? [],
            serverURL: "",
            token: "",
            quality: playback.quality.choice,
            plan: plan,
            sourceKbps: file.sourceKbps,
            mediaIndex: 0,
            transcodeSessionID: isTranscode ? sessionID : nil,
            measuredKbps: playback.quality.throughput?.kbps,
            measuredAt: playback.quality.throughput?.at,
            startTime: startTime,
            directPlaySessionID: isTranscode ? nil : sessionID,
            providerPlayback: playback,
            isForAirPlay: forAirPlay && isTranscode
        )
    }

    // MARK: - Reporting

    @discardableResult
    func reportProgress(for request: PlexPlaybackRequest, time: TimeInterval, state: String) async -> ServerSessionChange? {
        // A downloaded file keeps its own resume point; the server hears at the end, or when it is back.
        if request.isLocal {
            ClientHost.offline.noteProgress(for: request, offsetMs: Int(time * 1000), watched: false, persist: state != "playing")
            if state == "stopped", let key = request.item.ratingKey {
                ClientHost.offline.recordProgress(providerID: provider.id, itemID: key, offsetMs: Int(time * 1000),
                                          durationMs: request.item.duration, watched: false, at: Date())
            }
            return nil
        }
        guard let playback = request.providerPlayback else { return nil }
        try? await PlaybackReportTimeout.run(for: reportTimeout) { @MainActor in
            await self.ledger.report(self.reportKey(request), make: { self.reporter(for: playback) }, state: state, time: time)
        }
        return nil
    }

    func openPlaySession(_ request: PlexPlaybackRequest) async -> ServerRefusal? {
        guard let playback = request.providerPlayback else { return nil }
        try? await PlaybackReportTimeout.run(for: reportTimeout) { @MainActor in
            await self.ledger.open(self.reportKey(request), make: { self.reporter(for: playback) }, position: request.startTime ?? 0)
        }
        return nil
    }

    /// Ends a replaced stream's session, direct play or transcode, at the last position it reported,
    /// so the server frees what it holds without moving the resume point.
    func stopTranscode(_ request: PlexPlaybackRequest) async {
        guard let playback = request.providerPlayback else { return }
        try? await PlaybackReportTimeout.run(for: reportTimeout) { @MainActor in
            await self.ledger.stop(self.reportKey(request), make: { self.reporter(for: playback) }, fallback: request.startTime ?? 0)
        }
    }

    private func reporter(for playback: ProviderPlayback) -> any ProgressReporter {
        playback.progressReporter()
    }

    /// One report per play session; a request with no session id is its own.
    private func reportKey(_ request: PlexPlaybackRequest) -> String {
        request.providerPlayback?.stream.playSessionID ?? request.id
    }

    // MARK: - Items

    func markWatched(_ request: PlexPlaybackRequest) async {
        if request.isLocal, let key = request.item.ratingKey {
            ClientHost.offline.noteProgress(for: request, offsetMs: 0, watched: true, persist: true)
            let duration = request.item.duration
            ClientHost.offline.recordProgress(providerID: provider.id, itemID: key, offsetMs: duration ?? 0,
                                      durationMs: duration, watched: true, at: Date())
            return
        }
        guard let ref = request.providerPlayback?.item.ref else { return }
        try? await PlaybackReportTimeout.run(for: reportTimeout) { @MainActor in
            try await self.provider.markPlayed(ref)
        }
    }

    func nextEpisode(after episode: PlexMetadata, in request: PlexPlaybackRequest) async -> PlexMetadata? {
        guard let key = episode.ratingKey, let current = items[key] ?? request.providerPlayback?.detail.item,
              current.ref.itemID == key else { return nil }
        let result = await EpisodePicker.upNext(after: current, provider: provider)
        register(result.season + [result.next].compactMap { $0 })
        if let next = result.next { return ProviderPlaybackMetadata.listing(item: next) }
        // Offline, or the server has no more: the next episode that is on the device.
        let center = ClientHost.offline
        guard let downloaded = DownloadRules.nextDownloaded(
            afterShow: current.grandparentRef?.itemID, season: current.seasonNumber ?? 0, episode: current.episodeNumber ?? 0,
            providerID: provider.id, in: center.visibleRecords) else { return nil }
        register([downloaded.item])
        return ProviderPlaybackMetadata.listing(item: downloaded.item)
    }

    /// The transcode reads its picks from the URL it was built with, so there is nothing to write.
    func selectStream(_ picks: TrackPicks, in request: PlexPlaybackRequest) async {}

    func artworkURL(for item: PlexMetadata, kind: PlexSession.ArtworkKind, width: Int, height: Int) -> URL? {
        guard let key = item.ratingKey, let known = items[key] else { return nil }
        let art: URL? = switch kind {
        case .poster: known.kind == .episode
            ? known.grandparentArtwork?.poster ?? known.artwork.poster : known.artwork.poster
        case .thumb: known.artwork.thumbnail ?? known.artwork.poster
        case .backdrop: known.artwork.backdrop ?? known.artwork.thumbnail
        }
        return art.map { provider.imageURL($0, width: width, height: height) }
    }

    /// Chapters carry no server image path in the shim.
    func imageURL(path: String?, width: Int, height: Int, serverID: String?) -> URL? { nil }

    /// After a stopped report and a scrobble: send what a download queued, then repaint.
    func watchStateDidChange() async {
        _ = await ClientHost.offline.flushProviders()
        await onWatchStateChange()
    }
}
