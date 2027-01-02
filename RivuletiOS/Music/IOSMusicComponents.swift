// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// A pushed Music page. Registered once on the Music tab's stack.
enum IOSMusicRoute: Hashable {
    case destination(MediaLibrary, MusicLibraryDestination, filter: MusicListFilter = .all)
    case genres(MediaLibrary)
    case downloaded(MediaLibrary)
    /// `zoom` names the tile it opened from, so the push and the pop zoom from it.
    case album(MusicAlbum, zoom: String? = nil)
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
    @Published private(set) var hasLyrics = false
    @Published private(set) var overrides: [MediaItemRef: Bool] = [:]
    private var bag = Set<AnyCancellable>()

    var isPlaying: Bool { state == .playing }

    private init() {
        let queue = MusicQueue.shared
        queue.$currentTrack.removeDuplicates { $0?.ref == $1?.ref }.sink { [weak self] in self?.track = $0 }.store(in: &bag)
        queue.$playbackState.removeDuplicates().sink { [weak self] in self?.state = $0 }.store(in: &bag)
        queue.$currentLyrics.map { $0?.isEmpty == false }.removeDuplicates().assign(to: &$hasLyrics)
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
            .id(url)
            .overlay {
                if url == nil { Image(systemName: symbol).font(.title2).foregroundStyle(.secondary) }
            }
            .aspectRatio(1, contentMode: .fit)
    }
}

/// An album, playlist or artist tile: square art (a circle for an artist) over a title and a line.
struct IOSMusicTile: View {
    /// Two across on a phone, as Apple Music's grids.
    static let columns = [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .top)]

    let url: URL?
    let title: String
    var subtitle: String?
    var isArtist = false
    /// The art is the source of a zoom into the page.
    var zoom: String?

    var body: some View {
        VStack(alignment: isArtist ? .center : .leading, spacing: 2) {
            IOSMusicArt(url: url, symbol: isArtist ? "music.mic" : "music.note")
                .clipShape(isArtist ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: 8)))
                .musicZoomSource(zoom)
                .padding(.bottom, 4)
            Text(title).font(.subheadline).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: isArtist ? .center : .leading)
        .accessibilityElement(children: .combine)
    }
}

struct IOSAlbumLink: View {
    let album: MusicAlbum
    let subtitle: String?
    @Environment(\.plexZoomScope) private var scope

    var body: some View {
        let zoom = "music|\(scope)|\(album.ref.providerID)|\(album.ref.itemID)"
        NavigationLink(value: IOSMusicRoute.album(album, zoom: zoom)) {
            IOSMusicTile(url: album.artwork.poster, title: album.title, subtitle: subtitle, zoom: zoom)
        }
        .buttonStyle(.plain)
        .contextMenu { IOSMusicAlbumMenu(album: album) }
    }
}

/// An album row or tile's long press, in Apple Music's order.
struct IOSMusicAlbumMenu: View {
    let album: MusicAlbum

    var body: some View {
        let tracks: MusicActions.TrackSource = { [ref = album.ref] in try await MusicActions.tracks(under: ref) }
        ControlGroup {
            IOSMusicDownloadAction(source: tracks, under: album.ref)
            IOSMusicFavoriteAction(ref: album.ref, stored: album.userState.isFavorite)
        }
        Button("Play", systemImage: "play.fill") { MusicActions.play(tracks) }
        Button("Shuffle", systemImage: "shuffle") { MusicActions.play(tracks, shuffled: true) }
        Divider()
        IOSMusicQueueActions(tracks: tracks, providerID: album.ref.providerID)
    }
}

/// An artist row or tile's long press.
struct IOSMusicArtistMenu: View {
    let artist: MusicArtist

    var body: some View {
        let tracks: MusicActions.TrackSource = { [ref = artist.ref] in try await MusicActions.tracks(under: ref, artist: true) }
        ControlGroup {
            IOSMusicDownloadAction(source: tracks, under: artist.ref)
            IOSMusicFavoriteAction(ref: artist.ref, stored: artist.userState.isFavorite)
        }
        Button("Play", systemImage: "play.fill") { MusicActions.play(tracks) }
        Button("Shuffle", systemImage: "shuffle") { MusicActions.play(tracks, shuffled: true) }
        Divider()
        IOSMusicQueueActions(tracks: tracks, providerID: artist.ref.providerID)
    }
}

