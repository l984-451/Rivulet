// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// What the engine does to a given audio codec on the aether route.
///
/// Exists so the INFO sheet can tell the truth. Some codecs reach the decoder
/// as the file stored them, others are re-encoded to FLAC on-device before
/// they are packaged into the HLS segments AVPlayer consumes. Both are
/// on-device work with no server session behind them, which is why the sheet
/// used to describe them identically, but they are not the same thing and the
/// difference is exactly what #245 reporters were trying to see.
enum AetherAudioDelivery {

    /// Codecs the engine passes through untouched, per `AetherPlayer.load`'s
    /// `audioBridgeMode: .lossless` note. Everything not listed here (TrueHD,
    /// DTS, DTS-HD MA, MP3, Opus and friends) is re-encoded to FLAC.
    ///
    /// Stored lowercased. `dca` is FFmpeg's name for the DTS family and is
    /// absent for the same reason DTS is: it gets the FLAC encode.
    static let streamCopiedCodecs: Set<String> = [
        "aac", "ac3", "eac3", "ec3",
    ]

    /// Whether the engine re-encodes this codec instead of copying it.
    static func isReencoded(codec: String?) -> Bool {
        guard let codec else { return false }
        let normalized = codec.lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        guard !normalized.isEmpty else { return false }
        return !streamCopiedCodecs.contains(normalized)
    }
}
