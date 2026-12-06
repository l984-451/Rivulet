// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  Audio and subtitle track memory (UserDefaults, last write wins, per Plex Home
//  profile). Forced and regular subtitles are different intents: a regular
//  intent falls back to a forced track, a forced intent never takes a regular one.
//

import Foundation

// MARK: - Intent Model

/// What the user wants for subtitles, globally.
///
/// `.off` is only ever written by an explicit user pick. Resolution that
/// *falls back* to off (because the current title has no matching track)
/// must NOT overwrite the stored intent — it re-engages on the next title
/// that does have a match.
enum SubtitleIntent: Codable, Equatable {
    case off
    case track(language: String, forced: Bool, hearingImpaired: Bool, codec: String?)
    /// Full subtitles in `language` when the audio is in another language,
    /// forced ones when it isn't. The default when nothing is stored.
    case foreignAudio(language: String, hearingImpaired: Bool)
}

/// What the user wants for audio, globally.
struct AudioIntent: Codable, Equatable {
    let language: String
    let codec: String?
    let channels: Int?

    init(language: String, codec: String? = nil, channels: Int? = nil) {
        self.language = language
        self.codec = codec
        self.channels = channels
    }
}

// MARK: - Track Intent Construction

extension SubtitleIntent {
    /// Build an intent from a track the user explicitly picked.
    /// An empty-string language stands in for a track with none.
    init(from track: MediaTrack) {
        self = .track(
            language: track.languageCode ?? track.language ?? "",
            forced: track.isForced,
            hearingImpaired: track.isHearingImpaired,
            codec: track.codec
        )
    }

    /// The intent a player pick leaves behind. Under Foreign Audio, a pick
    /// that fits the mode (a forced track, or subtitles over foreign audio)
    /// keeps the mode and only updates the language, and Off covers the
    /// current title only (#432). A forced pick means "on in this language",
    /// never a switch to Forced Only (#425).
    static func afterPick(_ track: MediaTrack?, replacing current: SubtitleIntent,
                          audioLanguage: String?) -> SubtitleIntent {
        guard let track else {
            if case .foreignAudio = current { return current }
            return .off
        }
        let language = track.languageCode ?? track.language ?? ""
        // A track without a language says nothing about the next title: the pick holds for this one, and
        // the saved mode stays. Saved, it set "Always" in no language, which matched no track elsewhere
        // and let generated subtitles in.
        guard TrackLanguage.isKnown(language) else { return current }
        if case .foreignAudio = current,
           track.isForced || TrackLanguage.isForeign(audioLanguage, to: language) {
            return .foreignAudio(language: language, hearingImpaired: track.isHearingImpaired)
        }
        var forced = false
        if track.isForced, case .track(_, true, _, _) = current { forced = true }
        return .track(language: language, forced: forced,
                      hearingImpaired: track.isHearingImpaired, codec: track.codec)
    }

    /// `afterPick` plus the Foreign Audio a pick displaced: remembered when a pick turns it into a
    /// track, and returned to by a later Off.
    static func afterPick(_ track: MediaTrack?, replacing current: SubtitleIntent, resuming resume: SubtitleIntent?,
                          audioLanguage: String?) -> (intent: SubtitleIntent, resume: SubtitleIntent?) {
        let next = afterPick(track, replacing: current, audioLanguage: audioLanguage)
        switch current {
        case .foreignAudio:
            if case .foreignAudio = next { return (next, nil) }
            return (next, current)
        case .track:
            if track == nil, let resume { return (resume, nil) }
            return (next, resume)
        case .off:
            // Off was chosen outright, so nothing is waiting to come back.
            return (next, nil)
        }
    }

    /// The subtitle language this intent asks for, if any.
    var language: String? {
        switch self {
        case .off: return nil
        case .track(let language, _, _, _), .foreignAudio(let language, _):
            return TrackLanguage.isKnown(language) ? language : nil
        }
    }
}

extension AudioIntent {
    init(from track: MediaTrack) {
        self.init(
            language: track.languageCode ?? track.language ?? "",
            codec: track.codec,
            channels: track.channels
        )
    }
}

// MARK: - Language Normalization

enum TrackLanguage {
    /// Normalize a language code to a canonical comparison key.
    ///
    /// Sources are wildly inconsistent: Plex reports "eng", AetherEngine
    /// reports whatever the container says ("en", "eng", sometimes
    /// "English"). Map the common two-letter / three-letter / English-name
    /// spellings of the same language onto a single key so they compare equal.
    static func normalize(_ code: String?) -> String {
        guard let raw = code?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return "" }

