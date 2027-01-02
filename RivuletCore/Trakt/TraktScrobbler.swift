// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  TraktScrobbler.swift
//  Rivulet
//
//  Sends playing and stopped reports to Trakt alongside the server's own
//  progress reports. Session identity includes the provider id, not just a
//  rating key, because two servers can use the same key for different titles.
//

import Foundation

nonisolated struct TraktScrobbleItem: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case movie(ids: [String: String])
        case episode(ids: [String: String])
        case showEpisode(showIDs: [String: String], season: Int, number: Int)
    }

    let kind: Kind
    let title: String?
    let year: Int?

    var body: [String: any Sendable] {
        switch kind {
        case .movie(let ids):
            var movie: [String: any Sendable] = ["ids": Self.wire(ids)]
            if let title { movie["title"] = title }
            if let year { movie["year"] = year }
            return ["movie": movie]
        case .episode(let ids):
            return ["episode": ["ids": Self.wire(ids)] as [String: any Sendable]]
        case .showEpisode(let showIDs, let season, let number):
            var show: [String: any Sendable] = ["ids": Self.wire(showIDs)]
            if let title { show["title"] = title }
            return ["show": show, "episode": ["season": season, "number": number] as [String: any Sendable]]
        }
    }

    private static func wire(_ ids: [String: String]) -> [String: any Sendable] {
        var out: [String: any Sendable] = [:]
        for (key, value) in ids {
            switch key {
            case "imdb": if value.hasPrefix("tt") { out[key] = value }
            case "tmdb", "tvdb", "trakt": if let number = Int(value) { out[key] = number }
            default: break
            }
        }
        return out
    }

    static func ids(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in raw {
            let key = key.lowercased()
            guard ["imdb", "tmdb", "tvdb", "trakt"].contains(key), !value.isEmpty else { continue }
            out[key] = value
        }
        return out
    }

    static func ids(guids: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for guid in guids {
            if out["imdb"] == nil, let imdb = PlexMetadata.extractImdbId(from: guid) { out["imdb"] = imdb }
            if out["tmdb"] == nil, let tmdb = PlexMetadata.extractTmdbId(from: guid) { out["tmdb"] = String(tmdb) }
            if out["tvdb"] == nil, let tvdb = PlexMetadata.extractTvdbId(from: guid) { out["tvdb"] = String(tvdb) }
        }
        return out
    }

    static func make(for item: PlexMetadata, showIDs: @Sendable () async -> [String: String]) async -> TraktScrobbleItem? {
        let own = ids(guids: (item.Guid ?? []).compactMap(\.id) + [item.guid].compactMap { $0 })
        switch item.type {
        case "movie":
            guard !own.isEmpty else { return nil }
            return TraktScrobbleItem(kind: .movie(ids: own), title: item.title, year: item.year)
        case "episode":
            if !own.isEmpty { return TraktScrobbleItem(kind: .episode(ids: own), title: nil, year: nil) }
            guard let season = item.parentIndex, let number = item.index, number > 0 else { return nil }
            let show = ids(await showIDs())
            guard !show.isEmpty else { return nil }
            return TraktScrobbleItem(kind: .showEpisode(showIDs: show, season: season, number: number),
                                     title: item.grandparentTitle, year: nil)
        default:
            return nil
        }
    }

    static func make(for item: MediaItem, detail: MediaItemDetail?,
                     showIDs: @Sendable () async -> [String: String]) async -> TraktScrobbleItem? {
        var raw = detail?.externalIDs ?? [:]
        for (key, value) in item.externalIDs ?? [:] where raw[key] == nil { raw[key] = value }
        let own = ids(raw)
        switch item.kind {
        case .movie:
            guard !own.isEmpty else { return nil }
            return TraktScrobbleItem(kind: .movie(ids: own), title: item.title, year: item.year)
        case .episode:
            if !own.isEmpty { return TraktScrobbleItem(kind: .episode(ids: own), title: nil, year: nil) }
            guard let season = item.seasonNumber, let number = item.episodeNumber, number > 0 else { return nil }
            let show = ids(await showIDs())
            guard !show.isEmpty else { return nil }
            return TraktScrobbleItem(kind: .showEpisode(showIDs: show, season: season, number: number),
                                     title: item.seriesTitle, year: nil)
        default:
            return nil
        }
    }
}

