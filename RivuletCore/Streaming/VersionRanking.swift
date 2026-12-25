// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  VersionRanking.swift
//  Rivulet
//
//  Which file of a multi-version item plays. One rule for Plex and every
//  MediaProvider: 2D before 3D, then resolution tier, dynamic range, bitrate.
//  A server that keeps the user's own order (AIOStreams) is followed instead.
//

import Foundation

nonisolated enum VersionChoice: Equatable, Sendable {
    case best
    case source(String)        // Plex Media.id / Jellyfin MediaSource.Id
    case matchingTier(Int)     // a `VersionRanking.tier` value; Up Next keeps it
}

nonisolated enum VersionRanking {
    struct Key: Comparable, Sendable {
        /// True for a 3D file. Apple TV has no 3D output, so a 3D file never wins over a 2D one.
        var is3D = false
        let tier: Int
        let range: Int
        /// Bits per second; 0 when unknown.
        let bitrate: Int
        /// False for a version the server lists but cannot read; never picked while another plays.
        var present = true
        /// The server's place for this version. Two keys that carry one compare by it alone.
        var serverRank: Int?

        static func < (a: Key, b: Key) -> Bool {
            if let first = a.serverRank, let second = b.serverRank { return first > second }
            return (a.is3D ? 0 : 1, a.tier, a.range, a.bitrate) < (b.is3D ? 0 : 1, b.tier, b.range, b.bitrate)
        }
    }

    /// A file or version name tagged 3D the way Jellyfin, Emby and Plex users name them:
    /// "Avatar 3D (2009)", "Movie.3D.HSBS", "Movie (SBS)", "Movie - MVC".
    static func is3D(name: String?) -> Bool {
        guard let name, !name.isEmpty else { return false }
        return name.range(of: #"(?<![A-Za-z0-9])(3d|h?sbs|fsbs|h?tab|ftab|hou|mvc)(?![A-Za-z0-9])"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Resolution class: 2160, 1080, 720, 576, 480, or 0 when unknown.
    /// The provider's label wins over pixel height, which crops below nominal.
    static func tier(label: String?, height: Int?) -> Int {
        switch label?.lowercased() {
        case "4k", "2160": return 2160
        case "1080": return 1080
        case "720": return 720
        case "576": return 576
        case "480", "sd": return 480
        default: break
        }
        guard let height else { return 0 }
        switch height {
        case 1600...: return 2160
        case 800..<1600: return 1080
        case 620..<800: return 720
        case 500..<620: return 576
        case 1..<500: return 480
        default: return 0
        }
    }

    /// Range rank matches `PlexMediaMapper.videoTrack`: DV 4, HDR10 2, HLG 1, SDR 0.
    static func key(_ media: PlexMedia) -> Key {
        let video = (media.Part?.first?.Stream ?? []).first { $0.streamType == 1 }
        let range: Int = if video?.DOVIPresent == true {
            4
        } else if video?.colorTrc == "smpte2084" && video?.colorPrimaries == "bt2020" {
            2
        } else if video?.colorTrc == "arib-std-b67" {
            1
        } else {
            0
        }
        return Key(is3D: is3D(name: media.Part?.first?.file),
                   tier: tier(label: media.videoResolution, height: media.height ?? video?.height),
                   range: range,
                   bitrate: (media.bitrate ?? 0) * 1000,
                   present: !media.isMissing)
    }

    /// Moves the chosen version of a server-ordered `Media` array to the front.
    /// `serverIndex` is its original position, which Plex's transcoder calls `mediaIndex`.
    static func select(_ choice: VersionChoice, in media: [PlexMedia],
                       capKbps: Int? = nil) -> (media: [PlexMedia], serverIndex: Int) {
        guard let index = pick(choice, ids: media.map { "\($0.id)" }, keys: media.map(key), capKbps: capKbps) else {
            return (media, 0)
        }
        var reordered = media
        reordered.insert(reordered.remove(at: index), at: 0)
        return (reordered, index)
    }

    /// Indices best first; equal keys keep their original order.
    static func rankedIndices(_ keys: [Key]) -> [Int] {
        keys.indices.sorted { keys[$0] != keys[$1] ? keys[$0] > keys[$1] : $0 < $1 }
    }

    /// Under a cap, `.best` and `.matchingTier` prefer a version that fits without
    /// dropping below the tier the cap's step would give; `.source` ignores the cap.
    static func pick(_ choice: VersionChoice, ids: [String], keys: [Key], capKbps: Int? = nil) -> Int? {
        let all = rankedIndices(keys)
        let live = all.filter { keys[$0].present }
        let ranked = live.isEmpty ? all : live
        let pool: [Int]
        switch choice {
        case .best:
            pool = ranked
        case .source(let id):
            return ranked.first { ids[$0] == id } ?? ranked.first
        case .matchingTier(let tier):
            let matching = ranked.filter { keys[$0].tier == tier }
            pool = matching.isEmpty ? ranked : matching
        }
        guard let capKbps else { return pool.first }
        let minTier = QualityDecision.highestStep(atMost: capKbps).tier
        let eligible = pool.filter { keys[$0].bitrate > 0 && keys[$0].tier >= minTier }
        return eligible.first { keys[$0].bitrate <= capKbps * 1000 }
            ?? eligible.min { keys[$0].bitrate < keys[$1].bitrate }
            ?? pool.first
    }
}
