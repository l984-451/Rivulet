// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The player's Details popover: the media facts, then the engine's live stats, read again each
/// second so the HDR and Dolby Vision rows settle while it is open.
struct MacPlayerDetailsPane: View {
    let sections: () -> [PlaybackDetails.Section]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            List {
                ForEach(sections(), id: \.title) { section in
                    Section(section.title) {
                        ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                            if let label = row.label {
                                LabeledContent(label) { Text(verbatim: row.value).monospacedDigit().textSelection(.enabled) }
                            } else {
                                Text(verbatim: row.value)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 400, height: 460)
    }
}
