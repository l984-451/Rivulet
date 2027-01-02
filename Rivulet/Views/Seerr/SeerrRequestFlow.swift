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
        func choose(_ seasons: [Int]) { Self.ask(model, seasons: seasons, from: presenter, sourceFrame: sourceFrame) }
        let header = extra.isEmpty ? nil : TileMenuHeader(title: title, detail: detail)
        let open = model.requestableSeasons
        if open.count == 1 {
            // One season left: nothing to tick.
            guard !extra.isEmpty else { return choose(open) }
            let request = TileMenuAction(verbatim: model.buttonTitle, systemImage: "plus.circle") { choose(open) }
            return present([[request], extra], header: header, from: presenter, sourceFrame: sourceFrame)
        }
        present(seasonMenu(model, ask: choose) + (extra.isEmpty ? [] : [extra]), header: header,
                from: presenter, sourceFrame: sourceFrame)
    }

    /// The ticks of one open season list, shared by its rows.
    private final class SeasonPicker {
        var selection: SeerrSeasonSelection
        init(_ selection: SeerrSeasonSelection) { self.selection = selection }
    }

    /// Request (n) first, so Select on the open menu asks for what is ticked; then All Seasons and each
    /// season. A season that can't be requested shows its state, dimmed.
    private static func seasonMenu(_ model: SeerrRequestModel, ask: @escaping @MainActor ([Int]) -> Void) -> [[TileMenuAction]] {
        let picker = SeasonPicker(SeerrSeasonSelection(selectable: model.requestableSeasons))
        let rows = model.seasons.map { season -> TileMenuAction in
            let label = model.label(for: season)
            let state = model.availability(of: season)
            guard state.canRequest else {
                return TileMenuAction(verbatim: label, systemImage: state.symbolName, handler: {}).disabled
            }
            return TileMenuAction.checkbox(verbatim: label,
                                           checked: { picker.selection.isChecked(season.number) },
                                           toggle: { picker.selection.toggle(season.number) })
        }
        let most = picker.selection.selectable.count
        guard most > 0 else { return rows.isEmpty ? [] : [rows] }
        let request = TileMenuAction.live(
            systemImage: "plus.circle",
            sizedFor: [String(localized: "Request (\(most))")],
            title: { String(localized: "Request (\(picker.selection.count))") },
            enabled: { picker.selection.count > 0 },
            handler: { ask(picker.selection.numbers) })
        let all = TileMenuAction.checkbox(verbatim: String(localized: "All Seasons"),
                                          checked: { picker.selection.allChecked },
                                          toggle: { picker.selection.toggleAll() })
        return [[request], [all] + rows]
    }

    /// A menu of qualities when there is a choice, else the request itself.
    private static func ask(_ model: SeerrRequestModel, seasons: [Int]?, from presenter: UIViewController,
                            sourceFrame: CGRect?) {
        guard let choices = model.choices(for: seasons) else { return send(model, seasons: seasons, quality: nil, from: presenter) }
        let rows = choices.map { option in
            TileMenuAction(verbatim: option.title, systemImage: option.is4K ? "4k.tv" : "tv") {
                send(model, seasons: seasons, quality: option, from: presenter)
            }
        }
        Task {
            await waitUntilFree(presenter)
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
