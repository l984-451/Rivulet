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
                                    .font(.title2.weight(.bold))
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
                .onChange(of: active) { _, line in
                    if let line { withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(line, anchor: .center) } }
                }
            }
        } else {
            ContentUnavailableView("No Lyrics", systemImage: "quote.bubble")
        }
    }
}

/// What plays next. A tap jumps to that song.
struct IOSUpNextView: View {
    @ObservedObject private var queue = MusicQueue.shared

    var body: some View {
        if queue.queue.isEmpty {
            ContentUnavailableView("Nothing Up Next", systemImage: "list.bullet")
        } else {
            List {
                Section("Up Next") {
                    ForEach(queue.queue.indices, id: \.self) { index in
                        let track = queue.queue[index]
                        Button { queue.jumpToQueueItem(at: index) } label: {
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
                                Text(musicClock(track.duration)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

/// A song's "Add to Playlist": New Playlist, then the server's own regular playlists.
struct IOSAddToPlaylistMenu: View {
    let tracks: MusicActions.TrackSource
    let providerID: String

    var body: some View {
        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            Button("New Playlist", systemImage: "plus") {
                IOSMusicSession.shared.newPlaylist = IOSNewPlaylistRequest(tracks: tracks, providerID: providerID)
            }
            ForEach(MusicActions.playlists.filter { $0.ref.providerID == providerID }) { playlist in
                Button(playlist.title, systemImage: "music.note.list") { MusicActions.add(tracks, to: playlist) }
            }
        }
    }
}

/// A New Playlist waiting for its name; the root host shows the alert.
struct IOSNewPlaylistRequest {
    let tracks: MusicActions.TrackSource
    let providerID: String
}