        switch raw {
        case "en", "eng", "english": return "eng"
        case "es", "spa", "esp", "spanish", "castilian": return "spa"
        case "fr", "fra", "fre", "french": return "fra"
        case "de", "deu", "ger", "german": return "deu"
        case "it", "ita", "italian": return "ita"
        case "pt", "por", "portuguese": return "por"
        case "ja", "jpn", "japanese": return "jpn"
        case "ko", "kor", "korean": return "kor"
        case "zh", "zho", "chi", "chinese", "mandarin": return "zho"
        case "ru", "rus", "russian": return "rus"
        case "ar", "ara", "arabic": return "ara"
        case "hi", "hin", "hindi": return "hin"
        case "nl", "nld", "dut", "dutch": return "nld"
        case "sv", "swe", "swedish": return "swe"
        case "no", "nor", "nb", "nob", "norwegian", "norwegian bokmål": return "nor"
        case "da", "dan", "danish": return "dan"
        case "fi", "fin", "finnish": return "fin"
        case "pl", "pol", "polish": return "pol"
        case "tr", "tur", "turkish": return "tur"
        case "he", "heb", "hebrew": return "heb"
        case "th", "tha", "thai": return "tha"
        case "vi", "vie", "vietnamese": return "vie"
        case "cs", "ces", "cze", "czech": return "ces"
        case "el", "ell", "gre", "greek": return "ell"
        case "hu", "hun", "hungarian": return "hun"
        case "uk", "ukr", "ukrainian": return "ukr"
        default: return raw
        }
    }

    static let english = "eng"

    /// Audio intent sentinel: the file's main (default) track, whatever its language.
    static let original = "original"

    /// Languages offered in Settings, as normalized keys.
    static let choices = [
        "ara", "zho", "ces", "dan", "nld", "eng", "fin", "fra", "deu", "ell",
        "heb", "hin", "hun", "ita", "jpn", "kor", "nor", "pol", "por", "rus",
        "spa", "swe", "tha", "tur", "ukr", "vie"
    ]

    /// The device's language, the subtitle default. `Locale.current` reports English
    /// for any language the app has no catalog for, so this reads the system's list.
    static var device: String { language(fromPreferred: Locale.preferredLanguages) }

    static func language(fromPreferred preferred: [String]) -> String {
        let code = normalize(preferred.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier })
        return code.isEmpty ? english : code
    }

    static func displayName(_ code: String) -> String {
        let alpha2 = Locale.LanguageCode(code).identifier(.alpha2) ?? code
        return Locale.current.localizedString(forLanguageCode: alpha2)?.capitalized ?? code
    }

    /// False for missing, undetermined and "no linguistic content" tags.
    static func isKnown(_ code: String?) -> Bool {
        !["", "und", "mis", "mul", "zxx"].contains(normalize(code))
    }

    /// Both languages known and different.
    static func isForeign(_ audio: String?, to subtitle: String?) -> Bool {
        isKnown(audio) && isKnown(subtitle) && !matches(audio, subtitle)
    }

    static func matches(_ a: String?, _ b: String?) -> Bool {
        let na = normalize(a)
        let nb = normalize(b)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na == nb
    }
}

// MARK: - Codec Normalization / Ranking

enum TrackCodec {
    /// Canonical lowercase codec key for *matching* (not display).
    /// Mirrors `MediaTrack.normalizedSubtitleCodec`'s style, extended to audio.
    static func normalize(_ codec: String?) -> String {
        guard let raw = codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return "" }

        switch raw {
        // Audio
        case "aac", "a_aac", "aac_latm": return "aac"
        case "ac3", "a_ac3", "ac-3": return "ac3"
        case "eac3", "a_eac3", "e-ac-3", "ec-3": return "eac3"
        case "truehd", "a_truehd", "mlp": return "truehd"
        case "dts", "dca": return "dts"
        case "dtshd", "dts-hd", "dts_hd": return "dtshd"
        case "dts-hd ma", "dtshd-ma", "dtshd_ma", "dts-hd_ma": return "dtshdma"
        case "flac", "a_flac": return "flac"
        case "opus", "a_opus": return "opus"
        case "mp3", "mp2": return "mp3"
        case "pcm", "lpcm": return "pcm"
        case "vorbis", "a_vorbis": return "vorbis"
        // Subtitles
        case "subrip", "srt": return "srt"
        case "ass", "ssa": return "ass"
        case "pgs", "hdmv_pgs_subtitle", "pgssub": return "pgs"
        case "dvdsub", "dvd_subtitle", "vobsub": return "dvdsub"
        case "mov_text", "tx3g": return "mov_text"
        case "webvtt", "vtt": return "webvtt"
        default: return raw
        }
    }

    static func matches(_ a: String?, _ b: String?) -> Bool {
        normalize(a) == normalize(b)
    }

    /// Audio codec quality tier, high → low.
    /// TrueHD / DTS-HD MA (lossless) → EAC3 / DTS → AC3 → AAC → everything else.
    static func audioTier(_ codec: String?) -> Int {
        switch normalize(codec) {
        case "truehd", "dtshdma", "dtshd", "flac", "pcm": return 4
        case "eac3", "dts": return 3
        case "ac3": return 2
        case "aac": return 1
        default: return 0
        }
    }
}

