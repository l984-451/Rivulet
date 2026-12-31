// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AVFoundation
import MediaPlayer

extension MusicHost {
    /// tvOS's answers for the shared music playback; call at launch, before `MusicQueue.shared`.
    static func installTV() {
        activateAudioSession = { PlaybackAudioSessionConfigurator.activatePlaybackSession(mode: .default, owner: $0) }
        preferOutputChannels = { channels in
            let session = AVAudioSession.sharedInstance()
            let maximum = session.maximumOutputNumberOfChannels
            guard maximum > 0 else { return }
            try? session.setPreferredOutputNumberOfChannels(min(channels, maximum))
        }
        // The shared cache: its TLS trust works on raw-IP servers and Now Playing reuses the bytes.
        nowPlayingArtwork = { url in
            guard let image = await ImageCacheManager.shared.image(for: url, quality: .thumb) else { return nil }
            return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MusicActions.onFailure = { MusicPresenter.reportFailure($0) }
    }
}
