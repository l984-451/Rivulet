// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AVFoundation
import MediaPlayer

extension MusicHost {
    /// iOS's answers for the shared music playback; call at launch, before `MusicQueue.shared`.
    static func installIOS() {
        crossfadeDuration = { MusicAudioProcessor.crossfadeDuration }
        activateAudioSession = { _ in
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback || session.routeSharingPolicy != .longFormAudio {
                try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            }
            try? session.setActive(true)
        }
        preferOutputChannels = { channels in
            let session = AVAudioSession.sharedInstance()
            let maximum = session.maximumOutputNumberOfChannels
            guard maximum > 0 else { return }
            try? session.setPreferredOutputNumberOfChannels(min(channels, maximum))
        }
        nowPlayingArtwork = { url in
            guard let image = await IOSArtworkCache.shared.image(for: url) else { return nil }
            return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        localFile = { DownloadCenter.shared.localMusicFile(for: $0) }
        downloadedMusic = { DownloadCenter.shared.downloadedMusic }
        MusicActions.onFailure = { IOSMusicSession.shared.failure = MusicActions.failureMessage($0) }
        IOSMusicSession.shared.start()
    }
}
