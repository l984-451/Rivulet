// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ProfilePinMenu.swift
//  Rivulet
//
//  Hold Select on a profile with a remembered PIN to forget it (#1070).
//  The app's tile menu, not SwiftUI's contextMenu: that rides UIKit's
//  context menus, which never engage on tvOS 26.
//

import SwiftUI
import UIKit

#if os(tvOS)

@MainActor
enum ProfilePinMenu {
    private static weak var popup: TileMenuPopupViewController?

    /// True while the menu is up. The held press's release can still reach the
    /// profile's button, which must not switch profile under the menu.
    static var isOpen: Bool { popup?.viewIfLoaded?.window != nil }

    fileprivate static func present(for user: PlexHomeUser, from host: UIViewController, sourceFrame: CGRect?) {
        let profiles = PlexUserProfileManager.shared
        let forget = TileMenuAction(title: "Forget PIN", systemImage: "lock", destructive: true) {
            profiles.forgetPin(for: user)
            // Top Shelf shows the current profile only while its PIN is remembered.
            if profiles.selectedUser?.uuid == user.uuid {
                Task { await TopShelfFeed.refresh() }
            }
        }
        let menu = TileMenuPopupViewController(sections: [[forget]], sourceFrame: sourceFrame)
        popup = menu
        // animated: false: the popup runs its own grow-from-the-tile entrance.
        host.present(menu, animated: false)
    }
}

/// Put behind a profile grid. Installs the tile menus' Select hold on the
/// screen's hosting view and opens the menu for the focused profile, when
/// that profile has a remembered PIN.
struct ProfilePinMenuCatcher: UIViewRepresentable {
    /// The profile that has focus, or nil when focus is on something else.
    let focusedUser: () -> PlexHomeUser?

    func makeUIView(context: Context) -> ProfilePinMenuCatcherView {
        let view = ProfilePinMenuCatcherView()
        view.focusedUser = focusedUser
        return view
    }

    func updateUIView(_ uiView: ProfilePinMenuCatcherView, context: Context) {
        uiView.focusedUser = focusedUser
    }

    static func dismantleUIView(_ uiView: ProfilePinMenuCatcherView, coordinator: ()) {
        uiView.uninstall()
    }
}

final class ProfilePinMenuCatcherView: UIView {
    var focusedUser: (() -> PlexHomeUser?)?
    private var recognizer: UILongPressGestureRecognizer?
    private weak var hostView: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { uninstall() } else { install() }
    }

    /// Presses go to the focused view and its ancestors, never to this
    /// background sibling, so the hold goes on the screen controller's view.
    private func install() {
        guard recognizer == nil, let host = hostingController?.view else { return }
        let hold = TileLongPress.makeRecognizer(target: self, action: #selector(handleHold(_:)))
        host.addGestureRecognizer(hold)
        recognizer = hold
        hostView = host
    }

    func uninstall() {
        if let recognizer { hostView?.removeGestureRecognizer(recognizer) }
        recognizer = nil
        hostView = nil
    }

    private var hostingController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }

    @objc private func handleHold(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began,
              let host = hostingController,
              // A PIN sheet or an open menu already covers the grid.
              host.presentedViewController == nil,
              let user = focusedUser?(),
              PlexUserProfileManager.shared.hasRememberedPin(for: user) else { return }
        ProfilePinMenu.present(for: user, from: host, sourceFrame: focusedFrame())
    }

    /// The focused avatar in window coordinates, so the menu opens beside it.
    private func focusedFrame() -> CGRect? {
        guard let window, let item = UIFocusSystem.focusSystem(for: self)?.focusedItem else { return nil }
        if let view = item as? UIView { return view.convert(view.bounds, to: nil) }
        guard let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return nil }
        return space.convert(item.frame, to: window)
    }
}

#endif
