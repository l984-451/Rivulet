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
    /// Lenient: some answers (the subtitle search) send it as a string.
    /// Use `id` (computed below) as the stable public identifier.
    let _id: PlexNumber?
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
    let HDR10PlusPresent: PlexBool?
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
        if let value = _id?.value, let id = Int(exactly: value) { return id }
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

/// A flag PMS may send as a JSON bool, a 0/1 number, or a "1"/"true" string.
/// Anything else is nil, so one odd attribute cannot fail the whole read.
nonisolated struct PlexBool: Codable, Sendable {
    let value: Bool?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let flag = try? c.decode(Bool.self) {
            value = flag
            return
        }
        if let text = try? c.decode(String.self) {
            switch text.lowercased() {
            case "1", "true": value = true
            case "0", "false": value = false
            default: value = nil
            }
            return
        }
        value = (try? c.decode(Int.self)).map { $0 == 1 }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

/// `/library/metadata/<key>/subtitles` answer: `MediaContainer.Stream[]`.
/// A number PMS may send as a string or a number. Anything else is nil, so one odd
/// attribute cannot fail the whole metadata read.
nonisolated struct PlexNumber: Codable, Sendable {
    let value: Double?

    init(value: Double?) { self.value = value }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        value = (try? c.decode(Double.self)) ?? (try? c.decode(String.self)).flatMap(Double.init)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

/// An optional Int that some servers send as a string ("26").
@propertyWrapper
nonisolated struct PlexLenientInt: Codable, Hashable, Sendable {
    var wrappedValue: Int?

    init(wrappedValue: Int?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        wrappedValue = try PlexNumber(from: decoder).value.flatMap(Int.init(exactly:))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

nonisolated extension KeyedDecodingContainer {
    /// A wrapped property is decoded as required, so a missing key needs this.
    func decode(_ type: PlexLenientInt.Type, forKey key: Key) throws -> PlexLenientInt {
        try decodeIfPresent(type, forKey: key) ?? PlexLenientInt(wrappedValue: nil)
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
