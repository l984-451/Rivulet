// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The menus around a request, shared by the Search tile's long press and the detail page's
// Request pill. `SeerrRequestModel` decides what they offer and sends the request.

import UIKit

@MainActor
enum SeerrRequestFlow {
    /// Asks for whatever `model` still needs to know (season, quality), then requests. `extra` and the
    /// title head the season list from a Search tile only; the detail page already shows the title.
    static func start(_ model: SeerrRequestModel, title: String, detail: String? = nil, extra: [TileMenuAction] = [],
                      from presenter: UIViewController, sourceFrame: CGRect?) {
        guard model.kind == .tv, !model.loadFailed else {
            return ask(model, seasons: nil, from: presenter, sourceFrame: sourceFrame)
        }
        present(seasonMenu(model, from: presenter, sourceFrame: sourceFrame) + (extra.isEmpty ? [] : [extra]),
                header: extra.isEmpty ? nil : TileMenuHeader(title: title, detail: detail),
                from: presenter, sourceFrame: sourceFrame)
    }

    /// The season list for a show: All Seasons when more than one can be asked for, then each with its state.
    private static func seasonMenu(_ model: SeerrRequestModel, from presenter: UIViewController,
                                   sourceFrame: CGRect?) -> [[TileMenuAction]] {
        func ask(_ seasons: [Int]?) { Self.ask(model, seasons: seasons, from: presenter, sourceFrame: sourceFrame) }
        var sections: [[TileMenuAction]] = []
        if model.requestableSeasons.count > 1 {
            sections.append([TileMenuAction(title: "Request All Seasons", systemImage: "plus.circle") { ask(nil) }])
        }
        let rows = model.seasons.map { season -> TileMenuAction in
            let state = model.availability(of: season)
            let label = model.label(for: season)
            return state.canRequest
                ? TileMenuAction(title: "Request \(label)", systemImage: state.symbolName) { ask([season.number]) }
                : TileMenuAction(verbatim: label, systemImage: state.symbolName, handler: {})
        }
        if !rows.isEmpty { sections.append(rows) }
        return sections
    }

    /// The destination servers, with Advanced for their profiles, when there is a choice (a plain list of
    /// qualities if the servers can't be read), else the request itself.
    private static func ask(_ model: SeerrRequestModel, seasons: [Int]?, from presenter: UIViewController,
                            sourceFrame: CGRect?) {
        guard let choices = model.choices(for: seasons) else { return send(model, seasons: seasons, quality: nil, from: presenter) }
        let rows = choices.map { option in
            TileMenuAction(verbatim: option.title, systemImage: option.is4K ? "4k.tv" : "tv") {
                send(model, seasons: seasons, quality: option, from: presenter)
            }
        }
        Task {
            let menu = await SeerrCatalog.destinationMenu(model.kind, options: choices)
            await waitUntilFree(presenter)
            if let menu {
                guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
                presenter.present(SeerrRequestPopupViewController(menu: menu, sourceFrame: sourceFrame) { option in
                    send(model, seasons: seasons, quality: option, from: presenter)
                }, animated: false)
                return
            }
            // Just the choices: the title is already on screen, and a header adds a rule above them.
            present([rows], header: nil, from: presenter, sourceFrame: sourceFrame)
        }
    }

    private static func send(_ model: SeerrRequestModel, seasons: [Int]?, quality: SeerrQualityOption?,
                             from presenter: UIViewController) {
        Task { [weak presenter] in
            await model.request(seasons: seasons, quality: quality)
            guard let presenter else { return }
            if let error = model.error {
                model.error = nil
                showMessage(title: String(localized: "Couldn’t Request"), message: error, from: presenter)
            } else if model.pendingApproval {
                model.pendingApproval = false
                showMessage(title: String(localized: "Requested"),
                            message: String(localized: "Your request is waiting for approval in Seerr."), from: presenter)
            }
        }
    }

    // MARK: - Shared pieces

    /// A menu dismisses itself as its action runs; the next popup waits for it to leave.
    static func waitUntilFree(_ presenter: UIViewController) async {
        for _ in 0..<20 where presenter.presentedViewController != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    static func present(_ sections: [[TileMenuAction]], header: TileMenuHeader?,
                        from presenter: UIViewController, sourceFrame: CGRect?) {
        guard presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil,
              sections.contains(where: { !$0.isEmpty }) else { return }
        // animated: false: the popup runs its own grow-from-the-source entrance, as the app's other menus.
        presenter.present(TileMenuPopupViewController(sections: sections, sourceFrame: sourceFrame, header: header),
                          animated: false)
    }

    static func showMessage(title: String, message: String, from presenter: UIViewController) {
        Task { [weak presenter] in
            guard let presenter else { return }
            await waitUntilFree(presenter)
            guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
            presenter.present(ConfirmationPopupViewController(
                title: title, message: message, confirmTitle: String(localized: "OK"),
                cancelTitle: nil, onConfirm: {}), animated: true)
        }
    }
}
