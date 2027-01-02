// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  ProfilePickerOverlay.swift
//  Rivulet
//
//  Full-screen profile picker shown on app launch (optional)
//

import SwiftUI

/// Full-screen overlay for selecting a profile on app launch: Plex Home users, or the
/// Jellyfin and Emby users `ServerUserProfiles` offers when Plex has none to switch to.
struct ProfilePickerOverlay: View {
    @StateObject private var profileManager = PlexUserProfileManager.shared
    @Binding var isPresented: Bool
    /// Called when a profile was entered, just before the picker closes.
    var onSelected: () -> Void = {}
    /// Lists the Jellyfin and Emby users instead of Plex Home users.
    var showsServerUsers = false
    /// Called after a switch to another Jellyfin or Emby user, so the shell can go to Home.
    var onServerUserSwitched: () -> Void = {}

    @State private var selectedUserForPin: PlexHomeUser?
    @State private var showPinEntry = false
    @State private var pinEntryError: String?
    @State private var isLoading = false
    @State private var serverProfiles = ServerUserProfiles.profiles
    @State private var switchingServerID: String?
    /// Why the last switch to a server user did not happen.
    @State private var serverFailure: String?
    @FocusState private var focusedID: String?

    var body: some View {
        ZStack {
            // Background
            Rectangle()
                .fill(.background)
                .ignoresSafeArea()

            GeometryReader { proxy in
                VStack(spacing: 50) {
                    // Header
                    VStack(spacing: 12) {
                        Text("Who's Watching?")
                            .font(.system(size: 64, weight: .bold))
                            .foregroundStyle(Color.primary)
    
                        Text(verbatim: listFailed ? profileManager.usersError ?? "" : String(localized: "Select a profile to continue"))
                            .font(.system(size: 28))
                            .foregroundStyle(Color.primary.opacity(0.6))
                    }
                    .padding(.top, 80)
    
                    Spacer()
    
                    // Profile grid. Hugs its rows and scrolls once they pass the header's room.
                    ScrollView {
                        LazyVGrid(columns: gridColumns, spacing: 40) {
                            if showsServerUsers {
                                // Colored by place, not id: server users often have no picture, and each should differ.
                                ForEach(Array(serverProfiles.enumerated()), id: \.element.id) { index, profile in
                                    ProfileAvatarButton(
                                        name: profile.name,
                                        serverName: namesServers ? profile.serverName : nil,
                                        imageURL: profile.imageURL,
                                        colorSeed: index,
                                        pinBadge: .none,
                                        isLoading: switchingServerID == profile.id,
                                        isFocused: focusedID == profile.id
                                    ) {
                                        selectServerProfile(profile)
                                    }
                                    .focused($focusedID, equals: profile.id)
                                }
                            } else {
                                ForEach(profileManager.homeUsers) { user in
                                    ProfileAvatarButton(
                                        name: user.displayName,
                                        serverName: nil,
                                        imageURL: user.thumb.flatMap { URL(string: $0) },
                                        colorSeed: user.id,
                                        pinBadge: user.protected
                                            ? (profileManager.usersWithRememberedPins.contains(user.uuid) ? .remembered : .locked)
                                            : .none,
                                        isLoading: isLoading && selectedUserForPin?.id == user.id,
                                        isFocused: focusedID == String(user.id)
                                    ) {
                                        selectProfile(user)
                                    }
                                    .focused($focusedID, equals: String(user.id))
                                }
                            }
                        }
                        .padding(.horizontal, 120)
                        // Room for the focus grow inside the scroll view's clip.
                        .padding(.vertical, 20)
                    }
                    .frame(maxHeight: max(0, proxy.size.height - 320))
                    .fixedSize(horizontal: false, vertical: true)
    
                    // The profile list did not load: plex.tv unreachable, or it no longer takes the
                    // sign-in, which only signing out gets past (#1014).
                    if !showsServerUsers, profileManager.homeUsers.isEmpty {
                        HStack(spacing: 40) {
                            Button("Try Again") {
                                Task { await profileManager.fetchHomeUsers() }
                            }
                            Button("Sign Out") { PlexAuthManager.shared.signOut() }
                        }
                        .disabled(profileManager.isLoadingUsers)
                    }
    
                    Spacer()
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .sheet(isPresented: $showPinEntry) {
            if let user = selectedUserForPin {
                PinEntrySheet(
                    user: user,
                    error: $pinEntryError,
                    onSubmit: { pin, rememberPin in
                        Task {
                            await verifyAndSwitch(user: user, pin: pin, rememberPin: rememberPin)
                        }
                    },
                    onCancel: {
                        showPinEntry = false
                        selectedUserForPin = nil
                        pinEntryError = nil
                    }
                )
            }
        }
        // The picker is a gate (launch setting, or content withheld): Menu must
        // not close it. Swallowing the exit command also keeps tvOS from
        // dismissing the cover. The PIN sheet handles its own Menu.
        .onExitCommand {}
        .background(ProfilePinMenuCatcher { [profileManager, focusedID, showsServerUsers] in
            showsServerUsers ? nil : profileManager.homeUsers.first { String($0.id) == focusedID }
        })
        .alert(ServerUserSwitchResult.failureTitle, isPresented: Binding(get: { serverFailure != nil }, set: { if !$0 { serverFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: serverFailure ?? "")
        }
        .onAppear {
            // The signed-in server user, else the first profile.
            if showsServerUsers {
                focusedID = (serverProfiles.first(where: \.isActive) ?? serverProfiles.first)?.id
            } else if let first = profileManager.homeUsers.first {
                focusedID = String(first.id)
            }
        }
    }

    private var listFailed: Bool {
        !showsServerUsers && profileManager.homeUsers.isEmpty && profileManager.usersError != nil
    }

    /// Whether to list Jellyfin and Emby users. Never while Plex content waits for a profile:
    /// a server user can't unlock it, and an unloaded Plex list has to keep its Try Again (#1014).
    static func listsServerUsers(plexHasMultipleProfiles: Bool, plexNeedsProfile: Bool) -> Bool {
        !plexHasMultipleProfiles && !plexNeedsProfile
    }

    /// Server names show only when the users come from more than one server.
    private var namesServers: Bool {
        Set(serverProfiles.map { "\($0.kind.rawValue):\($0.serverName)" }).count > 1
    }

    private var gridColumns: [GridItem] {
        // Responsive columns based on number of users
        let count = showsServerUsers ? serverProfiles.count : profileManager.homeUsers.count
        let columnCount = min(count, 5)
        return Array(repeating: GridItem(.flexible(), spacing: 40), count: columnCount)
    }

    private func selectProfile(_ user: PlexHomeUser) {
        // The release of a hold that opened the Forget PIN menu.
        guard !ProfilePinMenu.isOpen else { return }

        if user.requiresPin {
            // Try remembered PIN first
            if profileManager.hasRememberedPin(for: user) {
                Task {
                    isLoading = true
                    selectedUserForPin = user
                    let (success, pinWasInvalid) = await profileManager.selectUserWithRememberedPin(user)
                    if success {
                        isLoading = false
                        selectedUserForPin = nil
                        finish()
                    } else {
                        isLoading = false
                        // Show PIN entry with error if PIN was invalid
                        pinEntryError = pinWasInvalid ? String(localized: "Saved PIN is no longer valid. Please enter your PIN.") : nil
                        showPinEntry = true
                    }
                }
            } else {
                selectedUserForPin = user
                pinEntryError = nil
                showPinEntry = true
            }
        } else {
            Task {
                isLoading = true
                selectedUserForPin = user
                let success = await profileManager.selectUser(user, pin: nil)
                isLoading = false
                selectedUserForPin = nil
                if success {
                    finish()
                }
            }
        }
    }

    /// Server users have no PIN: the signed-in one enters at once, another is switched to first.
    private func selectServerProfile(_ profile: ServerUserProfiles.Profile) {
        guard switchingServerID == nil else { return }
        guard !profile.isActive else {
            finish()
            return
        }
        switchingServerID = profile.id
        Task {
            let result = await ServerUserProfiles.switchTo(profile)
            switchingServerID = nil
            if let message = result.message(userName: profile.name) {
                serverFailure = message
                return
            }
            if result.didSwitch { onServerUserSwitched() }
            finish()
        }
    }

    private func finish() {
        onSelected()
        isPresented = false
    }

    private func verifyAndSwitch(user: PlexHomeUser, pin: String, rememberPin: Bool) async {
        isLoading = true
        pinEntryError = nil

        let success = await profileManager.selectUser(user, pin: pin)

        if success {
            if rememberPin {
                profileManager.rememberPin(pin, for: user)
                // The switch's Home fetch ran before the PIN was saved, and cleared Top Shelf.
                Task { await TopShelfFeed.refresh() }
            }
            showPinEntry = false
            selectedUserForPin = nil
            finish()
        } else {
            pinEntryError = String(localized: "Incorrect PIN. Please try again.")
        }

        isLoading = false
    }
}

// MARK: - Profile Avatar Button

private struct ProfileAvatarButton: View {
    enum PinBadge { case none, locked, remembered }

    let name: String
    /// The user's server, when the picker lists users of more than one.
    let serverName: String?
    let imageURL: URL?
    let colorSeed: Int
    let pinBadge: PinBadge
    let isLoading: Bool
    let isFocused: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 16) {
                // Avatar
                ZStack {
                    avatarView
                        .frame(width: 160, height: 160)
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isFocused ? Color.primary.opacity(0.8) : Color.primary.opacity(0.15),
                                    lineWidth: isFocused ? 3 : 1
                                )
                        )

                    if isLoading {
                        Circle()
                            .fill(.black.opacity(0.5))
                            .frame(width: 160, height: 160)

                        ProgressView()
                            .scaleEffect(1.5)
                    }

                    // PIN indicator
                    if pinBadge != .none && !isLoading {
                        Image(systemName: pinBadge == .remembered ? "lock.open.fill" : "lock.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(pinBadge == .remembered ? .green : .white)
                            .padding(8)
                            .background(Circle().fill(.black.opacity(0.6)))
                            .offset(x: 60, y: 60)
                    }
                }

                // Name
                VStack(spacing: 4) {
                    Text(verbatim: name)
                        .font(.system(size: 26, weight: isFocused ? .semibold : .regular))
                        .foregroundStyle(Color.primary.opacity(isFocused ? 1.0 : 0.7))
                        .lineLimit(1)
                    if let serverName {
                        Text(verbatim: serverName)
                            .font(.system(size: 20))
                            .foregroundStyle(Color.primary.opacity(0.5))
                            .lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(NoFocusEffectButtonStyle())
        .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isFocused)
    }

    @ViewBuilder
    private var avatarView: some View {
        if let url = imageURL {
            CachedAsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                case .empty:
                    avatarPlaceholder
                case .failure:
                    avatarPlaceholder
                @unknown default:
                    avatarPlaceholder
                }
            }
        } else {
            avatarPlaceholder
        }
    }

    private var avatarPlaceholder: some View {
        ZStack {
            Circle()
                .fill(profileColor.gradient)

            Text(verbatim: name.prefix(1).uppercased())
                .font(.system(size: 64, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    private var profileColor: Color {
        let colors: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo]
        return colors[abs(colorSeed) % colors.count]
    }
}

#Preview {
    ProfilePickerOverlay(isPresented: .constant(true))
}
