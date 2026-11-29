// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Settings > Servers > Seerr: the server address, then signing in with the Plex, Jellyfin or Emby
// account (a session kept in the Keychain), or the admin API key as an advanced option. Behind
// Search's Request row and the detail page's Request button.

import UIKit

extension SettingsContent {
    static var seerr: [SettingsRowItem] {
        var rows = [
            SettingsRowItem(
                id: "seerrAddress", title: "Server Address",
                kind: .textEntry(value: { SeerrSettings.serverAddress },
                                 placeholder: String(localized: "Server Address"),
                                 hint: nil, suggestions: [], keyboardType: .URL,
                                 set: { SeerrSettings.serverAddress = $0 }))
        ]
        if SeerrSettings.sessionCookie.isEmpty {
            if seerrPlexToken != nil {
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
                kind: .action(destructive: false, handler: { vc in
                    SeerrSettings.signOut()
                    SeerrCatalog.sessionRenewed()
                    (vc as? SettingsPageViewController)?.reloadRows()
                })))
        }
        rows += [
            SettingsRowItem(
                id: "seerrCheck", title: "Check Connection",
                kind: .action(destructive: false, handler: { vc in checkSeerr(from: vc) })),
            .header("Advanced"),
            SettingsRowItem(
                id: "seerrAPIKey", title: "API Key",
                kind: .textEntry(value: { SeerrSettings.apiKey },
                                 placeholder: String(localized: "API Key"),
                                 hint: nil, suggestions: [], keyboardType: .asciiCapable, isSecure: true,
                                 set: { SeerrSettings.apiKey = $0 }))
        ]
        if !SeerrSettings.serverAddress.isEmpty || SeerrSettings.credential != nil {
            rows.append(SettingsRowItem(
                id: "seerrRemove", title: "Remove Seerr",
                kind: .action(destructive: true, handler: { vc in
                    vc.present(ConfirmationPopupViewController(
                        title: String(localized: "Remove Seerr?"),
                        message: String(localized: "Search stops showing titles to request. Seerr itself is unchanged."),
                        confirmTitle: String(localized: "Remove"),
                        destructive: true,
                        onConfirm: {
                            SeerrSettings.clear()
                            (vc as? SettingsPageViewController)?.reloadRows()
                        }), animated: true)
                })))
        }
        return rows
    }

    /// The Servers page row's value: the server, or Off.
    static var seerrServerValue: String {
        if SeerrCatalog.sessionExpired { return String(localized: "Sign In Again") }
        return SeerrSettings.isConfigured ? SeerrSettings.displayHost : String(localized: "Off")
    }

    private static var isCheckingSeerr = false

    private static var seerrSignedInValue: String {
        let method: String
        switch SeerrSettings.signIn {
        case .plex: method = "Plex"
        case .jellyfin, .quickConnect, nil: method = "Jellyfin"
        }
        if SeerrCatalog.sessionExpired { return String(localized: "Session Expired") }
        let user = SeerrSettings.signedInUser
        return user.isEmpty ? method : "\(user) (\(method))"
    }

    /// The address to sign in at, or a prompt for it.
    private static func seerrSignInClient(from vc: UIViewController) -> SeerrClient? {
        guard let base = SeerrSettings.addressBase else {
            showSeerrResult(title: String(localized: "Enter the Server Address"),
                            message: String(localized: "Enter Seerr’s address first, such as 192.168.1.10:5055."),
                            from: vc)
            return nil
        }
        return SeerrClient(base: base, credential: nil)
    }

    // MARK: - Signing in

    /// The token of the Plex account, or Home profile, in use.
    private static var seerrPlexToken: String? {
        let manager = PlexAuthManager.shared
        return [manager.accountContentToken, manager.authToken].compactMap { $0 }.first { !$0.isEmpty }
    }

    private static func signInWithPlex(from vc: UIViewController) {
        guard let client = seerrSignInClient(from: vc), let token = seerrPlexToken else { return }
        Task {
            do {
                signedIn(try await client.signInWithPlex(token: token), via: .plex, from: vc)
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
                vc.present(SeerrQuickConnectViewController(client: client, code: code) { result in
                    switch result {
                    case .success(let session?): signedIn(session, via: .quickConnect, from: vc)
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
                                             via: .jellyfin, from: vc)
                                } catch {
                                    showSeerrResult(title: String(localized: "Couldn’t Sign In"),
                                                    message: error.localizedDescription, from: vc)
                                }
                            }
                        }), animated: true)
                }
            }), animated: true)
    }

    private static func signedIn(_ session: SeerrSession, via method: SeerrSettings.SignIn, from vc: UIViewController) {
        SeerrSettings.store(session, via: method)
        SeerrCatalog.sessionRenewed()
        (vc as? SettingsPageViewController)?.reloadRows()
        let message = session.user.isEmpty
            ? String(localized: "Search now shows titles you can request.")
            : String(localized: "Signed in as \(session.user). Search now shows titles you can request.")
        showSeerrResult(title: String(localized: "Signed In"), message: message, from: vc)
    }

    // MARK: - Check

    private static func checkSeerr(from vc: UIViewController) {
        guard !isCheckingSeerr else { return }
        guard let client = SeerrClient.configured else {
            showSeerrResult(title: String(localized: "Seerr Isn’t Set Up"),
                            message: String(localized: "Enter the server address, then sign in or add an API key."),
                            from: vc)
            return
        }
        isCheckingSeerr = true
        Task { [weak vc] in
            defer { isCheckingSeerr = false }
            do {
                let info = try await client.check()
                guard let vc, vc.viewIfLoaded?.window != nil else { return }
                showSeerrResult(title: String(localized: "Connected"),
                                message: String(localized: "Seerr \(info.version), signed in as \(info.user). Search now shows titles you can request."),
                                from: vc)
            } catch is CancellationError {
                return
            } catch {
                SeerrCatalog.note(error)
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