extension View {
    /// The art an album page zooms out of. Nil, or no namespace on the stack, leaves it plain.
    func musicZoomSource(_ id: String?) -> some View { modifier(MusicZoom(id: id, isSource: true)) }
    /// An album page's zoom from the tile it opened from.
    func musicZoomDestination(_ id: String?) -> some View { modifier(MusicZoom(id: id, isSource: false)) }
}

private struct MusicZoom: ViewModifier {
    let id: String?
    let isSource: Bool
    @Environment(\.plexZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if let id, let namespace {
            if isSource {
                content.matchedTransitionSource(id: id, in: namespace)
            } else {
                content.navigationTransition(.zoom(sourceID: id, in: namespace))
            }
        } else {
            content
        }
    }
}

extension View {
    /// An album or playlist page's background, tinted from its cover as Apple Music's.
    func musicArtworkBackground(_ url: URL?) -> some View { modifier(MusicArtworkBackground(url: url)) }
}

private struct MusicArtworkBackground: ViewModifier {
    let url: URL?
    @State private var tint: Color?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                Group {
                    if let tint {
                        tint.mix(with: scheme == .dark ? .black : .white, by: scheme == .dark ? 0.55 : 0.7)
                    } else {
                        Color(.systemBackground)
                    }
                }
                .ignoresSafeArea()
            }
            .task(id: url) { await load() }
    }

    /// The cover's dominant color, read off the main thread from the copy the header already loaded.
    private func load() async {
        guard let url, let image = await IOSArtworkCache.shared.image(for: ArtworkSizing.fitted(url, maxPixel: 900)),
              let cgImage = image.cgImage else { return }
        let color = await Task.detached(priority: .utility) { ArtworkColor.dominant(cgImage) }.value
        guard !Task.isCancelled, let color else { return }
        withAnimation(.easeOut(duration: 0.35)) { tint = Color(cgColor: color) }
    }
}

// MARK: - Buttons and rows

/// Play and Shuffle, two equal capsules at the top of Albums and Songs.
struct IOSMusicPlayButtons: View {
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            capsule("Play", symbol: "play.fill", action: play)
            capsule("Shuffle", symbol: "shuffle", action: shuffle)
        }
    }

    private func capsule(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 45)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(Color(.secondarySystemBackground), in: .capsule)
    }
}

/// An album or playlist page's controls: round Shuffle, the white Play capsule, round Download.
struct IOSMusicPageControls<Download: View>: View {
    let play: () -> Void
    let shuffle: () -> Void
    let isEmpty: Bool
    @ViewBuilder let download: Download

    var body: some View {
        HStack(spacing: 14) {
            Button(action: shuffle) { round("shuffle") }
                .accessibilityLabel("Shuffle")
            Button(action: play) {
                Label("Play", systemImage: "play.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(.systemBackground))
                    .frame(width: 160, height: 48)
                    .background(.primary, in: .capsule)
            }
            download
        }
        .buttonStyle(.plain)
        .disabled(isEmpty)
    }

    private func round(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

/// Download, its progress ring while saving, and a filled glyph once every track is on the device. A tap on that removes them.
struct IOSMusicDownloadButton: View {
    /// The tracks on the page, for the state.
    let tracks: [MusicTrack]
    var playlist: MusicPlaylist?
    /// Every track: more than `tracks` while a playlist's pages are still to come.
    let source: MusicActions.TrackSource
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let state = downloads.musicDownloadState(for: tracks.map(\.ref))
        Button {
            switch state {
            case .downloaded, .downloading: downloads.removeMusicDownloads(tracks.map(\.ref), playlist: playlist?.ref)
            case .none, .failed:
                Task {
                    do { downloads.downloadMusic(try await source(), playlist: playlist) } catch { MusicActions.onFailure(error) }
                }
            }
        } label: {
            Group {
                switch state {
                case .downloading(let fraction):
                    ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small).tint(.primary)
                case .downloaded: Image(systemName: "arrow.down.circle.fill")
                case .failed: Image(systemName: "exclamationmark.arrow.circlepath")
                case .none: Image(systemName: "arrow.down")
                }
            }
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .glassEffect(.regular.interactive(), in: .circle)
            .contentTransition(.symbolEffect(.replace))
            .animation(.snappy, value: state)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .downloaded || isDownloading(state) ? "Remove Download" : "Download")
    }

    private func isDownloading(_ state: MusicDownloadState) -> Bool {
        if case .downloading = state { true } else { false }
    }
}

/// A menu's Download or Remove Download for an album, artist or playlist whose tracks are fetched on tap.
struct IOSMusicDownloadAction: View {
    let source: MusicActions.TrackSource
    /// The album or artist the tracks belong to; nil for a playlist.
    var under: MediaItemRef?
    var playlist: MusicPlaylist?
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let saved = savedRefs
        if saved.isEmpty {
            Button("Download", systemImage: "arrow.down.circle") {
                Task {
                    do { downloads.downloadMusic(try await source(), playlist: playlist) } catch { MusicActions.onFailure(error) }
                }
            }
        } else {
            Button("Remove Download", systemImage: "trash", role: .destructive) {
                downloads.removeMusicDownloads(saved, playlist: playlist?.ref)
            }
        }
    }

