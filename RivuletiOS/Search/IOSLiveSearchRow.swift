// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// A guide program in Search: a 16:9 thumbnail (16:9 marks it as Live TV beside the library's
/// posters), the title, then when and where it airs, red while it is on.
struct IOSLiveSearchRow: View {
    let result: LiveSearchResult
    let now: Date

    private var program: UnifiedProgram { result.featured.program }
    private var channel: UnifiedChannel { result.featured.channel }

    var body: some View {
        HStack(spacing: 12) {
            IOSLiveSearchThumbnail(program: program, channel: channel)
                .frame(width: 96, height: 54)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: program.displayTitle)
                    .lineLimit(2)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(result.isOnNow(at: now) ? String(localized: "Plays the channel") : "")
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

/// The program's wide art, else the channel's logo on a blurred field of whatever art there is.
private struct IOSLiveSearchThumbnail: View {
    let program: UnifiedProgram
    let channel: UnifiedChannel
    @State private var wideArt: URL?

    var body: some View {
        ZStack {
            if let wideArt {
                IOSPlexImage(url: wideArt)
            } else {
                Color(white: 0.16)
                IOSPlexImage(url: program.posterURL ?? program.iconURL ?? channel.logoURL)
                    .blur(radius: 12)
                    .opacity(0.7)
                IOSLiveLogo(url: channel.logoURL)
                    .environment(\.colorScheme, .dark)
                    .padding(10)
            }
        }
        .modifier(IOSLiveWideArt(program: program, url: $wideArt))
    }
}

/// A channel in Search's Live TV scope: logo, "103 · Sport Plus", what is on now and how far
/// through it is, then what is next.
struct IOSLiveChannelSearchRow: View {
    let channel: UnifiedChannel
    let program: UnifiedProgram?
    let next: UnifiedProgram?
    let now: Date

    var body: some View {
        HStack(spacing: 12) {
            IOSLiveLogo(url: channel.logoURL)
                .frame(width: 96, height: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: channel.numberAndName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let program {
                    Text(verbatim: program.displayTitle)
                    if program.endTime > program.startTime {
                        ProgressView(value: min(max(now.timeIntervalSince(program.startTime)
                                                    / program.endTime.timeIntervalSince(program.startTime), 0), 1))
                    }
                } else {
                    Text("No guide data").foregroundStyle(.secondary)
                }
                if let next {
                    Text("Next: \(next.displayTitle) at \(next.startTime.formatted(.dateTime.hour().minute()))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays the channel")
    }
}
