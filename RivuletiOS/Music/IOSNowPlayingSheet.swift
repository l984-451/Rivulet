// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AVKit
import SwiftUI

/// Full-screen Now Playing: cover, title, star, scrubber, transport, shuffle and repeat, AirPlay.
struct IOSNowPlayingSheet: View {
    @ObservedObject private var queue = MusicQueue.shared
    @ObservedObject private var now = IOSMusicNowState.shared
    /// The scrubber's position while a finger is on it; nil follows the clock.
    @State private var scrubbing: Double?
    /// What the middle of the page shows.
    @State private var pane = Pane.cover

    private enum Pane { case cover, lyrics, queue }

    var body: some View {
        if let track = now.track {
            VStack(spacing: 24) {
                Capsule().fill(.secondary.opacity(0.5)).frame(width: 36, height: 5).padding(.top, 8)
                    .accessibilityHidden(true)
                switch pane {
                case .cover:
                    Spacer(minLength: 0)
                    IOSMusicArt(url: track.artwork.poster, pixels: 1200)
                        .clipShape(.rect(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
                        .scaleEffect(now.isPlaying ? 1 : 0.88)
                        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: now.isPlaying)
                        .padding(.horizontal, 12)
                case .lyrics: IOSLyricsView()
                case .queue: IOSUpNextView()
                }
                titleRow(track)
                scrubber(track)
                transport
                Spacer(minLength: 0)
                bottomRow
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)
            .background { backdrop(track) }
            .presentationDragIndicator(.hidden)
        }
    }

    // MARK: - Pieces

    private func titleRow(_ track: MusicTrack) -> some View {
        let _ = now.overrides
        let favorite = queue.isFavorite(track)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.title3.weight(.semibold)).lineLimit(1)
                Text([track.artistName, track.albumTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Button { _ = queue.toggleFavorite(track) } label: {
                Image(systemName: favorite ? "star.fill" : "star").font(.title3)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel(favorite ? String(localized: "Unfavorite") : String(localized: "Favorite"))
            Menu {
                IOSAddToPlaylistMenu(tracks: { [track] in [track] }, providerID: track.ref.providerID)
            } label: {
                Image(systemName: "ellipsis").font(.title3).frame(width: 40, height: 40)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("More")
        }
    }

    private func scrubber(_ track: MusicTrack) -> some View {
        let duration = max(queue.duration, track.duration, 1)
        let position = min(scrubbing ?? queue.currentTime, duration)
        return VStack(spacing: 2) {
            Slider(value: Binding(get: { position }, set: { scrubbing = $0 }), in: 0...duration) { editing in
                if !editing, let target = scrubbing {
                    queue.seek(to: target)
                    scrubbing = nil
                }
            }
            HStack {
                Text(musicClock(position))
                Spacer()
                Text("-" + musicClock(duration - position))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack {
            Button { queue.skipToPrevious() } label: { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel("Previous")
            Spacer()
            Button { queue.togglePlayPause() } label: {
                if now.state == .loading {
                    ProgressView().controlSize(.large)
                } else {
                    Image(systemName: now.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 44))
                }
            }
            .frame(width: 64, height: 64)
            .accessibilityLabel(now.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
            Spacer()
            Button { queue.skipToNext() } label: { Image(systemName: "forward.fill").font(.title) }
                .accessibilityLabel("Next")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private var bottomRow: some View {
        HStack {
            Button { queue.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.title3).foregroundStyle(queue.isShuffled ? Color.accentColor : .secondary)
            }
            .accessibilityLabel("Shuffle")
            .accessibilityAddTraits(queue.isShuffled ? .isSelected : [])
            Spacer()
            paneButton(.lyrics, symbol: "quote.bubble", label: "Lyrics")
                .disabled(queue.currentLyrics == nil)
            Spacer()
            IOSMusicRoutePicker().frame(width: 32, height: 32)
            Spacer()
            paneButton(.queue, symbol: "list.bullet", label: "Up Next")
            Spacer()
            Button { queue.cycleRepeatMode() } label: {
                Image(systemName: queue.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(queue.repeatMode == .off ? .secondary : Color.accentColor)
            }
            .accessibilityLabel("Repeat")
            .accessibilityAddTraits(queue.repeatMode == .off ? [] : .isSelected)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
    }

    private func paneButton(_ target: Pane, symbol: String, label: LocalizedStringKey) -> some View {
        Button { pane = pane == target ? .cover : target } label: {
            Image(systemName: symbol).font(.title3).foregroundStyle(pane == target ? Color.accentColor : .secondary)
        }
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(pane == target ? .isSelected : [])
    }

    /// The cover, blurred and dimmed: the page takes its colors from the music.
    private func backdrop(_ track: MusicTrack) -> some View {
        ZStack {
            Rectangle().fill(.background)
            IOSMusicArt(url: track.artwork.poster, pixels: 180)
                .scaleEffect(3)
                .blur(radius: 70)
                .opacity(0.8)
        }
        .ignoresSafeArea()
    }
}

/// The system AirPlay button, tinted to sit with the other controls.
private struct IOSMusicRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .tintColor
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
