// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AVFAudio
import os
import SwiftUI
import UIKit

/// Account > About > Send Diagnostics: the iOS sections of the report (`DiagnosticsSnapshot`).
@MainActor
enum IOSDiagnostics {
    static func send(browse: BrowseStore) async -> DiagnosticsSnapshot.Outcome {
        await DiagnosticsSnapshot.send(sections: { sections(browse: browse) }, state: currentState)
    }

    private static func sections(browse: BrowseStore) -> [String: Any] {
        let platform = ProcessInfo.processInfo.isiOSAppOnMac ? "iOS app on Mac"
            : UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        let defaults = UserDefaults.standard
        return [
            "rivulet_app": DiagnosticsSnapshot.app(platform: platform),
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
        // The cached route: reading AVAudioSession here blocks the main thread.
        let route = AudioRouteCache.current
        var result = DiagnosticsSnapshot.device(os: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
            .merging([
                "app_available_memory_mb": Int(os_proc_available_memory() / 1_048_576),
                "audio_outputs": route.outputs.map(\.rawValue),
                "audio_latency_ms": Int(route.outputLatency * 1000),
            ]) { _, new in new }
        if let screen = UIApplication.shared.appScenes.first?.screen {
            result["screen"] = "\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) @\(screen.maximumFramesPerSecond)Hz"
        }
        return result
    }

    private static func currentState() -> [String: Any] {
        let playback = IOSPlaybackController.shared
        return [
            "player_open": playback.session != nil,
            "player_state": playback.session.map { playerState($0.player.state) } ?? "none",
            "pip_active": playback.isPictureInPictureActive,
            "external_screen": playback.isOnExternalScreen,
            "app_state": UIApplication.shared.applicationState == .active ? "active" : "inactive",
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
struct IOSSendDiagnosticsRow: View {
    @EnvironmentObject private var plex: PlexSession
    @State private var isSending = false
    @State private var result: DiagnosticsSnapshot.Outcome?

    var body: some View {
        Button {
            guard !isSending else { return }
            isSending = true
            Task {
                result = await IOSDiagnostics.send(browse: plex.browse)
                isSending = false
            }
        } label: {
            HStack {
                Text("Send Diagnostics")
                Spacer()
                if isSending { ProgressView() }
            }
        }
        .disabled(isSending)
        .alert(alertTitle, isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("OK", role: .cancel) {}
            if case .server(let code) = result {
                Button("Copy Code") { UIPasteboard.general.string = code }
            }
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
