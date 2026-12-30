// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Settings > Servers > Seerr: the server address, then signing in with the Plex, Jellyfin or Emby
// account (a session kept in the Keychain), or the admin API key as an advanced option. Behind
// Search's Request row and the detail page's Request button.

import UIKit

extension SettingsContent {
    private static var seerrDraft = SeerrSettings.Draft()
    private static var seerrRemoveError: String?

    static func beginSeerrEditing() {
        seerrDraft = SeerrSettings.editing
        seerrRemoveError = nil
    }

    static var seerr: [SettingsRowItem] {
        var rows = [
            SettingsRowItem(
                id: "seerrAddress", title: "Server Address",
                kind: .textEntry(value: { seerrDraft.address },
                                 placeholder: String(localized: "Server Address"),
                                 hint: nil, suggestions: seerrAddressSuggestions, keyboardType: .URL,
                                 set: { seerrDraft.address = $0 }))
        ]
        if seerrDraft.session == nil {
            if SeerrSettings.plexToken != nil {
                rows.append(SettingsRowItem(
                    id: "seerrSignInPlex", title: "Sign In with Plex",
                    kind: .action(destructive: false, handler: { vc in signInWithPlex(from: vc) })))
            }
            rows.append(SettingsRowItem(
                id: "seerrSignInQuickConnect", title: "Sign In with Jellyfin Quick Connect",
                kind: .action(destructive: false, handler: { vc in signInWithQuickConnect(from: vc) })))
            rows.append(SettingsRowItem(
                id: "seerrSignInJellyfin", title: "Sign In with Jellyfin or Emby",
                kind: .action(destructive: false, handler: { vc in signInWithPassword(from: vc) })))
        } else {
            rows.append(SettingsRowItem(
                id: "seerrSignedIn", title: "Signed In",
                kind: .info(value: { seerrSignedInValue })))
            rows.append(SettingsRowItem(
                id: "seerrSignOut", title: "Sign Out",
                kind: .action(destructive: true, handler: { vc in
                    removeSeerr(from: vc, keepAddress: true)
                })))
        }
        rows.append(SettingsRowItem(
            id: "seerrCheck", title: "Check Connection",
            kind: .action(destructive: false, handler: { vc in checkSeerr(from: vc) })))
        if seerrDraft.session == nil {
            rows.append(.header("Advanced"))
            rows.append(SettingsRowItem(
                id: "seerrAPIKey", title: "API Key",
                kind: .action(destructive: false, handler: { vc in enterAPIKey(from: vc) })))
        }
        if SeerrSettings.isSyncBlocked {
            rows.append(.header("iCloud has a different Seerr account"))
        }
        if let seerrRemoveError { rows.append(.header(verbatim: seerrRemoveError)) }
        if SeerrSettings.isConfigured || !seerrDraft.address.isEmpty || !seerrDraft.apiKey.isEmpty {
            rows.append(SettingsRowItem(
                id: "seerrRemove", title: "Remove Seerr",
                kind: .action(destructive: true, handler: { vc in
                    removeSeerr(from: vc, keepAddress: false)
                })))
        }
        return rows
    }

    private static func removeSeerr(from vc: UIViewController, keepAddress: Bool) {
        let revision = SeerrSettings.revision
        func remove(_ scope: SignOutScope) {
            guard revision == SeerrSettings.revision else { return }
            do {
                let address = seerrDraft.address
                try SeerrSettings.clear(scope: scope)
                seerrDraft = .init(address: keepAddress ? address : "")
                seerrRemoveError = nil
            } catch {
                seerrRemoveError = error.localizedDescription
            }
            (vc as? SettingsPageViewController)?.reloadRows()
        }
        if SeerrSettings.isSynced {
            presentSignOutChoice(
                on: vc, title: keepAddress ? String(localized: "Sign Out") : String(localized: "Remove Seerr?"),
                message: String(localized: "Your Seerr sign-in is shared through iCloud. Sign out of this device only, or of every device?"),
                thisDevice: { remove(.thisDevice) }, everywhere: { remove(.everywhere) })
        } else if keepAddress {
            remove(.thisDevice)
        } else {
            vc.present(ConfirmationPopupViewController(
                title: String(localized: "Remove Seerr?"),
                message: String(localized: "Search stops showing titles to request. Seerr itself is unchanged."),
                confirmTitle: String(localized: "Remove"), destructive: true,
                onConfirm: { remove(.thisDevice) }), animated: true)
        }
    }