// MARK: - Commentary / Audio-Description Detection

enum TrackCommentary {
    /// Keywords that mark a track as commentary or audio description.
    private static let markers = [
        "commentary",
        "commentaire",
        "kommentar",
        "comentario",
        "commento",
        "director",
        "description",
        "descriptive",
        "described",
        "narration",
        "dvs",
        "visually impaired",
        "visual impaired"
    ]

    /// Whether a track is commentary or audio description, excluded from auto-select only.
    /// Plex has no flag for either, so the Plex side is a title-text match.
    static func isCommentaryOrDescription(_ track: MediaTrack) -> Bool {
        // AetherEngine reads the container's disposition bits and reports this
        // outright. Trust it when set; the title match below is the fallback for
        // files that don't flag the disposition (and for the Plex/HLS route,
        // which has no such flag at all).
        if track.isCommentary || track.isAudioDescription { return true }

        let haystacks = [track.extendedDisplayTitle, track.name, track.language]
            .compactMap { $0?.lowercased() }
        for text in haystacks {
            for marker in markers where text.contains(marker) {
                return true
            }
        }
        return false
    }
}

// MARK: - Resolution (pure reads — never writes intent)

enum TrackIntentResolver {
    /// Whether Generated Subtitles may stand in (the switch and the player's own state checked by the
    /// caller): subtitles set to Always in a known language, no track the file lists could be that
    /// language (one without a language may well be), and English or unlabeled audio.
    static func allowsGeneratedSubtitles(intent: SubtitleIntent, tracks: [MediaTrack], audioLanguage: String?) -> Bool {
        guard case let .track(language, false, _, _) = intent, TrackLanguage.isKnown(language) else { return false }
        guard !tracks.contains(where: { !$0.isForced && !TrackLanguage.isKnown($0.languageCode ?? $0.language) }) else {
            return false
        }
        return audioLanguage.map { TrackLanguage.normalize($0) == TrackLanguage.english } ?? true
    }

    // MARK: Subtitles

    /// Resolve the stored subtitle intent against the tracks of the current title.
    ///
    /// Returns `nil` for off. A nil from no matching track must not rewrite the stored intent.
    ///
    /// Ladder for `.track(language:forced:hearingImpaired:codec:)`:
    ///   1. language + forced + hearingImpaired + codec (SRT when `prefersSRT`,
    ///      else the codec of the last pick)
    ///   2. language + forced + hearingImpaired
    ///   3. language + forced (an SRT track first when `prefersSRT`)
    ///   4. regular intent only: a forced track in the language (#425, files that
    ///      flag full subtitles forced). A forced intent never takes a full track.
    ///   5. off
    ///
    /// `.foreignAudio` asks for full subtitles when `audioLanguage` is known
    /// and differs, falling back to forced; otherwise forced only.
    static func resolveSubtitle(intent: SubtitleIntent, in tracks: [MediaTrack],
                                audioLanguage: String? = nil,
                                prefersSRT: Bool = TrackIntentStore.prefersSRT) -> MediaTrack? {
        switch intent {
        case .off:
            return nil

        case let .foreignAudio(language, hearingImpaired):
            if TrackLanguage.isForeign(audioLanguage, to: language),
               let full = resolveSubtitle(intent: .track(language: language, forced: false,
                                                         hearingImpaired: hearingImpaired, codec: nil), in: tracks,
                                          prefersSRT: prefersSRT) {
                return full
            }
            return resolveSubtitle(intent: .track(language: language, forced: true,
                                                  hearingImpaired: hearingImpaired, codec: nil), in: tracks,
                                   prefersSRT: prefersSRT)

        case let .track(language, forced, hearingImpaired, codec):
            // Every tier requires language AND the forced bit to agree.
            let base = tracks.filter {
                TrackLanguage.matches($0.languageCode ?? $0.language, language)
                    && $0.isForced == forced
            }
            guard !base.isEmpty else {
                guard !forced else { return nil }
                return resolveSubtitle(intent: .track(language: language, forced: true,
                                                      hearingImpaired: hearingImpaired, codec: codec), in: tracks,
                                       prefersSRT: prefersSRT)
            }

            // The setting outranks the format of the last pick, so a title without SRT doesn't
            // turn the preference off for the next one.
            let wantedCodec = prefersSRT ? "srt" : codec

            // 1. + hearingImpaired + codec
            if let wantedCodec, !wantedCodec.isEmpty {
                if let exact = base.first(where: {
                    $0.isHearingImpaired == hearingImpaired
                        && TrackCodec.matches($0.codec, wantedCodec)
                }) {
                    return exact
                }
            }

            // 2. + hearingImpaired
            if let hiMatch = base.first(where: { $0.isHearingImpaired == hearingImpaired }) {
                return hiMatch
            }

            // 3. language + forced only
            if prefersSRT, let srt = base.first(where: { TrackCodec.matches($0.codec, "srt") }) {
                return srt
            }
            return base.first
        }
    }