@MainActor
final class TraktScrobbler {
    static let shared = TraktScrobbler(account: { TraktAccount.shared.generation })

    private struct Session: Sendable {
        let id = UUID()
        let key: String
        let server: MediaProviderKind
        let account: Int
        let item: Task<TraktScrobbleItem?, Never>
        var started = false
        var progress: Double = 0
        var startGeneration = 0
    }

    private var session: Session?
    private var queue: Task<Void, Never>?
    private let client: TraktClient
    private let isSignedIn: @MainActor () -> Bool
    private let isOn: (MediaProviderKind) -> Bool
    private let account: @MainActor () -> Int
    private let providerForID: @MainActor (String) -> (any MediaProvider)?

    init(client: TraktClient = .shared,
         isSignedIn: @escaping @MainActor () -> Bool = { TraktConfig.isConfigured && TraktAccount.shared.isSignedIn },
         isOn: @escaping (MediaProviderKind) -> Bool = { TraktScrobbleSettings.isOn($0) },
         account: @escaping @MainActor () -> Int = { 0 },
         providerForID: @escaping @MainActor (String) -> (any MediaProvider)? = {
             MediaProviderRegistry.shared.provider(for: $0)
         }) {
        self.client = client
        self.isSignedIn = isSignedIn
        self.isOn = isOn
        self.account = account
        self.providerForID = providerForID
    }

    func report(_ item: PlexMetadata, server: MediaProviderKind, providerID: String = "",
                state: PlaybackTimeline.State, at time: TimeInterval,
                showIDs: @escaping @Sendable () async -> [String: String] = { [:] }) {
        // Sign-out and opt-out suppress every further send, including a closing stop.
        guard isSignedIn(), isOn(server) else { session = nil; return }
        guard item.type == "movie" || item.type == "episode",
              let ms = item.duration, ms > 0, let ratingKey = item.ratingKey else { stopCurrent(); return }
        let progress = min(max(time / (Double(ms) / 1000) * 100, 0), 100)
        let account = account()
        let key = "\(account)|\(server.rawValue)|\(providerID)|\(ratingKey)"
        if session?.key != key {
            stopCurrent()
            let snapshot = item
            session = Session(key: key, server: server, account: account,
                              item: Task { await TraktScrobbleItem.make(for: snapshot, showIDs: showIDs) })
        }
        update(state: state, progress: progress)
    }

    func report(_ item: MediaItem, detail: MediaItemDetail? = nil, provider: any MediaProvider,
                state: PlaybackTimeline.State, at time: TimeInterval, duration: TimeInterval? = nil) {
        // Sign-out and opt-out suppress every further send, including a closing stop.
        guard isSignedIn(), isOn(provider.kind) else { session = nil; return }
        guard item.kind == .movie || item.kind == .episode else { stopCurrent(); return }
        let seconds = duration ?? item.runtime ?? 0
        guard seconds > 0 else { stopCurrent(); return }
        let progress = min(max(time / seconds * 100, 0), 100)
        let account = account()
        let key = "\(account)|\(provider.kind.rawValue)|\(provider.sessionKey)|\(item.ref.itemID)"
        if session?.key != key {
            stopCurrent()
            let showIDs: @Sendable () async -> [String: String] = {
                guard let show = item.grandparentRef else { return [:] }
                return (try? await provider.fullDetail(for: show))?.externalIDs ?? [:]
            }
            session = Session(key: key, server: provider.kind, account: account,
                              item: Task { await TraktScrobbleItem.make(for: item, detail: detail, showIDs: showIDs) })
        }
        update(state: state, progress: progress)
    }

