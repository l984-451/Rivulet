// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

struct MediaBadges: View {
    enum Style { case watchOnly, poster, featured }

    let item: MediaItem
    let style: Style
    let checkmarkFont: Font

    var body: some View {
        let edition = style == .watchOnly ? nil : MediaItem.shortEdition(item.editionTitle)
        let watched = item.progressBarFraction == nil && item.isWatched
        ZStack(alignment: .topTrailing) {
            if let count = item.unwatchedEpisodeCount {
                Text(count, format: .number)
                    .monospacedDigit()
                    .mediaBadge()
            } else if watched {
                Image(systemName: "checkmark.circle.fill")
                    .font(edition == nil ? checkmarkFont : .subheadline)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.55))
            }
            if let edition {
                Text(edition)
                    .lineLimit(1)
                    .mediaBadge()
                    // Featured and regular posters share the existing watched-badge offset.
                    .padding(.top, watched ? 22 : 0)
            }
        }
        .accessibilityHidden(style == .featured)
    }
}

private extension View {
    func mediaBadge() -> some View {
        font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
    }
}
