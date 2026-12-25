// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AppKit
import AuthenticationServices
import Combine

/// Plex's sign-in page in the system web sheet. The page never hands control back (plex.tv
/// will not forward to a custom scheme), so the PIN poll notices the sign-in and the owner
/// closes the sheet when `PlexSession.authenticationURL` clears.
/// Parity source: IOSPlexWebSignIn in RivuletiOS/Plex/IOSPlexWebSignIn.swift.
@MainActor
final class MacPlexWebSignIn: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var isOpen = false
    private var session: ASWebAuthenticationSession?
    /// Each open gets a number, so a late completion from a closed session changes nothing.
    private var generation = 0

    func open(_ url: URL) {
        guard !isOpen else { return }
        isOpen = true
        generation += 1
        let opened = generation
        // The callback is never reached; it is only there because a session must name one.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("rivulet")) { @Sendable [weak self] _, _ in
            Task { @MainActor [self] in self?.ended(opened) }
        }
        session.presentationContextProvider = self
        self.session = session
        if !session.start() { ended(opened) }
    }

    func close() {
        session?.cancel()
        ended(generation)
    }

    private func ended(_ opened: Int) {
        guard opened == generation else { return }
        generation += 1
        session = nil
        isOpen = false
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor()
    }
}
