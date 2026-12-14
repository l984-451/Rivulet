// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MediaTrack.swift
//  Rivulet
//
//  Unified track model for audio and subtitle streams
//

import Foundation

/// Represents an audio or subtitle track from any player engine
nonisolated struct MediaTrack: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let language: String?
    let languageCode: String?
    let languageTag: String?
    let codec: String?
    let isDefault: Bool
    let isForced: Bool
    let isHearingImpaired: Bool

    /// Plex's long-form descriptive title when present (e.g.,
    /// "English (AC3 5.1) - Director's Commentary"). Preferred over `name`
    /// in user-facing pickers so commentary / audio-description / SDH
    /// tracks are distinguishable from the main mix.
    let extendedDisplayTitle: String?

    /// The stream's own title tag ("Signs & Songs", "Commentary"); nil when it has none.
    let title: String?

    // Audio-specific
    let channels: Int?
    /// Plex's codec profile ("ma", "dolby truehd + dolby atmos"); nil from the engine.
    let profile: String?

    // Subtitle-specific
    let subtitleKey: String?  // Plex URL path for external subtitles (e.g., "/library/streams/12345")

    /// True for a commentary / audio-description track.
    ///
    /// AetherEngine reports this directly (`TrackInfo.isCommentary`, read from
    /// the container's disposition bits). Plex exposes NO such flag, so on the
    /// Plex side it stays false and `TrackCommentary.isCommentaryOrDescription`
    /// falls back to matching the title text.
    let isCommentary: Bool

    /// True for an audio-description track (`TrackInfo.isVisualImpaired`). Engine-only, like `isCommentary`.
    let isAudioDescription: Bool

    /// The track's index within the container's stream list.
    ///
    /// The join key between the engine and Plex (see TrackMerge). `nil` for external sidecars.
    let streamIndex: Int?

    /// Engine-side marker: true for AetherEngine tracks registered from an
    /// external sidecar file (TrackInfo.isExternal). The Plex-side analogue is
    /// `subtitleKey != nil`. Sidecars are paired by registration order, not by
    /// stream index (see `TrackMerge`).
    let isExternal: Bool

    init(
        id: Int,
        name: String,
        language: String? = nil,
        languageCode: String? = nil,
        languageTag: String? = nil,
        codec: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false,
        isHearingImpaired: Bool = false,
        isCommentary: Bool = false,
        isAudioDescription: Bool = false,
        extendedDisplayTitle: String? = nil,
        title: String? = nil,
        channels: Int? = nil,
        profile: String? = nil,
        subtitleKey: String? = nil,
        streamIndex: Int? = nil,
        isExternal: Bool = false
    ) {
        self.id = id
        self.name = name
        self.language = language
        self.languageCode = languageCode
        self.languageTag = languageTag
        self.codec = codec
        self.isDefault = isDefault
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.isCommentary = isCommentary
        self.isAudioDescription = isAudioDescription
        self.extendedDisplayTitle = extendedDisplayTitle
        self.title = title
        self.channels = channels
        self.profile = profile
        self.subtitleKey = subtitleKey
        self.streamIndex = streamIndex
        self.isExternal = isExternal
    }

    /// Creates a MediaTrack from a PlexStream
    init(from stream: PlexStream) {
        self.id = stream.id
        self.name = stream.displayTitle ?? stream.title ?? stream.language ?? String(localized: "Track \(stream.id)")
        self.language = stream.language
        self.languageCode = stream.languageCode
        self.languageTag = stream.languageTag
        self.codec = stream.codec
        self.isDefault = stream.default ?? false
        self.isForced = stream.forced ?? false
        self.isHearingImpaired = stream.hearingImpaired ?? false
        self.isCommentary = false  // Plex has no commentary flag; title-matched instead.
        self.isAudioDescription = false
        self.extendedDisplayTitle = stream.extendedDisplayTitle
        self.title = stream.title
        self.channels = stream.channels
        self.profile = stream.profile
        self.subtitleKey = stream.key
        self.streamIndex = stream.index
        self.isExternal = false
    }

    /// Bridge from agnostic `AudioTrack` for use in pickers like
    /// `TrackSelectionSheet` that pre-date the agnostic models.
    /// `id` round-trips through Int — provider IDs that aren't numeric
    /// won't survive this bridge, but Plex/Jellyfin both use numeric IDs.
    init(from track: AudioTrack) {
        self.id = Int(track.id) ?? 0
        self.name = track.title ?? track.language ?? String(localized: "Track \(track.id)")
        self.language = track.language
        self.languageCode = track.language
        self.languageTag = nil
        self.codec = track.codec
        self.isDefault = track.isDefault
        self.isForced = track.isForced
        self.isHearingImpaired = false
        self.isCommentary = false
        self.isAudioDescription = false
        self.extendedDisplayTitle = track.extendedTitle
        self.title = track.title
        self.channels = track.channels
        self.profile = track.profile
        self.subtitleKey = nil
        self.streamIndex = track.index
        self.isExternal = false
    }

    /// Bridge from agnostic `SubtitleTrack`.
    init(from track: SubtitleTrack) {
        self.id = Int(track.id) ?? 0
        self.name = track.title ?? track.language ?? String(localized: "Track \(track.id)")
        self.language = track.language
        self.languageCode = track.language
        self.languageTag = nil
        self.codec = track.codec
        self.isDefault = track.isDefault
        self.isForced = track.isForced
        self.isHearingImpaired = track.isHearingImpaired
        self.isCommentary = false
        self.isAudioDescription = false
        self.extendedDisplayTitle = track.extendedTitle
        self.title = track.title
        self.channels = nil
        self.profile = nil
        self.subtitleKey = track.externalURL?.path
        // Sidecars aren't in the container, so they have no stream index.
        self.streamIndex = track.externalURL == nil ? track.index : nil
        self.isExternal = track.externalURL != nil
    }

    /// Display name with additional info. Prefers Plex's long-form
    /// `extendedDisplayTitle` when present so commentary / SDH / etc.
    /// are distinguishable; otherwise falls back to the synthesized
    /// `name`. Forced / SDH suffixes are appended in either case.
    var displayName: String {
        var components: [String] = [extendedDisplayTitle ?? name]

        if isForced {
            components.append("(Forced)")
        }
        if isHearingImpaired {
            components.append("(SDH)")
        }

        return components.joined(separator: " ")
    }

    // MARK: - Audio Display Helpers

    /// "TrueHD 7.1 Atmos", from codec, profile and channels.
    var audioFormat: String {
        AudioTrack(id: "", index: 0, codec: codec ?? "", profile: profile, channels: inferredChannels,
                   channelLayout: nil, language: nil, title: nil, extendedTitle: nil, bitrate: nil,
                   samplingRate: nil, isDefault: false, isForced: false, isSelected: false).qualityLabel
    }

    /// "Commentary" or "Audio Description", from the track's flags and title.
    var audioRole: String? {
        guard TrackCommentary.isCommentaryOrDescription(self) else { return nil }
        let text = [extendedDisplayTitle, name].compactMap { $0?.lowercased() }.joined(separator: " ")
        let described = isAudioDescription
            || ["descri", "narration", "dvs", "impaired"].contains(where: text.contains)
        return described ? String(localized: "Audio Description") : String(localized: "Commentary")
    }

    var describesVideo: Bool { audioRole == String(localized: "Audio Description") }

    /// Audio menu row: the language over "HDrezka 18+ • AC3 2.0" or "Commentary • TrueHD 7.1 Atmos" (#447).
    var audioMenuTitle: String { language ?? String(localized: "Unknown Language") }
    func audioMenuSubtitle(among tracks: [MediaTrack]) -> String {
        let described = audioDescription(among: tracks)
        // "Commentary by Sam Mendes" already says what the role would.
        let role = described?.lowercased().contains("commentary") == true ? nil : audioRole
        return [role, described, codec == nil ? nil : audioFormat].compactMap { $0 }.joined(separator: " • ")
    }

    /// The track's title, when it tells this row from another with the same language above it.
    /// The rest is the uploader's ("BTM", "pahe.li"), and only a commentary's speakers stand alone.
    private func audioDescription(among tracks: [MediaTrack]) -> String? {
        func described(_ track: MediaTrack) -> String? {
            AudioTrackTitle.description(of: track.title, language: track.language, languageCode: track.languageCode)
        }
        guard let own = described(self) else { return nil }
        if language == nil || own.lowercased().contains("commentary") { return own }
        return tracks.contains { $0.id != id && $0.language == language && described($0) != own } ? own : nil
    }

    /// Subtitle menu row: the language over "Forced • Signs & Songs • ASS" (#447). A track without a
    /// language is "Undefined Language", not the server's whole description of it.
    var subtitleMenuTitle: String {
        guard TrackLanguage.isKnown(languageCode ?? language) else { return String(localized: "Undefined Language") }
        return language ?? name
    }
    var subtitleMenuSubtitle: String {
        var flags: [String] = []
        if isForced { flags.append(String(localized: "Forced")) }
        if isHearingImpaired { flags.append("SDH") }
        if isCommentary { flags.append(String(localized: "Commentary")) }
        // The track's own title, unless it only repeats the language and the flags.
        var leftover = title?.lowercased() ?? ""
        for word in [language, languageCode].compactMap({ $0?.lowercased() }) + flags.map({ $0.lowercased() }) {
            leftover = leftover.replacingOccurrences(of: word, with: "")
        }
        let described = leftover.contains { $0.isLetter || $0.isNumber } ? title : nil
        let external = isExternal || subtitleKey != nil
        let format: String? = if codec == nil {
            external ? String(localized: "External") : nil
        } else if external {
            String(localized: "\(formattedCodec) External")
        } else {
            formattedCodec
        }
        return (flags + [described, format]).compactMap { $0 }.joined(separator: " • ")
    }

    /// Formatted codec name (e.g., "AAC", "TrueHD", "DTS-HD MA")
    var formattedCodec: String {
        guard let codec = codec?.lowercased() else { return String(localized: "Audio") }

        switch codec {
        case "aac": return "AAC"
        case "ac3", "a_ac3": return "AC3"
        case "eac3", "a_eac3": return "EAC3"
        case "truehd", "a_truehd": return "TrueHD"
        case "dts": return "DTS"
        case "dca": return "DTS"
        case "dtshd", "dts-hd": return "DTS-HD"
        case "dts-hd ma", "dtshd-ma": return "DTS-HD MA"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "mp3", "mp2": return "MP3"
        case "pcm", "lpcm": return "LPCM"
        case "vorbis": return "Vorbis"
        // Subtitles
        case "subrip", "srt": return "SRT"
        case "ass", "ssa": return "ASS"
        case "pgs", "hdmv_pgs_subtitle", "pgssub": return "PGS"
        case "dvdsub", "dvd_subtitle", "vobsub": return "VOBSUB"
        case "mov_text": return "TX3G"
        case "webvtt", "vtt": return "WebVTT"
        case "cc_dec": return "CC"
        default: return codec.uppercased()
        }
    }

    /// Normalize subtitle codec names to a canonical lowercase identifier so
    /// Plex and FFmpeg names compare equal (e.g. "subrip" ↔ "srt",
    /// "hdmv_pgs_subtitle" ↔ "pgs"). Used for matching, not display.
    static func normalizedSubtitleCodec(_ codec: String?) -> String {
        guard let codec = codec?.lowercased() else { return "unknown" }
        switch codec {
        case "subrip", "srt": return "srt"
        case "ass", "ssa": return "ass"
        case "pgs", "hdmv_pgs_subtitle", "pgssub": return "pgs"
        case "dvdsub", "dvd_subtitle", "vobsub": return "dvdsub"
        case "mov_text", "tx3g": return "mov_text"
        case "webvtt", "vtt": return "webvtt"
        default: return codec
        }
    }

    /// Inferred channel count from either explicit channels or parsed from name
    private var inferredChannels: Int? {
        // Use explicit channels if available
        if let channels = channels, channels > 0 {
            return channels
        }

        // Try to parse from track name ("2ch", "6ch", etc. are common)
        let nameLower = name.lowercased()

        // Check for explicit channel count patterns
        if let match = nameLower.range(of: #"(\d+)\s*ch"#, options: .regularExpression) {
            let numStr = nameLower[match].filter { $0.isNumber }
            if let num = Int(numStr) {
                return num
            }
        }

        // Check for common layout names
        if nameLower.contains("7.1") { return 8 }
        if nameLower.contains("5.1") { return 6 }
        if nameLower.contains("stereo") { return 2 }
        if nameLower.contains("mono") { return 1 }

        return nil
    }

    /// Channel layout description (e.g., "Stereo", "5.1", "7.1")
    var channelLayout: String {
        guard let channels = inferredChannels else { return "" }

        switch channels {
        case 1: return String(localized: "Mono")
        case 2: return String(localized: "Stereo")
        case 3: return "2.1"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels)ch"
        }
    }

    /// Full audio format string (e.g., "AAC · Stereo", "TrueHD · 7.1")
    var audioFormatString: String {
        var parts: [String] = [formattedCodec]
        if !channelLayout.isEmpty {
            parts.append(channelLayout)
        }
        return parts.joined(separator: " · ")
    }

    /// Language as uppercase display string (e.g., "ENGLISH", "SPANISH")
    var languageDisplay: String {
        // Get the language code to convert
        let code = languageCode ?? language

        guard let code = code, !code.isEmpty else {
            return "UNKNOWN"
        }

        // Convert language code to full name using Locale
        if let fullName = Locale.current.localizedString(forLanguageCode: code) {
            return fullName.uppercased()
        }

        // Fallback: common language codes
        switch code.lowercased() {
        case "eng", "en": return "ENGLISH"
        case "spa", "es": return "SPANISH"
        case "fra", "fr": return "FRENCH"
        case "deu", "de", "ger": return "GERMAN"
        case "ita", "it": return "ITALIAN"
        case "por", "pt": return "PORTUGUESE"
        case "jpn", "ja": return "JAPANESE"
        case "kor", "ko": return "KOREAN"
        case "zho", "zh", "chi": return "CHINESE"
        case "rus", "ru": return "RUSSIAN"
        case "ara", "ar": return "ARABIC"
        case "hin", "hi": return "HINDI"
        case "und": return "UNKNOWN"
        default: return code.uppercased()
        }
    }
}
