// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// Shared by the iOS settings page and the Mac account sheet.
@available(tvOS, unavailable)
struct SeerrSignInFields: View {
    @ObservedObject private var sync = CloudSync.shared
    @Binding var draft: SeerrSettings.Draft
    @State private var username = JellyfinSession.account?.userName ?? EmbySession.account?.userName ?? ""
    @State private var password = ""
    @State private var enteringPassword = false
    @State private var code: String?
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        Section {
            if let session = draft.session {
                LabeledContent("Signed In", value: session.user)
                if SeerrCatalog.sessionExpired {
                    Text(SeerrError.sessionExpired.localizedDescription)
                }
                SeerrRemovalButton(draft: $draft, keepAddress: true)
            } else if task != nil {
                if let code {
                    Text(verbatim: code).font(.title.monospacedDigit())
                    Text("Enter this code in Jellyfin > Settings > Quick Connect on a device that’s already signed in.")
                }
                ProgressView()
                Button("Cancel") { task?.cancel() }
            } else if enteringPassword {
                TextField("User Name", text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                Button("Sign In") {
                    let name = username
                    let secret = password
                    password = ""
                    signIn { try await $0.signInWithJellyfin(username: name, password: secret) }
                }
                .disabled(username.isEmpty || password.isEmpty)
                Button("Cancel") { reset() }
            } else {
                if SeerrSettings.plexToken != nil {
                    Button("Sign In with Plex") {
                        guard let token = SeerrSettings.plexToken else { return }
                        signIn { try await $0.signInWithPlex(token: token) }
                    }
                }
                Button("Sign In with Jellyfin Quick Connect") {
                    signIn { client in
                        let challenge = try await client.quickConnectInitiate()
                        try Task.checkCancellation()
                        code = challenge.code
                        return try await client.waitForQuickConnect(secret: challenge.secret)
                    }
                }
                Button("Sign In with Jellyfin or Emby") { enteringPassword = true }
                DisclosureGroup("Advanced") {
                    SecureField("API Key", text: $draft.apiKey)
                        .autocorrectionDisabled()
                    Button("Sign In") { signInWithKey() }
                        .disabled(draft.credentials == nil)
                    Text("Find the API key in Seerr under Settings > General. Requests are made as Seerr's admin and approved automatically. Restricted profiles can't request.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if SeerrSettings.isConfigured && sync.blockedAccountIDs.contains(SeerrProfile.current.syncID) {
                Text("iCloud has a different Seerr account.")
                    .foregroundStyle(.secondary)
            }
            if let error {
                Text(verbatim: error).foregroundStyle(.red)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SeerrSettings.didChangeNotification)) { _ in
            draft = SeerrSettings.editing
        }
        .onChange(of: draft.address) { reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        task?.cancel()
        enteringPassword = false
        password = ""
        error = nil
    }

    /// The key is saved only once Seerr has accepted it.
    private func signInWithKey() {
        error = nil
        task = Task {
            defer { task = nil }
            do {
                _ = try await SeerrSettings.checkAndSave(draft)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func signIn(_ action: @escaping @MainActor (SeerrClient) async throws -> SeerrSession?) {
        guard let base = SeerrSettings.apiBase(from: draft.address) else {
            error = String(localized: "Enter Seerr’s address first, such as 192.168.1.10:5055.")
            return
        }
        let client = SeerrClient.signInClient(base: base)
        error = nil
        task = Task {
            defer {
                task = nil
                code = nil
            }
            do {
                let session = try await action(client)
                guard !Task.isCancelled, client.canSubmit(), base == SeerrSettings.apiBase(from: draft.address) else { return }
                guard let session else {
                    throw SeerrError.quickConnectTimedOut
                }
                try SeerrSettings.save(.init(address: draft.address, session: session))
                draft = SeerrSettings.saved
                enteringPassword = false
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                if error as? SeerrError == .quickConnectUnavailable { enteringPassword = true }
            }
        }
    }
}

@available(tvOS, unavailable)
struct SeerrRemovalButton: View {
    @Binding var draft: SeerrSettings.Draft
    let keepAddress: Bool
    var onRemoved: () -> Void = {}
    @State private var confirming = false
    @State private var revision = 0
    @State private var failure: String?

    var body: some View {
        Button(role: .destructive) {
            revision = SeerrSettings.revision
            confirming = true
        } label: {
            if keepAddress { Text("Sign Out") } else { Text("Remove Seerr") }
        }
        .confirmationDialog(keepAddress ? Text("Sign Out") : Text("Remove Seerr?"),
                            isPresented: $confirming, titleVisibility: .visible) {
            if SeerrSettings.isSynced {
                Button("This Device Only") { remove(.thisDevice) }
                Button("All Devices", role: .destructive) { remove(.everywhere) }
            } else if keepAddress {
                Button("Sign Out", role: .destructive) { remove(.thisDevice) }
            } else {
                Button("Remove", role: .destructive) { remove(.thisDevice) }
            }
        } message: {
            if SeerrSettings.isSynced {
                let name = "Seerr"
                Text("Your \(name) sign-in is shared through iCloud. Sign out of this device only, or of every device?")
            } else if keepAddress {
                Text("You can sign back in at any time.")
            } else {
                Text("Search stops showing titles to request. Seerr itself is unchanged.")
            }
        }
        .alert("Seerr", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: failure ?? "")
        }
    }

    private func remove(_ scope: SignOutScope) {
        guard revision == SeerrSettings.revision else { return }
        do {
            let address = draft.address
            try SeerrSettings.clear(scope: scope)
            draft = .init(address: keepAddress ? address : "")
            onRemoved()
        } catch {
            failure = error.localizedDescription
        }
    }
}
