// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The player's Details sheet: the media facts, then the engine's live stats, read again each
/// second so the HDR and Dolby Vision rows settle while it is open.
struct IOSPlayerDetailsPane: View {
    let sections: () -> [PlaybackDetails.Section]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                List {
                    ForEach(sections(), id: \.title) { section in
                        Section(section.title) {
                            ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                                if let label = row.label {
                                    LabeledContent(label) { Text(verbatim: row.value).monospacedDigit() }
                                } else {
                                    Text(verbatim: row.value)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
