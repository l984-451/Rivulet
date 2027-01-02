// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// The next episode over the credits: what it is, the countdown to it, Play Now and Dismiss.
struct IOSUpNextCard: View {
    let caption: UpNextCaption
    let artworkURL: URL?
    let state: UpNextState
    let play: () -> Void
    let dismiss: () -> Void

    var body: some View {
        // The tall card where it fits, the wide one on a sideways phone or in a short window.
        ViewThatFits(in: .vertical) {
            tall
            wide
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var tall: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            artwork
            VStack(alignment: .leading, spacing: 4) {
                titles
                if let summary = caption.summary {
                    Text(summary).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(3)
                }
                if let minutes = caption.minutes {
                    Text("\(minutes) min").font(.footnote).foregroundStyle(.white.opacity(0.5)).padding(.top, 2)
                }
            }
            buttons
        }
        .padding(20)
        .frame(maxWidth: 360)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var wide: some View {
        HStack(spacing: 16) {
            artwork.frame(width: 176)
            VStack(alignment: .leading, spacing: 8) {
                header
                VStack(alignment: .leading, spacing: 2) { titles }
                buttons
            }
        }
        .padding(16)
        .frame(maxWidth: 480)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack {
            Text("Up Next").font(.title3.bold())
            Spacer()
            if let remaining = state.remaining { ring(remaining) }
        }
        // The ring's height, so the card keeps its size when the countdown stops.
        .frame(minHeight: 36)
    }

    private var artwork: some View {
        Color.white.opacity(0.1)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { IOSPlexImage(url: artworkURL) }
            .clipShape(.rect(cornerRadius: 14))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var titles: some View {
        if let show = caption.show {
            Text(show).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let number = caption.number {
                Text(number).font(.footnote.monospaced().weight(.semibold)).foregroundStyle(.white.opacity(0.5)).fixedSize()
            }
            Text(caption.title).font(.headline).lineLimit(1)
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: play) {
                Label("Play Now", systemImage: "play.fill").font(.callout.weight(.semibold)).foregroundStyle(.black).lineLimit(1)
            }
            .buttonStyle(.glassProminent)
            .tint(.white)
            Button(action: dismiss) {
                Text("Dismiss").font(.callout.weight(.medium)).lineLimit(1)
            }
            .buttonStyle(.glass)
        }
    }

    private func ring(_ remaining: Int) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0, to: state.total > 0 ? Double(remaining) / Double(state.total) : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: remaining)
            Text("\(remaining)").font(.callout.bold().monospacedDigit())
        }
        .frame(width: 36, height: 36)
        .accessibilityElement()
        .accessibilityLabel("Countdown")
        .accessibilityValue("\(remaining) seconds")
    }
}
