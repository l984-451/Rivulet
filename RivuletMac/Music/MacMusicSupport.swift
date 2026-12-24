// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AppKit
import Combine
import MediaPlayer
import SwiftUI

extension MusicHost {
    /// The Mac's answers for music playback: a cover for the system card, and an alert for a failed request.
    /// macOS has no audio session, so the other hooks stay at their defaults.
    static func installMac() {
        nowPlayingArtwork = { url in
            guard let image = await MacArtworkCache.shared.image(for: url) else { return nil }
            return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
        }
        localFile = { DownloadCenter.shared.localMusicFile(for: $0) }
        downloadedMusic = { DownloadCenter.shared.downloadedMusic }
        MusicActions.onFailure = { error in
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't Play")
            alert.informativeText = MusicActions.failureMessage(error)
            alert.runModal()
        }
    }
}

/// The few things of `MusicQueue` that rows and tiles read, republished only when they change.
/// A row that observed the queue itself would redraw twice a second with the clock.
@MainActor
final class MacMusicState: ObservableObject {
    static let shared = MacMusicState()

    @Published private(set) var currentRef: MediaItemRef?
    @Published private(set) var isPlaying = false
    @Published private(set) var hasTrack = false
    @Published private(set) var isShuffled = false
    @Published private(set) var repeatMode = MusicRepeatMode.off
    @Published private(set) var favorites: [MediaItemRef: Bool] = [:]
    /// The Now Playing page is up. The queue's own flag follows it: `MusicActions.play` raises that
    /// one, and only this page should fetch lyrics.
    @Published var showsNowPlaying = false {
        didSet { MusicQueue.shared.showNowPlaying = showsNowPlaying }
    }
    private var bag = Set<AnyCancellable>()

    private init() {
        let queue = MusicQueue.shared
        queue.$currentTrack.map { $0?.ref }.removeDuplicates().assign(to: &$currentRef)
        queue.$currentTrack.map { $0 != nil }.removeDuplicates().assign(to: &$hasTrack)
        queue.$playbackState.map { $0 == .playing }.removeDuplicates().assign(to: &$isPlaying)
        queue.$isShuffled.removeDuplicates().assign(to: &$isShuffled)
        queue.$repeatMode.removeDuplicates().assign(to: &$repeatMode)
        queue.$favoriteOverrides.assign(to: &$favorites)
        // Nothing loaded, or a film started: the page has nothing to show.
        $hasTrack.filter { !$0 }.sink { [weak self] _ in self?.showsNowPlaying = false }.store(in: &bag)
        NotificationCenter.default.publisher(for: .plexPlaybackStarted)
            .sink { [weak self] _ in self?.showsNowPlaying = false }.store(in: &bag)
        // `play*` raises the queue's flag on its own; put it back to what this page says.
        queue.$showNowPlaying.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                guard let self, on != showsNowPlaying else { return }
                queue.showNowPlaying = showsNowPlaying
            }
            .store(in: &bag)
    }
}

/// A square cover, resized by its server. Without an image it shows a note.
struct MacMusicArt: View {
    let url: URL?
    let providerID: String
    /// Square side in points; nil fills the width it is given.
    var size: CGFloat?
    var circular = false
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let pixels = Int((size ?? 220) * displayScale)
        MacImage(url: browse.imageURL(url, providerID: providerID, width: pixels, height: pixels))
            .overlay {
                if url == nil {
                    Image(systemName: circular ? "music.microphone" : "music.note")
                        .font(.system(size: (size ?? 120) * 0.3))
                        .foregroundStyle(.tertiary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
            .overlay {
                (circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
                    .stroke(.primary.opacity(0.1), lineWidth: 0.5)
            }
    }
}

/// An album, artist or playlist in a grid: cover, title, one caption line.
struct MacMusicTile: View {
    let title: String
    let caption: String?
    let artwork: URL?
    let providerID: String
    var circular = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: circular ? .center : .leading, spacing: 6) {
                MacMusicArt(url: artwork, providerID: providerID, circular: circular)
                    .macTileHover()
                Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: circular ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([title, caption].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Play, Shuffle, Play Next, Play Last and Download over an entry's tracks, fetched when asked.
struct MacMusicPlayMenu: View {
    let entry: MusicLibraryEntry

    var body: some View {
        let entry = entry
        Button("Play", systemImage: "play.fill") { MusicActions.play { try await entry.fetchTracks() } }
        Button("Shuffle", systemImage: "shuffle") { MusicActions.play({ try await entry.fetchTracks() }, shuffled: true) }
        Divider()
        Button("Play Next", systemImage: "text.insert") { MusicActions.playNext { try await entry.fetchTracks() } }
        Button("Play Last", systemImage: "text.append") { MusicActions.playAfter { try await entry.fetchTracks() } }
        Divider()
        MacMusicDownloadMenuItem(entry: entry)
    }
}

extension MusicLibraryEntry {
    /// The tracks Play on this entry plays; offline, an album's or artist's downloaded ones.
    func fetchTracks() async throws -> [MusicTrack] {
        switch self {
        case .track(let track): return [track]
        case .album: return try await MusicActions.tracks(under: ref)
        case .artist: return try await MusicActions.tracks(under: ref, artist: true)
        case .playlist(let playlist): return try await MusicActions.playlistTracks(playlist)
        }
    }
}

enum MacMusicFormat {
    /// "3:45", or "1:02:03" past an hour.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "1 hr 5 min" for an album's length.
    static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

/// One track in an album, playlist or Songs list. The row marks what is playing and carries the star.
struct MacMusicTrackRow: View {
    enum Lead { case number(Int?), art }

    let track: MusicTrack
    let lead: Lead
    var showsArtist = false
    @ObservedObject private var state = MacMusicState.shared

    var body: some View {
        let isCurrent = state.currentRef == track.ref
        let favorite = state.favorites[track.ref] ?? MusicQueue.shared.isFavorite(track)
        HStack(spacing: 12) {
            switch lead {
            case .number(let number):
                ZStack {
                    if isCurrent {
                        Image(systemName: state.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text(number.map(String.init) ?? "").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .frame(width: 28)
            case .art:
                MacMusicArt(url: track.artwork.poster, providerID: track.ref.providerID, size: 36)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(1).foregroundStyle(isCurrent ? Color.accentColor : .primary)
                if showsArtist, let line = [track.artistName, track.albumTitle].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                    Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button {
                MusicQueue.shared.toggleFavorite(track)
            } label: {
                Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? Color.yellow : .secondary)
            }
            .buttonStyle(.plain)
            .opacity(favorite ? 1 : 0.5)
            .help(favorite ? "Remove from Favorites" : "Add to Favorites")
            Text(MacMusicFormat.clock(track.duration)).foregroundStyle(.secondary).monospacedDigit().frame(width: 52, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
