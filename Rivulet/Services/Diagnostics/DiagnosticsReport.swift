// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Settings > About > Send Diagnostics: the tvOS sections of the report. The shared sections,
// the log and the upload are `DiagnosticsSnapshot`'s.

import AVFoundation
import AVKit
import Foundation
import os
import UIKit

@MainActor
enum DiagnosticsReport {
    static var isSending: Bool { DiagnosticsSnapshot.isSending }

    static func send(window: UIWindow?, onStart: () -> Void) async -> DiagnosticsSnapshot.Outcome {
        await DiagnosticsSnapshot.send(
            sections: { collect(window: window) }, state: { currentState(window: window) }, onStart: onStart)
    }

    /// What the app was doing at send time: the frontmost screen's type and the player's state.
    private static func currentState(window: UIWindow?) -> [String: Any] {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return [
            "frontmost_screen": top.map { String(describing: type(of: $0)) } ?? "none",
            "player_open": top.map { String(describing: type(of: $0)).contains("Player") } ?? false,
            "os_available_memory_mb": Int(os_proc_available_memory() / 1_048_576),
        ]
    }

    // MARK: - Sections

    /// Every section, keyed by name. Values are JSON-safe (strings, numbers, bools, arrays, dictionaries).
    static func collect(window: UIWindow?) -> [String: Any] {
        [
            "rivulet_app": DiagnosticsSnapshot.app(platform: "tvOS"),
            "rivulet_device": device(window: window),
            "plex": DiagnosticsSnapshot.plex(),
            "plex_profile": DiagnosticsSnapshot.profile(),
            "streaming": DiagnosticsSnapshot.streaming(),
            "captions": captions(),
            "home": home(),
            "other_servers": otherServers(),
            "library_browse": libraryBrowse(),
            "live_tv": DiagnosticsSnapshot.liveTV(),
            "top_shelf": topShelf(),
        ]
    }

    private static func device(window: UIWindow?) -> [String: Any] {
        let screen = window?.screen ?? UIScreen.main
        let audio = AVAudioSession.sharedInstance()
        return DiagnosticsSnapshot.device(os: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
            .merging([
                "app_available_memory_mb": Int(os_proc_available_memory() / 1_048_576),
                "screen": "\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) @\(screen.maximumFramesPerSecond)Hz",
                "hdr_eligible": AVPlayer.eligibleForHDRPlayback,
                "hdr_modes": AVPlayer.availableHDRModes.rawValue,
                "match_content": window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false,
                "audio_outputs": AudioRouteCache.current.outputs.map(\.rawValue),
                "audio_max_channels": audio.maximumOutputNumberOfChannels,
                "audio_channels": audio.outputNumberOfChannels,
                "audio_sample_rate": audio.sampleRate,
                "audio_latency_ms": Int(AudioRouteCache.current.outputLatency * 1000),
            ]) { _, new in new }
    }

    /// Adds the skip lengths and the system's show-on-skip-back setting to the shared captions.
    private static func captions() -> [String: Any] {
        DiagnosticsSnapshot.captions().merging([
            "skip_forward_seconds": Int(InputConfig.tapSeekSeconds),
            "skip_back_seconds": Int(InputConfig.tapSeekBackSeconds),
            "system_show_on_skip_back": UniversalPlayerViewModel.systemShowsSubtitlesOnSkipBack(),
        ]) { _, new in new }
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

    private static func topShelf() -> [String: Any] {
        var result = TopShelfCache.shared.diagnostics()
        let auth = PlexAuthManager.shared
        let profiles = PlexUserProfileManager.shared
        // TopShelfFeed's PIN rule, evaluated now.
        result["pin_gate_blocks"] = auth.relocksOnLaunch
            && !(profiles.selectedUser.map(profiles.hasRememberedPin(for:)) ?? false)
        return result
    }
}
