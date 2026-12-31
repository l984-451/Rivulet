// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MusicPlayer.swift
//  Rivulet
//
//  Audio-only player for music: AVQueuePlayer, or the engine for codecs
//  AVPlayer cannot decode (#544). Handles sweet fades and audio session.
//

import Foundation
import AVFoundation
import Combine

/// Internal state for the music player
enum MusicPlayerState: Equatable {
    case idle
    case loading
    case playing
    case paused
    case ended
}

/// Audio-only player backed by AVQueuePlayer, or by `MusicEngineTrack` for a track
/// whose codec AVPlayer cannot decode. Handles volume fading and audio session management.
@MainActor
class MusicPlayer: ObservableObject {

    // MARK: - Published State

    @Published var state: MusicPlayerState = .idle
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0

    // MARK: - Private State

    private var player: AVQueuePlayer?
    private var currentItem: AVPlayerItem?
    /// The item queued behind the current one for a gapless hand-off, with what an engine fallback needs.
    private var next: Entry?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var nextStatusObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var didPlayToEndObserver: NSObjectProtocol?
    private var fadeTimer: Timer?
    private var preloading = false
    private(set) var readyForCrossfade = false
    private var outgoing: MusicPlayer?
    private var mixTimer: Timer?
    private var seekTarget: TimeInterval?
    private let engineTrack = MusicEngineTrack()
    private var usesEngine = false
    /// Where fades rest: the track's loudness cut on AVPlayer. The engine applies its gain itself.
    private var restingVolume: Float = 1
    private var fadeTarget: Float = 1

    private struct Entry {
        let item: AVPlayerItem
        let url: URL
        let headers: [String: String]
        let gainDB: Double?

        init(url: URL, headers: [String: String], gainDB: Double?) {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
            self.url = url
            self.headers = headers
            self.gainDB = gainDB
        }

        var volume: Float { gainDB.map { Float(pow(10, $0 / 20)) } ?? 1 }
    }

    /// The queue player moved on to the item `enqueueNext` queued: the new track is playing.
    var onAdvance: (() -> Void)?

    /// Sweet fade duration for pause/resume
    private let sweetFadeDuration: TimeInterval = 0.3

    // MARK: - Initialization

    init() {
        engineTrack.onState = { [weak self] in self?.state = $0 }
        engineTrack.onDuration = { [weak self] in self?.duration = $0 }
        engineTrack.onTime = { [weak self] time in
            // A seek in flight still reports the position it left.
            if let self, self.seekTarget == nil { self.currentTime = time }
        }
    }

    // MARK: - Playback Controls

    /// Load and play an audio URL. `useEngine` sends it to AetherEngine, for codecs AVPlayer cannot
    /// decode. `gainDB` is the track's loudness correction.
    func load(url: URL, headers: [String: String], useEngine: Bool = false, gainDB: Double? = nil) {
        open(url: url, headers: headers, useEngine: useEngine, gainDB: gainDB, preload: false)
    }

    /// Open a second stream without taking the audio session or starting its clock.
    func prepareForCrossfade(url: URL, headers: [String: String], useEngine: Bool, gainDB: Double?) {
        open(url: url, headers: headers, useEngine: useEngine, gainDB: gainDB, preload: true)
    }