    // MARK: Audio

    /// Resolve the stored audio intent against the tracks of the current title.
    ///
    /// Ladder (`TrackLanguage.original` takes the file's main track instead):
    ///   1. Exact: language + codec + channels (commentary allowed — the user
    ///      explicitly asked for this track shape).
    ///   2. Same language, best quality (commentary excluded).
    ///   3. English, best quality (commentary excluded).
    ///   4. File default, else first track (commentary excluded where possible).
    /// With the system's Audio Descriptions on, the result's described twin wins when there is one.
    static func resolveAudio(intent: AudioIntent?, in tracks: [MediaTrack],
                             prefersAudioDescription: Bool = SystemMediaAccessibility.prefersAudioDescription) -> MediaTrack? {
        let pick = resolveAudioIgnoringDescription(intent: intent, in: tracks)
        guard prefersAudioDescription, let pick, !pick.describesVideo else { return pick }
        return tracks.first {
            $0.describesVideo && TrackLanguage.matches($0.languageCode ?? $0.language, pick.languageCode ?? pick.language)
        } ?? pick
    }

    private static func resolveAudioIgnoringDescription(intent: AudioIntent?, in tracks: [MediaTrack]) -> MediaTrack? {
        guard !tracks.isEmpty else { return nil }

        // Auto-selection tiers never pick commentary / audio description.
        let selectable = tracks.filter { !TrackCommentary.isCommentaryOrDescription($0) }

        // Original: the file's main track, at the best quality in its language.
        if intent?.language == TrackLanguage.original {
            guard let main = selectable.first(where: { $0.isDefault }) ?? selectable.first else {
                return tracks.first(where: { $0.isDefault }) ?? tracks.first
            }
            let sameLanguage = selectable.filter {
                TrackLanguage.matches($0.languageCode ?? $0.language, main.languageCode ?? main.language)
            }
            return bestByQuality(sameLanguage) ?? main
        }

        // 1. Exact match — honors an explicitly-picked commentary track.
        if let intent {
            if let exact = tracks.first(where: {
                TrackLanguage.matches($0.languageCode ?? $0.language, intent.language)
                    && TrackCodec.matches($0.codec, intent.codec)
                    && $0.channels == intent.channels
            }) {
                return exact
            }
        }

        // 2. Same language, best quality.
        if let intent, !TrackLanguage.normalize(intent.language).isEmpty {
            let sameLanguage = selectable.filter {
                TrackLanguage.matches($0.languageCode ?? $0.language, intent.language)
            }
            if let best = bestByQuality(sameLanguage) {
                return best
            }
        }

        // 3. English, best quality.
        let english = selectable.filter {
            TrackLanguage.normalize($0.languageCode ?? $0.language) == TrackLanguage.english
        }
        if let best = bestByQuality(english) {
            return best
        }

        // 4. File default, else first track.
        if let def = selectable.first(where: { $0.isDefault }) {
            return def
        }
        if let first = selectable.first {
            return first
        }
        // Every track is commentary-flagged (or a false positive). Take what's there.
        return tracks.first(where: { $0.isDefault }) ?? tracks.first
    }

    /// Rank by channel count desc, then codec tier desc, then original order.
    private static func bestByQuality(_ candidates: [MediaTrack]) -> MediaTrack? {
        guard !candidates.isEmpty else { return nil }
        return candidates.enumerated().max { lhs, rhs in
            let lc = lhs.element.channels ?? 0
            let rc = rhs.element.channels ?? 0
            if lc != rc { return lc < rc }
            let lt = TrackCodec.audioTier(lhs.element.codec)
            let rt = TrackCodec.audioTier(rhs.element.codec)
            if lt != rt { return lt < rt }
            // Stable: earlier index wins ties.
            return lhs.offset > rhs.offset
        }?.element
    }
}

// MARK: - Persistence

/// Last-write-wins track memory, per Plex Home profile. A profile that has
/// saved nothing reads the device-wide value (no profile, or from before #432).
enum TrackIntentStore {

    // Current keys
    private static let subtitleKey = "trackIntent.subtitle"
    private static let audioKey = "trackIntent.audio"
    private static let resumeKey = "trackIntent.subtitleResume"
    private static let migratedKey = "trackIntent.migratedFromLegacy"
    private static let preferSRTKey = "trackIntent.preferSRT"

    // Legacy keys (the old SubtitlePreferenceManager / AudioPreferenceManager)
    private static let legacyAudioLanguageKey = "audioPreferenceLanguage"
    private static let legacyAudioJSONKey = "audioPreference"
    private static let legacyAudioMigratedKey = "audioPreferenceMigrated"

