// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  TraktAccount.swift
//  Rivulet
//
//  Device-local Trakt sign-in. The device-code flow keeps tokens in the
//  Keychain; this slice deliberately does not add them to iCloud sync.
//

import Combine
import Foundation

@MainActor
final class TraktAccount: ObservableObject {
    enum State: Equatable {
        case signedOut
        case requestingCode
        case waiting(TraktDeviceCode)
        case signedIn(username: String)
        case failed(String)
    }

    static let shared = TraktAccount()
    @Published private(set) var state: State
    /// Changes on sign-in/sign-out, but not when a refresh rotates the same account's tokens.
    @Published private(set) var generation = 0
    private var signIn: Task<Void, Never>?
    private var signInTicket = 0
    private static let usernameKey = "traktUsername"

    var isSignedIn: Bool { tokens != nil }
    var tokens: TraktTokens? { TraktTokens.decode(KeychainHelper.get(TraktTokens.keychainKey)) }

    private init() {
        let stored = TraktTokens.decode(KeychainHelper.get(TraktTokens.keychainKey))
        state = stored == nil ? .signedOut : .signedIn(username: UserDefaults.standard.string(forKey: Self.usernameKey) ?? "")
    }

    func store(_ new: TraktTokens?) {
        write(new, advancesGeneration: true)
    }

    /// A refresh may finish only if the account it started for is still current.
    /// MainActor serialization makes the comparison and Keychain write one operation.
    func storeIfCurrent(_ expected: TraktTokens, _ new: TraktTokens?) -> TraktTokenUpdate {
        let stored = tokens
        guard stored == expected else { return .changed(stored) }
        if new == nil { invalidateSignIn() }
        write(new, advancesGeneration: new == nil)
        return .stored(new)
    }

    private func write(_ new: TraktTokens?, advancesGeneration: Bool) {
        let old = tokens
        let changed = new != old
        guard changed || new == nil else { return }
        if advancesGeneration && changed { generation += 1 }
        if let new, let text = new.encoded {
            _ = KeychainHelper.set(text, forKey: TraktTokens.keychainKey)
            if old == nil { state = .signedIn(username: UserDefaults.standard.string(forKey: Self.usernameKey) ?? "") }
        } else {
            _ = KeychainHelper.delete(TraktTokens.keychainKey)
            UserDefaults.standard.removeObject(forKey: Self.usernameKey)
            state = .signedOut
        }
    }

    private func invalidateSignIn() {
        signInTicket += 1
        signIn?.cancel()
        signIn = nil
    }

    func startSignIn(client: TraktClient = .shared) {
        invalidateSignIn()
        let ticket = signInTicket
        state = .requestingCode
        signIn = Task { [weak self] in
            guard let code = await client.deviceCode() else {
                self?.failSignIn(ticket, String(localized: "Couldn’t reach Trakt. Check your connection and try again."))
                return
            }
            guard self?.signInTicket == ticket, !Task.isCancelled else { return }
            self?.state = .waiting(code)
            var interval = code.interval
            let deadline = Date().addingTimeInterval(code.expiresIn)
            while self?.signInTicket == ticket, !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(for: .seconds(interval))
                guard self?.signInTicket == ticket, !Task.isCancelled else { return }
                switch await client.poll(code, store: { [weak self] tokens in
                    await MainActor.run {
                        guard let self, self.signInTicket == ticket else { return false }
                        self.store(tokens)
                        return true
                    }
                }) {
                case .pending: continue
                case .slowDown: interval += 1
                case .signedIn(let tokens):
                    await self?.finishSignIn(tokens, client: client, ticket: ticket)
                    return
                case .failed:
                    self?.failSignIn(ticket, String(localized: "The code was not accepted. Try again."))
                    return
                }
            }
            if !Task.isCancelled {
                self?.failSignIn(ticket, String(localized: "The code expired. Try again."))
            }
        }
    }

    private func failSignIn(_ ticket: Int, _ message: String) {
        guard signInTicket == ticket else { return }
        state = .failed(message)
    }

    private func finishSignIn(_ tokens: TraktTokens, client: TraktClient, ticket: Int) async {
        guard signInTicket == ticket, !Task.isCancelled else { return }
        let generation = generation
        let name = await client.username(with: tokens, accountGeneration: generation) ?? ""
        guard signInTicket == ticket, self.generation == generation, isSignedIn, !Task.isCancelled else { return }
        UserDefaults.standard.set(name, forKey: Self.usernameKey)
        state = .signedIn(username: name)
    }

    func cancelSignIn() {
        invalidateSignIn()
        if case .signedIn = state { return }
        state = tokens == nil ? .signedOut : .signedIn(username: UserDefaults.standard.string(forKey: Self.usernameKey) ?? "")
    }

    func signOut(client: TraktClient = .shared) {
        invalidateSignIn()
        let old = tokens
        store(nil)
        if let old { Task { await client.revoke(old) } }
    }

    func refreshUsername(client: TraktClient = .shared) {
        guard isSignedIn else { return }
        let generation = generation
        Task { [weak self] in
            guard let name = await client.username(accountGeneration: generation), !name.isEmpty else { return }
            guard self?.generation == generation, self?.isSignedIn == true else { return }
            UserDefaults.standard.set(name, forKey: Self.usernameKey)
            self?.state = .signedIn(username: name)
        }
    }
}

/// Which server kinds may report playback to Trakt. Xtream is intentionally
/// left out of this first slice; its provider arrives with #813.
nonisolated enum TraktScrobbleSettings {
    static let kinds: [MediaProviderKind] = [.plex, .jellyfin, .emby]
    static func key(_ kind: MediaProviderKind) -> String { "traktScrobble_\(kind.rawValue)" }

    static func isOn(_ kind: MediaProviderKind, defaults: UserDefaults = .standard) -> Bool {
        guard kinds.contains(kind) else { return false }
        return defaults.object(forKey: key(kind)) as? Bool ?? true
    }

    static func set(_ on: Bool, for kind: MediaProviderKind, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: key(kind))
    }

    @MainActor static var setUpKinds: [MediaProviderKind] {
        let present = Set(MediaProviderRegistry.shared.providers.values.map(\.kind))
        return kinds.filter { kind in
            kind == .plex ? PlexAuthManager.shared.isAuthenticated || present.contains(.plex) : present.contains(kind)
        }
    }

    static func name(_ kind: MediaProviderKind) -> String {
        switch kind {
        case .plex: "Plex"
        case .jellyfin: "Jellyfin"
        case .emby: "Emby"
        default: kind.rawValue
        }
    }
}