    private var savedRefs: [MediaItemRef] {
        if let playlist { return downloads.downloadedTracks(inPlaylist: playlist.ref).map(\.ref) }
        guard let under else { return [] }
        return downloads.downloadedMusic.tracks.filter { $0.albumRef == under || $0.artistRef == under }.map(\.ref)
    }
}

/// Favorite or Undo Favorite for an album or artist; the queue holds the toggle so the page and menus agree.
struct IOSMusicFavoriteAction: View {
    let ref: MediaItemRef
    let stored: Bool
    @ObservedObject private var now = IOSMusicNowState.shared

    var body: some View {
        let favorite = MusicQueue.shared.isFavorite(ref, stored: stored)
        Button(favorite ? String(localized: "Undo Favorite") : String(localized: "Favorite"),
               systemImage: favorite ? "star.slash" : "star") {
            MusicQueue.shared.toggleFavorite(ref, stored: stored)
        }
    }
}

/// One song: a star gutter, a track number or cover, the title and artist, a "..." menu. The playing song is marked.
struct IOSMusicTrackRow: View {
    let track: MusicTrack
    /// Shown instead of cover art on an album page.
    var number: Int?
    var showsArt = false
    let play: () -> Void
    @ObservedObject private var now = IOSMusicNowState.shared
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let isCurrent = now.track?.ref == track.ref
        HStack(spacing: 0) {
            Button(action: play) {
                HStack(spacing: 10) {
                    Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.pink)
                        .frame(width: 10)
                        .opacity(MusicQueue.shared.isFavorite(track) ? 1 : 0)
                        .accessibilityHidden(!MusicQueue.shared.isFavorite(track))
                        .accessibilityLabel("Favorite")
                    leading(isCurrent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).foregroundStyle(isCurrent ? Color.pink : .primary).lineLimit(1)
                        if number == nil, let artist = track.artistName {
                            Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    downloadMark
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis").font(.body.bold()).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.primary)
            .accessibilityLabel("More for \(track.title)")
        }
        .contextMenu { actions }
        .swipeActions(edge: .leading) {
            Button { MusicActions.playNext { [track] in [track] } } label: {
                Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward").labelStyle(.iconOnly)
            }
            .tint(.indigo)
            Button { MusicActions.playAfter { [track] in [track] } } label: {
                Label("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward").labelStyle(.iconOnly)
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing) {
            // No destructive role: SwiftUI would animate the row away, and it stays.
            if downloads.musicRecord(for: track.ref) == nil {
                Button { downloads.downloadMusic([track]) } label: {
                    Label("Download", systemImage: "arrow.down").labelStyle(.iconOnly)
                }
                .tint(.blue)
            } else {
                Button { downloads.removeMusicDownloads([track.ref]) } label: {
                    Label("Remove Download", systemImage: "trash").labelStyle(.iconOnly)
                }
                .tint(.red)
            }
        }
    }

    @ViewBuilder
    private var downloadMark: some View {
        switch downloads.musicDownloadState(for: [track.ref]) {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel("Downloaded")
        case .downloading(let fraction):
            ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.mini)
        case .none, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var actions: some View {
        let favorite = MusicQueue.shared.isFavorite(track)
        ControlGroup {
            if downloads.musicRecord(for: track.ref) == nil {
                Button("Download", systemImage: "arrow.down.circle") { downloads.downloadMusic([track]) }
            } else {
                Button("Remove Download", systemImage: "trash", role: .destructive) {
                    downloads.removeMusicDownloads([track.ref])
                }
            }
            Button(favorite ? String(localized: "Undo Favorite") : String(localized: "Favorite"),
                   systemImage: favorite ? "star.slash" : "star") { _ = MusicQueue.shared.toggleFavorite(track) }
        }
        IOSMusicQueueActions(tracks: { [track] in [track] }, providerID: track.ref.providerID)
        Section {
            // An album page numbers its rows, and the album is already open.
            if number == nil, let ref = track.albumRef {
                NavigationLink(value: IOSMusicRoute.album(MusicAlbum(
                    ref: ref, title: track.albumTitle ?? "", sortTitle: nil, artistRef: track.artistRef,
                    artistName: track.artistName, year: nil, artwork: track.artwork, trackCount: nil,
                    totalDuration: nil, genres: [], userState: .empty))) {
                    Label("Go to Album", systemImage: "square.stack")
                }
            }
            if let ref = track.artistRef, let name = track.artistName {
                NavigationLink(value: IOSMusicRoute.artist(MusicArtist(
                    ref: ref, name: name, sortName: nil, artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
                    genres: [], yearRange: nil, userState: .empty))) {
                    Label("Go to Artist", systemImage: "music.microphone")
                }
            }
        }
    }

    @ViewBuilder
    private func leading(_ isCurrent: Bool) -> some View {
        if let number {
            ZStack {
                if isCurrent {
                    Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: now.isPlaying)
                        .foregroundStyle(.pink)
                } else {
                    Text("\(number)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .frame(width: 26)
        } else if showsArt {
            IOSMusicArt(url: track.artwork.poster, pixels: 180)
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 5))
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.4))
                        Image(systemName: "waveform").foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: now.isPlaying)
                    }
                }
        }
    }
}