    private static let legacySubEnabledKey = "subtitlePreferenceEnabled"
    private static let legacySubLanguageKey = "subtitlePreferenceLanguage"
    private static let legacySubCodecKey = "subtitlePreferenceCodec"
    private static let legacySubHIKey = "subtitlePreferenceHearingImpaired"
    private static let legacySubJSONKey = "subtitlePreference"
    private static let legacySubMigratedKey = "subtitlePreferenceMigrated"

    // Defaults injectable for tests.
    nonisolated(unsafe) static var defaults: UserDefaults = .standard

    // MARK: Profile scoping

    /// Keyed off `selectedPlexUserId`, as `HomeRowSettings` is.
    private static func profileKey(_ base: String) -> String {
        guard let userId = defaults.object(forKey: PlexProfileSession.savedUserIDKey) as? Int else { return base }
        return "\(base)_user_\(userId)"
    }

    /// The profile's value, else the device-wide one. Empty data is a profile's
    /// saved "nothing", so it never falls through.
    private static func storedData(_ base: String) -> Data? {
        migrateLegacyIfNeeded()
        return defaults.data(forKey: profileKey(base)) ?? defaults.data(forKey: base)
    }

    private static func store(_ value: (some Encodable)?, _ base: String) {
        migrateLegacyIfNeeded()
        let key = profileKey(base)
        if let value {
            if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
        } else if key == base {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(Data(), forKey: key)
        }
    }

    // MARK: Subtitle

    /// The stored subtitle intent, or `nil` if the user has never picked one.
    /// `.off` means the user explicitly turned subtitles off.
    static var subtitleIntent: SubtitleIntent? {
        get { storedData(subtitleKey).flatMap { try? JSONDecoder().decode(SubtitleIntent.self, from: $0) } }
        set { store(newValue, subtitleKey) }
    }

    /// The Foreign Audio a player pick displaced, which Off in the player returns to.
    static var subtitleResume: SubtitleIntent? {
        get { storedData(resumeKey).flatMap { try? JSONDecoder().decode(SubtitleIntent.self, from: $0) } }
        set { store(newValue, resumeKey) }
    }

    /// Saves what a player pick leaves behind (the intent and any Foreign Audio it displaced).
    static func savePick(_ track: MediaTrack?, audioLanguage: String?) {
        let saved = SubtitleIntent.afterPick(track, replacing: effectiveSubtitleIntent, resuming: subtitleResume,
                                             audioLanguage: audioLanguage)
        subtitleIntent = saved.intent
        subtitleResume = saved.resume
    }

    /// Settings' Prefer SRT: an SRT track wins over other formats in the chosen language.
    static var prefersSRT: Bool {
        get { storedData(preferSRTKey).flatMap { try? JSONDecoder().decode(Bool.self, from: $0) } ?? false }
        set { store(newValue, preferSRTKey) }
    }

    /// Whether the user has ever explicitly expressed a subtitle intent.
    static var hasSubtitleIntent: Bool {
        storedData(subtitleKey)?.isEmpty == false
    }

    /// What playback resolves against: Foreign Audio in the device's
    /// language when nothing is stored.
    static var effectiveSubtitleIntent: SubtitleIntent {
        effectiveSubtitleIntent(stored: subtitleIntent, captionsAlwaysOn: SystemMediaAccessibility.captionsAlwaysOn)
    }

    /// The system's Closed Captions + SDH turns full subtitles on, SDH first, in the saved language.
    static func effectiveSubtitleIntent(stored: SubtitleIntent?, captionsAlwaysOn: Bool) -> SubtitleIntent {
        guard captionsAlwaysOn else {
            return stored ?? .foreignAudio(language: TrackLanguage.device, hearingImpaired: false)
        }
        return .track(language: stored?.language ?? TrackLanguage.device, forced: false,
                      hearingImpaired: true, codec: nil)
    }

    // MARK: Audio

    static var audioIntent: AudioIntent? {
        get { storedData(audioKey).flatMap { try? JSONDecoder().decode(AudioIntent.self, from: $0) } }
        set { store(newValue, audioKey) }
    }

    /// The audio intent to resolve against, defaulting to English when the
    /// user has never picked anything (matching the old
    /// `AudioPreference.defaultEnglish` behavior).
    static var effectiveAudioIntent: AudioIntent {
        audioIntent ?? AudioIntent(language: TrackLanguage.english)
    }

    // MARK: Migration

    /// One-time migration off the legacy preference keys.
    ///
    /// Legacy subtitle data has NO forced bit — the old Settings picker could
    /// only express a language — so it migrates as `forced: false`. A user who
    /// set "Spanish" in Settings keeps Spanish.
    static func migrateLegacyIfNeeded() {
        guard !defaults.bool(forKey: migratedKey) else { return }
        defaults.set(true, forKey: migratedKey)

        migrateLegacyAudio()
        migrateLegacySubtitle()
        removeLegacyKeys()
    }