    private func update(state: PlaybackTimeline.State, progress: Double) {
        guard var current = session else { return }
        current.progress = progress
        switch state {
        case .playing where !current.started:
            current.started = true
            current.startGeneration += 1
            enqueue(current, .start, progress: progress)
        case .paused, .stopped:
            if current.started {
                current.started = false
                enqueue(current, .stop, progress: progress)
            }
            if state == .stopped { session = nil; return }
        default:
            break
        }
        session = current
    }

    private func stopCurrent() {
        guard let current = session else { return }
        if current.started { enqueue(current, .stop, progress: current.progress) }
        session = nil
    }

    private func enqueue(_ session: Session, _ action: TraktClient.ScrobbleAction, progress: Double) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            guard self.isSignedIn(), self.isOn(session.server), self.account() == session.account
            else { self.invalidate(session, action: action); return }
            guard let resolved = await session.item.value else { self.invalidate(session, action: action); return }
            guard self.isSignedIn(), self.isOn(session.server), self.account() == session.account
            else { self.invalidate(session, action: action); return }
            await self.client.scrobble(action, body: resolved.body, progress: progress,
                                       accountGeneration: session.account)
        }
    }

    private func invalidate(_ candidate: Session, action: TraktClient.ScrobbleAction) {
        guard case .start = action, let current = session, current.id == candidate.id,
              current.key == candidate.key, current.startGeneration == candidate.startGeneration else { return }
        session = nil
    }

    func drain() async { await queue?.value }
}

extension TraktScrobbler {
    /// Stable across a selected Plex server's LAN/relay URL changes whenever its machine id is known.
    func plexProviderID(for serverURL: String) -> String {
        let auth = PlexAuthManager.shared
        if auth.isCurrentServerURL(serverURL), let machineID = auth.selectedServerMachineID {
            return DownloadIdentity.plexProviderID(machineID: machineID)
        }
        if let server = PlexExtraServers.shared.current.first(where: { $0.url == serverURL }) {
            return server.providerID
        }
        return serverURL
    }

    /// The request shape shared by the iOS, iPad and Mac players.
    func report(_ request: PlexPlaybackRequest, state: PlaybackTimeline.State, at time: TimeInterval) {
        let duration = request.item.duration.map { Double($0) / 1000 }
        if let playback = request.providerPlayback {
            report(playback.item, detail: playback.detail, provider: playback.provider,
                   state: state, at: time, duration: duration ?? playback.item.runtime)
            return
        }
        if let downloadID = request.downloadProviderID {
            guard let kind = MediaProviderKind(providerID: downloadID) else { return }
            if let item = request.downloadItem, let provider = providerForID(downloadID) {
                report(item, detail: nil, provider: provider, state: state, at: time,
                       duration: duration ?? item.runtime)
                return
            }
            // Without the original provider, only IDs already on the item are safe. In particular,
            // do not turn an offline Jellyfin/Emby episode into a Plex scrobble or guess its show.
            report(request.item, server: kind, providerID: downloadID, state: state, at: time) {
                guard kind == .plex, let showKey = request.item.grandparentRatingKey,
                      !request.serverURL.isEmpty, let show = try? await PlexNetworkManager.shared.getMetadata(
                        serverURL: request.serverURL, authToken: request.token,
                        ratingKey: showKey, includeGuids: true) else { return [:] }
                return TraktScrobbleItem.ids(guids: (show.Guid ?? []).compactMap(\.id) + [show.guid].compactMap { $0 })
            }
            return
        }
        let serverURL = request.serverURL, token = request.token, showKey = request.item.grandparentRatingKey
        report(request.item, server: .plex, providerID: plexProviderID(for: serverURL), state: state, at: time) {
            guard let showKey, !serverURL.isEmpty, let show = try? await PlexNetworkManager.shared.getMetadata(
                serverURL: serverURL, authToken: token, ratingKey: showKey, includeGuids: true) else { return [:] }
            return TraktScrobbleItem.ids(guids: (show.Guid ?? []).compactMap(\.id) + [show.guid].compactMap { $0 })
        }
    }
}
