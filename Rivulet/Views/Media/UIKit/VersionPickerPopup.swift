// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  VersionPickerPopup.swift
//  Rivulet
//
//  The "Play Version" list for an item with more than one file. Built on the
//  tile menu popup; the pick plays once and is not remembered.
//

import UIKit

extension VersionPicker {
    /// The list for `detail` and its other `copies`. `title` heads it (a show names the episode Play
    /// starts). Versions the server holds back are asked for first, under a spinner; `onLoaded` gets them.
    static func present(for detail: MediaItemDetail, copies: [Copy] = [],
                        title: String = String(localized: "Play Version"),
                        from host: UIViewController, sourceFrame: CGRect?,
                        onLoaded: ((MediaItemDetail) -> Void)? = nil,
                        onPick: @escaping (Option) -> Void) {
        guard detail.versionLoader != nil else {
            present(options(for: detail, copies: copies), title: title, from: host, sourceFrame: sourceFrame, onPick: onPick)
            return
        }
        weak var loading: TileMenuPopupViewController?
        let row = TileMenuAction.pending(title: "Loading…", sizedFor: [String(localized: "No Versions Found")]) {
            [weak host] in
            let loaded = await loadVersions(of: detail)
            if let loaded { onLoaded?(loaded) }
            let found = loaded.map { options(for: $0, copies: copies) } ?? []
            if let host, let popup = loading, !popup.isDismissing, found.count >= 2 {
                popup.animateOut {
                    present(found, title: title, from: host, sourceFrame: sourceFrame, onPick: onPick)
                }
                return TileMenuAction(title: "Loading…", systemImage: "") {}
            }
            // One version is no list, but it still plays.
            if let only = loaded?.mediaSources.first {
                let option = Option(source: only, copy: nil, server: nil)
                return TileMenuAction(verbatim: rows(for: [option])[0].title, systemImage: "play.fill") { onPick(option) }
            }
            return TileMenuAction(title: "No Versions Found", systemImage: "exclamationmark.circle") {}
        }
        let popup = TileMenuPopupViewController(sections: [[row]], sourceFrame: sourceFrame,
                                                header: TileMenuHeader(title: title))
        loading = popup
        host.topmostPresented.present(popup, animated: false)
    }

    /// Plain rows while every label fits one; otherwise names over their details.
    private static func present(_ options: [Option], title: String, from host: UIViewController,
                                sourceFrame: CGRect?, onPick: @escaping (Option) -> Void) {
        guard options.count >= 2 else { return }
        let labels = labels(for: options)
        let isPlain = !labels.contains { $0.contains(where: \.isNewline) }
            && TileMenuPopupViewController.fitsPlainRows(labels)
        let rows = isPlain ? labels.map { Row(title: $0, details: []) } : rows(for: options)
        let actions = zip(options, rows).map { option, row in
            var action = TileMenuAction(verbatim: row.title, systemImage: "play.fill") { onPick(option) }
            action.details = row.details
            return action
        }
        let popup = TileMenuPopupViewController(sections: [actions], sourceFrame: sourceFrame,
                                                header: TileMenuHeader(title: title))
        // The popup runs its own entrance from `sourceFrame`.
        host.topmostPresented.present(popup, animated: false)
    }
}

extension TitleCopies {
    /// The servers that can hold another copy of `shown`, from the library lists the sidebar already loaded.
    static func servers(for shown: MediaItem) -> [any MediaProvider] {
        var libraries = ServerDataStore.shared.libraries
        if let selected = MediaProviderRegistry.shared.plexProvider?.id {
            libraries += PlexDataStore.shared.libraries.map { PlexMediaMapper.library($0, providerID: selected) }
        }
        return servers(for: shown, libraries: libraries)
    }
}
