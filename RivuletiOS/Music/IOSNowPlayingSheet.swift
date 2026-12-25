// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AVKit
import MediaPlayer
import SwiftUI

struct IOSNowPlayingSheet: View {
    @ObservedObject private var now = IOSMusicNowState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pane = Pane.cover

    private enum Pane { case cover, lyrics, queue }

    var body: some View {
        if let track = now.track {
            GeometryReader { proxy in
                let wide = proxy.size.width > proxy.size.height
                let spacing: CGFloat = proxy.size.height < 690 ? 8 : 20
                Group {
                    if wide {
                        HStack(spacing: 32) {
                            content(track)
                            VStack(spacing: spacing) {
                                titleRow(track)
                                controls(track)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        VStack(spacing: spacing) {
                            if pane != .cover { titleRow(track) }
                            content(track)
                            if pane == .cover { titleRow(track) }
                            controls(track)
                        }
                    }
                }
                .padding(.horizontal, wide ? 20 : 30)
                .padding(.top, wide ? 16 : 28)
                .padding(.bottom, 10)
                .frame(maxWidth: wide ? 980 : 540)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background { backdrop(track) }
            .foregroundStyle(.white)
            .tint(.white)
            .preferredColorScheme(.dark)
            .presentationDragIndicator(.visible)
            .modifier(IOSMusicAlerts())
        }
    }

    @ViewBuilder
    private func content(_ track: MusicTrack) -> some View {
        Group {
            switch pane {
            case .cover:
                IOSMusicArt(url: track.artwork.poster, pixels: 1200)
                    .clipShape(.rect(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 14)
                    .scaleEffect(now.isPlaying || reduceMotion ? 1 : 0.82)
                    .animation(.spring(response: 0.45, dampingFraction: 0.8), value: now.isPlaying)
            case .lyrics: IOSLyricsView()
            case .queue: IOSUpNextView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func titleRow(_ track: MusicTrack) -> some View {
        let favorite = MusicQueue.shared.isFavorite(track)
        return HStack(spacing: 6) {
            if pane != .cover {
                Button { show(.cover) } label: {
                    IOSMusicArt(url: track.artwork.poster, pixels: 180)
                        .frame(width: 52, height: 52)
                        .clipShape(.rect(cornerRadius: 7))
                }
                .accessibilityLabel("Show Artwork")
                .padding(.trailing, 6)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).font(.title3.weight(.semibold))
                if let artist = track.artistName ?? track.albumTitle {
                    Text(artist).font(.title3).foregroundStyle(.white.opacity(0.72))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { _ = MusicQueue.shared.toggleFavorite(track) } label: {
                roundIcon(favorite ? "star.fill" : "star")
            }
            .accessibilityLabel(favorite ? String(localized: "Unfavorite") : String(localized: "Favorite"))
            Menu {
                if let album = track.albumTitle { Text(album) }
                IOSAddToPlaylistMenu(tracks: { [track] in [track] }, providerID: track.ref.providerID)
            } label: {
                roundIcon("ellipsis")
            }
            .accessibilityLabel("More")
        }
        .buttonStyle(.plain)
    }

    private func roundIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold))
            .frame(width: 34, height: 34)
            .background(.white.opacity(0.16), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func controls(_ track: MusicTrack) -> some View {
        IOSMusicProgress(track: track)
            .id(track.ref)
        HStack {
            Button { MusicQueue.shared.skipToPrevious() } label: {
                Image(systemName: "backward.fill").frame(width: 60, height: 60)
            }
            .accessibilityLabel("Previous")
            Spacer()
            Button { MusicQueue.shared.togglePlayPause() } label: {
                if now.state == .loading {
                    ProgressView().controlSize(.large)
                } else {
                    Image(systemName: now.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 48))
                }
            }
            .frame(width: 64, height: 64)
            .accessibilityLabel(now.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
            Spacer()
            Button { MusicQueue.shared.skipToNext() } label: {
                Image(systemName: "forward.fill").frame(width: 60, height: 60)
            }
            .accessibilityLabel("Next")
        }
        .font(.system(size: 32))
        .buttonStyle(.plain)
        .padding(.horizontal, 18)

        // Simulator has no adjustable output and renders an empty MPVolumeView.
        #if !targetEnvironment(simulator)
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").accessibilityHidden(true)
            IOSMusicVolume().frame(height: 32)
            Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.7))
        #endif

        HStack {
            paneButton(.lyrics, symbol: "quote.bubble", label: "Lyrics")
                .disabled(!now.hasLyrics && pane != .lyrics)
            Spacer()
            IOSMusicRoutePicker().frame(width: 44, height: 44)
            Spacer()
            paneButton(.queue, symbol: "list.bullet", label: "Playing Next")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 26)
    }

    private func show(_ target: Pane) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            pane = pane == target ? .cover : target
        }
    }

    private func paneButton(_ target: Pane, symbol: String, label: LocalizedStringKey) -> some View {
        Button { show(target) } label: {
            Image(systemName: symbol).font(.title2)
                .frame(width: 44, height: 44)
                .background(.white.opacity(pane == target ? 0.22 : 0), in: .rect(cornerRadius: 12))
        }
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(pane == target ? .isSelected : [])
    }

    private func backdrop(_ track: MusicTrack) -> some View {
        Color(white: 0.17)
            .overlay {
                if let url = track.artwork.poster {
                    IOSMusicArt(url: url, pixels: 180)
                        .scaledToFill()
                        .scaleEffect(1.35)
                        .blur(radius: 65)
                        .saturation(1.45)
                }
            }
            .overlay(LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.65)],
                                    startPoint: .top, endPoint: .bottom))
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Only the progress view and the active pane need the playback clock.
private struct IOSMusicProgress: View {
    let track: MusicTrack
    @ObservedObject private var queue = MusicQueue.shared
    @GestureState private var scrubbing: Double?
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let duration = max(queue.duration, track.duration, 1)
        let position = min(max(0, scrubbing ?? queue.currentTime), duration)
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            VStack(spacing: 7) {
                Capsule().fill(.white.opacity(0.25))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white.opacity(scrubbing == nil ? 0.72 : 1))
                            .frame(width: width * position / duration)
                    }
                    .frame(height: scrubbing == nil ? 6 : 11)
                    .animation(.easeOut(duration: 0.15), value: scrubbing != nil)
                HStack {
                    Text(musicClock(position))
                    Spacer()
                    Text("−" + musicClock(duration - position))
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($scrubbing) { value, state, _ in
                    state = target(value.location.x / width, duration: duration)
                }
                .onEnded { value in
                    queue.seek(to: target(value.location.x / width, duration: duration))
                })
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback Position")
        .accessibilityValue("\(musicClock(position)) of \(musicClock(duration))")
        .accessibilityAdjustableAction { adjustment in
            queue.seek(to: min(duration, max(0, position + (adjustment == .increment ? 10 : -10))))
        }
    }

    private func target(_ fraction: Double, duration: TimeInterval) -> TimeInterval {
        min(1, max(0, direction == .rightToLeft ? 1 - fraction : fraction)) * duration
    }
}

private struct IOSMusicVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volume = MPVolumeView()
        volume.tintColor = .white.withAlphaComponent(0.75)
        volume.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return volume
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

private struct IOSMusicRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .white
        picker.activeTintColor = .systemPink
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
