// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Settings > About > Send Diagnostics: a snapshot of app state, settings, the persisted log
// (this launch and the last) and recent playback sessions, uploaded to our server, which returns
// the short code the user quotes. A failed send is kept and tried again with the next one.
// Counts, kinds and flags only: no titles, server names or addresses.

import AVFoundation
import AVKit
import Foundation
import OSLog
import UIKit

@MainActor
enum DiagnosticsReport {
    private(set) static var isSending = false

    enum Outcome {
        case server(code: String)
        case failed
    }

    /// Uploads the report to our server for its code. If that fails the report is kept on disk
    /// for the next send.
    static func send(window: UIWindow?, onStart: () -> Void) async -> Outcome {
        isSending = true
        defer { isSending = false }
        onStart()
        _ = NetworkPathMonitor.shared  // starts the monitor if nothing has yet, so the path is known below
        // Let the row's spinner draw before the snapshot's main-thread work.
        try? await Task.sleep(for: .milliseconds(50))

        var full = collect(window: window)
        full["settings"] = settingsSnapshot()
        full["current_state"] = currentState(window: window)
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

    /// What the app was doing at send time: the frontmost screen's type and the player's state.
    private static func currentState(window: UIWindow?) -> [String: Any] {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        var state = DiagnosticsHistory.processState()
        state["frontmost_screen"] = top.map { String(describing: type(of: $0)) } ?? "none"
        state["player_open"] = top.map { String(describing: type(of: $0)).contains("Player") } ?? false
        state["os_available_memory_mb"] = Int(os_proc_available_memory() / 1_048_576)
        return state
    }

    // MARK: - Sections

    /// Every section, keyed by name. Values are JSON-safe (strings, numbers, bools, arrays, dictionaries).
    static func collect(window: UIWindow?) -> [String: Any] {
        [
            "rivulet_app": app(),
            "rivulet_device": device(window: window),
            "plex": plex(),
            "plex_profile": profile(),
            "streaming": streaming(),
            "captions": captions(),
            "home": home(),
            "other_servers": otherServers(),
            "library_browse": libraryBrowse(),
            "live_tv": liveTV(),
            "top_shelf": topShelf(),
        ]
    }

    private static func app() -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "platform": "tvOS",
            "version": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "locale": Locale.current.identifier,
            "languages": Array(Locale.preferredLanguages.prefix(4)),
            "time_zone": TimeZone.current.identifier,
            // Unset means the shell's default: complete when any source exists.
            "setup_complete": UserDefaults.standard.object(forKey: "setupComplete") as? Bool ?? "unset",
        ]
    }

    private static func device(window: UIWindow?) -> [String: Any] {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let process = ProcessInfo.processInfo
        let screen = window?.screen ?? UIScreen.main
        let audio = AVAudioSession.sharedInstance()
        let freeDisk = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? -1
        return [
            "model": model,
            "os": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "memory_mb": Int(process.physicalMemory / 1_048_576),
            "app_available_memory_mb": Int(os_proc_available_memory() / 1_048_576),
            "free_disk_mb": freeDisk / 1_048_576,
            "thermal_state": process.thermalState.rawValue,
            "system_uptime_min": Int(process.systemUptime / 60),
            "network": NetworkPathMonitor.shared.interfaceKind,
            "screen": "\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) @\(screen.maximumFramesPerSecond)Hz",
            "hdr_eligible": AVPlayer.eligibleForHDRPlayback,
            "hdr_modes": AVPlayer.availableHDRModes.rawValue,
            "match_content": window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false,
            "audio_outputs": AudioRouteCache.current.outputs.map(\.rawValue),
            "audio_max_channels": audio.maximumOutputNumberOfChannels,
            "audio_channels": audio.outputNumberOfChannels,
            "audio_sample_rate": audio.sampleRate,
            "audio_latency_ms": Int(AudioRouteCache.current.outputLatency * 1000),
        ]
    }

    private static func plex() -> [String: Any] {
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

    /// The quality settings in effect, defaults included (the settings dump only holds changed keys),
    /// and which one the selected Plex server gets.
    private static func streaming() -> [String: Any] {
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

    /// What decides when subtitles show: the saved choice, the skip lengths, and the system's
    /// own caption settings, which the settings snapshot cannot see.
    private static func captions() -> [String: Any] {
        [
            "subtitle_choice": TrackIntentStore.subtitleIntent.map { String(describing: $0) } ?? "none saved",
            "skip_forward_seconds": Int(InputConfig.tapSeekSeconds),
            "skip_back_seconds": Int(InputConfig.tapSeekBackSeconds),
            "system_show_on_skip_back": UniversalPlayerViewModel.systemShowsSubtitlesOnSkipBack(),
            "system_caption_display": SystemMediaAccessibility.captionDisplayName,
        ]
    }

    /// Which of the server's connections is in use, described without the address.
    private static func connectionKind(_ url: String, server: PlexDevice?) -> String {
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

    private static func profile() -> [String: Any] {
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

    private static func home() -> [String: Any] {
        let store = PlexDataStore.shared
        return [
            "hubs": store.hubs.count,
            "continue_watching": store.continueWatchingHub?.Metadata?.count ?? -1,
            // Visibility 1/2 (excluded from home) also drops the library from Continue Watching.
            "libraries": store.libraries.map { "\($0.type) visibility=\($0.hidden ?? 0)" },
            "rows": store.homeItems.count,
            "row_items": store.homeItems.map(\.items.count),
            "hubs_error": store.hubsError ?? "none",
            "libraries_error": store.librariesError ?? "none",
        ]
    }

    private static func otherServers() -> [String: Any] {
        let store = ServerDataStore.shared
        return [
            "sources": store.sources.map { String($0.providerID.prefix { $0 != ":" }) },
            "libraries": store.libraries.count,
            "home_rows": store.homeRows.count,
        ]
    }

    /// Each library's saved sort, view and Unwatched choice for this profile, by kind (no names).
    private static func libraryBrowse() -> [[String: Any]] {
        let settings = LibrarySettingsManager.shared
        let plex = PlexDataStore.shared.libraries.map { ($0.key, "plex", $0.type) }
        let others = ServerDataStore.shared.libraries.map {
            ($0.settingsKey, String($0.providerID.prefix { $0 != ":" }), String(describing: $0.kind))
        }
        return (plex + others).map { key, server, kind in
            [
                "server": server,
                "kind": kind,
                "sort": settings.librarySortOptions[key]?.rawValue ?? "default",
                "view": settings.savedViewMode(key)?.rawValue ?? "default",
                "unwatched_only": settings.unwatchedOnly(key),
            ]
        }
    }

    private static func liveTV() -> [String: Any] {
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

    private static func topShelf() -> [String: Any] {
        var result = TopShelfCache.shared.diagnostics()
        let auth = PlexAuthManager.shared
        let profiles = PlexUserProfileManager.shared
        // TopShelfFeed's PIN rule, evaluated now.
        result["pin_gate_blocks"] = auth.relocksOnLaunch
            && !(profiles.selectedUser.map(profiles.hasRememberedPin(for:)) ?? false)
        return result
    }

    // MARK: - Settings and log

    /// The app's own settings: numbers, flags and short plain strings. Anything that could be a
    /// credential, address or name is left out.
    private static func settingsSnapshot() -> [String: Any] {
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
