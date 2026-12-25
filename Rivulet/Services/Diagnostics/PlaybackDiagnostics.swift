// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Records each playback startup's chain (route, Aether failure, HLS fallback, preflight)
// and attaches it to the error that surfaces, so one Sentry event carries the cause (RIVULET-19).
// No-op when Sentry is not running.

import Foundation
import Sentry

/// Accumulates the full causal chain of a single playback startup attempt and
/// attaches it to any error captured for that attempt.
///
/// One instance per player session. Not thread-safe by design: it is only ever
/// touched from the player's main-actor-isolated view model.
@MainActor
final class PlaybackDiagnostics {

    /// Stable Sentry context block name. Lands as a dedicated section on the event.
    private static let contextKey = "playback"

    /// The media fingerprint: what we were trying to play, and with what streams.
    /// Set once at startup so every subsequent capture carries it.
    private var media: [String: Any] = [:]

    /// The startup story so far, in order. Each entry is one step.
    private var timeline: [String] = []

    /// The primary route's failure, if it already died.
    private var rootCause: [String: Any]?

    /// What the HLS preflight actually observed, attempt by attempt.
    private var preflightObservations: [String] = []

    /// The engine's own recent lines when the primary route failed (RIVULET-70):
    /// the failure's cause is a line the error itself does not carry.
    private var engineLogTail: [String] = []

    /// The server is reachable only through Plex's relay, which 500s raw part fetches,
    /// so these sessions go to a capped HLS transcode (#211).
    private var isRelay = false
    /// Streaming quality in effect (`original`, `auto`, or a step's kbps) and home/away. Tags, never URLs.
    private var streamQuality: String?
    private var streamLocation: String?

    // MARK: - Persistent history

    /// This session's row in `PlaybackHistory`, which outlives the launch.
    private var historyID: String?
    private var sessionStart = Date()
    private var hasStarted = false

    private func record(_ change: @escaping @Sendable (inout PlaybackSessionRecord) -> Void) {
        guard let historyID else { return }
        PlaybackHistory.shared.update(historyID, change)
    }

    /// First frame of playback: start latency is measured from `setMedia`.
    func noteStarted() {
        guard !hasStarted else { return }
        hasStarted = true
        let ms = Int(Date().timeIntervalSince(sessionStart) * 1000)
        record { $0.startLatencyMs = ms }
    }

    func noteStall(seconds: TimeInterval) {
        record { $0.stallCount += 1; $0.stallSeconds += seconds }
    }

    func noteSeek() { record { $0.seekCount += 1 } }

    /// The session left its planned route for the server's transcode.
    func noteFellBackToHLS() { record { if $0.route != "hls" { $0.fellBackTo = "hls" } } }

    func noteError(_ text: String) {
        let line = SensitiveDataRedactor.redact(String(text.prefix(160)))
        record { if $0.errors.count < 6 { $0.errors.append(line) } }
    }

    /// Closes the row once; later calls (stop after ended) keep the first outcome.
    func noteEnd(_ end: PlaybackSessionRecord.End, position: TimeInterval) {
        let at = Int(position)
        record {
            guard $0.end == .running else { return }
            $0.end = end
            $0.endedAt = Date()
            $0.lastPositionSec = at
        }
    }

    private func beginHistory(_ metadata: PlexMetadata, route: String) {
        if historyID != nil { noteEnd(.nextItem, position: 0) }
        let media = metadata.Media?.first
        let streams = media?.Part?.first?.Stream ?? []
        let video = streams.first { $0.isVideo }
        let audio = streams.first { $0.isAudio }
        var record = PlaybackSessionRecord()
        record.route = route.lowercased()
        record.delivery = record.route == "hls" ? "transcode" : "direct_play"
        record.mediaType = metadata.type ?? "unknown"
        record.container = media?.container ?? "unknown"
        record.videoCodec = video?.codec ?? "unknown"
        record.resolution = media?.videoResolution ?? "unknown"
        record.hdr = metadata.hasDolbyVision ? "dolby_vision p\(video?.DOVIProfile ?? -1)"
            : (video?.isHDR ?? false) ? "hdr" : "sdr"
        record.bitrateClass = PlaybackSessionRecord.bitrateClass(kbps: video?.bitrate)
        record.audio = "\(audio?.codec ?? "?") \(audio?.channels ?? 0)ch"
        historyID = record.id
        sessionStart = Date()
        hasStarted = false
        PlaybackHistory.shared.begin(record)
    }

    // MARK: - Media fingerprint