struct IOSMusicQueueActions: View {
    let tracks: MusicActions.TrackSource
    let providerID: String

    var body: some View {
        IOSAddToPlaylistMenu(tracks: { try await tracks() }, providerID: providerID)
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { MusicActions.playNext { try await tracks() } }
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { MusicActions.playAfter { try await tracks() } }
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

/// The A to Z strip on a title-sorted list's trailing edge. A touch or drag jumps to the letter under it.
struct IOSMusicLetterStrip: View {
    let index: LibraryAlphabetIndex
    let letter: MusicScrollLetter
    let jump: (_ offset: Int) -> Void
    @State private var picked: Int?
    /// Resets when the system cancels the drag too, which `onEnded` does not report.
    @GestureState private var isTouched = false

    private static let row: CGFloat = 15

    var body: some View {
        VStack(spacing: 0) {
            ForEach(index.entries.indices, id: \.self) { i in
                Text(index.entries[i].title)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: Self.row)
            }
        }
        .foregroundStyle(.pink)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($isTouched) { _, touched, _ in touched = true }.onChanged { value in
            let i = min(max(Int(value.location.y / Self.row), 0), index.entries.count - 1)
            guard i != picked else { return }
            picked = i
            jump(index.entries[i].offset)
            letter.picked = index.entries[i].title
        })
        .onChange(of: isTouched) { if !isTouched { (picked, letter.picked) = (nil, nil) } }
        .onDisappear { letter.picked = nil }
        .sensoryFeedback(.selection, trigger: picked) { _, new in new != nil }
        .accessibilityElement()
        .accessibilityLabel("Index")
        .accessibilityAdjustableAction { direction in
            let current = picked ?? -1
            let i = direction == .increment ? min(current + 1, index.entries.count - 1) : max(current - 1, 0)
            picked = i
            jump(index.entries[i].offset)
        }
    }
}

/// The letter the list is at, large over its middle, while the strip is touched or the list scrolls fast.
struct IOSMusicLetterBubble: View {
    let letter: MusicScrollLetter

    var body: some View {
        ZStack {
            if let shown = letter.shown {
                Text(verbatim: shown)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .frame(width: 96, height: 96)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: letter.shown == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