    private func open(url: URL, headers: [String: String], useEngine: Bool, gainDB: Double?, preload: Bool) {
        cleanUp()
        preloading = preload
        if !preload { MusicHost.activateAudioSession("MusicPlayer") }

        // AVPlayer's volume cannot go past 1, so a lift plays through the engine.
        if useEngine || (gainDB ?? 0) > 0 { return loadEngine(url: url, headers: headers, gainDB: gainDB) }
        let entry = Entry(url: url, headers: headers, gainDB: gainDB)
        restingVolume = entry.volume
        currentItem = entry.item

        let queuePlayer = AVQueuePlayer(items: [entry.item])
        queuePlayer.actionAtItemEnd = .advance
        queuePlayer.automaticallyWaitsToMinimizeStalling = true
        queuePlayer.volume = preload ? 0 : restingVolume
        self.player = queuePlayer

        state = .loading
        observeStatus(of: entry, startsPlayback: true)

        // The queue player moves to an enqueued item by itself.
        itemObserver = queuePlayer.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.currentItemChanged() }
        }

        // Observe playback end
        didPlayToEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // An enqueued item takes over by itself: only the last item's end is the track's.
                if item == self.currentItem, self.next == nil {
                    self.state = .ended
                }
            }
        }

        // Time observer for progress tracking
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = queuePlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Read now: a tick delivered after a hand-off would carry the last track's time.
                let seconds = self.player?.currentTime().seconds ?? .nan
                // A seek in flight still reports the position it left.
                if self.seekTarget == nil, !seconds.isNaN && !seconds.isInfinite {
                    self.currentTime = seconds
                }
            }
        }
    }

    /// Follows the item's status: duration and channels when it is ready, the engine if AVPlayer refuses it.
    /// `startsPlayback` is a fresh load; an item that took over a playing queue is already running.
    private func observeStatus(of entry: Entry, startsPlayback: Bool) {
        statusObserver?.invalidate()
        statusObserver = entry.item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.duration = item.duration.seconds.isNaN ? 0 : item.duration.seconds
                    if self.preloading {
                        self.readyForCrossfade = true
                        return
                    }
                    if startsPlayback { self.state = .playing }
                    await Self.preferOutputChannels(for: item.asset, apply: MusicHost.preferOutputChannels)
                    guard startsPlayback, self.currentItem === item else { return }
                    self.player?.play()
                case .failed:
                    print("🎵 MusicPlayer: Item failed: \(item.error?.localizedDescription ?? "unknown")")
                    // A codec not on the engine list that AVPlayer still refused: the engine may play it.
                    let preload = self.preloading
                    self.cleanUp()
                    self.preloading = preload
                    self.loadEngine(url: entry.url, headers: entry.headers, gainDB: entry.gainDB)
                default:
                    break
                }
            }
        }
    }

    /// A bare AVPlayer never sets the session's output channel count, so surround music left HDMI as
    /// stereo. Ask for the track's own count, as the engine's audio path does. Off main: it is an XPC call.
    nonisolated private static func preferOutputChannels(for asset: AVAsset, apply: @Sendable (Int) -> Void) async {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let format = try? await track.load(.formatDescriptions).first,
              let channels = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mChannelsPerFrame
        else { return }
        apply(Int(channels))
    }

    private func loadEngine(url: URL, headers: [String: String], gainDB: Double?) {
        usesEngine = true
        state = .loading
        engineTrack.load(url: url, headers: headers, gainDB: gainDB) { [weak self] in
            guard let self else { return }
            if self.preloading {
                self.readyForCrossfade = true
            } else {
                self.engineTrack.volume = 1
                self.engineTrack.play()
            }
        } onFailure: { [weak self] in self?.state = .idle }
    }

    /// Whether `enqueueNext` can take a track: AVPlayer is playing one (the engine has no queue).
    var canEnqueue: Bool { !usesEngine && player != nil && currentItem != nil && player?.currentItem === currentItem }

    /// Queues the next track behind the current one, so AVQueuePlayer plays it with no gap. False when
    /// it cannot: the engine is playing, one is already queued, or a loudness lift needs the engine.
    func enqueueNext(url: URL, headers: [String: String], gainDB: Double?) -> Bool {
        guard canEnqueue, next == nil, (gainDB ?? 0) <= 0, let player else { return false }
        let entry = Entry(url: url, headers: headers, gainDB: gainDB)
        guard player.canInsert(entry.item, after: nil) else { return false }
        player.insert(entry.item, after: nil)
        next = entry
        // A queued item that fails is dropped here; the queue sees it gone and the track loads cold.
        nextStatusObserver = entry.item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.next?.item === item, item.status == .failed else { return }
                self.dropEnqueued()
            }
        }
        return true
    }

    var hasEnqueued: Bool { next != nil }

    /// Takes the queued item back out. False when the queue player has already moved onto it: that
    /// hand-off is in flight and `onAdvance` follows.
    @discardableResult
    func dropEnqueued() -> Bool {
        guard let next else { return true }
        // Removing the item that is playing would skip it.
        guard player?.currentItem !== next.item else { return false }
        nextStatusObserver?.invalidate()
        nextStatusObserver = nil
        self.next = nil
        player?.remove(next.item)
        return true
    }

    private func currentItemChanged() {
        guard let next, let player, player.currentItem === next.item else { return }
        nextStatusObserver?.invalidate()
        nextStatusObserver = nil
        self.next = nil
        currentItem = next.item
        currentTime = 0
        let length = next.item.duration.seconds
        duration = length.isNaN ? 0 : length
        // Loudness leveling is the player's volume, so it changes at the swap, not before.
        restingVolume = next.volume
        if fadeTimer?.isValid == true {
            if fadeTarget > 0 { fadeVolume(to: restingVolume) }
        } else if state == .playing {
            player.volume = restingVolume
        }
        observeStatus(of: next, startsPlayback: false)
        onAdvance?()
    }

    // MARK: - Crossfade

    var canCrossfade: Bool {
        state == .playing && seekTarget == nil && fadeTimer?.isValid != true && outgoing == nil
    }

    /// Each player keeps its own normalization gain. The new player owns transport and the
    /// old one only supplies the tail, so a skip or a seek can end both sides of the mix.
    func startCrossfade(from previous: MusicPlayer, seconds: TimeInterval) {
        preloading = false
        readyForCrossfade = false
        outgoing = previous
        outputVolume = 0
        if usesEngine {
            engineTrack.play()
        } else {
            player?.playImmediately(atRate: 1)
            if let asset = currentItem?.asset {
                Task { await Self.preferOutputChannels(for: asset, apply: MusicHost.preferOutputChannels) }
            }
        }
        state = .playing
        let timer = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let previous = self.outgoing else { return timer.invalidate() }
                // Follow audio time rather than counting timer fires. A buffering incoming
                // stream leaves the old song at full volume until playback really begins.
                let fraction = min(1, max(0, self.playbackTime / seconds))
                guard fraction < 1, previous.state == .playing, self.state == .playing else {
                    return self.finishCrossfade()
                }
                let angle = fraction * .pi / 2
                previous.outputVolume = previous.restingVolume * Float(cos(angle))
                self.outputVolume = self.restingVolume * Float(sin(angle))
            }
        }
        mixTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func finishCrossfade() {
        guard let outgoing else { return }
        mixTimer?.invalidate()
        mixTimer = nil
        self.outgoing = nil
        outgoing.stop()
        if fadeTimer?.isValid != true { outputVolume = restingVolume }
    }

    func play() {
        finishCrossfade()
        guard usesEngine || player != nil else { return }
        // Sweet fade in
        outputVolume = 0
        if usesEngine { engineTrack.play() } else { player?.play() }
        state = .playing
        fadeVolume(to: restingVolume)
    }

    func pause() {
        guard usesEngine || player != nil else { return }
        // Fade both tracks from their current levels without a sudden jump in volume.
        mixTimer?.invalidate()
        outgoing?.pause()
        fadeVolume(to: 0) { [weak self] in
            guard let self else { return }
            if self.usesEngine { self.engineTrack.pause() } else { self.player?.pause() }
            self.finishCrossfade()
            self.state = .paused
        }
    }

    func stop() {
        player?.pause()
        cleanUp()
        state = .idle
    }

    func seek(to time: TimeInterval) {
        finishCrossfade()
        if usesEngine {
            seekTarget = time
            Task {
                await engineTrack.seek(to: time)
                if seekTarget == time { seekTarget = nil }
            }
            return
        }
        guard let player else { return }
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        seekTarget = time
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                // A newer seek owns the target by now if it differs.
                if self?.seekTarget == time { self?.seekTarget = nil }
            }
        }
    }

    /// The player's own clock, read now: `currentTime` only ticks twice a second.
    var playbackTime: TimeInterval {
        // A seek in flight still reports the position it left.
        if let seekTarget { return seekTarget }
        if usesEngine { return engineTrack.currentTime }
        guard let seconds = player?.currentTime().seconds, seconds.isFinite else { return currentTime }
        return seconds
    }

    // MARK: - Volume Fading

    private(set) var outputVolume: Float {
        get { usesEngine ? engineTrack.volume : player?.volume ?? 1 }
        set { if usesEngine { engineTrack.volume = newValue } else { player?.volume = newValue } }
    }

    private func fadeVolume(to target: Float, completion: (() -> Void)? = nil) {
        fadeTimer?.invalidate()
        fadeTarget = target

        let startVolume = outputVolume
        let steps = 15
        let stepDuration = sweetFadeDuration / Double(steps)
        let volumeStep = (target - startVolume) / Float(steps)
        var currentStep = 0

        fadeTimer = Timer.scheduledTimer(withTimeInterval: stepDuration, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                currentStep += 1
                if currentStep >= steps {
                    self.outputVolume = target
                    timer.invalidate()
                    completion?()
                } else {
                    self.outputVolume = startVolume + volumeStep * Float(currentStep)
                }
            }
        }
    }

    // MARK: - Cleanup

    private func cleanUp() {
        finishCrossfade()
        preloading = false
        readyForCrossfade = false
        fadeTimer?.invalidate()
        fadeTimer = nil

        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil

        statusObserver?.invalidate()
        statusObserver = nil
        nextStatusObserver?.invalidate()
        nextStatusObserver = nil
        itemObserver?.invalidate()
        itemObserver = nil

        if let observer = didPlayToEndObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        didPlayToEndObserver = nil

        engineTrack.stop()
        usesEngine = false
        restingVolume = 1
        player?.removeAllItems()
        player = nil
        currentItem = nil
        next = nil
        seekTarget = nil
        currentTime = 0
        duration = 0
    }
}
