// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The bar at the window's bottom while a track is loaded, and the Now Playing page it opens.
/// Placed by the root; it observes only `MacMusicState`, so the root never redraws with the clock.
struct MacMusicBarHost: View {
    @ObservedObject private var state = MacMusicState.shared

    var body: some View {
        if state.hasTrack {
            VStack(spacing: 0) {
                Divider()
                MacMusicBar()
            }
            .background(.bar)
        }
    }
}

/// Covers the detail column with the Now Playing page.
struct MacNowPlayingOverlay: View {
    @ObservedObject private var state = MacMusicState.shared

    var body: some View {
        if state.showsNowPlaying, state.hasTrack {
            MacNowPlayingPage()
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The play, previous and next buttons, sized for the bar or the page.
private struct MacMusicTransport: View {
    @ObservedObject var queue: MusicQueue
    var large = false

    var body: some View {
        HStack(spacing: large ? 28 : 16) {
            Button { queue.toggleShuffle() } label: { Image(systemName: "shuffle") }
                .foregroundStyle(queue.isShuffled ? Color.accentColor : .secondary)
                .help(queue.isShuffled ? "Shuffle: On" : "Shuffle: Off")
            Button { queue.skipToPrevious() } label: { Image(systemName: "backward.fill").font(large ? .title2 : .body) }
                .help("Previous")
            Button { queue.togglePlayPause() } label: {
                ZStack {
                    if queue.playbackState == .loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: queue.playbackState == .playing ? "pause.fill" : "play.fill")
                            .font(large ? .system(size: 34) : .title2)
                    }
                }
                .frame(width: large ? 44 : 28, height: large ? 44 : 28)
            }
            .help(queue.playbackState == .playing ? "Pause" : "Play")
            Button { queue.skipToNext() } label: { Image(systemName: "forward.fill").font(large ? .title2 : .body) }
                .help("Next")
            Button { queue.cycleRepeatMode() } label: { Image(systemName: queue.repeatMode == .one ? "repeat.1" : "repeat") }
                .foregroundStyle(queue.repeatMode == .off ? Color.secondary : Color.accentColor)
                .help("Repeat")
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
    }
}

/// Position, drag to seek. Holds the dragged value locally and seeks once on release.
private struct MacMusicScrubber: View {
    @ObservedObject var queue: MusicQueue
    @State private var scrubbing: Double?

    var body: some View {
        let shown = scrubbing ?? queue.currentTime
        HStack(spacing: 8) {
            Text(MacMusicFormat.clock(shown)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
            Slider(value: Binding(get: { shown }, set: { scrubbing = $0 }), in: 0...max(queue.duration, 1)) { editing in
                if !editing, let time = scrubbing {
                    queue.seek(to: time)
                    scrubbing = nil
                }
            }
            .controlSize(.small)
            Text(MacMusicFormat.clock(queue.duration)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
        }
    }
}

private struct MacMusicFavoriteButton: View {
    let track: MusicTrack
    @ObservedObject private var state = MacMusicState.shared

    var body: some View {
        let favorite = state.favorites[track.ref] ?? MusicQueue.shared.isFavorite(track)
        Button { MusicQueue.shared.toggleFavorite(track) } label: {
            Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? Color.yellow : .secondary)
        }
        .buttonStyle(.plain)
        .help(favorite ? "Remove from Favorites" : "Add to Favorites")
    }
}

struct MacMusicBar: View {
    @ObservedObject private var queue = MusicQueue.shared
    @ObservedObject private var state = MacMusicState.shared

    var body: some View {
        if let track = queue.currentTrack {
            HStack(spacing: 20) {
                Button { state.showsNowPlaying.toggle() } label: {
                    HStack(spacing: 10) {
                        MacMusicArt(url: track.artwork.poster, providerID: track.ref.providerID, size: 44)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.callout.weight(.medium)).lineLimit(1)
                            Text(track.artistName ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: 250)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show Now Playing")
                .accessibilityLabel("Now Playing, \(track.title)")

                MacMusicTransport(queue: queue)
                MacMusicScrubber(queue: queue).frame(minWidth: 200)
                MacMusicFavoriteButton(track: track)
                Button { state.showsNowPlaying.toggle() } label: {
                    Image(systemName: state.showsNowPlaying ? "chevron.down" : "chevron.up")
                }
                .buttonStyle(.plain)
                .help(state.showsNowPlaying ? "Hide Now Playing" : "Show Now Playing")
            }
            .padding(.horizontal, 16)
            .frame(height: 64)
        }
    }
}

/// The full Now Playing page: cover, title, scrubber, transport and favorite. Lyrics and Up Next open beside the cover.
struct MacNowPlayingPage: View {
    @ObservedObject private var queue = MusicQueue.shared
    @ObservedObject private var state = MacMusicState.shared
    @EnvironmentObject private var browse: BrowseStore
    /// What sits beside the cover.
    @State private var pane = Pane.none

    private enum Pane { case none, lyrics, queue }

    var body: some View {
        if let track = queue.currentTrack {
            ZStack {
                backdrop(track)
                VStack(spacing: 22) {
                    Spacer(minLength: 0)
                    HStack(alignment: .center, spacing: 40) {
                        MacMusicArt(url: track.artwork.poster, providerID: track.ref.providerID, size: pane == .none ? 340 : 280)
                            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                        switch pane {
                        case .none: EmptyView()
                        case .lyrics: MacLyricsView().frame(maxWidth: 420, maxHeight: 380)
                        case .queue: MacUpNextView().frame(maxWidth: 420, maxHeight: 380)
                        }
                    }
                    VStack(spacing: 4) {
                        Text(track.title).font(.title.bold()).lineLimit(2).multilineTextAlignment(.center)
                        Text(track.artistName ?? "").font(.title3).foregroundStyle(.secondary).lineLimit(1)
                        if let album = track.albumTitle {
                            Text(album).font(.callout).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    MacMusicScrubber(queue: queue).frame(maxWidth: 520)
                    MacMusicTransport(queue: queue, large: true)
                    HStack(spacing: 20) {
                        MacMusicFavoriteButton(track: track).font(.title3)
                        paneButton(.lyrics, symbol: "quote.bubble", help: "Lyrics").disabled(queue.currentLyrics == nil)
                        paneButton(.queue, symbol: "list.bullet", help: "Up Next")
                        Menu {
                            MacAddToPlaylistMenu(tracks: { [track] in [track] }, providerID: track.ref.providerID)
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("More")
                    }
                    Spacer(minLength: 0)
                }
                .padding(32)
            }
            .overlay(alignment: .topLeading) {
                Button { state.showsNowPlaying = false } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Hide Now Playing")
                    .padding(20)
            }
        }
    }

    private func paneButton(_ target: Pane, symbol: String, help: LocalizedStringKey) -> some View {
        Button { pane = pane == target ? .none : target } label: {
            Image(systemName: symbol).font(.title3).foregroundStyle(pane == target ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The cover, blown up and blurred, under a material.
    private func backdrop(_ track: MusicTrack) -> some View {
        MacMusicArt(url: track.artwork.poster, providerID: track.ref.providerID, size: 160)
            .frame(width: 160, height: 160)
            .scaleEffect(12)
            .blur(radius: 6)
            .opacity(0.5)
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background)
            .overlay(.ultraThinMaterial)
    }
}