    private static func migrateLegacyAudio() {
        // The old manager itself migrated a JSON blob (`audioPreference`) into
        // `audioPreferenceLanguage`. That migration may or may not have run, so
        // read both: individual key first, then the blob.
        var language = defaults.string(forKey: legacyAudioLanguageKey)

        if language == nil,
           let data = defaults.data(forKey: legacyAudioJSONKey),
           let blob = try? JSONDecoder().decode(LegacyAudioBlob.self, from: data) {
            language = blob.languageCode
        }

        guard let language, !language.isEmpty else { return }
        // Language only — the old model stored no codec or channel count.
        if let data = try? JSONEncoder().encode(AudioIntent(language: language)) {
            defaults.set(data, forKey: audioKey)
        }
    }

    private static func migrateLegacySubtitle() {
        var enabled: Bool?
        var language: String?
        var codec: String?
        var hearingImpaired = false

        if defaults.object(forKey: legacySubEnabledKey) != nil
            || defaults.object(forKey: legacySubLanguageKey) != nil
            || defaults.object(forKey: legacySubCodecKey) != nil
            || defaults.object(forKey: legacySubHIKey) != nil {
            enabled = defaults.bool(forKey: legacySubEnabledKey)
            language = defaults.string(forKey: legacySubLanguageKey)
            codec = defaults.string(forKey: legacySubCodecKey)
            hearingImpaired = defaults.bool(forKey: legacySubHIKey)
        } else if let data = defaults.data(forKey: legacySubJSONKey),
                  let blob = try? JSONDecoder().decode(LegacySubtitleBlob.self, from: data) {
            enabled = blob.enabled
            language = blob.languageCode
            codec = blob.codec
            hearingImpaired = blob.preferHearingImpaired
        }

        guard let enabled else { return }

        let intent: SubtitleIntent
        if enabled, let language, !language.isEmpty {
            // Legacy data carries no forced bit; the old picker could only
            // express a language, so it was always a regular track.
            intent = .track(
                language: language,
                forced: false,
                hearingImpaired: hearingImpaired,
                codec: codec
            )
        } else {
            intent = .off
        }

        if let data = try? JSONEncoder().encode(intent) {
            defaults.set(data, forKey: subtitleKey)
        }
    }

    private static func removeLegacyKeys() {
        for key in [
            legacyAudioLanguageKey, legacyAudioJSONKey, legacyAudioMigratedKey,
            legacySubEnabledKey, legacySubLanguageKey, legacySubCodecKey,
            legacySubHIKey, legacySubJSONKey, legacySubMigratedKey
        ] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Test seam: wipe all current + legacy keys.
    static func resetAll() {
        for key in [
            subtitleKey, audioKey, resumeKey, migratedKey, preferSRTKey,
            legacyAudioLanguageKey, legacyAudioJSONKey, legacyAudioMigratedKey,
            legacySubEnabledKey, legacySubLanguageKey, legacySubCodecKey,
            legacySubHIKey, legacySubJSONKey, legacySubMigratedKey
        ] {
            defaults.removeObject(forKey: key)
        }
    }

    // Legacy JSON shapes, kept only so the one-time migration can decode them.
    private struct LegacyAudioBlob: Codable {
        var languageCode: String?
    }

    private struct LegacySubtitleBlob: Codable {
        var enabled: Bool
        var languageCode: String?
        var codec: String?
        var preferHearingImpaired: Bool
    }
}

// MARK: - Starting Tracks

extension TrackIntentResolver {
    /// The server's audio pick from the account's language, followed only while no audio language is
    /// saved (#382). With one saved, its `selected` stream is ignored, as subtitles' is (#636): it can't
    /// tell a pick from the account's auto-select, other apps, or Rivulet's own transcode requests.
    static func plexChosenAudioStreamID(in streams: [PlexStream], hasAudioIntent: Bool) -> Int? {
        guard !hasAudioIntent else { return nil }
        return streams.first { $0.isAudio && $0.selected == true }?.id
    }

    /// The stream ids a title starts on, from the stored intents (the server's audio pick only
    /// while no audio language is saved). The subtitle is the title's own last pick, else the saved choice's (#636).
    /// `audioOverride` is the playing track, carried through a reload of the same title.
    static func startingPlexSelection(streams: [PlexStream], audioOverride: Int? = nil,
                                      titleKey: String? = nil) -> TrackPicks {
        let audio = streams.filter(\.isAudio).map { MediaTrack(from: $0) }
        let subtitles = streams.filter(\.isSubtitle).map { MediaTrack(from: $0) }
        let chosenAudio = audioOverride
            ?? plexChosenAudioStreamID(in: streams, hasAudioIntent: TrackIntentStore.audioIntent != nil)
        let audioID = chosenAudio.flatMap { id in audio.contains { $0.id == id } ? id : nil }
            ?? resolveAudio(intent: TrackIntentStore.effectiveAudioIntent, in: audio)?.id
        let playing = audio.first { $0.id == audioID }
        let subtitle = startingSubtitle(in: subtitles, audioLanguage: playing?.languageCode ?? playing?.language,
                                        titleKey: titleKey)
        return TrackPicks(audio: audioID, subtitle: SubtitlePick(subtitle?.id))
    }

