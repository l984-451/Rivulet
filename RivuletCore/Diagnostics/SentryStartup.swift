// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  SentryStartup.swift
//  RivuletCore
//
//  The one Sentry configuration for both apps: the tracesSampler and the
//  beforeSend credential scrubbing must hold on each. Callers own deferral and
//  DEBUG gating.
//

import Sentry

public enum SentryStartup {
    /// Which app sent the event (both report into one project). Passed in by the
    /// caller: no `#if os` here, and `UIDevice.systemName` splits iPads across
    /// "iOS" and "iPadOS". `macOS` is the iOS app running on a Mac (Designed for
    /// iPad), so Mac-only runtime failures can be told apart from iPad ones.
    public enum Platform: String {
        case tvOS
        case iOS
        case macOS
    }

    /// MUST be main-actor isolated: `SentrySDK.start` builds the SDK's
    /// dependency container, which reads `UIApplication.applicationState` and
    /// installs swizzling plus session / app-hang tracking. Called off the main
    /// actor it trips the Main Thread Checker on every launch.
    @MainActor
    /// `configure` sets options that only exist on the caller's platform.
    /// Starts at once on a stored ingest pass (so last launch's crash goes out), or after fetching one.
    public static func start(platform: Platform, configure: @escaping (Options) -> Void = { _ in }) {
        if let pass = IngestPass.cached() {
            start(platform: platform, pass: pass, configure: configure)
            if IngestPass.cached(margin: IngestPass.refreshMargin) == nil {
                // ponytail: the new pass serves the next launch; a process alive past the old one's expiry goes quiet.
                Task { _ = await IngestPass.fetch() }
            }
        } else {
            Task {
                guard let pass = await IngestPass.fetch() else { return }
                start(platform: platform, pass: pass, configure: configure)
            }
        }
    }

    @MainActor
    private static func start(platform: Platform, pass: String, configure: @escaping (Options) -> Void) {
        guard let dsn = IngestPass.dsn(Secrets.sentryDSN, pass: pass) else { return }
        SentrySDK.start { options in
            options.dsn = dsn
            options.debug = false
            // Initial scope, so startup events carry the tag. It tags without
            // splitting grouping: a shared-code crash stays one issue.
            options.initialScope = { scope in
                scope.setTag(value: platform.rawValue, key: "platform")
                return scope
            }
            // Measured transactions at 1.0, everything else at 0.05. Swizzling
            // emits a transaction per view appearance and request, and a full
            // quota makes Sentry drop spans server-side, biasing the named ones.
            options.tracesSampler = { context in
                ["live.join", "live.av"].contains(context.transactionContext.name)
                    ? NSNumber(value: 1.0)
                    : NSNumber(value: 0.05)
            }
            // Only consulted if the sampler ever returns nil.
            options.tracesSampleRate = 0.05
            options.attachStacktrace = true
            options.enableAutoSessionTracking = true
            // Off: it filed every 5xx from any host (IPTV proxies, picons, Plex
            // part fetches) as an error, ~1/4 of the error quota. Our own
            // request paths log what they need.
            options.enableCaptureFailedRequests = false
            options.enableSwizzling = true
            options.beforeSendSpan = { SentryEventRedaction.redact($0) }
            // Default is every host: no trace headers to Plex, IPTV or Jellyfin servers.
            options.tracePropagationTargets = []
            // Logs skip beforeSend, so they get their own scrub.
            options.enableLogs = true
            options.beforeSendLog = { SentryEventRedaction.redact($0) }
            // Every crumb, SDK-made ones (network, screens) included, also goes to the diagnostics log.
            options.beforeBreadcrumb = { crumb in
                DiagLog.mirror(crumb)
                return crumb
            }
            // App Hang tracking (ANR Tracker V2 on tvOS, no toggle in 9.x).
            // <unknown> in-app frames mean missing dSYMs for that build.
            options.enableAppHangTracking = true
            options.appHangTimeoutInterval = 2
            configure(options)

            options.beforeSend = { event in
                // A hang is reported by the process that hung, so its footprint now is the one that
                // mattered. (A watchdog kill arrives next launch: it reads the scope's `memory` context.)
                if event.exceptions?.first?.type?.hasPrefix("App Hang") == true {
                    var context = event.context ?? [:]
                    context["hang_process"] = ["footprint_mb": DiagnosticsHistory.footprintMB()]
                    event.context = context
                }
                // Over 30 s is a suspended process, not blocked work. Dropped before admit so it costs no budget.
                if event.exceptions?.first?.type?.hasPrefix("App Hang") == true,
                   let upper = Self.appHangUpperBound(event.exceptions?.first?.value ?? ""), upper > 30 {
                    return nil
                }
                // Two non-fatal hangs per launch; "Fatal App Hang" (watchdog kills) always goes.
                if event.exceptions?.first?.type?.hasPrefix("App Hang") == true,
                   !SentryBridge.admit("app-hang", limit: 2) {
                    return nil
                }
                // Drop cancelled URL request errors — these are normal when
                // navigating away. "CancellationError" is listed explicitly:
                // Swift's structured-concurrency error stringifies as
                // "CancellationError()", which matches neither "Code=-999"
                // nor the lowercase double-l "cancelled" (RIVULET-19). This
                // is a backstop; the real fix is not raising the event.
                func isCancellationText(_ text: String) -> Bool {
                    text.contains("Code=-999")
                        || text.contains("cancelled")
                        || text.contains("CancellationError")
                }
                if let exceptions = event.exceptions,
                   exceptions.contains(where: { isCancellationText($0.value ?? "") }) {
                    return nil
                }
                if let message = event.message?.formatted,
                   message.contains("Code=-999")
                    || message.contains("CancellationError")
                    || (message.contains("NSURLErrorDomain") && message.contains("cancelled")) {
                    return nil
                }
                // Plex tokens and IPTV credentials ride in URL queries. This hook
                // covers SDK-built events and NSError URLs no call site can reach.
                return SentryEventRedaction.redact(event)
            }
        }
        SentryBridge.isActive = true
        // Settings usage, at most daily, once launch work has settled.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            SettingsUsageTelemetry.sendIfDue()
        }
    }

    /// Upper bound in seconds from "hanging between X and Y seconds" or "at least N ms".
    nonisolated static func appHangUpperBound(_ text: String) -> Double? {
        let number = #"(\d+(?:\.\d+)?)"#
        if let m = text.firstMatch(of: try! Regex(#"between \#(number) and \#(number) seconds"#)),
           let s = m.output[2].substring, let v = Double(s) { return v }
        if let m = text.firstMatch(of: try! Regex(#"at least \#(number) ?ms"#)),
           let s = m.output[1].substring, let v = Double(s) { return v / 1000 }
        return nil
    }
}
