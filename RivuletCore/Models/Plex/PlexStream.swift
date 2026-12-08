// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlexStream.swift
//  Rivulet
//
//  Media stream information (video, audio, subtitle tracks)
//

import Foundation

/// Represents a media stream within a Plex media part
/// streamType: 1 = video, 2 = audio, 3 = subtitle
nonisolated struct PlexStream: Codable, Identifiable, Sendable {
    /// Plex-assigned stream id. `nil` for streams embedded in the video
    /// container (e.g., EIA-608 closed captions with `embeddedInVideo: "1"`),
    /// which Plex omits because they're baked into their parent stream.
    /// Use `id` (computed below) as the stable public identifier.
    let _id: Int?
    let streamType: Int
    /// Stream index within the containing part. Used to synthesize a stable
    /// `id` when Plex omits one.
    let index: Int?
    let codec: String?
    let codecID: String?
    let language: String?
    let languageCode: String?
    let languageTag: String?
    let displayTitle: String?
    let title: String?
    let `default`: Bool?
    let forced: Bool?
    let selected: Bool?

    // Video-specific
    let bitDepth: Int?
    let chromaLocation: String?
    let chromaSubsampling: String?
    let colorPrimaries: String?
    let colorRange: String?
    let colorSpace: String?
    let colorTrc: String?
    let DOVIBLCompatID: Int?
    let DOVIBLPresent: Bool?
    let DOVIELPresent: Bool?
    let DOVILevel: Int?
    let DOVIPresent: Bool?
    let DOVIProfile: Int?
    let DOVIRPUPresent: Bool?
    let DOVIVersion: String?
    let HDR10PlusPresent: Bool?
    let frameRate: Double?
    let height: Int?
    let width: Int?
    let level: Int?
    let profile: String?
    let refFrames: Int?
    let scanType: String?
    /// "40:33" on an anamorphic stream; absent when the pixels are square.
    var pixelAspectRatio: String?

    // Audio-specific
    let audioChannelLayout: String?
    let channels: Int?
    let bitrate: Int?
    let samplingRate: Int?
    /// ReplayGain to -18 LUFS. PMS 1.43 sends it as a string ("-10.86").
    var gain: PlexNumber?

    // Subtitle-specific
    let format: String?
    let key: String?           // For external subtitles
    let extendedDisplayTitle: String?
    let hearingImpaired: Bool?

    // MARK: - Identifiable

    /// Stable identifier. Uses Plex's `_id` verbatim when present; otherwise
    /// synthesizes a negative id from `streamType` + `index` so embedded
    /// streams (e.g., closed captions baked into the video) still participate
    /// in `Identifiable` / `ForEach` without colliding with real Plex ids.
    var id: Int {
        if let _id { return _id }
        return -((streamType * 1_000_000) + (index ?? 0) + 1)
    }

    // MARK: - Codable

    enum CodingKeys: String, CodingKey {
        case _id = "id"
        case streamType, index
        case codec, codecID
        case language, languageCode, languageTag
        case displayTitle, title
        case `default`, forced, selected
        case bitDepth, chromaLocation, chromaSubsampling
        case colorPrimaries, colorRange, colorSpace, colorTrc
        case DOVIBLCompatID, DOVIBLPresent, DOVIELPresent
        case DOVILevel, DOVIPresent, DOVIProfile
        case DOVIRPUPresent, DOVIVersion
        case HDR10PlusPresent
        case frameRate, height, width, level, profile, refFrames, scanType, pixelAspectRatio
        case audioChannelLayout, channels, bitrate, samplingRate, gain
        case format, key, extendedDisplayTitle, hearingImpaired
    }

    // MARK: - Convenience Properties

    var isVideo: Bool { streamType == 1 }
    var isAudio: Bool { streamType == 2 }
    var isSubtitle: Bool { streamType == 3 }

    /// Whether this is an HDR stream
    var isHDR: Bool {
        guard isVideo else { return false }
        // Check for HDR indicators
        if let colorTrc = colorTrc?.lowercased() {
            if colorTrc.contains("smpte2084") || colorTrc.contains("pq") ||
               colorTrc.contains("hlg") || colorTrc.contains("arib-std-b67") {
                return true
            }
        }
        if let colorSpace = colorSpace?.lowercased() {
            if colorSpace.contains("bt2020") {
                return true
            }
        }
        return false
    }

    /// Whether this is Dolby Vision
    var isDolbyVision: Bool {
        DOVIPresent == true || DOVIProfile != nil
    }

    /// Whether this subtitle format requires VLC for proper rendering
    var isAdvancedSubtitle: Bool {
        guard isSubtitle else { return false }
        let advancedFormats = ["ass", "ssa", "pgs", "pgssub", "dvdsub", "dvbsub", "vobsub", "hdmv_pgs_subtitle"]
        if let codec = codec?.lowercased() {
            return advancedFormats.contains(codec)
        }
        if let format = format?.lowercased() {
            return advancedFormats.contains(format)
        }
        return false
    }
}

