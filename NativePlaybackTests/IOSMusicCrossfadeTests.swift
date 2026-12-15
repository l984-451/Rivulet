// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

#if os(iOS)
import AVFoundation
import Testing
@testable import Rivulet_iOS

@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct IOSMusicCrossfadeTests {
    @Test func transitionsRespectTheSettingAndBothTrackLengths() {
        #expect(CrossfadeDuration.off.overlap(from: 120, to: 240) == 0)
        #expect(CrossfadeDuration.medium.overlap(from: 120, to: 240) == 5)
        #expect(CrossfadeDuration.veryLong.overlap(from: 8, to: 240) == 4)
        #expect(CrossfadeDuration.long.overlap(from: 120, to: 6) == 3)
        #expect(CrossfadeDuration.short.overlap(from: 120, to: .nan) == 0)
    }

    /// Two real local audio streams. Silent samples keep this safe to run on speakers.
    private func audioFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 8))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<Int(format.channelCount) {
            buffer.floatChannelData?[channel].update(repeating: 0, count: Int(buffer.frameLength))
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2
        ])
        try file.write(from: buffer)
        return url
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    @Test func twoPlayersOverlapAndRespectLoudnessThenRetireTheOldTrack() async throws {
        let url = try audioFile()
        let first = MusicPlayer(), second = MusicPlayer()
        defer {
            first.stop()
            second.stop()
            try? FileManager.default.removeItem(at: url)
        }
        first.load(url: url, headers: [:])
        second.prepareForCrossfade(url: url, headers: [:], useEngine: false, gainDB: -6)
        try await waitFor { first.playbackTime > 0.1 && second.readyForCrossfade }
        #expect(second.playbackTime == 0)
        #expect(second.outputVolume == 0)
        let start = first.playbackTime
        second.startCrossfade(from: first, seconds: 2)
        try await waitFor { second.playbackTime > 0.8 }
        #expect(first.playbackTime > start)
        #expect(first.outputVolume > 0 && first.outputVolume < 1)
        #expect(second.outputVolume > 0 && second.outputVolume < 0.51)
        try await waitFor { first.state == .idle }
        #expect(second.state == .playing)
        #expect(abs(second.outputVolume - 0.5012) < 0.001)
    }

    @Test(arguments: [false, true])
    func preloadingWaitsForTheTransitionAndSeekingStopsTheOldTrack(useEngine: Bool) async throws {
        let url = try audioFile()
        let first = MusicPlayer(), second = MusicPlayer()
        defer {
            first.stop()
            second.stop()
            try? FileManager.default.removeItem(at: url)
        }
        first.load(url: url, headers: [:])
        second.prepareForCrossfade(url: url, headers: [:], useEngine: useEngine, gainDB: nil)
        try await waitFor { first.playbackTime > 0.1 && second.readyForCrossfade }
        try await Task.sleep(for: .milliseconds(400))
        #expect(second.playbackTime < 0.05)
        #expect(second.state != .playing)
        second.startCrossfade(from: first, seconds: 2)
        try await waitFor { second.playbackTime > 0.1 }
        second.seek(to: 4)
        #expect(first.state == .idle)
        #expect(second.outputVolume == 1)
    }
}
#endif
