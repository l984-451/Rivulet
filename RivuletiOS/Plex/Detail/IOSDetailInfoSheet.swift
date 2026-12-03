// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// What More opens, as in the Apple TV app: the whole synopsis, year, runtime and badges, then the
/// Information, Languages and Accessibility sections tvOS and the Mac list (`TitleInfoSections`).
struct IOSDetailInfoSheet: View {
    let item: MediaItem
    let detail: MediaItemDetail?
    let summary: String
    let prefix: String?

    @Environment(\.dismiss) private var dismiss

    private var source: MediaSource? { detail?.primarySource }

    private var meta: String {
        [item.year.map(String.init), item.runtimeText].compactMap { $0 }.joined(separator: " · ")
    }

    private var subtitle: String {
        (detail?.genres.nilIfEmpty ?? item.genres)?.prefix(2).joined(separator: ", ") ?? ""
    }

    private var sections: [TitleInfoSections.Section] {
        guard let detail else { return [] }
        return TitleInfoSections.sections(
            detail: detail, source: source, runtimeText: item.runtimeText,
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
                        Text("\(Text(verbatim: prefix.map { "\($0) " } ?? "").bold())\(summary)")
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
