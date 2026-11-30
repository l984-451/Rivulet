// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// Full "stats for nerds" snapshot for the Info popup's Advanced tab. An
/// app-side wrapper so the view layer never depends
/// on the engine's own `LiveTelemetry` type. Every field is optional and
/// path-asymmetric: e.g. `observedFps` is nil on the native/AVPlayer path,
/// `droppedFrameCount` / `avSyncGapMs` / `forwardBufferSeconds` are nil on the
/// software path. The Advanced view renders only the non-nil rows.
///
/// The init defaults every field to nil so both the engine mapping and tests
/// can name just the fields they care about.
struct AetherAdvancedStats {
    // Decoder identity (from engine.activeVideoDecoder / activeAudioDecoder).
    let backend: String?
    let audioBridge: String?
    /// How the session's audio reaches the renderer, mapped from the engine's
    /// own `audioDelivery`. Worth a row of its own because `audioBridge` names
    /// a decoder and this names a FATE: "Video only" here is the engine saying
    /// the source has audio it could not deliver, which no decoder label shows.
    let audioDelivery: String?
    // Enthusiast telemetry.
    let instantBitrateMbps: Double?
    let averageBitrateMbps: Double?
    let audioBridgeBitrateMbps: Double?
    let observedFps: Double?
    let droppedFrameCount: Int?
    let forwardBufferSeconds: Double?
    let cachedBytes: Int64?
    let networkThroughputMbps: Double?
    let networkTransferredBytes: Int64?
    let avSyncGapMs: Double?
    // Engine internals.
    let producerRestartCount: Int?
    let muxedBytesLifetime: Int64?
    let serverBytesSentLifetime: Int64?
    let serverRequestCount: Int?
    let demuxerBytesFetched: Int64?
    let audioBridgeLiveBytes: Int?
    let rssMb: Int?

    init(
        backend: String? = nil,
        audioBridge: String? = nil,
        audioDelivery: String? = nil,
        instantBitrateMbps: Double? = nil,
        averageBitrateMbps: Double? = nil,
        audioBridgeBitrateMbps: Double? = nil,
        observedFps: Double? = nil,
        droppedFrameCount: Int? = nil,
        forwardBufferSeconds: Double? = nil,
        cachedBytes: Int64? = nil,
        networkThroughputMbps: Double? = nil,
        networkTransferredBytes: Int64? = nil,
        avSyncGapMs: Double? = nil,
        producerRestartCount: Int? = nil,
        muxedBytesLifetime: Int64? = nil,
        serverBytesSentLifetime: Int64? = nil,
        serverRequestCount: Int? = nil,
        demuxerBytesFetched: Int64? = nil,
        audioBridgeLiveBytes: Int? = nil,
        rssMb: Int? = nil
    ) {
        self.backend = backend
        self.audioBridge = audioBridge
        self.audioDelivery = audioDelivery
        self.instantBitrateMbps = instantBitrateMbps
        self.averageBitrateMbps = averageBitrateMbps
        self.audioBridgeBitrateMbps = audioBridgeBitrateMbps
        self.observedFps = observedFps
        self.droppedFrameCount = droppedFrameCount
        self.forwardBufferSeconds = forwardBufferSeconds
        self.cachedBytes = cachedBytes
        self.networkThroughputMbps = networkThroughputMbps
        self.networkTransferredBytes = networkTransferredBytes
        self.avSyncGapMs = avSyncGapMs
        self.producerRestartCount = producerRestartCount
        self.muxedBytesLifetime = muxedBytesLifetime
        self.serverBytesSentLifetime = serverBytesSentLifetime
        self.serverRequestCount = serverRequestCount
        self.demuxerBytesFetched = demuxerBytesFetched
        self.audioBridgeLiveBytes = audioBridgeLiveBytes
        self.rssMb = rssMb
    }

    /// True when every display field is nil (no decoder labels yet AND no
    /// telemetry). The Advanced view shows a single "Gathering stats…" line
    /// in that case rather than a blank tab.
    var isEmpty: Bool {
        backend == nil && audioBridge == nil
            && instantBitrateMbps == nil && averageBitrateMbps == nil
            && audioBridgeBitrateMbps == nil && observedFps == nil
            && droppedFrameCount == nil && forwardBufferSeconds == nil
            && cachedBytes == nil && networkThroughputMbps == nil
            && networkTransferredBytes == nil && avSyncGapMs == nil
            && producerRestartCount == nil && muxedBytesLifetime == nil
            && serverBytesSentLifetime == nil && serverRequestCount == nil
            && demuxerBytesFetched == nil && audioBridgeLiveBytes == nil
            && rssMb == nil
    }
}
