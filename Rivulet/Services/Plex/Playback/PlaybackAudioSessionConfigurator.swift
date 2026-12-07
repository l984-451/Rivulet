// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlaybackAudioSessionConfigurator.swift
//  Rivulet
//
//  Shared audio-session setup for playback paths.
//

import Foundation
import AVFoundation
import Sentry

struct RouteAudioSnapshot: Sendable {
    let isAirPlay: Bool
    let maximumOutputChannels: Int
    let sampleRate: Double
    let supportsMultichannelContent: Bool
    let outputPortTypes: [String]
    let outputPortNames: [String]

    var isLikelyMultichannelAirPlay: Bool {
        isAirPlay && maximumOutputChannels > 2
    }
}

enum RouteAudioPolicyProfile: String, Sendable {
    case local
    case airPlayStereo
    case airPlayMultichannel
}

struct RouteAudioPolicy: Sendable, Equatable {
    let profile: RouteAudioPolicyProfile
    let useAudioPullMode: Bool
    let audioPullStartBufferDuration: TimeInterval
    let audioPullResumeBufferDuration: TimeInterval
    let targetOutputSampleRate: Int
    let preferAudioEngineForPCM: Bool
    let forceClientDecodeAllAudio: Bool
    let forceClientDecodeCodecs: Set<String>
    let enableSurroundReEncoding: Bool
    let useSignedInt16Audio: Bool
    let forceDownmixToStereo: Bool
    let audioBackpressureMaxWait: TimeInterval
}

enum PlaybackAudioSessionConfigurator {
    private static var lastActivationTimestamp: CFAbsoluteTime = 0
    private static var lastActivationModeRawValue: String = ""
    private static let minimumReactivationInterval: CFAbsoluteTime = 0.75

