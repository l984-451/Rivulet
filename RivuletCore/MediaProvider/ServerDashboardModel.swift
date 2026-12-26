// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  ServerDashboardModel.swift
//  Rivulet
//
//  The server dashboard's state for every app (#798): the plays in progress, refreshed every five
//  seconds while a dashboard is open, and two minutes of bandwidth, CPU and RAM samples.
//

import Combine
import Foundation

@MainActor
final class ServerDashboardModel: ObservableObject {
    /// Samples the charts span: two minutes at one per refresh.
    static let capacity = 24
    static let refreshInterval: Duration = .seconds(5)

    @Published private(set) var plays: [ActivePlayback] = []
    /// Servers that did not answer the last refresh.
    @Published private(set) var failed: [String] = []
    /// Megabits per second, the sum of the plays that are not paused.
    @Published private(set) var bandwidth: [Double] = []
    @Published private(set) var hostCPU: [Double] = []
    @Published private(set) var processCPU: [Double] = []
    @Published private(set) var hostRAM: [Double] = []
    @Published private(set) var processRAM: [Double] = []
    /// The newest load, when a server reports one.
    @Published private(set) var usage: ResourceUsage?
    /// Whether any signed-in server reports its load (only Plex does); the CPU and RAM panels show only then.
    @Published private(set) var reportsResources = false
    /// Set once the first refresh has answered.
    @Published private(set) var loaded = false

    private let providers: @MainActor () -> [any MediaProvider]
    private var task: Task<Void, Never>?

    init(providers: @escaping @MainActor () -> [any MediaProvider]) {
        self.providers = providers
    }

    /// More than one server can answer, so each card names its server.
    var namesServers: Bool {
        providers().filter { $0 is any ServerActivitySource }.count > 1
    }

    func start() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Ends `play` on its device; the card goes at once, ahead of the next refresh.
    func stop(_ play: ActivePlayback) async throws {
        try await ServerActivity.stop(play)
        plays.removeAll { $0.id == play.id }
    }

    private func refresh() async {
        let providers = providers()
        async let activity = ServerActivity.load(from: providers)
        async let resources = ServerActivity.resources(from: providers)
        let (list, failed) = await activity
        let load = await resources
        guard !Task.isCancelled else { return }

        plays = list
        self.failed = failed
        reportsResources = ServerActivity.reportsResources(providers)
        Self.push(Double(list.filter { !$0.isPaused }.compactMap(\.bitrate).reduce(0, +)) / 1_000_000, &bandwidth)
        usage = load?.usage
        if let usage = load?.usage {
            Self.push(usage.hostCPU, &hostCPU)
            Self.push(usage.processCPU, &processCPU)
            Self.push(usage.hostMemory, &hostRAM)
            Self.push(usage.processMemory, &processRAM)
        }
        loaded = true
    }

    private static func push(_ value: Double, _ samples: inout [Double]) {
        samples.append(value)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    // MARK: - Text, shared by every app's view

    nonisolated static func megabits(_ value: Double) -> String {
        let number = value >= 10 ? value.formatted(.number.precision(.fractionLength(0)))
                                 : value.formatted(.number.precision(.fractionLength(1)))
        return "\(number) Mbit/s"
    }

    nonisolated static func percent(_ value: Double) -> String { "\(Int(value.rounded())) %" }

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

extension ActivePlayback {
    /// A show's name for an episode, else the title.
    var heading: String { item.kind == .episode ? (item.seriesTitle ?? item.title) : item.title }

    /// "S1 E3 · Title" for an episode, the year for a movie.
    var detail: String? {
        if item.kind == .episode {
            guard let s = item.seasonNumber, let e = item.episodeNumber else { return item.title }
            return String(localized: "S\(s) E\(e) · \(item.title)")
        }
        return item.year.map(String.init)
    }

    var posterURL: URL? {
        item.kind == .episode
            ? (item.grandparentArtwork?.poster ?? item.artwork.poster ?? item.artwork.thumbnail)
            : (item.artwork.poster ?? item.artwork.thumbnail)
    }

    var methodName: String? {
        switch method {
        case .directPlay: String(localized: "Direct Play")
        case .directStream: String(localized: "Direct Stream")
        case .transcode: String(localized: "Transcode")
        case nil: nil
        }
    }

    var timeText: String {
        if let position, let runtime = item.runtime {
            return "\(ServerDashboardModel.clock(position)) / \(ServerDashboardModel.clock(runtime))"
        }
        return isPaused ? String(localized: "Paused") : String(localized: "dashboard.playing", defaultValue: "Playing")
    }

    /// The user, with the server's name when several can answer.
    func who(namesServer: Bool) -> String {
        [user, namesServer ? serverName : nil].compactMap { $0 }.joined(separator: " · ")
    }
}
