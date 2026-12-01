// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The bar above the tab bar while a song is loaded: art, title, play and pause, next. A tap opens Now Playing.
/// Inline (the tab bar minimized) it keeps the art, title and play button.
struct IOSMiniPlayer: View {
    let open: () -> Void
    @ObservedObject private var now = IOSMusicNowState.shared
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        if let track = now.track {
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        IOSMusicArt(url: track.artwork.poster, pixels: 180)
                            .frame(width: 36, height: 36)
                            .clipShape(.rect(cornerRadius: 6))
                        Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Now Playing")
                .accessibilityValue(track.title)
                playPause
                if placement != .inline {
                    Button { MusicQueue.shared.skipToNext() } label: {
                        Image(systemName: "forward.fill").font(.title3)
                    }
                    .accessibilityLabel("Next")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
    }

    private var playPause: some View {
        Button { MusicQueue.shared.togglePlayPause() } label: {
            if now.state == .loading {
                ProgressView()
            } else {
                Image(systemName: now.isPlaying ? "pause.fill" : "play.fill").font(.title3)
            }
        }
        .frame(width: 32)
        .accessibilityLabel(now.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
    }
}
