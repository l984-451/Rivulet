// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//  The synthetic closed-caption row for direct play (#969). Plex lists the
//  embedded CC stream in metadata, but the engine only surfaces its own track
//  once A53 detection fires, so until then the subtitle menu has no CC row.

import Foundation

enum ClosedCaptionTrack {

    /// AetherEngine's synthetic CEA-608 track id (`a53ClosedCaptionTrackID`).
    static let trackID = 99_608

    /// The codecs AetherEngine's probe treats as embedded closed captions.
    private static let embeddedCodes: Set<String> = ["eia_608", "eia_708", "cea708", "cea_708"]

    /// A CC row when Plex metadata holds an embedded CC subtitle stream and the
    /// engine's subtitle list has none; nil otherwise.
    static func missing(plex: [PlexStream], engineSubtitles: [(id: Int, codec: String)]) -> MediaTrack? {
        guard plex.contains(where: { $0.isSubtitle && embeddedCodes.contains(($0.codec ?? "").lowercased()) }) else { return nil }
        guard !engineSubtitles.contains(where: { $0.id == trackID || embeddedCodes.contains($0.codec.lowercased()) }) else { return nil }
        return MediaTrack(id: trackID, name: String(localized: "Closed Captions"), codec: "eia_608")
    }
}