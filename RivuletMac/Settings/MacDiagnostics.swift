// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AppKit
import SwiftUI

/// Settings > General > About > Send Diagnostics: the Mac sections of the report (`DiagnosticsSnapshot`).
@MainActor
enum MacDiagnostics {
    static func send(browse: BrowseStore, playback: MacPlaybackController) async -> DiagnosticsSnapshot.Outcome {
        await DiagnosticsSnapshot.send(sections: { sections(browse: browse) }, state: { currentState(playback) })
    }

    private static func sections(browse: BrowseStore) -> [String: Any] {
        let defaults = UserDefaults.standard
        return [
            "rivulet_app": DiagnosticsSnapshot.app(platform: "macOS"),
            "rivulet_device": device(),
            "plex": DiagnosticsSnapshot.plex(),
            "plex_profile": DiagnosticsSnapshot.profile(),
            "streaming": DiagnosticsSnapshot.streaming(),
            "captions": DiagnosticsSnapshot.captions().merging([
                "skip_forward_seconds": defaults.object(forKey: SkipLengthKeys.forward) as? Int ?? 10,
                "skip_back_seconds": defaults.object(forKey: SkipLengthKeys.back) as? Int ?? 10,
            ]) { _, new in new },
            "browse": DiagnosticsSnapshot.browse(browse),
            "live_tv": DiagnosticsSnapshot.liveTV(),
        ]
    }

    private static func device() -> [String: Any] {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var result = DiagnosticsSnapshot.device(
            os: "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
        if let screen = NSScreen.main {
            let scale = screen.backingScaleFactor
            result["screen"] = "\(Int(screen.frame.width * scale))x\(Int(screen.frame.height * scale)) @\(screen.maximumFramesPerSecond)Hz"
            result["screen_edr_headroom"] = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        }
        result["screens"] = NSScreen.screens.count
        return result
    }

    private static func currentState(_ playback: MacPlaybackController) -> [String: Any] {
        [
            "player_open": playback.session != nil,
            "player_state": playback.session.map { playerState($0.player.state) } ?? "none",
            "pip_active": playback.isPictureInPictureActive,
            "full_screen": NSApp.windows.contains { $0.styleMask.contains(.fullScreen) },
        ]
    }

    private static func playerState(_ state: AetherPlayer.State) -> String {
        switch state {
        case .idle: "idle"
        case .loading: "loading"
        case .playing: "playing"
        case .paused: "paused"
        case .ended: "ended"
        case .failed: "failed"
        }
    }
}

/// The About row: sends the report and shows the code to quote.
struct MacSendDiagnosticsRow: View {
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var playback: MacPlaybackController
    @State private var isSending = false
    @State private var result: DiagnosticsSnapshot.Outcome?

    var body: some View {
        LabeledContent("Diagnostics") {
            HStack {
                if isSending { ProgressView().controlSize(.small) }
                Button("Send") {
                    isSending = true
                    Task {
                        result = await MacDiagnostics.send(browse: browse, playback: playback)
                        isSending = false
                    }
                }
                .disabled(isSending)
            }
        }
        .alert(alertTitle, isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            if case .server(let code) = result {
                Button("Copy Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private var alertTitle: String {
        if case .server = result { return String(localized: "Diagnostics Sent") }
        return String(localized: "Couldn't Send Diagnostics")
    }

    private var alertMessage: String {
        if case .server(let code) = result {
            return String(localized: "Your code is \(code). Include it in your GitHub issue or message so the report can be found.")
        }
        return String(localized: "The report is saved and will be sent with your next attempt.")
    }
}
