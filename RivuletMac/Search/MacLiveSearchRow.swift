// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// A guide programme in Search: a 16:9 thumbnail (16:9 marks it as Live TV beside the library's
/// posters), the title, then when and where it airs, red while it is on. Port of IOSLiveSearchRow.
struct MacLiveSearchRow: View {
    let result: LiveSearchResult
    let now: Date
    @State private var hovering = false

    private var program: UnifiedProgram { result.featured.program }
    private var channel: UnifiedChannel { result.featured.channel }

    var body: some View {
        HStack(spacing: 12) {
            MacLiveSearchThumbnail(program: program, channel: channel)
                .frame(width: 112, height: 63)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: program.displayTitle)
                    .lineLimit(2)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(.quaternary.opacity(hovering ? 0.6 : 0), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }

    /// "LIVE · 1 Das Erste · 3 more channels", or "Sat 20:15 · Das Erste".
    private var detail: AttributedString {
        let onNow = result.isOnNow(at: now)
        var when = AttributedString(onNow
            ? (program.isLiveAiring ? String(localized: "LIVE") : String(localized: "On Now"))
            : LiveCardItem.startLabel(program, now: now))
        if onNow { when.foregroundColor = .red }
        let more = result.otherAirings.isEmpty ? nil : String(localized: "\(result.otherAirings.count) more channels")
        let rest = [channel.numberAndName, more].compactMap { $0 }.joined(separator: " · ")
        return when + AttributedString(" · " + rest)
    }
}

/// The programme's wide art, else the channel's logo on a blurred field of whatever art there is.
private struct MacLiveSearchThumbnail: View {
    let program: UnifiedProgram
    let channel: UnifiedChannel
    @State private var wideArt: URL?

    var body: some View {
        ZStack {
            if let wideArt {
                MacImage(url: wideArt)
            } else {
                Color(white: 0.16)
                MacImage(url: program.posterURL ?? program.iconURL ?? channel.logoURL)
                    .blur(radius: 12)
                    .opacity(0.7)
                MacLiveLogo(url: channel.logoURL)
                    .environment(\.colorScheme, .dark)
                    .padding(10)
            }
        }
        .modifier(MacLiveWideArt(program: program, url: $wideArt))
    }
}
