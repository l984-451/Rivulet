// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Send Diagnostics on every app: the shared sections, the settings and log dumps, and the
// upload that returns the short code the user quotes. Each app adds its own device and screen
// sections. Counts, kinds and flags only: no titles, server names or addresses.

import Foundation
import OSLog

@MainActor
enum DiagnosticsSnapshot {
    private(set) static var isSending = false

    enum Outcome {
        case server(code: String)
        case failed
    }

    /// Builds the report and uploads it for its code; a failed send is kept for the next one.
    /// `sections` and `state` are the app's own, read after the caller's spinner has drawn.
    static func send(sections: () -> [String: Any], state: () -> [String: Any], onStart: () -> Void = {}) async -> Outcome {
        isSending = true
        defer { isSending = false }
        onStart()
        _ = NetworkPathMonitor.shared  // starts the monitor if nothing has yet, so the path is known below
        // Let the row's spinner draw before the snapshot's main-thread work.
        try? await Task.sleep(for: .milliseconds(50))

        var full = sections()
        full["settings"] = settingsSnapshot()
        full["current_state"] = DiagnosticsHistory.processState().merging(state()) { _, new in new }
        let history = await Task.detached(priority: .userInitiated) { () -> [String: Any] in
            var sections = DiagnosticsHistory.sections()
            sections["log"] = recentLogLines()
            return sections
        }.value
        full.merge(history) { _, new in new }
        let redacted = SentryEventRedaction.redactAny(full)
        guard JSONSerialization.isValidJSONObject(redacted),
              let data = try? JSONSerialization.data(withJSONObject: redacted, options: [.sortedKeys])
        else { return .failed }

        if case .success(let code) = await DiagnosticsUploader.send(json: data) { return .server(code: code) }
        return .failed
    }

    // MARK: - Shared sections

