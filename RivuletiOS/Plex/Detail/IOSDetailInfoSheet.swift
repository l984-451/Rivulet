// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// What More opens, as in the Apple TV app: the whole synopsis, year, runtime and badges, then the
/// Information, Languages and Accessibility sections tvOS and the Mac list (`TitleInfoSections`).
struct IOSDetailInfoSheet: View {
    let item: MediaItem
    let detail: MediaItemDetail?
    /// What Play starts: a show's Play episode, whose file the sheet describes, as the hero's badges do.
    let playTarget: MediaItem?
    let summary: String
    let prefix: String?

    @Environment(\.dismiss) private var dismiss
    /// The detail of the file the sheet describes: the page's own for a movie, the Play episode's for a show.
    @State private var subject: MediaItemDetail?

    private var source: MediaSource? { (subject ?? detail)?.primarySource }

    private var meta: String {
        [item.year.map(String.init), item.runtimeText].compactMap { $0 }.joined(separator: " · ")
    }

    private var subtitle: String {
        (detail?.genres.nilIfEmpty ?? item.genres)?.prefix(2).joined(separator: ", ") ?? ""
    }

    private var sections: [TitleInfoSections.Section] {
        guard let detail else { return [] }
        return TitleInfoSections.sections(
            detail: detail, source: source, released: item.releaseDate.flatMap(IOSPlexInformationSection.formattedDate),
            runtimeText: item.runtimeText,
            languageName: { code in code.flatMap { $0.isEmpty ? nil : LanguageLabel.display($0) } })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 10) {
                        if let tagline = detail?.tagline, !tagline.isEmpty {
                            Text(verbatim: tagline).font(.headline)
                        }
                        Text(AttributedString(boldPrefix: prefix.map { "\($0) " } ?? "", summary))
                            .font(.body)
                            .textSelection(.enabled)
                        let badges = source?.detailBadges ?? []
                        if !meta.isEmpty || !badges.isEmpty {
                            HStack(spacing: 6) {
                                if !meta.isEmpty { Text(verbatim: meta).padding(.trailing, 2) }
                                ForEach(badges, id: \.self) { IOSMediaBadge(text: $0) }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(verbatim: section.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            ForEach(section.rows, id: \.self) { row in
                                VStack(alignment: .leading, spacing: 4) {
                                    if section.kind == .accessibility {
                                        IOSMediaBadge(text: row.label)
                                    } else {
                                        Text(verbatim: row.label).font(.subheadline.weight(.semibold))
                                    }
                                    Text(verbatim: row.value)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle(item.showTitle)
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            // A show has no file of its own; one request for its Play episode, made when the sheet opens.
            .task(id: playTarget?.ref) {
                guard let detail else { return }
                subject = await TitleCopies.subject(of: detail, playTarget: playTarget)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
