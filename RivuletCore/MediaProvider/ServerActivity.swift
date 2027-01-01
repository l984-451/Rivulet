// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  ServerActivity.swift
//  Rivulet
//
//  Settings > Servers > Dashboard (#798): what each signed-in server is playing right now.
//  Plex reads `/status/sessions`, Jellyfin and Emby `Sessions`. A server shows only the plays
//  this account may see: every user's for an owner or admin, otherwise the account's own.
//

import Foundation

/// One play in progress on a server.
nonisolated struct ActivePlayback: Sendable, Identifiable {
    enum Method: Sendable { case directPlay, directStream, transcode }

    let id: String
    let providerID: String
    /// The server's id for the session, to stop it.
    let sessionID: String?
    let serverName: String
    let item: MediaItem
    let user: String?
    /// The player, e.g. "Apple TV · Rivulet".
    let device: String?
    let position: TimeInterval?
    let isPaused: Bool
    let method: Method?
    /// What the stream takes, in bits per second, when the server says.
    let bitrate: Int?

    var progress: Double? {
        guard let position, let runtime = item.runtime, runtime > 0 else { return nil }
        return min(max(position / runtime, 0), 1)
    }
}

/// A server that can list its plays in progress.
protocol ServerActivitySource: MediaProvider {
    func activePlaybacks() async throws -> [ActivePlayback]
    /// Whether this account sees every user's plays (an admin or the owner), not only its own.
    func seesAllPlaybacks() async -> Bool
    /// Ends a play on whatever device runs it.
    func stopPlayback(sessionID: String) async throws
}

/// A server's own load, in percent (0–100).
nonisolated struct ResourceUsage: Sendable {
    let hostCPU: Double
    let processCPU: Double
    let hostMemory: Double
    let processMemory: Double
}

/// A server that reports its CPU and memory use. Only Plex does.
protocol ServerResourceSource: MediaProvider {
    func resourceUsage() async throws -> ResourceUsage?
}

@MainActor
enum ServerActivity {
    /// The first server that reports its load, and its name; nil when none does.
    static func resources(from providers: [any MediaProvider]) async -> (server: String, usage: ResourceUsage)? {
        for source in providers.compactMap({ $0 as? any ServerResourceSource }) {
            if let usage = try? await source.resourceUsage() { return (source.displayName, usage) }
        }
        return nil
    }

    /// Whether any signed-in server reports its load.
    static func reportsResources(_ providers: [any MediaProvider]) -> Bool {
        providers.contains { $0 is any ServerResourceSource }
    }

    /// Whether Settings offers the dashboard: this account administers at least one server.
    /// Settled by `checkAccess` each time the Servers page opens.
    static var dashboardAvailable = false

    /// Answers `dashboardAvailable`; true when it changed.
    static func checkAccess(_ providers: [any MediaProvider]) async -> Bool {
        var admin = false
        for source in providers.compactMap({ $0 as? any ServerActivitySource }) where await source.seesAllPlaybacks() {
            admin = true
            break
        }
        defer { dashboardAvailable = admin }
        return admin != dashboardAvailable
    }

    /// Every server's plays, playing before paused, then by server and title. A server that fails
    /// is named in `failed` instead.
    static func load(from providers: [any MediaProvider]) async -> (plays: [ActivePlayback], failed: [String]) {
        let sources = providers.compactMap { $0 as? any ServerActivitySource }
        var plays: [ActivePlayback] = []
        var failed: [String] = []
        await withTaskGroup(of: (String, [ActivePlayback]?).self) { group in
            for source in sources {
                group.addTask { (source.displayName, try? await source.activePlaybacks()) }
            }
            for await (name, result) in group {
                if let result { plays += result } else { failed.append(name) }
            }
        }
        plays.sort {
            if $0.isPaused != $1.isPaused { return !$0.isPaused }
            if $0.serverName != $1.serverName { return $0.serverName < $1.serverName }
            return $0.item.title < $1.item.title
        }
        return (plays, failed.sorted())
    }

