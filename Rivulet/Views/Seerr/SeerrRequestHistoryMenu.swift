// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// My Requests, opened from the Search tab: what was asked of Seerr, newest first, one row per
// request ("Title · State · date"). Select opens the title's page. Clear Available hides the
// requests already in the library, on this Apple TV only (`SeerrRequestHistory`).

import UIKit

@MainActor
enum SeerrRequestHistoryMenu {
    /// Seerr sends no title with a request; each is read once per launch.
    private static var titleCache: [String: String] = [:]

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    static func present(from presenter: UIViewController, sourceFrame: CGRect?,
                        open: @escaping @MainActor (MediaItem) -> Void) {
        Task {
            guard let client = SeerrClient.configured else {
                return SeerrRequestFlow.showMessage(title: String(localized: "Couldn’t Connect"),
                                                    message: SeerrError.notConfigured.localizedDescription, from: presenter)
            }
            do {
                let requests = await named(try await client.myRequests(), client: client)
                show(requests, from: presenter, sourceFrame: sourceFrame, open: open)
            } catch {
                SeerrRequestFlow.showMessage(title: String(localized: "Couldn’t Connect"), message: error.localizedDescription, from: presenter)
            }
        }
    }

    private static func show(_ requests: [SeerrUserRequest], from presenter: UIViewController, sourceFrame: CGRect?,
                             open: @escaping @MainActor (MediaItem) -> Void) {
        let history = SeerrRequestHistory(server: SeerrSettings.displayHost)
        let hidden = history.hiddenIDs
        var rows = SeerrRequestHistory.visible(requests, hidden: hidden).map { request in
            TileMenuAction(verbatim: line(for: request), systemImage: request.state.symbolName) {
                open(item(for: request))
            }
        }
        if rows.isEmpty { rows = [TileMenuAction(title: "No requests yet.", systemImage: "tray", handler: {})] }
        var sections = [rows]
        if SeerrRequestHistory.hasAvailable(requests, hidden: hidden) {
            sections.insert([TileMenuAction(title: "Clear Available", systemImage: "eye.slash") {
                history.clearAvailable(from: requests)
                Task {
                    await SeerrRequestFlow.waitUntilFree(presenter)
                    show(requests, from: presenter, sourceFrame: sourceFrame, open: open)
                }
            }], at: 0)
        }
        SeerrRequestFlow.present(sections, header: TileMenuHeader(title: String(localized: "My Requests")),
                                 from: presenter, sourceFrame: sourceFrame)
    }

    /// "Dune · Available · 12 Nov 2026".
    private static func line(for request: SeerrUserRequest) -> String {
        let name = request.title ?? (request.kind == .movie ? String(localized: "Movie") : String(localized: "TV Show"))
        var parts = [name, request.state.label]
        if let date = request.requestedAt { parts.append(dateFormatter.string(from: date)) }
        return parts.joined(separator: " · ")
    }

    private static func item(for request: SeerrUserRequest) -> MediaItem {
        SeerrTitle(tmdbID: request.tmdbID, kind: request.kind, title: request.title ?? "", overview: nil,
                   posterPath: nil, backdropPath: nil, releaseDate: nil, availability: .requestable).mediaItem
    }

    /// Fills each request's title, in parallel; one that can't be read keeps none.
    private static func named(_ requests: [SeerrUserRequest], client: SeerrClient) async -> [SeerrUserRequest] {
        let missing = Set(requests.map { key($0) }).filter { titleCache[$0] == nil }
        let targets = requests.filter { missing.contains(key($0)) }
        let found = await withTaskGroup(of: (String, String?).self) { group in
            var seen = Set<String>()
            for request in targets where seen.insert(key(request)).inserted {
                let kind = request.kind, id = request.tmdbID, name = key(request)
                group.addTask { (name, try? await client.title(kind, id)) }
            }
            var found: [String: String] = [:]
            for await (name, title) in group { if let title { found[name] = title } }
            return found
        }
        titleCache.merge(found) { _, new in new }
        return requests.map { request in
            var request = request
            request.title = titleCache[key(request)]
            return request
        }
    }

    private static func key(_ request: SeerrUserRequest) -> String { "\(request.kind.rawValue):\(request.tmdbID)" }
}