    /// Records what is playing and how it is encoded. Called once per session,
    /// before the first load attempt.
    func setMedia(_ metadata: PlexMetadata, route: String, startOffset: TimeInterval?, isRelay: Bool = false,
                  quality: String? = nil, location: String? = nil) {
        self.isRelay = isRelay
        streamQuality = quality
        streamLocation = location

        let part = metadata.Media?.first?.Part?.first
        let streams = part?.Stream ?? []
        let video = streams.first { $0.isVideo }
        let audio = streams.first { $0.isAudio }

        media = [
            "route": route,
            "is_relay": isRelay,
            "stream_quality": quality ?? "unknown",
            "stream_location": location ?? "unknown",
            "title": metadata.title ?? "unknown",
            "type": metadata.type ?? "unknown",
            "rating_key": metadata.ratingKey ?? "unknown",
            "container": metadata.Media?.first?.container ?? "unknown",
            "video_codec": video?.codec ?? "unknown",
            "video_codec_id": video?.codecID ?? "unknown",
            "video_profile": video?.profile ?? "unknown",
            // Resolution, HDR and bitrate correlate most with stalls; coarse copies
            // also go on the global scope through AppHangContext.setContent.
            "video_resolution": metadata.Media?.first?.videoResolution ?? "unknown",
            "video_width": video?.width ?? -1,
            "video_height": video?.height ?? -1,
            "video_bitrate_kbps": video?.bitrate ?? -1,
            "video_framerate": video?.frameRate ?? -1,
            "video_color_trc": video?.colorTrc ?? "none",
            "is_hdr": video?.isHDR ?? false,
            "hdr_format": metadata.hdrFormatDisplay ?? "SDR",
            "audio_codec": audio?.codec ?? "unknown",
            "audio_channels": audio?.channels ?? -1,
            "has_dolby_vision": metadata.hasDolbyVision,
            "dv_profile": video?.DOVIProfile ?? -1,
            "dv_bl_compat_id": video?.DOVIBLCompatID ?? -1,
            "subtitle_stream_count": streams.filter { $0.isSubtitle }.count,
            // A resumed start is harder on a Plex transcode than one at zero.
            "start_offset": startOffset ?? 0,
            "is_resume": (startOffset ?? 0) > 1
        ]
        let fingerprint = ["type", "rating_key", "container", "video_codec", "video_profile", "video_resolution",
                           "video_bitrate_kbps", "video_framerate", "hdr_format", "dv_profile", "audio_codec",
                           "audio_channels", "subtitle_stream_count", "stream_quality", "stream_location", "is_relay"]
            .map { "\($0)=\(media[$0].map { "\($0)" } ?? "?")" }.joined(separator: " ")
        beginHistory(metadata, route: route)
        DiagLog.notice(.playback, "Session \(route) offset=\(Int(startOffset ?? 0)) \(fingerprint)")
        step("session_start", detail: route)
    }

    // MARK: - Timeline

    /// Append one step to the startup story. Also drops a breadcrumb so the
    /// sequence survives even on an event this instance never sees (an App Hang,
    /// or an OS-level crash mid-startup).
    func step(_ name: String, detail: String? = nil) {
        let entry = detail.map { "\(name): \($0)" } ?? name
        timeline.append(entry)

        let crumb = Breadcrumb(level: .info, category: "playback.startup")
        crumb.message = entry
        SentryBridge.addBreadcrumb(crumb)
    }

    // MARK: - Root cause

    /// Records the primary route's failure before the fallback, and sends it as its own event
    /// even if the fallback succeeds. `engineKind` is the engine's raw `PlaybackErrorKind`, kept
    /// apart from the six-bucket `kind`. For `sourceRefused` / `sourceRateLimited`,
    /// `engineUnderlying.code` is the origin's HTTP status.
    func recordPrimaryFailure(_ error: Error,
                              kind: DirectPlayFailureKind,
                              route: String,
                              engineKind: String? = nil,
                              engineUnderlying: (domain: String?, code: Int?)? = nil,
                              engineLogTail: [String] = []) {
        let nsError = error as NSError
        self.engineLogTail = engineLogTail
        rootCause = [
            "route": route,
            "kind": kind.rawValue,
            "engine_kind": engineKind ?? "none",
            "message": error.localizedDescription,
            "domain": nsError.domain,
            "code": nsError.code,
            "underlying": (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)
                .map { "\($0.domain) code=\($0.code): \($0.localizedDescription)" } ?? "none"
        ]
        noteError("\(route)/\(kind.rawValue): \(error.localizedDescription)")
        step("primary_failed", detail: "\(route)/\(kind.rawValue): \(error.localizedDescription)")

        // The user's server or network said no: a log, not an error.
        if Self.isServerCondition(error: error, engineKind: engineKind)
            || Self.isServerCondition(underlying: engineUnderlying) {
            SentryBridge.log(.warn, "Primary route refused by origin", attributes: [
                "component": "playback",
                "playback_event": "primary_route_failed",
                "failed_route": route,
                "failure_kind": kind.rawValue,
                "engine_failure_kind": engineKind ?? "none",
                "engine_underlying_code": engineUnderlying?.code.map(String.init) ?? "none",
                "is_relay": isRelay,
            ])
            return
        }

        SentryBridge.capture(error: error) { scope in
            scope.setLevel(.warning)
            scope.setTag(value: "playback", key: "component")
            scope.setTag(value: "primary_route_failed", key: "playback_event")
            scope.setTag(value: route, key: "failed_route")
            scope.setTag(value: kind.rawValue, key: "failure_kind")
            if let engineKind {
                scope.setTag(value: engineKind, key: "engine_failure_kind")
            }
            if let engineUnderlying {
                if let domain = engineUnderlying.domain {
                    scope.setTag(value: domain, key: "engine_underlying_domain")
                }
                if let code = engineUnderlying.code {
                    scope.setTag(value: String(code), key: "engine_underlying_code")
                }
            }
            self.apply(to: scope)
        }
    }