    /// Ends `play` on its device, through its server.
    static func stop(_ play: ActivePlayback) async throws {
        guard let sessionID = play.sessionID,
              let source = MediaProviderRegistry.shared.provider(for: play.providerID) as? any ServerActivitySource
        else { throw MediaProviderError.unauthorized }
        try await source.stopPlayback(sessionID: sessionID)
    }

    nonisolated static func ticks(_ value: Int64?) -> TimeInterval? {
        value.map { TimeInterval($0) / 10_000_000 }
    }

    nonisolated static func method(_ playMethod: String?) -> ActivePlayback.Method? {
        switch playMethod {
        case "DirectPlay": .directPlay
        case "DirectStream": .directStream
        case "Transcode": .transcode
        default: nil
        }
    }

    nonisolated static func device(_ name: String?, _ client: String?) -> String? {
        let parts = [name, client].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Emby

nonisolated struct EmbySessionDTO: Decodable, Sendable {
    let id: String?
    let userName: String?
    let client: String?
    let deviceName: String?
    let nowPlayingItem: EmbyItem?
    let playState: ProviderPlayState?
    let itemRate: ProviderStreamRate?
    let transcodeRate: ProviderStreamRate?

    /// A transcode's output rate, else the file's.
    var bitrate: Int? { transcodeRate?.total ?? itemRate?.total }

    enum CodingKeys: String, CodingKey { case id, userName, client, deviceName, nowPlayingItem, playState, transcodingInfo }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try? c.decode(String.self, forKey: .id)
        userName = try? c.decode(String.self, forKey: .userName)
        client = try? c.decode(String.self, forKey: .client)
        deviceName = try? c.decode(String.self, forKey: .deviceName)
        // One odd item must not cost the whole list.
        nowPlayingItem = try? c.decode(EmbyItem.self, forKey: .nowPlayingItem)
        playState = try? c.decode(ProviderPlayState.self, forKey: .playState)
        itemRate = try? c.decode(ProviderStreamRate.self, forKey: .nowPlayingItem)
        transcodeRate = try? c.decode(ProviderStreamRate.self, forKey: .transcodingInfo)
    }
}

/// The parts of a session's item and transcode that tell the stream's bitrate.
nonisolated struct ProviderStreamRate: Decodable, Sendable {
    struct Stream: Decodable, Sendable { let bitRate: Int? }
    let bitrate: Int?
    let mediaStreams: [Stream]?
    /// The item's own figure, else its streams added up.
    var total: Int? {
        if let bitrate, bitrate > 0 { return bitrate }
        let sum = (mediaStreams ?? []).compactMap(\.bitRate).reduce(0, +)
        return sum > 0 ? sum : nil
    }
}

nonisolated struct ProviderPlayState: Decodable, Sendable {
    let positionTicks: Int64?
    let isPaused: Bool?
    let playMethod: String?
}

extension EmbyProvider: ServerActivitySource {
    func seesAllPlaybacks() async -> Bool { await currentPolicy().isAdministrator }

    func stopPlayback(sessionID: String) async throws {
        try await client.post("Sessions/\(sessionID)/Playing/Stop")
    }

