// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AppKit
import SwiftUI

/// The time-synced lyrics for the song playing: the current line large, the rest dimmed. A click on a line seeks to it.
struct MacLyricsView: View {
    @ObservedObject private var queue = MusicQueue.shared

    var body: some View {
        if let lines = queue.currentLyrics, !lines.isEmpty {
            let active = lines.activeIndex(at: queue.currentTime, lead: MusicLyricLine.lead)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(lines.indices, id: \.self) { index in
                            Button { queue.seek(to: lines[index].start) } label: {
                                Text(lines[index].text)
                                    .font(.title.weight(.bold))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .opacity(index == active ? 1 : 0.35)
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(.vertical, 60)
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

/// What plays next. A double click jumps to that song.
struct MacUpNextView: View {
    @ObservedObject private var queue = MusicQueue.shared

    var body: some View {
        if queue.queue.isEmpty {
            ContentUnavailableView("Nothing Up Next", systemImage: "list.bullet")
        } else {
            List {
                Section("Up Next") {
                    ForEach(queue.queue.indices, id: \.self) { index in
                        let track = queue.queue[index]
                        HStack(spacing: 12) {
                            MacMusicArt(url: track.artwork.poster, providerID: track.ref.providerID, size: 40)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title).lineLimit(1)
                                if let artist = track.artistName {
                                    Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(MacMusicFormat.clock(track.duration)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { queue.jumpToQueueItem(at: index) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { queue.jumpToQueueItem(at: index) }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }
}

/// "Add to Playlist": New Playlist, then the tracks' own server's regular playlists.
struct MacAddToPlaylistMenu: View {
    let tracks: MusicActions.TrackSource
    let providerID: String

    var body: some View {
        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            Button("New Playlist", systemImage: "plus") {
                guard let name = Self.askName() else { return }
                MusicActions.createPlaylist(named: name, seededWith: tracks, on: providerID)
            }
            ForEach(MusicActions.playlists.filter { $0.ref.providerID == providerID }) { playlist in
                Button(playlist.title, systemImage: "music.note.list") { MusicActions.add(tracks, to: playlist) }
            }
        }
    }

    private static func askName() -> String? {
        let alert = NSAlert()
        alert.messageText = String(localized: "New Playlist")
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
