// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

@preconcurrency import AVFoundation

/// A title's theme song as its file. `id` names the song, so a show, its season and its
/// episode (which share one) keep playing across pages.
nonisolated struct ThemeSong: Sendable, Equatable {
    let id: String
    let data: Data
}

/// Plays a title's theme song once, quietly, on its detail page, as Plex does. Off by default.
/// Pages reach it through `ThemeBackdrop.playsThemeMusic`, which already knows when a page is
/// on screen, uncovered and in the foreground.
@MainActor
final class ThemeMusic {
    static let shared = ThemeMusic()
    static let key = "themeMusic"
    static var isEnabled: Bool { SettingsStore.bool(key, default: false) }

    nonisolated static let volume: Float = 0.5
    nonisolated static let fade: TimeInterval = 1
    /// Player calls wait on the audio server, seconds at worst, so none run on main.
    private nonisolated static let audioQueue = DispatchQueue(label: "com.gstudios.rivulet.theme-music")

    typealias Resolver = @MainActor @Sendable (MediaItemRef) async throws -> ThemeSong?

    /// The song asked for, whether or not it could play.
    private(set) var songID: String?

    private let resolve: Resolver
    private let canPlay: @MainActor () -> Bool
    /// The page whose title plays: the last one to ask. Another page going quiet changes nothing.
    private var owner: ObjectIdentifier?
    private var item: MediaItemRef?
    private var songs: [MediaItemRef: ThemeSong] = [:]
    private var player: AVAudioPlayer?
    private var lookup: Task<Void, Never>?
    private var stopping: Task<Void, Never>?

    init(
        resolve: @escaping Resolver = { ref in
            try await MediaProviderRegistry.shared.provider(for: ref.providerID)?.themeSong(for: ref)
        },
        canPlay: @escaping @MainActor () -> Bool = { ThemeMusic.isEnabled && MusicQueue.shared.playbackState != .playing }
    ) {
        self.resolve = resolve
        self.canPlay = canPlay
    }

    /// `item` is the title `owner` shows now, or nil once it is off screen or covered.
    func request(_ item: MediaItemRef?, from owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        if let item, canPlay() {
            self.owner = id
            want(item)
        } else if self.owner == id || item != nil {
            self.owner = nil
            want(nil)
        }
    }

    /// The page went away without going quiet first.
    func release(_ owner: ObjectIdentifier) {
        guard self.owner == owner else { return }
        self.owner = nil
        want(nil)
    }

    private func want(_ next: MediaItemRef?) {
        guard next != item else { return }
        item = next
        lookup?.cancel()
        guard let next else { return fadeOut() }
        if let song = songs[next] { return play(song) }
        lookup = Task { [weak self, resolve] in
            // Theme music is optional: a failed lookup stays quiet.
            let song = try? await resolve(next)
            guard let self, !Task.isCancelled, self.item == next else { return }
            guard let song else { return self.fadeOut() }
            if self.songs.count > 20 { self.songs.removeAll() }
            self.songs[next] = song
            self.play(song)
        }
    }

    private func play(_ song: ThemeSong) {
        if song.id == songID, player != nil {
            // The same show's next page: carry on, back up if it was fading out.
            stopping?.cancel()
            stopping = nil
            onAudioQueue { if $0.isPlaying { $0.setVolume(Self.volume, fadeDuration: Self.fade) } }
            return
        }
        stop()
        songID = song.id
        guard let player = try? AVAudioPlayer(data: song.data) else { return }
        self.player = player
        onAudioQueue {
            $0.volume = 0
            $0.play()
            $0.setVolume(Self.volume, fadeDuration: Self.fade)
        }
    }

    private func fadeOut() {
        guard player != nil else { return stop() }
        guard stopping == nil else { return }
        onAudioQueue { $0.setVolume(0, fadeDuration: Self.fade) }
        stopping = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.fade)) } catch { return }
            self?.stopping = nil
            self?.stop()
        }
    }

    private func stop() {
        stopping?.cancel()
        stopping = nil
        onAudioQueue { $0.stop() }
        player = nil
        songID = nil
    }

    /// Serial, so a stop can't overtake the play before it.
    private func onAudioQueue(_ work: @escaping @Sendable (AVAudioPlayer) -> Void) {
        guard let player else { return }
        Self.audioQueue.async { work(player) }
    }
}