    func activePlaybacks() async throws -> [ActivePlayback] {
        let sessions: [EmbySessionDTO] = try await client.get("Sessions", [URLQueryItem(name: "ActiveWithinSeconds", value: "960")])
        let base = baseURL, providerID = id, server = displayName
        return sessions.compactMap { session in
            guard let dto = session.nowPlayingItem else { return nil }
            return ActivePlayback(
                id: "\(providerID)|\(session.id ?? dto.id.value)", providerID: providerID, sessionID: session.id,
                serverName: server,
                item: EmbyMediaMapper.item(dto, providerID: providerID, baseURL: base),
                user: session.userName, device: ServerActivity.device(session.deviceName, session.client),
                position: ServerActivity.ticks(session.playState?.positionTicks),
                isPaused: session.playState?.isPaused ?? false,
                method: ServerActivity.method(session.playState?.playMethod),
                bitrate: session.bitrate)
        }
    }
}

// MARK: - Jellyfin

nonisolated struct JellyfinSessionDTO: Decodable, Sendable {
    let id: String?
    let userName: String?
    let client: String?
    let deviceName: String?
    let nowPlayingItem: JFItem?
    let playState: ProviderPlayState?
    let itemRate: ProviderStreamRate?
    let transcodeRate: ProviderStreamRate?

    /// A transcode's output rate, else the file's.
    var bitrate: Int? { transcodeRate?.total ?? itemRate?.total }

    enum CodingKeys: String, CodingKey { case id, userName, client, deviceName, nowPlayingItem, playState, transcodingInfo }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try? c.decode(String.self, forKey: .id)
        userName = try? c.decode(String.self, forKey: .userName)
        client = try? c.decode(String.self, forKey: .client)
        deviceName = try? c.decode(String.self, forKey: .deviceName)
        nowPlayingItem = try? c.decode(JFItem.self, forKey: .nowPlayingItem)
        playState = try? c.decode(ProviderPlayState.self, forKey: .playState)
        itemRate = try? c.decode(ProviderStreamRate.self, forKey: .nowPlayingItem)
        transcodeRate = try? c.decode(ProviderStreamRate.self, forKey: .transcodingInfo)
    }
}

extension JellyfinProvider: ServerActivitySource {
    func seesAllPlaybacks() async -> Bool {
        let me: JFUserWithPolicy? = try? await client.get("Users/Me")
        return me?.policy?.isAdministrator == true
    }

    func stopPlayback(sessionID: String) async throws {
        try await client.post("Sessions/\(sessionID)/Playing/Stop")
    }

    func activePlaybacks() async throws -> [ActivePlayback] {
        let sessions: [JellyfinSessionDTO] = try await client.get("Sessions", [URLQueryItem(name: "activeWithinSeconds", value: "960")])
        let base = baseURL, providerID = id, server = displayName
        return sessions.compactMap { session in
            guard let dto = session.nowPlayingItem else { return nil }
            return ActivePlayback(
                id: "\(providerID)|\(session.id ?? dto.id ?? UUID().uuidString)", providerID: providerID,
                sessionID: session.id, serverName: server,
                item: JellyfinMediaMapper.item(dto, providerID: providerID, baseURL: base),
                user: session.userName, device: ServerActivity.device(session.deviceName, session.client),
                position: ServerActivity.ticks(session.playState?.positionTicks),
                isPaused: session.playState?.isPaused ?? false,
                method: ServerActivity.method(session.playState?.playMethod),
                bitrate: session.bitrate)
        }
    }
}

// MARK: - Plex