    // MARK: - Failure body probe (RIVULET-19)

    /// Logs what the stream URL returned when the aether route failed to open it
    /// (RIVULET-19, AVERROR_INVALIDDATA). A log because the primary-failure event is already sent;
    /// count by `probe_body_class`. Values come from `StreamBodyClassifier`: no URL, no body text.
    func recordFailureBodyProbe(
        summary: String,
        classification: String,
        status: Int,
        error: Error,
        kind: DirectPlayFailureKind
    ) {
        step("aether_failure_body_probe", detail: summary)

        SentryBridge.log(.warn, "Aether failure body probe", attributes: [
            "component": "playback",
            "playback_event": "aether_failure_body_probe",
            "failed_route": "aether",
            "failure_kind": kind.rawValue,
            "probe_body_class": classification,
            "probe_http_status": status,
            "probe_summary": summary,
            "is_relay": isRelay,
            "error": String(describing: error),
            "rating_key": media["rating_key"] as? String ?? "unknown",
        ])
    }

    // MARK: - HLS preflight

    /// Records one poll of the Plex transcode manifest: a 404 (never started) and an
    /// empty 200 (starving) are different bugs.
    func recordPreflightAttempt(_ attempt: Int, outcome: String) {
        preflightObservations.append("#\(attempt) \(outcome)")
        DiagLog.notice(.playback, "HLS preflight #\(attempt): \(outcome.prefix(160))")
    }

    // MARK: - Capture

    /// Capture a playback error with the entire causal chain attached.
    func capture(_ error: Error, event: String, extraTags: [String: String] = [:]) {
        noteError("\(event): \(error.localizedDescription)")
        // The server said no (Plex Pass, file gone, no stream to offer): a log, not an error.
        if Self.isServerRefusal(error) {
            step(event, detail: "server refused")
            SentryBridge.log(.warn, "Playback refused by the server", attributes: [
                "component": "playback",
                "playback_event": event,
                "is_relay": isRelay,
            ])
            return
        }
        if Self.isServerCondition(error: error, engineKind: (error as? PlayerError)?.engineKind) {
            step(event, detail: "server condition")
            SentryBridge.log(.warn, "Playback failed on a server condition", attributes: [
                "component": "playback",
                "playback_event": event,
                "engine_failure_kind": (error as? PlayerError)?.engineKind ?? "none",
                "is_relay": isRelay,
            ])
            return
        }
        SentryBridge.capture(error: error) { scope in
            scope.setTag(value: "playback", key: "component")
            scope.setTag(value: event, key: "playback_event")
            // The root cause goes on a tag too, so Sentry can filter by it.
            if let kind = self.rootCause?["kind"] as? String {
                scope.setTag(value: kind, key: "root_cause_kind")
            }
            for (key, value) in extraTags {
                scope.setTag(value: value, key: key)
            }
            self.apply(to: scope)
        }
    }

    nonisolated static func isServerRefusal(_ error: Error) -> Bool {
        if case PlayerError.serverRefused = error { return true }
        return ServerRefusal(error: error) != nil
    }

    /// The user's server or network refused or dropped us: not an app bug.
    nonisolated static func isServerCondition(error: Error, engineKind: String?) -> Bool {
        switch engineKind {
        case EngineFailureKind.sourceRefused, EngineFailureKind.sourceRateLimited,
             EngineFailureKind.sourceCertificateRejected:
            return true
        default: break
        }
        if let provider = error as? MediaProviderError {
            switch provider {
            case .notFound, .unreachable: return true
            default: return false
            }
        }
        if let player = error as? PlayerError, player == .serverUnreachable || player == .serverCouldNotPrepare { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
            && [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
                NSURLErrorNotConnectedToInternet].contains(ns.code)
    }

    /// The engine reports a dead server as its own open failure and keeps the network error underneath.
    nonisolated static func isServerCondition(underlying: (domain: String?, code: Int?)?) -> Bool {
        guard let domain = underlying?.domain, let code = underlying?.code else { return false }
        return isServerCondition(error: NSError(domain: domain, code: code), engineKind: nil)
    }

    /// Attach the accumulated chain to a scope.
    private func apply(to scope: Scope) {
        // A tag so relay failures are filterable (`is_relay:true`).
        scope.setTag(value: isRelay ? "true" : "false", key: "is_relay")
        if let streamQuality { scope.setTag(value: streamQuality, key: "stream_quality") }
        if let streamLocation { scope.setTag(value: streamLocation, key: "stream_location") }

        var context = media
        context["timeline"] = timeline
        if let rootCause {
            context["root_cause"] = rootCause
        }
        if !preflightObservations.isEmpty {
            context["hls_preflight"] = preflightObservations
        }
        if !engineLogTail.isEmpty {
            context["engine_log_tail"] = engineLogTail
        }
        scope.setContext(value: context, key: Self.contextKey)
    }
}
