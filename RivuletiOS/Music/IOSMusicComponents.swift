// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// A pushed Music page. Registered once on the Music tab's stack.
enum IOSMusicRoute: Hashable {
    case destination(MediaLibrary, MusicLibraryDestination)
    case genres(MediaLibrary)
    case album(MusicAlbum)
    case artist(MusicArtist)
    case playlist(MusicPlaylist)
}

extension MusicLibraryEntry {
    /// The page a tap opens; a song plays instead.
    var route: IOSMusicRoute? {
        switch self {
        case .album(let album): .album(album)
        case .artist(let artist): .artist(artist)
        case .playlist(let playlist): .playlist(playlist)
        case .track: nil
        }
    }
}

/// The queue's current track and favorites, without its twice-a-second clock: rows watch this, not the queue.
@MainActor
final class IOSMusicNowState: ObservableObject {
    static let shared = IOSMusicNowState()
    @Published private(set) var track: MusicTrack?
    @Published private(set) var state: MusicPlaybackState = .idle
    @Published private(set) var overrides: [MediaItemRef: Bool] = [:]
    private var bag = Set<AnyCancellable>()

    var isPlaying: Bool { state == .playing }

    private init() {
        let queue = MusicQueue.shared
        queue.$currentTrack.removeDuplicates { $0?.ref == $1?.ref }.sink { [weak self] in self?.track = $0 }.store(in: &bag)
        queue.$playbackState.removeDuplicates().sink { [weak self] in self?.state = $0 }.store(in: &bag)
        queue.$favoriteOverrides.sink { [weak self] in self?.overrides = $0 }.store(in: &bag)
    }
}

/// "3:07", or "1:02:09" past an hour.
func musicClock(_ time: TimeInterval) -> String {
    let total = Int(max(0, time.rounded()))
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: - Artwork

/// Square cover art, sized by the server to `pixels` and drawn through the shared iOS cache.
struct IOSMusicArt: View {
    let url: URL?
    var pixels = 480
    var symbol = "music.note"

    var body: some View {
        IOSPlexImage(url: url.map { ArtworkSizing.fitted($0, maxPixel: pixels) })
            .overlay {
                if url == nil { Image(systemName: symbol).font(.title2).foregroundStyle(.secondary) }
            }
            .aspectRatio(1, contentMode: .fit)
    }
}

/// An album, playlist or artist tile: square art (a circle for an artist) over a title and a line.
struct IOSMusicTile: View {
    let url: URL?
    let title: String
    var subtitle: String?
    var isArtist = false

    var body: some View {
        VStack(alignment: isArtist ? .center : .leading, spacing: 4) {
            IOSMusicArt(url: url, symbol: isArtist ? "music.mic" : "music.note")
                .clipShape(isArtist ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: 8)))
                .padding(.bottom, 4)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: isArtist ? .center : .leading)
        .accessibilityElement(children: .combine)
    }
}

extension MusicAlbum {
    /// "Artist" or "Artist · 2019".
    var subtitleLine: String? {
        [artistName, year.map(String.init)].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Buttons and rows

/// Play and Shuffle, the pair every Music page opens with.
struct IOSMusicPlayButtons: View {
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
            Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}

/// One song: a track number or cover, the title, the star, the length. The playing song is marked.
struct IOSMusicTrackRow: View {
    let track: MusicTrack
    /// Shown instead of cover art on an album page.
    var number: Int?
    var showsArt = false
    /// "Artist · Album" under the title, as in the Songs list.
    var showsAlbum = false
    let play: () -> Void
    @ObservedObject private var now = IOSMusicNowState.shared

    var body: some View {
        let isCurrent = now.track?.ref == track.ref
        let _ = now.overrides
        Button(action: play) {
            HStack(spacing: 12) {
                leading(isCurrent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).foregroundStyle(isCurrent ? Color.accentColor : .primary).lineLimit(1)
                    if let line = subtitle {
                        Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if MusicQueue.shared.isFavorite(track) {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Favorite")
                }
                Text(musicClock(track.duration)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            let favorite = MusicQueue.shared.isFavorite(track)
            Button(favorite ? String(localized: "Unfavorite") : String(localized: "Favorite"),
                   systemImage: favorite ? "star.slash" : "star") { _ = MusicQueue.shared.toggleFavorite(track) }
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { MusicActions.playNext { [track] in [track] } }
            Button("Play After", systemImage: "text.line.last.and.arrowtriangle.forward") { MusicActions.playAfter { [track] in [track] } }
            IOSAddToPlaylistMenu(tracks: { [track] in [track] }, providerID: track.ref.providerID)
        }
    }

    private var subtitle: String? {
        guard showsAlbum else { return number == nil ? track.artistName : nil }
        return [track.artistName, track.albumTitle].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func leading(_ isCurrent: Bool) -> some View {
        if let number {
            ZStack {
                if isCurrent {
                    Image(systemName: "speaker.wave.2.fill").symbolEffect(.variableColor.iterative, isActive: now.isPlaying)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("\(number)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .frame(width: 26)
        } else if showsArt {
            IOSMusicArt(url: track.artwork.poster, pixels: 180)
                .frame(width: 48, height: 48)
                .clipShape(.rect(cornerRadius: 6))
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.4))
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: now.isPlaying)
                    }
                }
        }
    }
}

/// A list's status line while it has nothing to show: a spinner, or a retry.
struct IOSMusicStatus: View {
    let isLoading: Bool
    let failed: Bool
    let isEmpty: Bool
    let retry: () -> Void

    var body: some View {
        if failed {
            ContentUnavailableView {
                Label("Couldn't Load Music", systemImage: "wifi.exclamationmark")
            } actions: {
                Button("Try Again", action: retry).buttonStyle(.bordered)
            }
        } else if isLoading {
            ProgressView()
        } else if isEmpty {
            ContentUnavailableView("Nothing Here", systemImage: "music.note")
        }
    }
}