/// A `/status/sessions` entry: the title's metadata plus who plays it where.
nonisolated struct PlexSessionEntry: Decodable, Sendable {
    struct User: Decodable, Sendable { let title: String? }
    struct Player: Decodable, Sendable { let title: String?; let product: String?; let state: String? }
    struct Session: Decodable, Sendable {
        let id: String?
        /// Kilobits per second.
        let bandwidth: Int?
    }
    struct Transcode: Decodable, Sendable { let videoDecision: String?; let audioDecision: String? }

    let meta: PlexMetadata
    let user: User?
    let player: Player?
    let session: Session?
    let transcode: Transcode?

    enum CodingKeys: String, CodingKey {
        case user = "User", player = "Player", session = "Session", transcode = "TranscodeSession"
    }

    init(from decoder: any Decoder) throws {
        meta = try PlexMetadata(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try? c.decode(User.self, forKey: .user)
        player = try? c.decode(Player.self, forKey: .player)
        session = try? c.decode(Session.self, forKey: .session)
        transcode = try? c.decode(Transcode.self, forKey: .transcode)
    }

    var method: ActivePlayback.Method {
        guard let transcode else { return .directPlay }
        return transcode.videoDecision == "transcode" || transcode.audioDecision == "transcode" ? .transcode : .directStream
    }
}

nonisolated struct PlexSessionsResponse: Decodable, Sendable {
    struct Container: Decodable, Sendable { let Metadata: [PlexSessionEntry]? }
    let MediaContainer: Container
}

extension PlexProvider: ServerActivitySource {
    /// The selected server when this account owns it; a shared server lists only the account's own plays.
    func seesAllPlaybacks() async -> Bool {
        await MainActor.run {
            MediaProviderRegistry.shared.plexProvider?.id == id && PlexAuthManager.shared.selectedServer?.owned == true
        }
    }

    /// Plex Web's own stop; Plex answers it only for a Plex Pass server.
    func stopPlayback(sessionID: String) async throws {
        var components = URLComponents(string: "\(serverURL)/status/sessions/terminate")
        components?.queryItems = [URLQueryItem(name: "sessionId", value: sessionID),
                                  URLQueryItem(name: "reason", value: String(localized: "Playback was stopped by the server's owner."))]
        guard let url = components?.url else { throw URLError(.badURL) }
        _ = try await networkManager.requestData(url, headers: networkManager.plexHeaders(authToken: authToken))
    }

    func activePlaybacks() async throws -> [ActivePlayback] {
        guard let url = URL(string: "\(serverURL)/status/sessions") else { throw URLError(.badURL) }
        let response: PlexSessionsResponse = try await networkManager.request(
            url, headers: networkManager.plexHeaders(authToken: authToken))
        let providerID = id, server = displayName, serverURL = serverURL, token = authToken
        return (response.MediaContainer.Metadata ?? []).map { entry in
            ActivePlayback(
                id: "\(providerID)|\(entry.session?.id ?? entry.meta.ratingKey ?? UUID().uuidString)", providerID: providerID,
                sessionID: entry.session?.id, serverName: server,
                item: PlexMediaMapper.item(entry.meta, providerID: providerID, serverURL: serverURL, authToken: token),
                user: entry.user?.title, device: ServerActivity.device(entry.player?.title, entry.player?.product),
                position: entry.meta.viewOffset.map { TimeInterval($0) / 1000 },
                isPaused: entry.player?.state == "paused",
                method: entry.method,
                bitrate: entry.session?.bandwidth.map { $0 * 1000 })
        }
    }
}

nonisolated struct PlexResourcesResponse: Decodable, Sendable {
    struct Sample: Decodable, Sendable {
        let at: Int?
        let hostCpuUtilization: Double?
        let processCpuUtilization: Double?
        let hostMemoryUtilization: Double?
        let processMemoryUtilization: Double?
    }
    struct Container: Decodable, Sendable { let StatisticsResources: [Sample]? }
    let MediaContainer: Container
}

extension PlexProvider: ServerResourceSource {
    /// The newest sample of `/statistics/resources`, which Plex Web's dashboard reads (owner only).
    func resourceUsage() async throws -> ResourceUsage? {
        guard let url = URL(string: "\(serverURL)/statistics/resources?timespan=6") else { throw URLError(.badURL) }
        let response: PlexResourcesResponse = try await networkManager.request(
            url, headers: networkManager.plexHeaders(authToken: authToken))
        guard let last = (response.MediaContainer.StatisticsResources ?? []).max(by: { ($0.at ?? 0) < ($1.at ?? 0) })
        else { return nil }
        return ResourceUsage(hostCPU: last.hostCpuUtilization ?? 0, processCPU: last.processCpuUtilization ?? 0,
                             hostMemory: last.hostMemoryUtilization ?? 0, processMemory: last.processMemoryUtilization ?? 0)
    }
}
