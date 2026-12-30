// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

extension SyncedAccountKind {
    /// Updates in place: a sign-in renewed on one device replaces the expired one of the same user on the others.
    static var seerr: SyncedAccountKind {
        SyncedAccountKind(
            kind: SeerrSettings.syncID, updatesInPlace: true,
            export: {
                SeerrProfile.stored.compactMap { SeerrSettings.saved($0).syncExport(for: $0) }.sorted { $0.id < $1.id }
            },
            adopt: { entry in
                let revision = SeerrSettings.revision
                let cycle = CloudSync.shared.activeAccountCheck
                return await SeerrSettings.adopt(entry, current: {
                    cycle != nil && cycle == CloudSync.shared.activeAccountCheck && revision == SeerrSettings.revision
                })
            },
            remove: { entry in
                guard let profile = SeerrProfile(syncID: entry.id),
                      entry.identity == SeerrSettings.saved(profile).syncIdentity else { return }
                try SeerrSettings.clear(profile, scope: .syncedRemoval)
            })
    }
}

extension SeerrSettings.Draft {
    /// The server and the Seerr user. A synced sign-in never replaces a different server, user or admin key.
    /// A sign-in without a user id falls back on its name.
    var syncIdentity: String? {
        guard let credentials else { return nil }
        let account = session.map { $0.userID.map { "user:\($0)" } ?? "name:\($0.user)" } ?? "admin"
        return "\(credentials.base.absoluteString)#\(account)"
    }

    @MainActor func syncExport(for profile: SeerrProfile) -> AccountExport? {
        guard let syncIdentity else { return nil }
        return AccountExport(id: profile.syncID, kind: SeerrSettings.syncID,
                             identity: syncIdentity, body: SyncBodies.encode(self))
    }
}

extension SeerrSettings {
    nonisolated static let syncID = "seerr"
    static var isSynced: Bool { isConfigured && CloudSync.shared.isSynced(accountID: SeerrProfile.current.syncID) }
    /// iCloud holds another Seerr account for this profile.
    static var isSyncBlocked: Bool {
        isConfigured && CloudSync.shared.blockedAccountIDs.contains(SeerrProfile.current.syncID)
    }

    /// Check the remote credential with Seerr before putting it in the local Keychain.
    static func adopt(_ entry: SyncedAccounts.Entry,
                      current: @MainActor () -> Bool,
                      local: @MainActor (SeerrProfile) -> Draft = { saved($0) },
                      persist: @MainActor (Draft, SeerrProfile) throws -> Void = { try save($0, for: $1, fromSync: true) },
                      client: (URL, SeerrCredential) -> SeerrClient = { SeerrClient(base: $0, credential: $1) }) async -> AdoptOutcome {
        guard let profile = SeerrProfile(syncID: entry.id), entry.kind == syncID, !entry.deleted,
              let draft = SyncBodies.decode(Draft.self, entry.body),
              let credentials = draft.credentials, entry.identity == draft.syncIdentity,
              draft.session == nil || draft.apiKey.isEmpty else { return .refused }
        /// Only an empty place, or an older sign-in of the same user, may be replaced.
        func isFree() -> Bool {
            let identity = local(profile).syncIdentity
            return identity == nil || identity == entry.identity
        }
        guard isFree() else { return .refused }
        guard current() else { return .unavailable }
        do {
            let user = try await client(credentials.base, credentials.credential).me()
            if let expected = draft.session?.userID, user.id != expected { return .refused }
            guard current(), isFree() else { return .unavailable }
            try persist(draft, profile)
            return .adopted
        } catch SeerrError.unauthorized, SeerrError.sessionExpired, SeerrError.server(status: 403, _) {
            return .refused
        } catch {
            return .unavailable
        }
    }
}
