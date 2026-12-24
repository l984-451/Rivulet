// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The time-synced lyrics for the song playing: the current line large, the rest dimmed. A tap on a line seeks to it.
struct IOSLyricsView: View {
    @ObservedObject private var queue = MusicQueue.shared

    var body: some View {
        if let lines = queue.currentLyrics, !lines.isEmpty {
            let active = lines.activeIndex(at: queue.currentTime, lead: MusicLyricLine.lead)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(lines.indices, id: \.self) { index in
                            Button { queue.seek(to: lines[index].start) } label: {
                                Text(lines[index].text)
                                    .font(.title.bold())
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .opacity(index == active ? 1 : 0.4)
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(.vertical, 40)
                }
                .onChange(of: active, initial: true) { _, line in
                    if let line { withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(line, anchor: .center) } }
                }
            }
        } else {
            ContentUnavailableView("No Lyrics", systemImage: "quote.bubble")
        }
    }
}

/// Queue positions, including repeated songs, are distinct even when they share a track ref.
struct IOSUpNextView: View {
    @ObservedObject private var queue = MusicQueue.shared
    @State private var showingHistory = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(showingHistory ? "History" : "Playing Next").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                modeButton("clock.arrow.circlepath", label: "History", selected: showingHistory) {
                    showingHistory.toggle()
                }
                modeButton("shuffle", label: "Shuffle", selected: queue.isShuffled) { queue.toggleShuffle() }
                modeButton(queue.repeatMode == .one ? "repeat.1" : "repeat", label: "Repeat",
                           selected: queue.repeatMode != .off) { queue.cycleRepeatMode() }
                    .accessibilityValue(queue.repeatMode == .one ? Text("One") : queue.repeatMode == .all ? Text("All") : Text("Off"))
            }
            if showingHistory && queue.history.isEmpty {
                ContentUnavailableView("No History", systemImage: "clock")
            } else if !showingHistory && queue.queue.isEmpty {
                ContentUnavailableView("Nothing Up Next", systemImage: "list.bullet")
            } else {
                List {
                    if showingHistory {
                        ForEach(queue.history.enumerated().reversed(), id: \.offset) { index, track in
                            row(track) { queue.jumpToHistoryItem(at: index) }
                        }
                    } else {
                        let upcoming = queue.queue
                        ForEach(upcoming.enumerated(), id: \.offset) { index, track in
                            row(track) { queue.jumpToQueueItem(at: index) }
                        }
                        .onMove { from, to in
                            queue.editUpcoming(upcoming) { $0.move(fromOffsets: from, toOffset: to) }
                        }
                        .onDelete { offsets in
                            queue.editUpcoming(upcoming) { $0.remove(atOffsets: offsets) }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .id(showingHistory)
            }
        }
    }

    private func row(_ track: MusicTrack, play: @escaping () -> Void) -> some View {
        Button(action: play) {
            HStack(spacing: 12) {
                IOSMusicArt(url: track.artwork.poster, pixels: 180)
                    .frame(width: 44, height: 44)
                    .clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                    if let artist = track.artistName {
                        Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(musicClock(track.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
        .listRowBackground(Color.clear)
    }

    private func modeButton(_ symbol: String, label: LocalizedStringKey, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(selected ? 0.3 : 0.09), in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A song's "Add to Playlist": New Playlist, then the server's own regular playlists.
struct IOSAddToPlaylistMenu: View {
    let tracks: MusicActions.TrackSource
    let providerID: String

    var body: some View {
        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            Button("New Playlist", systemImage: "plus") {
                IOSMusicSession.shared.newPlaylist = IOSNewPlaylistRequest(tracks: { try await tracks() }, providerID: providerID)
            }
            ForEach(MusicActions.playlists.filter { $0.ref.providerID == providerID }) { playlist in
                Button(playlist.title, systemImage: "music.note.list") { MusicActions.add({ try await tracks() }, to: playlist) }
            }
        }
    }
}

/// A New Playlist waiting for its name; the root host shows the alert.
struct IOSNewPlaylistRequest {
    let tracks: MusicActions.TrackSource
    let providerID: String
}
