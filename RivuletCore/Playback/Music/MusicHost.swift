// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation
import MediaPlayer

/// What differs per platform for music playback, installed by each app at launch before
/// `MusicQueue.shared` is first touched. The defaults do nothing, so a host that skips one
/// (macOS has no audio session) still plays.
@MainActor
enum MusicHost {
    /// Hosts opt in only where the listener can configure transitions.
    static var crossfadeDuration: () -> CrossfadeDuration = { .off }
    /// Makes the app's playback audio session active. `owner` names the caller for logs.
    static var activateAudioSession: (_ owner: String) -> Void = { _ in }
    /// Asks the output route for this many channels, so surround files are not left at stereo.
    /// Runs off the main thread (an XPC call), hence `@Sendable`.
    static var preferOutputChannels: @Sendable (_ channels: Int) -> Void = { _ in }
    /// The Now Playing card's cover for a track's artwork URL.
    static var nowPlayingArtwork: (_ url: URL) async -> MPMediaItemArtwork? = { _ in nil }
    /// A downloaded track's file, nil when it is not saved. Installed where downloads exist.
    static var localFile: @MainActor (MediaItemRef) -> URL? = { _ in nil }
    /// Everything downloaded, for the Downloaded pages.
    static var downloadedMusic: @MainActor () -> DownloadedMusic = { .empty }
}
