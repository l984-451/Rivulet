// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import AVFoundation
import Combine

/// What the music queue needs from the iOS audio session: calls and unplugged headphones pause it, the
/// end of a call resumes it. Also holds the failure `MusicActions` reports, which the root view shows.
@MainActor
final class IOSMusicSession: ObservableObject {
    static let shared = IOSMusicSession()

    @Published var failure: String?
    @Published var newPlaylist: IOSNewPlaylistRequest?
    private var interrupted = false
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            Task { @MainActor [weak self] in self?.interruption(type, options) }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            Task { @MainActor [weak self] in self?.routeChange(reason) }
        }
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?, _ options: AVAudioSession.InterruptionOptions) {
        let queue = MusicQueue.shared
        switch type {
        case .began:
            interrupted = queue.playbackState == .playing
            if interrupted { queue.pause() }
        case .ended:
            // Only a song this interruption stopped starts again.
            if interrupted, options.contains(.shouldResume) { queue.play() }
            interrupted = false
        default:
            break
        }
    }

    private func routeChange(_ reason: AVAudioSession.RouteChangeReason?) {
        guard reason == .oldDeviceUnavailable, MusicQueue.shared.playbackState == .playing else { return }
        MusicQueue.shared.pause()
    }
}
