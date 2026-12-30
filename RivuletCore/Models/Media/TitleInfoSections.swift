// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// The Information, Languages and Accessibility sections of a title's info sheet, in the Apple TV
/// app's order: the tvOS info popup, and the Mac and iOS info sheets. Each app draws them its own way
/// and names runtimes and languages its own way, so both come in from the caller.
enum TitleInfoSections {
    struct Row: Hashable, Sendable {
        let label: String
        let value: String
    }

    enum Kind: Hashable, Sendable { case information, languages, accessibility }

    struct Section: Hashable, Sendable, Identifiable {
        let kind: Kind
        let title: String
        let rows: [Row]
        var id: Kind { kind }
    }

    /// Every section with something in it. `source` is the file the sections describe: a show's is
    /// its Play episode's; a title not in the library has none. `released` is the full date, else the year shows.
    static func sections(detail: MediaItemDetail, source: MediaSource?, released: String? = nil, runtimeText: String?,
                         languageName: (String?) -> String?) -> [Section] {
        [
            Section(kind: .information, title: String(localized: "Information"),
                    rows: information(detail: detail, source: source, released: released, runtimeText: runtimeText)),
            Section(kind: .languages, title: String(localized: "Languages"), rows: languages(source, languageName: languageName)),
            Section(kind: .accessibility, title: String(localized: "Accessibility"), rows: accessibility(source))
        ].filter { !$0.rows.isEmpty }
    }

    static func information(detail: MediaItemDetail, source: MediaSource?, released: String? = nil,
                            runtimeText: String?) -> [Row] {
        var rows: [Row] = []
        if let released = released ?? detail.item.year.map(String.init) {
            rows.append(Row(label: String(localized: "Released"), value: released))
        }
        // A season or show has no runtime; its episode count and progress are the useful facts.
        let isContainer = detail.item.kind == .season || detail.item.kind == .show
        if isContainer, let progress = detail.item.childProgress, progress.total > 0 {
            rows.append(Row(label: String(localized: "Episodes"), value: "\(progress.total)"))
            rows.append(Row(label: String(localized: "Watched"),
                            value: String(localized: "\(progress.played) of \(progress.total)")))
        }
        if let runtimeText, !runtimeText.isEmpty { rows.append(Row(label: String(localized: "Run Time"), value: runtimeText)) }
        if let rating = detail.contentRating, !rating.isEmpty { rows.append(Row(label: String(localized: "Rated"), value: rating)) }
        if let region = detail.regionOfOrigin, !region.isEmpty {
            rows.append(Row(label: String(localized: "Region of Origin"), value: region))
        }
        let video = [source?.resolutionBadge, source?.videoTracks.first.flatMap { VersionPicker.codecName($0.codec) }]
            .compactMap { $0 }
        if !video.isEmpty { rows.append(Row(label: String(localized: "Video"), value: video.joined(separator: " · "))) }
        if let ratio = source?.aspectRatioLabel { rows.append(Row(label: String(localized: "Aspect Ratio"), value: ratio)) }
        return rows
    }

    /// Original Audio is the first audio track's language: no server marks which track is the original.
    static func languages(_ source: MediaSource?, languageName: (String?) -> String?) -> [Row] {
        guard let source else { return [] }
        var rows: [Row] = []
        if let first = source.audioTracks.first, let name = languageName(first.language) {
            rows.append(Row(label: String(localized: "Original Audio"), value: name))
        }
        if let summary = AudioLanguageSummary.text(source.audioTracks, name: { languageName($0) }) {
            rows.append(Row(label: String(localized: "Audio"), value: summary))
        }
        var seen = Set<String>()
        let subtitles = source.subtitleTracks.compactMap { track -> String? in
            guard let name = languageName(track.language) else { return nil }
            return track.isHearingImpaired ? "\(name) (SDH)" : name
        }.filter { seen.insert($0).inserted }
        if !subtitles.isEmpty { rows.append(Row(label: String(localized: "Subtitles"), value: subtitles.joined(separator: ", "))) }
        return rows
    }

    /// Apple's own explanations, under the badge each one belongs to ("SDH", "AD").
    static func accessibility(_ source: MediaSource?) -> [Row] {
        guard let source else { return [] }
        var rows: [Row] = []
        if source.subtitleTracks.contains(where: \.isHearingImpaired) {
            rows.append(Row(label: "SDH", value: String(localized: "Subtitles for the deaf and hard of hearing (SDH) refer to subtitles in the original language with the addition of relevant non-dialogue information.")))
        }
        if source.audioTracks.contains(where: { ($0.title ?? $0.extendedTitle ?? "").localizedCaseInsensitiveContains("descri") }) {
            rows.append(Row(label: "AD", value: String(localized: "Audio descriptions (AD) refer to a narration track describing what is happening on screen, to provide context for those who are blind or have low vision.")))
        }
        return rows
    }
}
