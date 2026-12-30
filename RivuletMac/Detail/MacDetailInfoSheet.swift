// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The detail page's Information, Languages and Accessibility sections: the rows shared with tvOS and
/// iOS (`TitleInfoSections`), with the studio and genres the Mac page has always listed first.
enum MacTitleInfo {
    static func sections(item: MediaItem, detail: MediaItemDetail, source: MediaSource?) -> [TitleInfoSections.Section] {
        var sections = TitleInfoSections.sections(
            detail: detail, source: source, released: item.releaseDate.flatMap(MacDetailInformation.formattedDate),
            runtimeText: item.runtimeText,
            languageName: { code in code.flatMap { $0.isEmpty ? nil : LanguageLabel.display($0) } })
        var lead: [TitleInfoSections.Row] = []
        if let studios = detail.studios.nilIfEmpty?.joined(separator: ", ") {
            lead.append(.init(label: String(localized: "Studio"), value: studios))
        }
        if let genres = (detail.genres.nilIfEmpty ?? item.genres)?.joined(separator: ", "), !genres.isEmpty {
            lead.append(.init(label: String(localized: "Genre"), value: genres))
        }
        guard !lead.isEmpty else { return sections }
        if let index = sections.firstIndex(where: { $0.kind == .information }) {
            sections[index] = .init(kind: .information, title: sections[index].title, rows: lead + sections[index].rows)
        } else {
            sections.insert(.init(kind: .information, title: String(localized: "Information"), rows: lead), at: 0)
        }
        return sections
    }
}

/// One section's rows: label over value, or an accessibility badge over Apple's explanation of it.
struct MacTitleInfoRows: View {
    let section: TitleInfoSections.Section

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(section.rows, id: \.self) { row in
                VStack(alignment: .leading, spacing: 4) {
                    if section.kind == .accessibility {
                        MacMediaBadge(text: row.label)
                    } else {
                        Text(verbatim: row.label).font(MacDetailType.label)
                    }
                    Text(verbatim: row.value)
                        .font(MacDetailType.body)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// What MORE opens, as in the Apple TV app: a sheet with the whole synopsis, the year, runtime and
/// badges, then Information, Languages and Accessibility. Done or Esc closes it.
struct MacDetailInfoSheet: View {
    let item: MediaItem
    let detail: MediaItemDetail?
    /// The file the sections describe: a show's is its Play episode's.
    let source: MediaSource?
    let summary: MacDetailSummary?
    /// "2026 · 1h 37m"
    let meta: String
    let badges: [String]

    @Environment(\.dismiss) private var dismiss

    private var subtitle: String {
        (detail?.genres.nilIfEmpty ?? item.genres)?.prefix(2).joined(separator: ", ") ?? ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    if let tagline = summary?.tagline, !tagline.isEmpty {
                        Text(verbatim: tagline).font(MacDetailType.label)
                    }
                    if let summary, !summary.body.isEmpty {
                        Text(AttributedString(boldPrefix: summary.prefix.map { "\($0) " } ?? "", summary.body))
                            .font(MacDetailType.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !meta.isEmpty || !badges.isEmpty {
                        HStack(spacing: 6) {
                            if !meta.isEmpty { Text(verbatim: meta).padding(.trailing, 2) }
                            ForEach(badges, id: \.self) { MacMediaBadge(text: $0) }
                        }
                        .font(MacDetailType.body)
                        .foregroundStyle(.secondary)
                    }
                }
                if let detail {
                    ForEach(MacTitleInfo.sections(item: item, detail: detail, source: source)) { section in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(verbatim: section.title)
                                .font(MacDetailType.section)
                                .accessibilityAddTraits(.isHeader)
                            MacTitleInfoRows(section: section)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        // The Apple TV app's header: title and genre centred, Done at the trailing edge. Not a toolbar:
        // in a Mac sheet that puts the title leading and Done in a bar along the bottom.
        .safeAreaBar(edge: .top) { header }
        .frame(width: 560, height: 640)
    }

    private var header: some View {
        ZStack {
            VStack(spacing: 2) {
                Text(verbatim: item.showTitle).font(MacDetailType.label.weight(.semibold))
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(MacDetailType.body).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 90)
            .accessibilityAddTraits(.isHeader)
            Button("Done") { dismiss() }
                .buttonStyle(.glass)
                // Esc closes it too, as in Apple's sheets.
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}