    static func app(platform: String) -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "platform": platform,
            "version": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "locale": Locale.current.identifier,
            "languages": Array(Locale.preferredLanguages.prefix(4)),
            "time_zone": TimeZone.current.identifier,
            // Unset means the shell's default: complete when any source exists.
            "setup_complete": UserDefaults.standard.object(forKey: "setupComplete") as? Bool ?? "unset",
        ]
    }

    /// The device facts every platform can read; apps add screen, audio and memory headroom.
    static func device(os: String) -> [String: Any] {
        let process = ProcessInfo.processInfo
        let machine = sysctlString("hw.machine")
        // A Mac's hw.machine is the architecture; its model is hw.model.
        let model = machine.hasPrefix("arm64") || machine.hasPrefix("x86") ? sysctlString("hw.model") : machine
        let freeDisk = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? -1
        return [
            "model": model,
            "os": os,
            "memory_mb": Int(process.physicalMemory / 1_048_576),
            "free_disk_mb": freeDisk / 1_048_576,
            "thermal_state": process.thermalState.rawValue,
            "system_uptime_min": Int(process.systemUptime / 60),
            "network": NetworkPathMonitor.shared.interfaceKind,
        ]
    }

    static func plex() -> [String: Any] {
        let auth = PlexAuthManager.shared
        var result: [String: Any] = [
            "signed_in": auth.isAuthenticated,
            "server_chosen": auth.selectedServerURL != nil,
            "has_server_token": auth.selectedServerToken != nil,
            "connected": auth.isConnected,
            "connection_error": auth.connectionError ?? "none",
        ]
        if let server = auth.selectedServer {
            result["server_version"] = server.productVersion
            result["server_platform"] = server.platform ?? "?"
            result["owned"] = server.owned ?? false
            result["https_required"] = server.httpsRequired ?? false
            result["connection_count"] = server.connections?.count ?? 0
        }
        if let url = auth.selectedServerURL {
            result["connection"] = connectionKind(url, server: auth.selectedServer)
        }
        return result
    }

    static func profile() -> [String: Any] {
        let auth = PlexAuthManager.shared
        let profiles = PlexUserProfileManager.shared
        var result: [String: Any] = [
            "home_users": profiles.homeUsers.count,
            "profiles_loaded": profiles.hasLoadedProfiles,
            "picker_after": profiles.profilePickerAfter ?? -1,
            "relocks_on_launch": auth.relocksOnLaunch,
            "content_withheld": auth.isContentWithheld,
            "content_owner_is_account": auth.contentOwnerID == 0,
            "remembered_pins": profiles.usersWithRememberedPins.count,
            "users_error": profiles.usersError ?? "none",
        ]
        if let user = profiles.selectedUser {
            result["selected"] = [
                "is_account": auth.isAccount(user),
                "admin": user.admin,
                "managed": user.isManagedUser,
                "restricted": user.restricted,
                "requires_pin": user.requiresPin,
                "pin_remembered": profiles.hasRememberedPin(for: user),
            ]
        } else {
            result["selected"] = "none"
        }
        return result
    }

    /// The quality settings in effect, defaults included (the settings dump only holds changed keys),
    /// and which one the selected Plex server gets.
    static func streaming() -> [String: Any] {
        var result: [String: Any] = [
            "home_quality": StreamingQuality.setting(home: true).rawValue,
            "away_quality": StreamingQuality.setting(home: false).rawValue,
            "network_counts_as_away": NetworkPathMonitor.shared.isAwayPath,
        ]
        if let url = PlexAuthManager.shared.selectedServerURL {
            result["plex_uses"] = StreamingQuality.isHome(serverURL: url) ? "home" : "away"
        }
        return result
    }

    /// The saved subtitle choice and the system's caption setting, which the settings dump cannot see.
    static func captions() -> [String: Any] {
        [
            "subtitle_choice": TrackIntentStore.subtitleIntent.map { String(describing: $0) } ?? "none saved",
            "system_caption_display": SystemMediaAccessibility.captionDisplayName,
        ]
    }

    static func liveTV() -> [String: Any] {
        let store = LiveTVDataStore.shared
        return [
            "sources": store.sources.map { source -> [String: Any] in
                [
                    "type": source.sourceType.rawValue,
                    "channels": source.channelCount,
                    "connected": source.isConnected,
                    "synced_min_ago": source.lastSync.map { Int(-$0.timeIntervalSinceNow / 60) } ?? -1,
                    "channel_profile": source.channelProfile != nil,
                ]
            },
            "channels": store.channels.count,
            "guide_channels": store.epg.count,
            "guide_hours_ahead": store.epgLoadedThrough.map { Int($0.timeIntervalSinceNow / 3600) } ?? -1,
            "guide_issues": store.epgIssues.map(\.reason),
            "channels_error": store.channelsError ?? "none",
        ]
    }

    /// iOS and Mac content: libraries and rows by server kind, never by name.
    static func browse(_ store: BrowseStore) -> [String: Any] {
        func kind(_ providerID: String) -> String { String(providerID.prefix { $0 != ":" }) }
        return [
            "libraries": store.libraries.map { "\(kind($0.providerID)) \($0.kind)" },
            "photo_libraries": store.photoLibraries.count,
            "shelves": store.shelves.count,
            "continue_watching": store.continueWatching.count,
            "has_servers": store.hasServers,
            "refreshed": store.hasRefreshed,
            "content_error": store.contentError ?? "none",
            "failing_servers": store.failures.keys.map(kind),
        ]
    }

    /// Which of the server's connections is in use, described without the address.
    static func connectionKind(_ url: String, server: PlexDevice?) -> String {
        let scheme = URL(string: url)?.scheme ?? "?"
        let host = URL(string: url)?.host ?? ""
        let hostKind = host.hasSuffix(".plex.direct") ? "plex.direct"
            : host.allSatisfy({ $0.isNumber || $0 == "." }) ? "ipv4" : host.contains(":") ? "ipv6" : "hostname"
        guard let server else { return "\(scheme) \(hostKind), server details not loaded" }
        guard let match = server.connections?.first(where: { url.hasPrefix($0.uri) }) else {
            return "\(scheme) \(hostKind), not in the server's connection list"
        }
        return "\(scheme) \(hostKind) \(match.relay ? "relay" : match.local ? "local" : "remote")"
    }

    nonisolated private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "?" }
        return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    // MARK: - Settings and log

    /// The app's own settings: numbers, flags and short plain strings. Anything that could be a
    /// credential, address or name is left out.
    static func settingsSnapshot() -> [String: Any] {
        let skippedPrefixes = ["NS", "Apple", "AK", "com.apple", "PK", "WebKit", "INNext"]
        let secretWords = ["token", "pin", "password", "secret", "url", "server", "address", "user", "email", "name"]
        var result: [String: Any] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() {
            guard !skippedPrefixes.contains(where: key.hasPrefix) else { continue }
            let lower = key.lowercased()
            guard !secretWords.contains(where: lower.contains) else { continue }
            switch value {
            case let number as NSNumber:
                result[key] = number
            case let string as String where string.count <= 40
                && !string.contains("/") && !string.contains("@") && !string.contains(":"):
                result[key] = string
            default:
                continue
            }
            if result.count >= 400 { break }
        }
        return result
    }

    /// This process's log since launch, newest last, in capped groups so one chatty source
    /// cannot push out the rest: Rivulet's own lines (the launch kept too), its network lines,
    /// AetherEngine, the engine's per-segment lines, and errors from everything else.
    /// `print` never reaches OSLog; see `DiagLog`.
    nonisolated static func recentLogLines() -> [String: Any] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries()
        else { return ["unavailable": true] }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        var app = LogBucket(head: 150, tail: 1350)
        var http = LogBucket(head: 0, tail: 400)
        var engine = LogBucket(head: 50, tail: 600)
        // A pump racing a whole file writes thousands of these in a minute (#676).
        var segments = LogBucket(head: 0, tail: 150)
        var system = LogBucket(head: 0, tail: 200)
        for case let entry as OSLogEntryLog in entries where entry.level.rawValue >= OSLogEntryLog.Level.notice.rawValue {
            let subsystem = entry.subsystem
            let isError = entry.level.rawValue >= OSLogEntryLog.Level.error.rawValue
            let line = "\(formatter.string(from: entry.date)) \(isError ? "E " : "")[\(entry.category)] \(entry.composedMessage)"
            if subsystem.hasPrefix("com.rivulet") || subsystem.hasPrefix("com.bain") {
                entry.category == DiagLog.Category.http.rawValue ? http.add(line) : app.add(line)
            } else if subsystem.hasPrefix("de.superuser404") {
                isPerSegment(entry.composedMessage) ? segments.add(line) : engine.add(line)
            } else if isError {
                system.add("\(line) {\(subsystem)}")
            }
        }
        return ["app": app.lines, "http": http.lines, "engine": engine.lines,
                "engine_segments": segments.lines, "system_errors": system.lines]
    }

    /// Engine lines written once per segment or connection.
    nonisolated static func isPerSegment(_ message: String) -> Bool {
        ["] #65 ledger seg-", "[AVIOReader] pump conn start", "[AVIOReader] pump window high water",
         "[HLSLocalServer] GET /"].contains { message.contains($0) }
    }
}

