// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// What iCloud carries for a Live TV source: its settings and the secrets that live in the Keychain
/// (Dispatcharr key, Xtream and Tvheadend password, M3U and guide URLs).
nonisolated struct LiveTVSyncBody: Codable, Equatable {
    var type: String
    var name: String
    var baseURL: String?
    var username: String?
    var channelProfile: String?
    var canRecord: Bool?
    var secret: String?
    var m3uURL: String?
    var epgURL: String?
}

extension LiveTVDataStore {
    static func syncID(forSource id: String) -> String { "livetv:" + id }

    /// The saved IPTV sources with their secrets. A server's own Live TV is not saved, so not here.
    func syncExports() async -> [AccountExport] {
        guard let data = userDefaults.data(forKey: sourcesKey),
              let configs = try? JSONDecoder().decode([SourceConfiguration].self, from: data) else { return [] }
        let wanted = configs.filter { ["dispatcharr", "m3u", "xtream", "tvheadend"].contains($0.type) }
        let keys = wanted.map { config in
            (config: config,
             secretKey: Self.apiTokenKey(sourceId: config.id),
             m3uKey: Self.playlistURLKey(sourceId: config.id),
             epgKey: Self.guideURLKey(sourceId: config.id))
        }
        // The Keychain reads run off the main thread: on the Mac each one is a securityd
        // round trip, and a sync cycle can land while the main thread is busy (RIVULET-6E).
        let secrets = await Task.detached {
            keys.map { key in
                (secret: KeychainHelper.get(key.secretKey) ?? key.config.apiToken,
                 m3uURL: KeychainHelper.get(key.m3uKey) ?? key.config.m3uURL,
                 epgURL: KeychainHelper.get(key.epgKey) ?? key.config.epgURL)
            }
        }.value
        return zip(wanted, secrets).map { config, got in
            let body = LiveTVSyncBody(
                type: config.type, name: config.name, baseURL: config.baseURL, username: config.username,
                channelProfile: config.channelProfile, canRecord: config.canRecord,
                secret: got.secret, m3uURL: got.m3uURL, epgURL: got.epgURL)
            return AccountExport(id: Self.syncID(forSource: config.id), kind: "livetv", identity: nil,
                                 body: SyncBodies.encode(body))
        }
    }

    /// Adds (or replaces) a source from another device. True when it is in use afterwards.
    func adoptSyncedSource(id: String, _ body: LiveTVSyncBody) async -> AdoptOutcome {
        let url = body.baseURL.flatMap(URL.init(string:))
        switch body.type {
        case "dispatcharr":
            guard let url else { return .refused }
            await addDispatcharrSource(baseURL: url, name: body.name, apiToken: body.secret, channelProfile: body.channelProfile)
        case "m3u":
            guard let m3u = body.m3uURL.flatMap(URL.init(string:)) else { return .refused }
            await addM3USource(m3uURL: m3u, epgURL: body.epgURL.flatMap(URL.init(string:)), name: body.name)
        case "xtream":
            guard let url, let username = body.username, let password = body.secret else { return .refused }
            await addXtreamSource(account: XtreamAccount(server: url, username: username, password: password), name: body.name)
        case "tvheadend":
            guard let url else { return .refused }
            await addTvheadendSource(account: TvheadendAccount(server: url, username: body.username, password: body.secret),
                                     name: body.name, canRecord: body.canRecord)
        default:
            return .refused
        }
        return hasSource(id: id) ? .adopted : .refused
    }
}

extension SyncedAccountKind {
    static var liveTV: SyncedAccountKind {
        let prefix = LiveTVDataStore.syncID(forSource: "")
        return SyncedAccountKind(
            kind: "livetv", updatesInPlace: true,
            export: { await LiveTVDataStore.shared.syncExports() },
            adopt: { entry in
                guard let body = SyncBodies.decode(LiveTVSyncBody.self, entry.body) else { return .refused }
                return await LiveTVDataStore.shared.adoptSyncedSource(id: String(entry.id.dropFirst(prefix.count)), body)
            },
            remove: { entry in await LiveTVDataStore.shared.removeSourceLocally(id: String(entry.id.dropFirst(prefix.count))) })
    }
}
