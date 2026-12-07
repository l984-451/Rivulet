// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  TrackPreferenceTests.swift
//  RivuletTests
//
//  Unit tests for the global track-memory model (TrackIntent.swift):
//  SubtitleIntent / AudioIntent resolution, commentary exclusion, and the
//  one-time migration off the legacy preference keys.
//

import XCTest
@testable import Rivulet

final class TrackPreferenceTests: XCTestCase {

    func test_deviceLanguage_followsSystemList() {
        XCTAssertEqual(TrackLanguage.language(fromPreferred: ["fr-CA", "en"]), "fra")
        XCTAssertEqual(TrackLanguage.language(fromPreferred: ["de-DE"]), "deu")
        XCTAssertEqual(TrackLanguage.language(fromPreferred: []), "eng")
    }

    private var suiteName: String!
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "TrackIntentTests.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
        TrackIntentStore.defaults = testDefaults
        TrackIntentStore.resetAll()
        TrackIntentStore.resetTitleSubtitlePicks()
    }

    override func tearDown() {
        testDefaults.removePersistentDomain(forName: suiteName)
        TrackIntentStore.defaults = .standard
        super.tearDown()
    }

    // MARK: - Helpers

    private func sub(
        _ id: Int,
        lang: String?,
        forced: Bool = false,
        hi: Bool = false,
        codec: String? = "srt",
        name: String? = nil
    ) -> MediaTrack {
        MediaTrack(
            id: id,
            name: name ?? "Subtitle \(id)",
            languageCode: lang,
            codec: codec,
            isForced: forced,
            isHearingImpaired: hi
        )
    }

    private func audio(
        _ id: Int,
        lang: String?,
        codec: String? = "ac3",
        channels: Int? = 2,
        isDefault: Bool = false,
        name: String = "Audio",
        extended: String? = nil
    ) -> MediaTrack {
        MediaTrack(
            id: id,
            name: name,
            languageCode: lang,
            codec: codec,
            isDefault: isDefault,
            extendedDisplayTitle: extended,
            channels: channels
        )
    }

    // MARK: - Prefer SRT

    /// Danish PGS listed first, Danish SRT second: the setting picks the SRT one under Foreign Audio.
    func testPreferSRTPicksSRTUnderForeignAudio() {
        let tracks = [sub(1, lang: "dan", codec: "pgs"), sub(2, lang: "dan", codec: "subrip"), sub(3, lang: "eng")]
        let intent = SubtitleIntent.foreignAudio(language: "dan", hearingImpaired: false)
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks, audioLanguage: "eng",
                                                           prefersSRT: false)?.id, 1)
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks, audioLanguage: "eng",
                                                           prefersSRT: true)?.id, 2)
    }

    /// The setting outranks the format of the last pick.
    func testPreferSRTOutranksRememberedCodec() {
        let tracks = [sub(1, lang: "dan", codec: "pgs"), sub(2, lang: "dan", codec: "srt")]
        let intent = SubtitleIntent.track(language: "dan", forced: false, hearingImpaired: false, codec: "pgs")
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks, prefersSRT: false)?.id, 1)
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks, prefersSRT: true)?.id, 2)
    }

    /// Never at the cost of the language, and SDH still comes before the format.
    func testPreferSRTKeepsLanguageAndSDHFirst() {
        let intent = SubtitleIntent.track(language: "dan", forced: false, hearingImpaired: true, codec: nil)
        let tracks = [sub(1, lang: "eng", codec: "srt"), sub(2, lang: "dan", hi: true, codec: "pgs"),
                      sub(3, lang: "dan", codec: "srt")]
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks, prefersSRT: true)?.id, 2)
        XCTAssertNil(TrackIntentResolver.resolveSubtitle(
            intent: .track(language: "dan", forced: false, hearingImpaired: false, codec: nil),
            in: [sub(1, lang: "eng", codec: "srt")], prefersSRT: true))
    }

    /// With no SDH match, an SRT track still wins the language-only tier.
    func testPreferSRTWithoutSDHMatch() {
        let intent = SubtitleIntent.track(language: "dan", forced: false, hearingImpaired: true, codec: nil)
        let tracks = [sub(1, lang: "dan", codec: "pgs"), sub(2, lang: "dan", codec: "srt")]
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks, prefersSRT: true)?.id, 2)
    }

    func testPreferSRTIsStoredAndOffByDefault() {
        XCTAssertFalse(TrackIntentStore.prefersSRT)
        TrackIntentStore.prefersSRT = true
        XCTAssertTrue(TrackIntentStore.prefersSRT)
        let tracks = [sub(1, lang: "dan", codec: "pgs"), sub(2, lang: "dan", codec: "srt")]
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(
            intent: .foreignAudio(language: "dan", hearingImpaired: false), in: tracks, audioLanguage: "eng")?.id, 2)
    }

    // MARK: - Per-title pick

    /// The second of two Danish SRT tracks, picked on a title, is found again when it reopens,
    /// even with the engine numbering the tracks differently.
    func testTitlePickFindsSameTrackAgain() {
        let plex = [sub(10, lang: "dan", codec: "srt"), sub(11, lang: "dan", codec: "srt"), sub(12, lang: "eng")]
        TrackIntentStore.saveTitleSubtitlePick(plex[1], in: plex, forKey: "plex:1", audioLanguage: "eng")
        let engine = [sub(3, lang: "da", codec: "subrip"), sub(4, lang: "da", codec: "subrip"), sub(5, lang: "en")]
        XCTAssertEqual(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: engine)?.id, 4)
        XCTAssertNil(TrackIntentStore.titleSubtitlePick(forKey: "plex:2", in: engine))
    }

    /// A pick the saved rules make anyway pins nothing.
    func testTitlePickSavedOnlyWhenItOverridesTheRules() {
        TrackIntentStore.subtitleIntent = .foreignAudio(language: "dan", hearingImpaired: false)
        let tracks = [sub(1, lang: "dan"), sub(2, lang: "dan")]
        TrackIntentStore.saveTitleSubtitlePick(tracks[0], in: tracks, forKey: "plex:1", audioLanguage: "eng")
        XCTAssertNil(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: tracks))
        TrackIntentStore.saveTitleSubtitlePick(tracks[1], in: tracks, forKey: "plex:1", audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: tracks)?.id, 2)
        XCTAssertEqual(TrackIntentResolver.startingSubtitle(in: tracks, audioLanguage: "eng", titleKey: "plex:1")?.id, 2)
    }

    /// Settings still decide: Off, Forced Only and the system's Closed Captions + SDH.
    func testTitlePickYieldsToSettings() {
        let full = sub(2, lang: "dan")
        XCTAssertFalse(TrackIntentResolver.allowsTitlePick(full, intent: .off, captionsAlwaysOn: false))
        XCTAssertFalse(TrackIntentResolver.allowsTitlePick(
            full, intent: .track(language: "dan", forced: true, hearingImpaired: false, codec: nil), captionsAlwaysOn: false))
        XCTAssertFalse(TrackIntentResolver.allowsTitlePick(
            full, intent: .foreignAudio(language: "dan", hearingImpaired: false), captionsAlwaysOn: true))
        XCTAssertTrue(TrackIntentResolver.allowsTitlePick(
            full, intent: .foreignAudio(language: "dan", hearingImpaired: false), captionsAlwaysOn: false))

        let tracks = [sub(1, lang: "dan"), full]
        TrackIntentStore.subtitleIntent = .foreignAudio(language: "dan", hearingImpaired: false)
        TrackIntentStore.saveTitleSubtitlePick(full, in: tracks, forKey: "plex:1", audioLanguage: "eng")
        TrackIntentStore.subtitleIntent = .off
        if !SystemMediaAccessibility.captionsAlwaysOn {
            XCTAssertNil(TrackIntentResolver.startingSubtitle(in: tracks, audioLanguage: "eng", titleKey: "plex:1"))
        }
    }

    /// One Plex Home profile's pick doesn't start another profile on that track.
    func testTitlePickIsPerProfile() {
        let tracks = [sub(1, lang: "dan"), sub(2, lang: "dan")]
        selectProfile(1)
        TrackIntentStore.saveTitleSubtitlePick(tracks[1], in: tracks, forKey: "plex:1", audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: tracks)?.id, 2)
        selectProfile(2)
        XCTAssertNil(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: tracks))
        selectProfile(1)
        XCTAssertEqual(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: tracks)?.id, 2)
        selectProfile(nil)
    }

    func testTitlePickOffForgetsAndMissingTrackIsNil() {
        let tracks = [sub(1, lang: "dan"), sub(2, lang: "dan", hi: true)]
        TrackIntentStore.saveTitleSubtitlePick(tracks[1], in: tracks, forKey: "plex:1", audioLanguage: "eng")
        XCTAssertNil(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: [sub(1, lang: "dan")]))
        TrackIntentStore.saveTitleSubtitlePick(nil, in: tracks, forKey: "plex:1", audioLanguage: "eng")
        XCTAssertNil(TrackIntentStore.titleSubtitlePick(forKey: "plex:1", in: tracks))
    }

    // MARK: - Subtitle resolution table

    /// Stored ENG forced + title has ENG forced → ENG forced.
    func testSubtitleForcedIntentMatchesForcedTrack() {
        let tracks = [
            sub(1, lang: "eng", forced: false),
            sub(2, lang: "eng", forced: true)
        ]
        let intent = SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: false, codec: "srt")

        let result = TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)

        XCTAssertEqual(result?.id, 2)
        XCTAssertTrue(result?.isForced ?? false)
    }

    /// Stored ENG forced + title has ENG regular only → Off.
    /// AND the stored intent must survive untouched.
    func testSubtitleForcedIntentWithNoForcedTrackResolvesOffAndKeepsIntent() {
        TrackIntentStore.subtitleIntent = .track(
            language: "eng", forced: true, hearingImpaired: false, codec: "srt"
        )

        let tracks = [
            sub(1, lang: "eng", forced: false),
            sub(2, lang: "spa", forced: false)
        ]

        let intent = TrackIntentStore.subtitleIntent!
        let result = TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)

        // Applied: Off. Never promoted to the full English caption track.
        XCTAssertNil(result)

        // Stored intent is NOT overwritten — it re-engages on the next title
        // that ships a forced English track.
        XCTAssertEqual(
            TrackIntentStore.subtitleIntent,
            .track(language: "eng", forced: true, hearingImpaired: false, codec: "srt")
        )
    }

    /// Stored ENG regular + title has ENG regular → ENG regular.
    func testSubtitleRegularIntentMatchesRegularTrack() {
        let tracks = [
            sub(1, lang: "eng", forced: true),
            sub(2, lang: "eng", forced: false)
        ]
        let intent = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: "srt")

        let result = TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)

        XCTAssertEqual(result?.id, 2)
        XCTAssertFalse(result?.isForced ?? true)
    }

    /// Stored ENG regular + title has ENG forced only → the forced track (#425), intent kept.
    func testSubtitleRegularIntentWithOnlyForcedTrackFallsBackToForced() {
        TrackIntentStore.subtitleIntent = .track(
            language: "eng", forced: false, hearingImpaired: false, codec: "srt"
        )

        let tracks = [sub(1, lang: "eng", forced: true), sub(2, lang: "fra", forced: false)]

        let result = TrackIntentResolver.resolveSubtitle(
            intent: TrackIntentStore.subtitleIntent!, in: tracks
        )

        XCTAssertEqual(result?.id, 1)
        XCTAssertEqual(
            TrackIntentStore.subtitleIntent,
            .track(language: "eng", forced: false, hearingImpaired: false, codec: "srt")
        )
    }

    /// Off + anything → Off.
    func testSubtitleOffIntentAlwaysResolvesOff() {
        let tracks = [
            sub(1, lang: "eng", forced: false),
            sub(2, lang: "eng", forced: true)
        ]

        XCTAssertNil(TrackIntentResolver.resolveSubtitle(intent: .off, in: tracks))
    }

    /// Language mismatch → Off, not "first available".
    func testSubtitleIntentWithNoLanguageMatchResolvesOff() {
        let tracks = [
            sub(1, lang: "fra"),
            sub(2, lang: "deu")
        ]
        let intent = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: "srt")

        XCTAssertNil(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks))
    }

    // MARK: - Subtitle match ladder

    func testSubtitleExactMatchLanguageForcedHICodec() {
        let tracks = [
            sub(1, lang: "eng", forced: true, hi: false, codec: "srt"),
            sub(2, lang: "eng", forced: true, hi: true, codec: "srt"),
            sub(3, lang: "eng", forced: true, hi: true, codec: "pgs")
        ]
        let intent = SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: true, codec: "pgs")

        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)?.id, 3)
    }

    func testSubtitleFallsBackToLanguageForcedHIWhenCodecAbsent() {
        let tracks = [
            sub(1, lang: "eng", forced: true, hi: false, codec: "srt"),
            sub(2, lang: "eng", forced: true, hi: true, codec: "srt")
        ]
        // Wants ASS, which doesn't exist. Falls to language + forced + HI.
        let intent = SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: true, codec: "ass")

        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)?.id, 2)
    }

    func testSubtitleFallsBackToLanguageForcedOnly() {
        let tracks = [
            sub(1, lang: "eng", forced: true, hi: false, codec: "srt")
        ]
        // Wants HI + ASS; neither exists. Language + forced still matches.
        let intent = SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: true, codec: "ass")

        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)?.id, 1)
    }

    /// Language codes are inconsistent across sources ("en" vs "eng").
    func testSubtitleLanguageNormalization() {
        let tracks = [sub(1, lang: "en", forced: true)]
        let intent = SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: false, codec: nil)

        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)?.id, 1)
    }

    /// Plex says "subrip", FFmpeg says "srt" — same codec.
    func testSubtitleCodecNormalization() {
        let tracks = [sub(1, lang: "eng", forced: false, hi: false, codec: "subrip")]
        let intent = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: "srt")

        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: tracks)?.id, 1)
    }

    /// The original bug: SubtitleIntent(from:) must carry the forced bit.
    func testSubtitleIntentFromTrackCarriesForcedBit() {
        let track = sub(7, lang: "eng", forced: true, hi: false, codec: "srt")

        XCTAssertEqual(
            SubtitleIntent(from: track),
            .track(language: "eng", forced: true, hearingImpaired: false, codec: "srt")
        )
    }

    // MARK: - Plex per-item selected stream vs stored intent

    /// The build-66 regression: an item whose Plex metadata carries a
    // MARK: - Audio resolution

    func testAudioReturnsNilForEmptyTracks() {
        XCTAssertNil(TrackIntentResolver.resolveAudio(
            intent: AudioIntent(language: "eng"), in: []
        ))
    }

    /// Tier 1: exact language + codec + channels wins over a "better" track.
    func testAudioExactMatchWins() {
        let tracks = [
            audio(1, lang: "eng", codec: "truehd", channels: 8),
            audio(2, lang: "eng", codec: "ac3", channels: 2)
        ]
        let intent = AudioIntent(language: "eng", codec: "ac3", channels: 2)

        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: intent, in: tracks)?.id, 2)
    }

    /// Tier 2: same language, best quality (channels desc, then codec tier).
    func testAudioSameLanguageBestQuality() {
        let tracks = [
            audio(1, lang: "spa", codec: "aac", channels: 2),
            audio(2, lang: "spa", codec: "ac3", channels: 6),
            audio(3, lang: "spa", codec: "truehd", channels: 8),
            audio(4, lang: "eng", codec: "truehd", channels: 8)
        ]
        // Exact (dts/6) doesn't exist → same-language best quality.
        let intent = AudioIntent(language: "spa", codec: "dts", channels: 6)

        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: intent, in: tracks)?.id, 3)
    }

    /// Codec tier breaks channel ties: TrueHD 5.1 beats AAC 5.1.
    func testAudioCodecTierBreaksChannelTie() {
        let tracks = [
            audio(1, lang: "eng", codec: "aac", channels: 6),
            audio(2, lang: "eng", codec: "truehd", channels: 6),
            audio(3, lang: "eng", codec: "ac3", channels: 6)
        ]
        let intent = AudioIntent(language: "eng", codec: nil, channels: nil)

        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: intent, in: tracks)?.id, 2)
    }

    /// Tier 3: preferred language absent → best English.
    func testAudioFallsBackToEnglish() {
        let tracks = [
            audio(1, lang: "eng", codec: "ac3", channels: 2),
            audio(2, lang: "eng", codec: "truehd", channels: 8),
            audio(3, lang: "fra", codec: "truehd", channels: 8)
        ]
        let intent = AudioIntent(language: "jpn")

        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: intent, in: tracks)?.id, 2)
    }

    func testAudioEnglishFallbackAcceptsVariousLanguageCodes() {
        let intent = AudioIntent(language: "jpn")

        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(
                intent: intent, in: [audio(1, lang: "en", channels: 6)]
            )?.id, 1
        )
        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(
                intent: intent, in: [audio(1, lang: "English", channels: 6)]
            )?.id, 1
        )
    }

    /// Tier 4: no preferred language, no English → file default.
    func testAudioFallsBackToFileDefault() {
        let tracks = [
            audio(1, lang: "fra", channels: 6),
            audio(2, lang: "deu", channels: 6, isDefault: true)
        ]
        let intent = AudioIntent(language: "jpn")

        let result = TrackIntentResolver.resolveAudio(intent: intent, in: tracks)
        XCTAssertEqual(result?.id, 2)
        XCTAssertTrue(result?.isDefault ?? false)
    }

    /// Tier 4b: no default either → first track.
    func testAudioFallsBackToFirstTrack() {
        let tracks = [
            audio(1, lang: "fra", channels: 6),
            audio(2, lang: "deu", channels: 6)
        ]
        let intent = AudioIntent(language: "jpn")

        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: intent, in: tracks)?.id, 1)
    }

    func testAudioIntentFromTrackCapturesCodecAndChannels() {
        let track = audio(9, lang: "jpn", codec: "eac3", channels: 6)

        XCTAssertEqual(
            AudioIntent(from: track),
            AudioIntent(language: "jpn", codec: "eac3", channels: 6)
        )
    }

    // MARK: - Commentary exclusion

    /// The real latent bug: max-by-channels would pick a 5.1 commentary track
    /// over the 5.1 main mix.
    func testCommentaryNeverAutoSelectedOverMainMix() {
        let tracks = [
            audio(1, lang: "eng", codec: "ac3", channels: 6, name: "English"),
            audio(2, lang: "eng", codec: "ac3", channels: 6,
                  name: "Commentary", extended: "English (AC3 5.1) - Director's Commentary")
        ]
        // No stored intent shape matches exactly → auto tiers.
        let intent = AudioIntent(language: "eng")

        let result = TrackIntentResolver.resolveAudio(intent: intent, in: tracks)

        XCTAssertEqual(result?.id, 1)
    }

    /// Even a *higher quality* commentary track is not auto-selected.
    func testHigherQualityCommentaryStillNotAutoSelected() {
        let tracks = [
            audio(1, lang: "eng", codec: "ac3", channels: 6, name: "Main"),
            audio(2, lang: "eng", codec: "truehd", channels: 8,
                  name: "Commentary", extended: "English TrueHD 7.1 Audio Commentary")
        ]

        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(intent: AudioIntent(language: "eng"), in: tracks)?.id,
            1
        )
    }

    func testAudioDescriptionNotAutoSelected() {
        let tracks = [
            audio(1, lang: "eng", codec: "ac3", channels: 2,
                  name: "AD", extended: "English - Audio Description"),
            audio(2, lang: "eng", codec: "ac3", channels: 2, name: "English")
        ]

        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(intent: AudioIntent(language: "eng"), in: tracks)?.id,
            2
        )
    }

    func testCommentaryExcludedFromEnglishFallbackTier() {
        let tracks = [
            audio(1, lang: "eng", codec: "truehd", channels: 8,
                  name: "Commentary", extended: "Director's Commentary"),
            audio(2, lang: "eng", codec: "ac3", channels: 2, name: "English")
        ]

        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(intent: AudioIntent(language: "jpn"), in: tracks)?.id,
            2
        )
    }

    func testCommentaryExcludedFromFileDefaultTier() {
        let tracks = [
            audio(1, lang: "fra", codec: "ac3", channels: 6, isDefault: true,
                  name: "Commentary", extended: "French Commentary"),
            audio(2, lang: "deu", codec: "ac3", channels: 6, name: "German")
        ]

        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(intent: AudioIntent(language: "jpn"), in: tracks)?.id,
            2
        )
    }

    /// An explicitly-picked commentary track IS restored — tier 1 exact match.
    func testExplicitlyPickedCommentaryIsRestored() {
        let tracks = [
            audio(1, lang: "eng", codec: "ac3", channels: 6, name: "English"),
            audio(2, lang: "eng", codec: "eac3", channels: 2,
                  name: "Commentary", extended: "English (EAC3 Stereo) - Director's Commentary")
        ]
        let intent = AudioIntent(from: tracks[1])

        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: intent, in: tracks)?.id, 2)
    }

    /// If literally every track looks like commentary, still return something.
    func testAllCommentaryTracksStillReturnsATrack() {
        let tracks = [
            audio(1, lang: "eng", channels: 2, name: "Commentary A"),
            audio(2, lang: "eng", channels: 2, isDefault: true, name: "Commentary B")
        ]

        XCTAssertEqual(
            TrackIntentResolver.resolveAudio(intent: AudioIntent(language: "spa"), in: tracks)?.id,
            2
        )
    }

    func testCommentaryDetectionKeywords() {
        for title in [
            "Director's Commentary",
            "Audio Commentary",
            "English - Audio Description",
            "Descriptive Audio",
            "Described Video",
            "Narration Track"
        ] {
            let track = audio(1, lang: "eng", extended: title)
            XCTAssertTrue(
                TrackCommentary.isCommentaryOrDescription(track),
                "Expected '\(title)' to be detected as commentary/description"
            )
        }

        XCTAssertFalse(
            TrackCommentary.isCommentaryOrDescription(
                audio(1, lang: "eng", extended: "English (TrueHD 7.1)")
            )
        )
    }

    // MARK: - Persistence

    func testNoStoredIntentByDefault() {
        XCTAssertNil(TrackIntentStore.subtitleIntent)
        XCTAssertFalse(TrackIntentStore.hasSubtitleIntent)
        XCTAssertNil(TrackIntentStore.audioIntent)
        XCTAssertEqual(TrackIntentStore.effectiveAudioIntent, AudioIntent(language: "eng"))
    }

    func testSubtitleIntentRoundTrips() {
        let intent = SubtitleIntent.track(language: "spa", forced: true, hearingImpaired: true, codec: "pgs")
        TrackIntentStore.subtitleIntent = intent

        XCTAssertEqual(TrackIntentStore.subtitleIntent, intent)
        XCTAssertTrue(TrackIntentStore.hasSubtitleIntent)
    }

    func testExplicitOffIsDistinctFromNoIntent() {
        TrackIntentStore.subtitleIntent = .off

        XCTAssertEqual(TrackIntentStore.subtitleIntent, .off)
        XCTAssertTrue(TrackIntentStore.hasSubtitleIntent)
    }

    func testAudioIntentRoundTrips() {
        let intent = AudioIntent(language: "jpn", codec: "flac", channels: 2)
        TrackIntentStore.audioIntent = intent

        XCTAssertEqual(TrackIntentStore.audioIntent, intent)
    }

    // MARK: - Per profile

    private func selectProfile(_ id: Int?) {
        if let id {
            testDefaults.set(id, forKey: PlexProfileSession.savedUserIDKey)
        } else {
            testDefaults.removeObject(forKey: PlexProfileSession.savedUserIDKey)
        }
    }

    /// Each Plex Home profile keeps its own choice (#432).
    func testProfilesKeepSeparateIntents() {
        selectProfile(1)
        TrackIntentStore.subtitleIntent = .off
        selectProfile(2)
        let always = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        TrackIntentStore.subtitleIntent = always

        XCTAssertEqual(TrackIntentStore.subtitleIntent, always)
        selectProfile(1)
        XCTAssertEqual(TrackIntentStore.subtitleIntent, .off)
    }

    /// A profile that has saved nothing reads the device-wide value, which its picks never change.
    func testProfileInheritsDeviceIntentUntilItPicks() {
        let foreign = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        TrackIntentStore.subtitleIntent = foreign
        selectProfile(1)
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreign)

        TrackIntentStore.subtitleIntent = .off
        selectProfile(nil)
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreign)
    }

    /// A profile's "follow the account" audio (nil) does not fall back to the device's language.
    func testProfileNilAudioDoesNotInheritDevice() {
        TrackIntentStore.audioIntent = AudioIntent(language: "jpn")
        selectProfile(1)
        TrackIntentStore.audioIntent = nil

        XCTAssertNil(TrackIntentStore.audioIntent)
        selectProfile(nil)
        XCTAssertEqual(TrackIntentStore.audioIntent, AudioIntent(language: "jpn"))
    }

    // MARK: - Migration

    func testMigratesLegacyAudioLanguageKey() {
        testDefaults.set("spa", forKey: "audioPreferenceLanguage")

        XCTAssertEqual(TrackIntentStore.audioIntent, AudioIntent(language: "spa"))
        // Legacy key removed.
        XCTAssertNil(testDefaults.string(forKey: "audioPreferenceLanguage"))
    }

    func testMigratesLegacyAudioJSONBlob() {
        let blob = ["languageCode": "fra"]
        testDefaults.set(try! JSONEncoder().encode(blob), forKey: "audioPreference")

        XCTAssertEqual(TrackIntentStore.audioIntent, AudioIntent(language: "fra"))
        XCTAssertNil(testDefaults.data(forKey: "audioPreference"))
    }

    func testMigratesLegacySubtitleIndividualKeys() {
        testDefaults.set(true, forKey: "subtitlePreferenceEnabled")
        testDefaults.set("spa", forKey: "subtitlePreferenceLanguage")
        testDefaults.set("srt", forKey: "subtitlePreferenceCodec")
        testDefaults.set(false, forKey: "subtitlePreferenceHearingImpaired")

        // Old data has no forced bit — migrates as forced: false.
        XCTAssertEqual(
            TrackIntentStore.subtitleIntent,
            .track(language: "spa", forced: false, hearingImpaired: false, codec: "srt")
        )
        XCTAssertNil(testDefaults.object(forKey: "subtitlePreferenceEnabled"))
        XCTAssertNil(testDefaults.string(forKey: "subtitlePreferenceLanguage"))
    }

    func testMigratesLegacySubtitleDisabledAsOff() {
        testDefaults.set(false, forKey: "subtitlePreferenceEnabled")
        testDefaults.set("eng", forKey: "subtitlePreferenceLanguage")

        XCTAssertEqual(TrackIntentStore.subtitleIntent, .off)
    }

    func testMigratesLegacySubtitleJSONBlob() {
        struct LegacyBlob: Encodable {
            let enabled: Bool
            let languageCode: String?
            let codec: String?
            let preferHearingImpaired: Bool
        }
        let blob = LegacyBlob(enabled: true, languageCode: "deu", codec: "ass", preferHearingImpaired: true)
        testDefaults.set(try! JSONEncoder().encode(blob), forKey: "subtitlePreference")

        XCTAssertEqual(
            TrackIntentStore.subtitleIntent,
            .track(language: "deu", forced: false, hearingImpaired: true, codec: "ass")
        )
        XCTAssertNil(testDefaults.data(forKey: "subtitlePreference"))
    }

    func testMigrationRunsOnlyOnce() {
        testDefaults.set("spa", forKey: "audioPreferenceLanguage")
        XCTAssertEqual(TrackIntentStore.audioIntent, AudioIntent(language: "spa"))

        // User then picks Japanese in the player.
        TrackIntentStore.audioIntent = AudioIntent(language: "jpn", codec: "flac", channels: 2)

        // A resurrected legacy key must not clobber the new intent.
        testDefaults.set("fra", forKey: "audioPreferenceLanguage")

        XCTAssertEqual(
            TrackIntentStore.audioIntent,
            AudioIntent(language: "jpn", codec: "flac", channels: 2)
        )
    }

    func testMigrationWithNoLegacyDataLeavesNoIntent() {
        TrackIntentStore.migrateLegacyIfNeeded()

        XCTAssertNil(TrackIntentStore.subtitleIntent)
        XCTAssertNil(TrackIntentStore.audioIntent)
    }

    // MARK: - Foreign Audio

    private var englishFilmSubs: [MediaTrack] {
        [sub(1, lang: "eng"), sub(2, lang: "eng", forced: true), sub(3, lang: "spa")]
    }

    func testForeignAudioShowsFullSubtitlesOverForeignAudio() {
        let intent = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: englishFilmSubs, audioLanguage: "jpn")?.id, 1)
    }

    func testForeignAudioShowsOnlyForcedOverNativeAudio() {
        let intent = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertEqual(TrackIntentResolver.resolveSubtitle(intent: intent, in: englishFilmSubs, audioLanguage: "en")?.id, 2)
        XCTAssertNil(TrackIntentResolver.resolveSubtitle(intent: intent, in: [sub(1, lang: "eng")], audioLanguage: "eng"))
    }

    func testForeignAudioTreatsUntaggedAudioAsNative() {
        let intent = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertNil(TrackIntentResolver.resolveSubtitle(intent: intent, in: [sub(1, lang: "eng")], audioLanguage: "und"))
        XCTAssertNil(TrackIntentResolver.resolveSubtitle(intent: intent, in: [sub(1, lang: "eng")], audioLanguage: nil))
    }

    func testNothingStoredMeansForeignAudio() {
        guard case .foreignAudio = TrackIntentStore.effectiveSubtitleIntent else {
            return XCTFail("default should be Foreign Audio")
        }
    }

    func testPickKeepsForeignAudioWhenItFitsTheMode() {
        let current = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertEqual(SubtitleIntent.afterPick(sub(1, lang: "eng", hi: true), replacing: current, audioLanguage: "jpn"),
                       .foreignAudio(language: "eng", hearingImpaired: true))
        XCTAssertEqual(SubtitleIntent.afterPick(sub(2, lang: "eng", forced: true), replacing: current, audioLanguage: "eng"),
                       .foreignAudio(language: "eng", hearingImpaired: false))
    }

    func testPickOfFullSubtitlesOverNativeAudioMeansAlways() {
        let current = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertEqual(SubtitleIntent.afterPick(sub(1, lang: "eng"), replacing: current, audioLanguage: "eng"),
                       .track(language: "eng", forced: false, hearingImpaired: false, codec: "srt"))
    }

    /// Off under Foreign Audio covers the title, not the mode (#432).
    func testOffPickKeepsForeignAudio() {
        let current = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertEqual(SubtitleIntent.afterPick(nil, replacing: current, audioLanguage: "jpn"), current)
        let always = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        XCTAssertEqual(SubtitleIntent.afterPick(nil, replacing: always, audioLanguage: "jpn"), .off)
    }

    private let foreignEng = SubtitleIntent.foreignAudio(language: "eng", hearingImpaired: false)

    /// The forum report: Foreign Audio, a track on, then Off, must end on Foreign Audio.
    func testOffAfterADisplacingPickReturnsToForeignAudio() {
        TrackIntentStore.subtitleIntent = foreignEng
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "eng")
        XCTAssertEqual(SubtitleMode.current, .always)
        TrackIntentStore.savePick(nil, audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreignEng)
        XCTAssertEqual(SubtitleMode.current, .foreignAudio)
        XCTAssertNil(TrackIntentStore.subtitleResume)
    }

    /// The pick and the Off can be in different titles, with another pick between.
    func testOffTitlesLaterStillReturnsToForeignAudio() {
        TrackIntentStore.subtitleIntent = foreignEng
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "eng")
        TrackIntentStore.savePick(sub(2, lang: "fra"), audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleResume, foreignEng)
        TrackIntentStore.savePick(nil, audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreignEng)
    }

    func testSettingsChoiceForgetsTheRememberedMode() {
        TrackIntentStore.subtitleIntent = foreignEng
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "eng")
        TrackIntentStore.setSubtitles(mode: .always)
        XCTAssertNil(TrackIntentStore.subtitleResume)
        TrackIntentStore.savePick(nil, audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, .off)
    }

    func testResetForgetsTheRememberedMode() {
        TrackIntentStore.subtitleIntent = foreignEng
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "eng")
        TrackIntentStore.resetAll()
        XCTAssertNil(TrackIntentStore.subtitleResume)
    }

    func testOffWithNothingDisplacedSavesOff() {
        TrackIntentStore.subtitleIntent = .track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        TrackIntentStore.savePick(nil, audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, .off)
        XCTAssertNil(TrackIntentStore.subtitleResume)
    }

    /// A remembered mode left beside Off (another device's sync) never comes back.
    func testOffModeDropsARememberedMode() {
        TrackIntentStore.subtitleIntent = .off
        TrackIntentStore.subtitleResume = foreignEng
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "eng")
        TrackIntentStore.savePick(nil, audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, .off)
    }

    func testFittingPickKeepsModeAndRemembersNothing() {
        TrackIntentStore.subtitleIntent = foreignEng
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "jpn")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreignEng)
        XCTAssertNil(TrackIntentStore.subtitleResume)
        TrackIntentStore.savePick(nil, audioLanguage: "jpn")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreignEng)
    }

    func testStoredValueFromBeforeStillDecodes() {
        let data = try! JSONEncoder().encode(foreignEng)
        testDefaults.set(data, forKey: "trackIntent.subtitle")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreignEng)
        XCTAssertNil(TrackIntentStore.subtitleResume)
        TrackIntentStore.savePick(sub(1, lang: "eng"), audioLanguage: "eng")
        TrackIntentStore.savePick(nil, audioLanguage: "eng")
        XCTAssertEqual(TrackIntentStore.subtitleIntent, foreignEng)
    }

    /// A forced pick turns subtitles on in its language; it never switches Always to Forced Only (#425).
    func testForcedPickNeverStoresForcedUnlessAlreadyForcedOnly() {
        let forcedTrack = sub(1, lang: "eng", forced: true)
        let always = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        XCTAssertEqual(SubtitleIntent.afterPick(forcedTrack, replacing: always, audioLanguage: "jpn"),
                       .track(language: "eng", forced: false, hearingImpaired: false, codec: "srt"))
        XCTAssertEqual(SubtitleIntent.afterPick(forcedTrack, replacing: .off, audioLanguage: "eng"),
                       .track(language: "eng", forced: false, hearingImpaired: false, codec: "srt"))
        let forcedOnly = SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: false, codec: nil)
        XCTAssertEqual(SubtitleIntent.afterPick(forcedTrack, replacing: forcedOnly, audioLanguage: "eng"),
                       .track(language: "eng", forced: true, hearingImpaired: false, codec: "srt"))
    }

    /// A track without a language (shown "Undefined - Default - ASS") holds for its title only: the saved
    /// mode stays.
    func testUnlabeledPick_keepsTheSavedMode() {
        let always = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        let foreign = SubtitleIntent.foreignAudio(language: "fra", hearingImpaired: false)
        for lang in [nil, "und", ""] as [String?] {
            let unlabeled = sub(7, lang: lang, codec: "ass")
            XCTAssertEqual(SubtitleIntent.afterPick(unlabeled, replacing: always, audioLanguage: "eng"), always)
            XCTAssertEqual(SubtitleIntent.afterPick(unlabeled, replacing: .off, audioLanguage: "eng"), .off)
            XCTAssertEqual(SubtitleIntent.afterPick(unlabeled, replacing: foreign, audioLanguage: "eng"), foreign)
        }
    }

    /// Generated subtitles stand in only when nothing in the file could be the wanted language.
    func testGeneratedSubtitles_neverOverAnUnlabeledTrack_norWithoutAKnownLanguage() {
        let always = SubtitleIntent.track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        let undefinedDefault = MediaTrack(id: 9, name: "Undefined - Default - ASS", codec: "ass", isDefault: true)
        XCTAssertFalse(TrackIntentResolver.allowsGeneratedSubtitles(intent: always, tracks: [undefinedDefault], audioLanguage: "eng"))
        XCTAssertFalse(TrackIntentResolver.allowsGeneratedSubtitles(intent: always, tracks: [sub(1, lang: "und")], audioLanguage: nil))
        // An unlabeled forced track is signs, not full subtitles: it does not stand in the way.
        XCTAssertTrue(TrackIntentResolver.allowsGeneratedSubtitles(intent: always, tracks: [sub(1, lang: nil, forced: true), sub(2, lang: "fra")],
                                                                   audioLanguage: "eng"))
        XCTAssertTrue(TrackIntentResolver.allowsGeneratedSubtitles(intent: always, tracks: [], audioLanguage: nil))
        // An "Always" saved in no language (an unlabeled pick, before) never generates.
        let noLanguage = SubtitleIntent.track(language: "", forced: false, hearingImpaired: false, codec: "ass")
        XCTAssertFalse(TrackIntentResolver.allowsGeneratedSubtitles(intent: noLanguage, tracks: [], audioLanguage: "eng"))
        XCTAssertFalse(TrackIntentResolver.allowsGeneratedSubtitles(intent: .foreignAudio(language: "eng", hearingImpaired: false),
                                                                   tracks: [], audioLanguage: "eng"))
        XCTAssertFalse(TrackIntentResolver.allowsGeneratedSubtitles(intent: .off, tracks: [], audioLanguage: "eng"))
        XCTAssertFalse(TrackIntentResolver.allowsGeneratedSubtitles(intent: always, tracks: [], audioLanguage: "fra"))
    }

    func testOldStoredIntentsStillDecode() throws {
        let data = try JSONEncoder().encode(SubtitleIntent.track(language: "eng", forced: true, hearingImpaired: false, codec: nil))
        XCTAssertEqual(try JSONDecoder().decode(SubtitleIntent.self, from: data),
                       .track(language: "eng", forced: true, hearingImpaired: false, codec: nil))
    }

    // MARK: - Original audio

    func testOriginalPicksTheMainTrackAtBestQuality() {
        let tracks = [
            audio(1, lang: "eng", codec: "eac3", channels: 6),
            audio(2, lang: "jpn", codec: "aac", channels: 2, isDefault: true),
            audio(3, lang: "jpn", codec: "truehd", channels: 6),
            audio(4, lang: "jpn", channels: 6, name: "Commentary")
        ]
        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: AudioIntent(language: TrackLanguage.original), in: tracks)?.id, 3)
    }

    func testOriginalWithNoDefaultTakesTheFirstTrack() {
        let tracks = [audio(1, lang: "fra"), audio(2, lang: "eng")]
        XCTAssertEqual(TrackIntentResolver.resolveAudio(intent: AudioIntent(language: TrackLanguage.original), in: tracks)?.id, 1)
    }

    // MARK: - Starting selection

    private func streams(_ json: String) -> [PlexStream] {
        try! JSONDecoder().decode([PlexStream].self, from: Data(json.utf8))
    }

    /// With an audio language saved, the server's `selected` audio is ignored, as subtitles' is (#636);
    /// the stored intent then picks subtitles.
    func testStartingSelectionIgnoresTheServersSelectedAudioOnceALanguageIsSaved() {
        TrackIntentStore.audioIntent = AudioIntent(language: "eng")
        TrackIntentStore.subtitleIntent = .track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        let start = TrackIntentResolver.startingPlexSelection(streams: streams(#"""
            [{"id":1,"streamType":2,"index":1,"languageCode":"eng","codec":"eac3","default":true},
             {"id":2,"streamType":2,"index":2,"languageCode":"jpn","codec":"aac","selected":true},
             {"id":3,"streamType":3,"index":3,"languageCode":"eng","codec":"srt"}]
            """#))
        XCTAssertEqual(start.audio, 1)
        XCTAssertEqual(start.subtitle, .track(3))
    }

    /// With no audio language saved, the server's pick from the account's language plays (#382).
    func testStartingSelectionFollowsTheServerWithNoAudioLanguageSaved() {
        let start = TrackIntentResolver.startingPlexSelection(streams: streams(#"""
            [{"id":1,"streamType":2,"index":1,"languageCode":"eng","codec":"eac3","default":true},
             {"id":2,"streamType":2,"index":2,"languageCode":"jpn","codec":"aac","selected":true}]
            """#))
        XCTAssertEqual(start.audio, 2)
    }

    /// A reload of the same title keeps the playing track over the saved language.
    func testStartingSelectionKeepsACarriedAudioTrack() {
        TrackIntentStore.audioIntent = AudioIntent(language: "eng")
        let start = TrackIntentResolver.startingPlexSelection(streams: streams(#"""
            [{"id":1,"streamType":2,"index":1,"languageCode":"eng","codec":"eac3","default":true},
             {"id":2,"streamType":2,"index":2,"languageCode":"jpn","codec":"aac"}]
            """#), audioOverride: 2)
        XCTAssertEqual(start.audio, 2)
    }

    /// The saved subtitle choice decides, whatever stream the server marks selected (#636):
    /// that mark comes from other apps and the account's own auto-select, never from a pick here.
    func testStartingSelectionIgnoresTheServersSelectedSubtitle() {
        let selectedSubtitle = #"""
            [{"id":1,"streamType":2,"index":1,"languageCode":"eng","default":true,"selected":true},
             {"id":3,"streamType":3,"index":3,"languageCode":"eng","codec":"srt","selected":true}]
            """#
        TrackIntentStore.subtitleIntent = .off
        XCTAssertEqual(TrackIntentResolver.startingPlexSelection(streams: streams(selectedSubtitle)).subtitle, .off)
        // Foreign Audio over English audio: no full subtitles, selected or not.
        TrackIntentStore.subtitleIntent = .foreignAudio(language: "eng", hearingImpaired: false)
        XCTAssertEqual(TrackIntentResolver.startingPlexSelection(streams: streams(selectedSubtitle)).subtitle, .off)
        // Always, in English: the saved choice turns them on by itself.
        TrackIntentStore.subtitleIntent = .track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        XCTAssertEqual(TrackIntentResolver.startingPlexSelection(streams: streams(selectedSubtitle)).subtitle, .track(3))
    }

    /// A provider's shim numbers a stream 0 (a Jellyfin sidecar); the intent can pick it.
    func testStartingSelectionCanPickStreamZero() {
        TrackIntentStore.subtitleIntent = .track(language: "eng", forced: false, hearingImpaired: false, codec: nil)
        let start = TrackIntentResolver.startingPlexSelection(streams: streams(#"""
            [{"id":0,"streamType":3,"languageCode":"eng","codec":"srt","key":"/s/0"},
             {"id":5,"streamType":2,"index":5,"languageCode":"eng","default":true,"selected":true}]
            """#))
        XCTAssertEqual(start.subtitle, .track(0))
    }

    // MARK: - Opening audio

    /// The reported file: the better English track is listed second. The engine opens on the
    /// starting pick by container index, or it switches to it mid-load and drops Dolby Vision.
    func testStartingAudioOpensOnTheSecondTrackByContainerIndex() {
        TrackIntentStore.audioIntent = AudioIntent(language: "eng", codec: "dts", channels: 8)
        let streams = self.streams(#"""
            [{"id":101,"streamType":2,"index":1,"languageCode":"eng","codec":"eac3","channels":8,"default":true},
             {"id":102,"streamType":2,"index":2,"languageCode":"eng","codec":"dca","channels":8}]
            """#)
        let start = TrackIntentResolver.startingPlexSelection(streams: streams)
        XCTAssertEqual(start.audio, 102)
        XCTAssertEqual(TrackIntentResolver.audioStreamIndex(ofPlexStream: start.audio, in: streams), 2)
    }

    /// A Jellyfin stream's id is the server's own numbering, offset by sidecars; the engine needs `index`.
    func testAudioStreamIndexIsTheContainerIndexNotTheID() {
        let streams = self.streams(#"""
            [{"id":0,"streamType":3,"languageCode":"eng","codec":"srt","key":"/s/0"},
             {"id":3,"streamType":2,"index":2,"languageCode":"eng","codec":"eac3"}]
            """#)
        XCTAssertEqual(TrackIntentResolver.audioStreamIndex(ofPlexStream: 3, in: streams), 2)
    }

    /// Only an audio stream maps; anything else leaves the engine's own pick.
    func testAudioStreamIndexIgnoresOtherStreams() {
        let streams = self.streams(#"""
            [{"id":1,"streamType":2,"index":1,"languageCode":"eng","codec":"eac3"},
             {"id":4,"streamType":3,"index":4,"languageCode":"eng","codec":"srt"}]
            """#)
        XCTAssertNil(TrackIntentResolver.audioStreamIndex(ofPlexStream: 4, in: streams))
        XCTAssertNil(TrackIntentResolver.audioStreamIndex(ofPlexStream: 9, in: streams))
        XCTAssertNil(TrackIntentResolver.audioStreamIndex(ofPlexStream: nil, in: streams))
    }

    // MARK: - Engine audio after load

    private func flagged(_ track: MediaTrack, commentary: Bool = false, described: Bool = false) -> MediaTrack {
        MediaTrack(id: track.id, name: track.name, languageCode: track.languageCode, codec: track.codec,
                   isDefault: track.isDefault, isCommentary: commentary, isAudioDescription: described,
                   channels: track.channels)
    }

    /// The engine opened on the starting pick; the post-load pass keeps it even where
    /// the engine's list would rank another track first (#627).
    func testEngineAudioKeepsTheOpenedTrack() {
        let opened = audio(1, lang: "eng", codec: "eac3", channels: 6)
        let tracks = [opened, audio(2, lang: "eng", codec: "truehd", channels: 8)]
        XCTAssertEqual(TrackIntentResolver.engineAudio(opened: opened, in: tracks,
                                                       intent: AudioIntent(language: "eng"))?.id, 1)
    }

    /// A commentary flag only the engine reads moves the pick to the intent's track.
    func testEngineAudioLeavesACommentaryTheServerCouldNotSee() {
        let opened = flagged(audio(2, lang: "eng", codec: "dts", channels: 8), commentary: true)
        let tracks = [audio(1, lang: "eng", codec: "eac3", channels: 6), opened]
        XCTAssertEqual(TrackIntentResolver.engineAudio(opened: opened, in: tracks,
                                                       intent: AudioIntent(language: "eng"))?.id, 1)
    }

    /// A saved commentary shape, or a carried pick, keeps the flagged track.
    func testEngineAudioKeepsAWantedCommentary() {
        let opened = flagged(audio(2, lang: "eng", codec: "dts", channels: 8), commentary: true)
        let tracks = [audio(1, lang: "eng", codec: "eac3", channels: 6), opened]
        XCTAssertEqual(TrackIntentResolver.engineAudio(opened: opened, in: tracks,
                                                       intent: AudioIntent(language: "eng", codec: "dts", channels: 8))?.id, 2)
        XCTAssertEqual(TrackIntentResolver.engineAudio(opened: opened, in: tracks, carried: true,
                                                       intent: AudioIntent(language: "eng"))?.id, 2)
    }
}
