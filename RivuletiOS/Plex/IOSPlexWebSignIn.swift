// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AuthenticationServices
import Combine
import UIKit

/// Plex's sign-in page in the system web sheet. The page never hands control back (plex.tv
/// will not forward to a custom scheme), so the PIN poll notices the sign-in and the owner
/// closes the sheet when `PlexSession.authenticationURL` clears.
/// Mac twin: RivuletMac/Settings/MacPlexWebSignIn.swift.
@MainActor
final class IOSPlexWebSignIn: ObservableObject {
    @Published private(set) var isOpen = false
    private var session: ASWebAuthenticationSession?
    /// The session holds its provider weakly.
    private var anchor: Anchor?
    /// Each open gets a number, so a late completion from a closed session changes nothing.
    private var generation = 0

    func open(_ url: URL) {
        guard !isOpen else { return }
        isOpen = true
        generation += 1
        let opened = generation
        // A sheet still sliding in refuses the presentation, so wait for it to land.
        if let coordinator = Self.topViewController?.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.start(url, generation: opened)
            }
        } else {
            start(url, generation: opened)
        }
    }

    func close() {
        session?.cancel()
        ended(generation)
    }

    private func start(_ url: URL, generation opened: Int) {
        guard opened == generation, isOpen else { return }
        guard let window = Self.window else { return ended(opened) }
        // The callback is never reached; it is only there because a session must name one.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("rivulet")) { @Sendable [weak self] _, _ in
            Task { @MainActor [self] in self?.ended(opened) }
        }
        let anchor = Anchor(window: window)
        session.presentationContextProvider = anchor
        self.anchor = anchor
        self.session = session
        if !session.start() { ended(opened) }
    }

    private func ended(_ opened: Int) {
        guard opened == generation else { return }
        generation += 1
        session = nil
        anchor = nil
        isOpen = false
    }

    private static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first
    }

    private static var topViewController: UIViewController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        let window: UIWindow
        init(window: UIWindow) { self.window = window }
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
    }
}