    /// The audio to select once the engine lists its tracks: `opened`, the starting pick the load
    /// opened on, mapped onto the engine's list rather than ranked again (#627). The one exception
    /// is a commentary or description flag the engine reads and Plex can't: the intent then ranks
    /// the engine's list. A `carried` pick is never second-guessed.
    static func engineAudio(opened: MediaTrack?, in tracks: [MediaTrack], carried: Bool = false,
                            intent: AudioIntent = TrackIntentStore.effectiveAudioIntent) -> MediaTrack? {
        if let opened, carried || !(opened.isCommentary || opened.isAudioDescription) { return opened }
        return resolveAudio(intent: intent, in: tracks) ?? opened
    }

    /// The container stream index of the Plex audio stream `id`: the track AetherEngine opens a
    /// file on (`audioSourceStreamIndex`). Its `index`, not its `id`, because a Jellyfin stream's
    /// id is the server's own numbering, offset by any sidecar files.
    static func audioStreamIndex(ofPlexStream id: Int?, in streams: [PlexStream]) -> Int? {
        guard let id else { return nil }
        return streams.first { $0.isAudio && $0.id == id }?.index
    }
}

// MARK: - Settings

/// The subtitle setting as Settings shows it; Forced Only is set only by a player pick.
enum SubtitleMode: String, CaseIterable {
    case foreignAudio = "Foreign Audio", always = "Always", off = "Off", forcedOnly = "Forced Only"

    init(_ intent: SubtitleIntent) {
        switch intent {
        case .off: self = .off
        case .foreignAudio: self = .foreignAudio
        case .track(_, let forced, _, _): self = forced ? .forcedOnly : .always
        }
    }

    /// The modes a picker lists: Forced Only only while it is current.
    static var choices: [SubtitleMode] {
        [.off, .foreignAudio, .always] + (current == .forcedOnly ? [.forcedOnly] : [])
    }

    static var current: SubtitleMode { SubtitleMode(TrackIntentStore.effectiveSubtitleIntent) }

    var title: String {
        switch self {
        case .foreignAudio: return String(localized: "Foreign Audio")
        case .always: return String(localized: "Always")
        case .off: return String(localized: "Off")
        case .forcedOnly: return String(localized: "Forced Only")
        }
    }
}

extension TrackIntentStore {
    /// The subtitle language Settings shows, the device's when nothing names one.
    static var subtitleLanguage: String {
        effectiveSubtitleIntent.language ?? TrackLanguage.device
    }

    static var subtitleSDH: Bool {
        switch effectiveSubtitleIntent {
        case .off: return false
        case .track(_, _, let hi, _), .foreignAudio(_, let hi): return hi
        }
    }

    /// A Settings change: one of mode, language or SDH, keeping the other two.
    static func setSubtitles(mode: SubtitleMode = .current, language: String? = nil, sdh: Bool? = nil) {
        let language = language ?? subtitleLanguage
        let sdh = sdh ?? subtitleSDH
        subtitleResume = nil
        switch mode {
        case .off:
            subtitleIntent = .off
        case .foreignAudio:
            subtitleIntent = .foreignAudio(language: language, hearingImpaired: sdh)
        case .always, .forcedOnly:
            subtitleIntent = .track(language: language, forced: mode == .forcedOnly, hearingImpaired: sdh, codec: nil)
        }
    }
}

extension TrackLanguage {
    /// The Audio Language setting's name for a stored code; nil follows the Plex account.
    static func audioSettingName(_ code: String?) -> String {
        guard let code else { return String(localized: "Plex Account") }
        if code == original { return String(localized: "Original") }
        // An untagged or unknown pick resolves to English (see resolveAudio).
        return isKnown(code) ? displayName(code) : displayName(english)
    }

    /// `choices` in display order.
    static var sortedChoices: [String] { choices.sorted { displayName($0) < displayName($1) } }
}

// MARK: - Per-Title Pick

/// The subtitle track picked in the player for one title, found again when the title reopens.
/// Track ids differ between the server's list and the engine's, so it is kept as the track's
/// shape plus its place among the title's tracks of that shape.
struct TitleSubtitlePick: Codable, Equatable {
    let language: String
    let codec: String
    let forced: Bool
    let hearingImpaired: Bool
    /// Which of the title's tracks with this shape, counted from 0.
    let ordinal: Int
    var savedAt: Date = Date()