    /// The Servers page row's value: the server, or Off.
    static var seerrServerValue: String {
        if SeerrCatalog.sessionExpired { return String(localized: "Sign In Again") }
        return SeerrSettings.isConfigured ? SeerrSettings.displayHost : String(localized: "Off")
    }

    private static var isCheckingSeerr = false

    private static var seerrSignedInValue: String {
        if SeerrCatalog.sessionExpired { return String(localized: "Session Expired") }
        return seerrDraft.session?.user ?? ""
    }

    // MARK: - Address

    /// One pill per machine: its servers' names over the address.
    private static var seerrAddressSuggestions: [(label: String, value: String)] {
        let registry = MediaProviderRegistry.shared
        var servers: [(kind: MediaProviderKind, url: String)] = []
        if let plex = PlexAuthManager.shared.selectedServerURL { servers.append((kind: .plex, url: plex)) }
        for case let extra as PlexProvider in registry.secondaryProviders { servers.append((kind: .plex, url: extra.serverURL)) }
        if let jellyfin = JellyfinSession.account?.serverURL.absoluteString { servers.append((kind: .jellyfin, url: jellyfin)) }
        if let emby = EmbySession.account?.serverURL.absoluteString { servers.append((kind: .emby, url: emby)) }
        return SeerrSettings.addressSuggestions(servers: servers)
            .map { (label: $0.origin + "\n" + $0.address, value: $0.address) }
    }

    /// The address to sign in at, or a prompt for it.
    private static func seerrSignInClient(from vc: UIViewController) -> SeerrClient? {
        guard let base = SeerrSettings.apiBase(from: seerrDraft.address) else {
            showSeerrResult(title: String(localized: "Enter the Server Address"),
                            message: String(localized: "Enter Seerr’s address first, such as 192.168.1.10:5055."),
                            from: vc)
            return nil
        }
        return SeerrClient.signInClient(base: base) {
            base == SeerrSettings.apiBase(from: seerrDraft.address)
        }
    }

    // MARK: - Signing in

    private static func signInWithPlex(from vc: UIViewController) {
        guard let client = seerrSignInClient(from: vc), let token = SeerrSettings.plexToken else { return }
        Task {
            do {
                signedIn(try await client.signInWithPlex(token: token), using: client, from: vc)
            } catch {
                showSeerrResult(title: String(localized: "Couldn’t Sign In"), message: error.localizedDescription, from: vc)
            }
        }
    }

    private static func signInWithQuickConnect(from vc: UIViewController) {
        guard let client = seerrSignInClient(from: vc) else { return }
        Task {
            do {
                let code = try await client.quickConnectInitiate()
                await SeerrRequestFlow.waitUntilFree(vc)
                guard client.canSubmit(), vc.viewIfLoaded?.window != nil, vc.presentedViewController == nil else { return }
                vc.present(SeerrQuickConnectViewController(client: client, code: code) { result in
                    switch result {
                    case .success(let session?): signedIn(session, using: client, from: vc)
                    case .success(nil): break
                    case .failure(let error):
                        showSeerrResult(title: String(localized: "Couldn’t Sign In"),
                                        message: error.localizedDescription, from: vc)
                    }
                }, animated: true)
            } catch let error as SeerrError where error.offersPasswordAfterQuickConnect {
                // Seerr refused Quick Connect (set up for Emby, or Quick Connect off): say so, and ask for the
                // user name and password only if the user picks that. Going straight to them looked like
                // Quick Connect asking for a password.
                await SeerrRequestFlow.waitUntilFree(vc)
                guard client.canSubmit(), vc.viewIfLoaded?.window != nil, vc.presentedViewController == nil else { return }
                vc.present(ConfirmationPopupViewController(
                    title: String(localized: "Quick Connect Not Available"),
                    message: error.localizedDescription,
                    confirmTitle: String(localized: "Use Password"),
                    destructive: false,
                    onConfirm: { signInWithPassword(from: vc) }), animated: true)
            } catch {
                showSeerrResult(title: String(localized: "Couldn’t Sign In"), message: error.localizedDescription, from: vc)
            }
        }
    }

