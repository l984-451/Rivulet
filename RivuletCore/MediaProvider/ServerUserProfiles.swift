// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How a switch to a saved Jellyfin or Emby user ended. The user's token is tried before anything changes.
enum ServerUserSwitchResult: Equatable {
    case switched
    /// Already the active user: nothing to do.
    case unchanged
    /// The server no longer accepts this user's token.
    case signInAgain
    case unreachable
    case failed

    var didSwitch: Bool { self == .switched }

    static var failureTitle: String { String(localized: "Couldn't Switch User") }

    /// What the picker tells the user; nil when the switch went through or had nothing to do.
    func message(userName: String) -> String? {
        switch self {
        case .switched, .unchanged: nil
        case .signInAgain: String(localized: "\(userName)'s sign-in has expired. Remove this user and add them again.")
        case .unreachable: String(localized: "Couldn't reach the server. Check the connection and try again.")
        case .failed: String(localized: "Couldn't switch to \(userName).")
        }
    }
}

/// The Jellyfin and Emby users the profile pickers offer, the way Plex Home users are offered.
/// A server with one signed-in user offers none: there is nothing to switch to.
@MainActor
enum ServerUserProfiles {
    struct Profile: Identifiable, Equatable, Sendable {
        let kind: MediaProviderKind
        let userID: String
        let name: String
        let serverName: String
        let isActive: Bool
        /// The server's picture of the user; a 404 when the user has none.
        let imageURL: URL?

        var id: String { "\(kind.rawValue):\(userID)" }
    }

    /// Users of every server with more than one, active users first, then by name.
    static var profiles: [Profile] {
        let jellyfin = JellyfinSession.users.count > 1 ? JellyfinSession.users.map { user in
            Profile(kind: .jellyfin, userID: user.userID, name: user.userName, serverName: user.serverName,
                    isActive: user.userID == JellyfinSession.account?.userID,
                    imageURL: imageURL(user.serverURL, path: "UserImage", query: [URLQueryItem(name: "userId", value: user.userID)]))
        } : []
        let emby = EmbySession.users.count > 1 ? EmbySession.users.map { user in
            Profile(kind: .emby, userID: user.userID, name: user.userName, serverName: user.serverName,
                    isActive: user.userID == EmbySession.account?.userID,
                    imageURL: imageURL(user.serverURL, path: "Users/\(user.userID)/Images/Primary", query: []))
        } : []
        return (jellyfin + emby).sorted {
            if $0.isActive != $1.isActive { return $0.isActive }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static var canSwitch: Bool { JellyfinSession.users.count > 1 || EmbySession.users.count > 1 }

    /// Makes `profile` its server's active user.
    @discardableResult
    static func switchTo(_ profile: Profile) async -> ServerUserSwitchResult {
        guard !profile.isActive else { return .unchanged }
        switch profile.kind {
        case .jellyfin: return await JellyfinSession.switchUser(to: profile.userID)
        case .emby: return await EmbySession.switchUser(to: profile.userID)
        default: return .failed
        }
    }

    /// Images need no token on either server (a bad one turns Emby's 200 into a 401).
    private static func imageURL(_ base: URL, path: String, query: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { return nil }
        components.queryItems = query + [URLQueryItem(name: "maxHeight", value: "320")]
        return components.url
    }
}