    init?(track: MediaTrack, in tracks: [MediaTrack]) {
        let twins = tracks.filter { Self.sameShape($0, track) }
        guard let ordinal = twins.firstIndex(where: { $0.id == track.id }) else { return nil }
        language = TrackLanguage.normalize(track.languageCode ?? track.language)
        codec = TrackCodec.normalize(track.codec)
        forced = track.isForced
        hearingImpaired = track.isHearingImpaired
        self.ordinal = ordinal
    }

    /// The track this pick names in `tracks`, if the title still has it.
    func track(in tracks: [MediaTrack]) -> MediaTrack? {
        let twins = tracks.filter {
            TrackLanguage.normalize($0.languageCode ?? $0.language) == language
                && TrackCodec.normalize($0.codec) == codec
                && $0.isForced == forced && $0.isHearingImpaired == hearingImpaired
        }
        return twins.indices.contains(ordinal) ? twins[ordinal] : nil
    }

    private static func sameShape(_ a: MediaTrack, _ b: MediaTrack) -> Bool {
        TrackLanguage.normalize(a.languageCode ?? a.language) == TrackLanguage.normalize(b.languageCode ?? b.language)
            && TrackCodec.normalize(a.codec) == TrackCodec.normalize(b.codec)
            && a.isForced == b.isForced && a.isHearingImpaired == b.isHearingImpaired
    }
}

extension TrackIntentStore {
    private static let titlePicksKey = "trackIntent.titleSubtitlePicks"
    /// The most titles remembered; the oldest picks go first.
    static let titlePicksLimit = 500

    private static var titlePicks: [String: TitleSubtitlePick] {
        get {
            defaults.data(forKey: profileKey(titlePicksKey))
                .flatMap { try? JSONDecoder().decode([String: TitleSubtitlePick].self, from: $0) } ?? [:]
        }
        set {
            var picks = newValue
            if picks.count > titlePicksLimit {
                for key in picks.sorted(by: { $0.value.savedAt < $1.value.savedAt })
                    .prefix(picks.count - titlePicksLimit).map(\.key) {
                    picks.removeValue(forKey: key)
                }
            }
            defaults.set(try? JSONEncoder().encode(picks), forKey: profileKey(titlePicksKey))
        }
    }

    /// The subtitle track picked for the title `key` last time it played, if it still has it.
    static func titleSubtitlePick(forKey key: String, in tracks: [MediaTrack]) -> MediaTrack? {
        titlePicks[key]?.track(in: tracks)
    }

    /// The key a title's pick is kept under, shared by every player (and the subtitle delay).
    static func titleKey(ratingKey: String?) -> String? {
        ratingKey.map { "plex:\($0)" }
    }

    /// Remembers a player pick for the title `key`, after `savePick`, only where it overrides what
    /// the saved rules would choose. Off, or a pick the rules make anyway, forgets it.
    static func saveTitleSubtitlePick(_ track: MediaTrack?, in tracks: [MediaTrack], forKey key: String?,
                                      audioLanguage: String?) {
        guard let key else { return }
        let ruled = TrackIntentResolver.resolveSubtitle(intent: effectiveSubtitleIntent, in: tracks,
                                                        audioLanguage: audioLanguage)
        var picks = titlePicks
        picks[key] = track.flatMap { $0.id == ruled?.id ? nil : TitleSubtitlePick(track: $0, in: tracks) }
        titlePicks = picks
    }

    /// Forgets the title `key`'s pick, so the saved rules decide when it reopens.
    static func forgetTitleSubtitlePick(forKey key: String?) {
        guard let key else { return }
        var picks = titlePicks
        picks[key] = nil
        titlePicks = picks
    }

    static func resetTitleSubtitlePicks() {
        defaults.removeObject(forKey: profileKey(titlePicksKey))
        defaults.removeObject(forKey: titlePicksKey)
    }
}

extension TrackIntentResolver {
    /// Whether the saved settings let a title's own pick stand: never with subtitles Off, only a
    /// forced track under Forced Only, and only an SDH track while the system's Closed Captions + SDH is on.
    static func allowsTitlePick(_ track: MediaTrack, intent: SubtitleIntent = TrackIntentStore.effectiveSubtitleIntent,
                                captionsAlwaysOn: Bool = SystemMediaAccessibility.captionsAlwaysOn) -> Bool {
        if captionsAlwaysOn && !track.isHearingImpaired { return false }
        switch intent {
        case .off: return false
        case .track(_, true, _, _): return track.isForced
        case .track, .foreignAudio: return true
        }
    }

    /// The subtitle a title starts on: its own last pick where the settings allow it, else the saved rules.
    static func startingSubtitle(in tracks: [MediaTrack], audioLanguage: String?, titleKey: String?) -> MediaTrack? {
        if let titleKey, let pick = TrackIntentStore.titleSubtitlePick(forKey: titleKey, in: tracks),
           allowsTitlePick(pick) {
            return pick
        }
        return resolveSubtitle(intent: TrackIntentStore.effectiveSubtitleIntent, in: tracks, audioLanguage: audioLanguage)
    }
}