/// Keeps the first `head` and last `tail` lines, notes how many fell between, and folds runs of
/// one repeated message into a count.
nonisolated struct LogBucket {
    let head: Int
    let tail: Int
    private var first: [String] = []
    private var last: [String] = []
    private var dropped = 0
    private var lastMessage = ""
    private var repeats = 0

    init(head: Int, tail: Int) {
        self.head = head
        self.tail = tail
    }

    mutating func add(_ line: String) {
        let line = String(line.prefix(400))
        // Everything after the timestamp, so a repeat at a new time still folds.
        let message = String(line.drop { $0 != " " })
        if message == lastMessage {
            repeats += 1
            return
        }
        flushRepeats()
        lastMessage = message
        append(line)
    }

    var lines: [String] {
        var copy = self
        copy.flushRepeats()
        return copy.first + (copy.dropped > 0 ? ["… \(copy.dropped) lines omitted …"] : []) + copy.last
    }

    private mutating func flushRepeats() {
        guard repeats > 0 else { return }
        append("  (repeated \(repeats)x)")
        repeats = 0
    }

    private mutating func append(_ line: String) {
        if first.count < head {
            first.append(line)
            return
        }
        last.append(line)
        if last.count > tail {
            // ponytail: O(n) removeFirst per overflow; fine at these sizes, ring buffer if it ever shows.
            last.removeFirst()
            dropped += 1
        }
    }
}