extension PlexStream {
    /// PMS writes some stream flags as "1"/"0" strings depending on the server
    /// version (RIVULET-7E), so one odd flag cannot fail the whole read.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _id = try c.decodeIfPresent(Int.self, forKey: ._id)
        streamType = try c.decode(Int.self, forKey: .streamType)
        index = try c.decodeIfPresent(Int.self, forKey: .index)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
        codecID = try c.decodeIfPresent(String.self, forKey: .codecID)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        languageCode = try c.decodeIfPresent(String.self, forKey: .languageCode)
        languageTag = try c.decodeIfPresent(String.self, forKey: .languageTag)
        displayTitle = try c.decodeIfPresent(String.self, forKey: .displayTitle)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        `default` = Self.flag(c, .default)
        forced = Self.flag(c, .forced)
        selected = Self.flag(c, .selected)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        chromaLocation = try c.decodeIfPresent(String.self, forKey: .chromaLocation)
        chromaSubsampling = try c.decodeIfPresent(String.self, forKey: .chromaSubsampling)
        colorPrimaries = try c.decodeIfPresent(String.self, forKey: .colorPrimaries)
        colorRange = try c.decodeIfPresent(String.self, forKey: .colorRange)
        colorSpace = try c.decodeIfPresent(String.self, forKey: .colorSpace)
        colorTrc = try c.decodeIfPresent(String.self, forKey: .colorTrc)
        DOVIBLCompatID = try c.decodeIfPresent(Int.self, forKey: .DOVIBLCompatID)
        DOVIBLPresent = Self.flag(c, .DOVIBLPresent)
        DOVIELPresent = Self.flag(c, .DOVIELPresent)
        DOVILevel = try c.decodeIfPresent(Int.self, forKey: .DOVILevel)
        DOVIPresent = Self.flag(c, .DOVIPresent)
        DOVIProfile = try c.decodeIfPresent(Int.self, forKey: .DOVIProfile)
        DOVIRPUPresent = Self.flag(c, .DOVIRPUPresent)
        DOVIVersion = try c.decodeIfPresent(String.self, forKey: .DOVIVersion)
        HDR10PlusPresent = Self.flag(c, .HDR10PlusPresent)
        frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        level = try c.decodeIfPresent(Int.self, forKey: .level)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        refFrames = try c.decodeIfPresent(Int.self, forKey: .refFrames)
        scanType = try c.decodeIfPresent(String.self, forKey: .scanType)
        pixelAspectRatio = try c.decodeIfPresent(String.self, forKey: .pixelAspectRatio)
        audioChannelLayout = try c.decodeIfPresent(String.self, forKey: .audioChannelLayout)
        channels = try c.decodeIfPresent(Int.self, forKey: .channels)
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        samplingRate = try c.decodeIfPresent(Int.self, forKey: .samplingRate)
        gain = try c.decodeIfPresent(PlexNumber.self, forKey: .gain)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        extendedDisplayTitle = try c.decodeIfPresent(String.self, forKey: .extendedDisplayTitle)
        hearingImpaired = Self.flag(c, .hearingImpaired)
    }

    /// A bool, 0/1, or a "1"/"true"/"yes"-style string; anything else is nil.
    private static func flag(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool? {
        if let value = try? c.decode(Bool.self, forKey: key) { return value }
        if let value = try? c.decode(Int.self, forKey: key) { return value != 0 }
        if let text = try? c.decode(String.self, forKey: key) {
            switch text.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }
}

/// `/library/metadata/<key>/subtitles` answer: `MediaContainer.Stream[]`.
/// A number PMS may send as a string or a number. Anything else is nil, so one odd
/// attribute cannot fail the whole metadata read.
nonisolated struct PlexNumber: Codable, Sendable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        value = (try? c.decode(Double.self)) ?? (try? c.decode(String.self)).flatMap(Double.init)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

nonisolated struct PlexStreamListWrapper: Codable, Sendable {
    let MediaContainer: Inner
    nonisolated struct Inner: Codable, Sendable {
        let Stream: [PlexStream]?
    }
}

/// The server root (`/`), read for its media deletion setting.
nonisolated struct PlexServerRootWrapper: Decodable, Sendable {
    let MediaContainer: Inner
    nonisolated struct Inner: Decodable, Sendable {
        let allowMediaDeletion: Bool?

        private enum CodingKeys: String, CodingKey { case allowMediaDeletion }

        // PMS writes this as a JSON bool or as 0/1 depending on version.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let flag = try? c.decodeIfPresent(Bool.self, forKey: .allowMediaDeletion) {
                allowMediaDeletion = flag
            } else {
                allowMediaDeletion = (try? c.decodeIfPresent(Int.self, forKey: .allowMediaDeletion)).flatMap { $0 }.map { $0 == 1 }
            }
        }
    }
}