    /// The user name (filled in from the Jellyfin or Emby account when known), then the password,
    /// which goes in the sign-in request only and is never kept.
    private static func signInWithPassword(from vc: UIViewController) {
        guard let client = seerrSignInClient(from: vc) else { return }
        let known = JellyfinSession.account?.userName ?? EmbySession.account?.userName ?? ""
        vc.present(TextEntryViewController(
            title: String(localized: "User Name"),
            message: String(localized: "Enter your Jellyfin or Emby user name and select Continue."),
            initialText: known, keyboardType: .asciiCapable, contentType: .username,
            submitTitle: String(localized: "Continue"), allowsEmpty: false,
            onCommit: { username in
                Task {
                    await SeerrRequestFlow.waitUntilFree(vc)
                    vc.present(TextEntryViewController(
                        title: String(localized: "Password"),
                        message: String(localized: "Enter the password for \(username) and select Sign In."),
                        initialText: "", keyboardType: .asciiCapable, isSecure: true, contentType: .password,
                        submitTitle: String(localized: "Sign In"),
                        onCommit: { password in
                            Task {
                                do {
                                    signedIn(try await client.signInWithJellyfin(username: username, password: password),
                                             using: client, from: vc)
                                } catch {
                                    showSeerrResult(title: String(localized: "Couldn’t Sign In"),
                                                    message: error.localizedDescription, from: vc)
                                }
                            }
                        }), animated: true)
                }
            }), animated: true)
    }

    /// The key is saved only once Seerr has accepted it.
    private static func enterAPIKey(from vc: UIViewController) {
        guard seerrSignInClient(from: vc) != nil else { return }
        vc.present(TextEntryViewController(
            title: String(localized: "API Key"), message: nil, initialText: seerrDraft.apiKey,
            keyboardType: .asciiCapable, isSecure: true, submitTitle: String(localized: "Sign In"), allowsEmpty: false,
            onCommit: { key in
                seerrDraft.apiKey = key
                checkSeerr(from: vc)
            }), animated: true)
    }

    private static func signedIn(_ session: SeerrSession, using client: SeerrClient, from vc: UIViewController) {
        guard client.canSubmit(), vc.viewIfLoaded?.window != nil else { return }
        do {
            try SeerrSettings.save(.init(address: seerrDraft.address, session: session))
            beginSeerrEditing()
        } catch {
            showSeerrResult(title: String(localized: "Couldn’t Sign In"), message: error.localizedDescription, from: vc)
            return
        }
        (vc as? SettingsPageViewController)?.reloadRows()
        let message = session.user.isEmpty
            ? String(localized: "Search now shows titles you can request.")
            : String(localized: "Signed in as \(session.user). Search now shows titles you can request.")
        showSeerrResult(title: String(localized: "Signed In"), message: message, from: vc)
    }

    // MARK: - Check

    private static func checkSeerr(from vc: UIViewController) {
        guard !isCheckingSeerr else { return }
        guard seerrDraft.credentials != nil else {
            showSeerrResult(title: String(localized: "Seerr Isn’t Set Up"),
                            message: String(localized: "Enter the server address, then sign in or add an API key."),
                            from: vc)
            return
        }
        let draft = seerrDraft
        isCheckingSeerr = true
        Task { [weak vc] in
            defer { isCheckingSeerr = false }
            do {
                let info = try await SeerrSettings.checkAndSave(draft)
                guard let vc, vc.viewIfLoaded?.window != nil else { return }
                showSeerrResult(title: String(localized: "Connected"),
                                message: String(localized: "Seerr \(info.version), signed in as \(info.user). Search now shows titles you can request."),
                                from: vc)
            } catch is CancellationError {
                return
            } catch {
                guard let vc, vc.viewIfLoaded?.window != nil else { return }
                showSeerrResult(title: String(localized: "Couldn’t Connect"),
                                message: error.localizedDescription, from: vc)
            }
        }
    }

    private static func showSeerrResult(title: String, message: String, from vc: UIViewController) {
        Task {
            await SeerrRequestFlow.waitUntilFree(vc)
            guard vc.viewIfLoaded?.window != nil, vc.presentedViewController == nil else { return }
            vc.present(ConfirmationPopupViewController(
                title: title, message: message, confirmTitle: String(localized: "OK"),
                cancelTitle: nil, onConfirm: {}), animated: true)
        }
    }
}