    /// Configure and activate a playback session optimized for long-form media.
    /// Uses long-form video routing on iOS and long-form audio on tvOS (video policy
    /// is unavailable on tvOS). Falls back to allowAirPlay when policy-based routing
    /// cannot be applied.
    static func activatePlaybackSession(mode: AVAudioSession.Mode, owner: String) {
        let session = AVAudioSession.sharedInstance()
        let now = CFAbsoluteTimeGetCurrent()

        // Skip setCategory/setActive when already configured: re-applying setCategory on a
        // running session renegotiates HDMI and breaks bitstream passthrough mid-stream.
        let alreadyConfigured = session.category == .playback
            && session.mode == mode
            && session.routeSharingPolicy == .longFormAudio
            && lastActivationModeRawValue == mode.rawValue
            && lastActivationTimestamp > 0
        if alreadyConfigured {
            Task { @MainActor in
                AudioRouteDiagnostics.shared.start(owner: owner)
                AudioRouteDiagnostics.shared.logCurrentRoute(owner: owner, reason: "activate_playback_session_reused")
            }
            return
        }

        // Multiple playback components may request activation back-to-back (NowPlaying + player).
        // Skip duplicate re-activation bursts to reduce route churn and log noise.
        if now - lastActivationTimestamp < minimumReactivationInterval &&
            lastActivationModeRawValue == mode.rawValue {
            Task { @MainActor in
                AudioRouteDiagnostics.shared.start(owner: owner)
                AudioRouteDiagnostics.shared.logCurrentRoute(owner: owner, reason: "activate_playback_session_reused")
            }
            return
        }

        var usingLongFormPolicy = false
        let preferredPolicy: AVAudioSession.RouteSharingPolicy = .longFormAudio
        let preferredPolicyName = "longFormAudio"

        // App Hang triage (RIVULET-41): setCategory/setActive call into the
        // media services daemon and can block the calling thread (often the
        // main thread, during HDMI/AirPlay route renegotiation). Bracket the
        // region so a watchdog kill here is attributable. Sentry's scope/
        // breadcrumb APIs are thread-safe, so this is safe from any isolation.
        appHangSectionEnter("audio_session_activate", owner: owner)
        defer { appHangSectionExit("audio_session_activate") }

        do {
            try session.setCategory(.playback, mode: mode, policy: preferredPolicy, options: [])
            usingLongFormPolicy = true
        } catch {
            do {
                try session.setCategory(.playback, mode: mode, options: [.allowAirPlay])
                playerDebugLog("🎵 \(owner): Audio category fallback set (.playback, mode: \(mode.rawValue), allowAirPlay)")
            } catch {
                playerDebugLog("🎵 \(owner): Could not set audio category: \(error.localizedDescription)")
            }
        }

        do {
            try session.setActive(true)
            lastActivationTimestamp = now
            lastActivationModeRawValue = mode.rawValue
            do {
                try session.setPreferredSampleRate(48_000)
            } catch {
                playerDebugLog("🎵 \(owner): Could not set preferred sample rate: \(error.localizedDescription)")
            }
            if #available(tvOS 15.0, iOS 15.0, *) {
                do {
                    try session.setSupportsMultichannelContent(true)
                } catch {
                    playerDebugLog("🎵 \(owner): Could not enable multichannel content support: \(error.localizedDescription)")
                }
            }
            let routeType = session.currentRoute.outputs.first?.portType.rawValue ?? "unknown"
            playerDebugLog("🎵 \(owner): Audio session active (route: \(routeType), policy: \(usingLongFormPolicy ? preferredPolicyName : "default"))")
            Task { @MainActor in
                AudioRouteDiagnostics.shared.start(owner: owner)
                AudioRouteDiagnostics.shared.logCurrentRoute(owner: owner, reason: "activate_playback_session")
            }
        } catch {
            playerDebugLog("🎵 \(owner): Failed to activate audio session: \(error.localizedDescription)")
        }
    }

    static func isAirPlayRouteActive() -> Bool {
        let session = AVAudioSession.sharedInstance()
        return session.currentRoute.outputs.contains(where: { $0.portType == .airPlay })
    }

    static func recommendedAudioPolicy(for snapshot: RouteAudioSnapshot) -> RouteAudioPolicy {
        guard snapshot.isAirPlay else {
            // Local HDMI: give the audio renderer a 0.5 s startup cushion. With 0 here
            // the renderer plays the very first sample and immediately underruns if the
            // read loop briefly stalls (which it does for ~10 s on 4K DV/HDR over HTTP
            // while TCP and FFmpeg's HTTP buffer warm up). The cushion absorbs that
            // warmup without changing steady-state behavior.
            return RouteAudioPolicy(
                profile: .local,
                useAudioPullMode: true,
                audioPullStartBufferDuration: 0.5,
                audioPullResumeBufferDuration: 0.2,
                targetOutputSampleRate: 0,
                preferAudioEngineForPCM: false,
                forceClientDecodeAllAudio: false,
                forceClientDecodeCodecs: [],
                enableSurroundReEncoding: false,
                useSignedInt16Audio: false,
                forceDownmixToStereo: false,
                audioBackpressureMaxWait: 0.75
            )
        }

        // Resample to the AirPlay route's sample rate (typically 44100Hz).
        // Without this, 48kHz decoded audio on a 44.1kHz route causes crackling.
        let airPlayRate = Int(snapshot.sampleRate)

        if snapshot.isLikelyMultichannelAirPlay {
            return RouteAudioPolicy(
                profile: .airPlayMultichannel,
                useAudioPullMode: true,
                audioPullStartBufferDuration: 1.0,
                audioPullResumeBufferDuration: 0.3,
                targetOutputSampleRate: airPlayRate,
                preferAudioEngineForPCM: false,
                forceClientDecodeAllAudio: true,
                forceClientDecodeCodecs: [],
                enableSurroundReEncoding: true,
                useSignedInt16Audio: true,
                forceDownmixToStereo: false,
                audioBackpressureMaxWait: 1.0
            )
        }

        return RouteAudioPolicy(
            profile: .airPlayStereo,
            useAudioPullMode: true,
            audioPullStartBufferDuration: 1.0,
            audioPullResumeBufferDuration: 0.3,
            targetOutputSampleRate: airPlayRate,
            preferAudioEngineForPCM: false,
            forceClientDecodeAllAudio: true,
            forceClientDecodeCodecs: [],
            enableSurroundReEncoding: false,
            useSignedInt16Audio: true,
            forceDownmixToStereo: true,
            audioBackpressureMaxWait: 2.0
        )
    }

    /// Conservative stereo PCM fallback used after repeated AirPlay instability events.
    /// This intentionally trades surround preservation for the same decode/buffer shape
    /// that is already used on stereo AirPlay/HomePod routes.
    static func stabilityFallbackAudioPolicy(for snapshot: RouteAudioSnapshot) -> RouteAudioPolicy {
        guard snapshot.isAirPlay else {
            return recommendedAudioPolicy(for: snapshot)
        }

        return RouteAudioPolicy(
            profile: .airPlayStereo,
            useAudioPullMode: true,
            audioPullStartBufferDuration: 1.0,
            audioPullResumeBufferDuration: 0.3,
            targetOutputSampleRate: Int(snapshot.sampleRate),
            preferAudioEngineForPCM: false,
            forceClientDecodeAllAudio: true,
            forceClientDecodeCodecs: [],
            enableSurroundReEncoding: false,
            useSignedInt16Audio: true,
            forceDownmixToStereo: true,
            audioBackpressureMaxWait: 2.0
        )
    }

    static func policyDecisionReason(for snapshot: RouteAudioSnapshot) -> String {
        if !snapshot.isAirPlay { return "local_output" }

        if snapshot.supportsMultichannelContent && snapshot.maximumOutputChannels <= 2 {
            return "airplay_stereo_forced_by_max_output_channels"
        }
        if snapshot.supportsMultichannelContent {
            return "airplay_supports_multichannel_content"
        }
        if snapshot.maximumOutputChannels > 2 {
            return "airplay_max_output_channels_\(snapshot.maximumOutputChannels)"
        }
        return "airplay_stereo_only"
    }
}

// MARK: - App Hang section bracketing (RIVULET-41)

private extension PlaybackAudioSessionConfigurator {

    /// Mark entry into a main-thread-blockable audio-session section on the
    /// Sentry scope + breadcrumb trail. Thread-safe; callable from any actor.
    static func appHangSectionEnter(_ name: String, owner: String) {
        SentryBridge.configureScope { $0.setTag(value: name, key: "main_thread_section") }
        let crumb = Breadcrumb(level: .info, category: "main_thread_section")
        crumb.message = "enter:\(name)"
        crumb.data = ["owner": owner]
        SentryBridge.addBreadcrumb(crumb)
    }

    static func appHangSectionExit(_ name: String) {
        SentryBridge.configureScope { $0.setTag(value: "none", key: "main_thread_section") }
        let crumb = Breadcrumb(level: .info, category: "main_thread_section")
        crumb.message = "exit:\(name)"
        SentryBridge.addBreadcrumb(crumb)
    }
}
