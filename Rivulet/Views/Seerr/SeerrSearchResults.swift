// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The Search tab's "Request" row: what Seerr finds that the library
// doesn't have. Select opens the title's detail page (its Request button asks Seerr); a long press
// opens a quick request menu. `PlexHomeViewController` holds one and feeds it each search.

import os
import UIKit

@MainActor
final class SeerrSearchResults {
    static let sectionID = HomeSectionID.searchGroup("seerr")

    private(set) var titles: [SeerrTitle] = []
    /// The kind the row on screen is limited to (the Movies and TV Shows tabs); nil shows both.
    private var shownKind: SeerrTitle.Kind?
    /// What the row on screen lists, tile for tile.
    private var shown: [SeerrTitle] { shownKind.map { kind in titles.filter { $0.kind == kind } } ?? titles }
    /// Repaints the row's tiles after a request changes a badge.
    private let onChange: () -> Void
    private var requestObserver: NSObjectProtocol?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        requestObserver = NotificationCenter.default.addObserver(
            forName: SeerrCatalog.didRequestNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let update = note.object as? SeerrCatalog.RequestUpdate else { return }
            Task { @MainActor [weak self] in
                self?.applyUpdate(update)
            }
        }
    }

    deinit {
        if let requestObserver { NotificationCenter.default.removeObserver(requestObserver) }
    }

    // MARK: - Search

    /// Pure fetch for `query`; callers replace `titles` via `apply(_:)` once the search token matches.
    func fetch(_ query: String) async -> [SeerrTitle] {
        let found = await SeerrCatalog.search(query)
        if SeerrCatalog.takeExpiryNotice() { Self.showExpiryNotice() }
        return found
    }

    /// Search would otherwise just lose its Request row: say why, once per expiry.
    private static func showExpiryNotice() {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        top.present(ConfirmationPopupViewController(
            title: String(localized: "Sign In to Seerr Again"),
            message: SeerrError.sessionExpired.localizedDescription,
            confirmTitle: String(localized: "OK"), cancelTitle: nil, onConfirm: {}), animated: true)
    }

    private func applyUpdate(_ update: SeerrCatalog.RequestUpdate) {
        guard let index = titles.firstIndex(where: { $0.kind == update.kind && $0.tmdbID == update.tmdbID }),
              titles[index].availability != update.availability else { return }
        titles[index].availability = update.availability
        onChange()
    }

    func apply(_ titles: [SeerrTitle]) {
        self.titles = SeerrCatalog.isAvailable ? titles : []
    }

    var hasResults: Bool { !titles.isEmpty }

    /// The row, after the library's own groups; only `kind`'s titles when given.
    func sections(of kind: SeerrTitle.Kind? = nil) -> [HomeSectionData] {
        shownKind = kind
        guard !shown.isEmpty else { return [] }
        return [.searchGrid(id: Self.sectionID, title: String(localized: "Request"),
                            items: shown.map(\.mediaItem))]
    }

    /// The tile's corner badge: its Seerr status. Nil for every other row.
    func badge(section: HomeSectionID, index: Int) -> String? {
        guard section == Self.sectionID else { return nil }
        return shown[safe: index]?.availability.badge
    }

    // MARK: - Long press

    /// A long press on a Request tile opens its quick menu. False for every other tile, so the
    /// caller's own menu runs.
    func select(section: HomeSectionID, index: Int, from presenter: UIViewController,
                sourceFrame: CGRect?, moreInfo: @escaping () -> Void) -> Bool {
        guard section == Self.sectionID, let title = shown[safe: index] else { return false }
        let more = TileMenuAction(title: "More Info",
                                  systemImage: "info.circle", handler: moreInfo)
        let detail = title.releaseDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil }
        let request = SeerrRequestModel(kind: title.kind, tmdbID: title.tmdbID)
        Task { [weak presenter] in
            await request.load()
            guard let presenter else { return }
            await SeerrRequestFlow.waitUntilFree(presenter)
            if title.kind == .tv, !request.loadFailed {
                SeerrRequestFlow.start(request, title: title.title, detail: detail, extra: [more],
                                       from: presenter, sourceFrame: sourceFrame)
                return
            }
            let first = request.canRequest
                ? TileMenuAction(verbatim: request.buttonTitle, systemImage: request.state.symbolName) { [weak presenter] in
                    guard let presenter else { return }
                    SeerrRequestFlow.start(request, title: title.title, from: presenter, sourceFrame: sourceFrame)
                }
                : TileMenuAction(verbatim: request.buttonTitle, systemImage: request.state.symbolName, handler: {})
            SeerrRequestFlow.present([[first], [more]], header: TileMenuHeader(title: title.title, detail: detail),
                                     from: presenter, sourceFrame: sourceFrame)
        }
        return true
    }
}
