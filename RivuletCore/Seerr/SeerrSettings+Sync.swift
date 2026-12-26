// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

extension SyncedAccountKind {
    static var seerr: SyncedAccountKind {
        SyncedAccountKind(
            kind: SeerrSettings.syncID, updatesInPlace: false,
            export: { SeerrSettings.saved.syncExport.map { [$0] } ?? [] },
            adopt: { entry in
                let revision = SeerrSettings.revision
                let cycle = CloudSync.shared.activeAccountCheck
                return await SeerrSettings.adopt(entry, current: {
                    cycle != nil && cycle == CloudSync.shared.activeAccountCheck &&
                        revision == SeerrSettings.revision && !PlexUserProfileManager.shared.isRestrictedProfile
                })
            },
            remove: { entry in
                guard entry.id == SeerrSettings.syncID, entry.identity == SeerrSettings.saved.syncIdentity else { return }
                try SeerrSettings.clear(scope: .syncedRemoval)
            })
    }
}

extension SeerrSettings.Draft {
    /// Like Plex, Seerr has one account slot. Never replace a different server, user or admin key
    /// sign-in with a synced account. Older sessions only stored a display name.
    var syncIdentity: String? {
        guard let credentials else { return nil }
        let account = session.map { $0.userID.map { "user:\($0)" } ?? "name:\($0.user)" } ?? "admin"
        return "\(credentials.base.absoluteString)#\(account)"
    }

    @MainActor var syncExport: AccountExport? {
        guard let syncIdentity else { return nil }
        return AccountExport(id: SeerrSettings.syncID, kind: SeerrSettings.syncID,
                             identity: syncIdentity, body: SyncBodies.encode(self))
    }
}

extension SeerrSettings {
    static let syncID = "seerr"
    static var isSynced: Bool { isConfigured && CloudSync.shared.isSynced(accountID: syncID) }

    /// Check the remote credential with Seerr before putting it in the local Keychain.
    static func adopt(_ entry: SyncedAccounts.Entry,
                      current: @MainActor () -> Bool,
                      configured: @MainActor () -> Bool = { isConfigured },
                      persist: @MainActor (Draft) throws -> Void = { try save($0, fromSync: true) },
                      client: (URL, SeerrCredential) -> SeerrClient = { SeerrClient(base: $0, credential: $1) }) async -> AdoptOutcome {
        guard !configured(), entry.id == syncID, entry.kind == syncID, !entry.deleted,
              let draft = SyncBodies.decode(Draft.self, entry.body),
              let credentials = draft.credentials, entry.identity == draft.syncIdentity,
              draft.session == nil || draft.apiKey.isEmpty else { return .refused }
        guard current() else { return .unavailable }
        do {
            let userID = try await client(credentials.base, credentials.credential).authenticatedUserID()
            if let expected = draft.session?.userID, userID != expected { return .refused }
            guard current(), !configured() else { return .unavailable }
            try persist(draft)
            return .adopted
        } catch SeerrError.unauthorized, SeerrError.sessionExpired, SeerrError.server(status: 403, _) {
            return .refused
        } catch {
            return .unavailable
        }
    }
}
