// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  GuideEmbeddedPreview.swift
//  Rivulet
//
//  Embedded hover preview for the tvOS Live TV guide: while the guide's focus
//  rests on a channel, that channel's live stream plays in a right-justified,
//  16:9 box occupying the top half of the screen. Focus moves are debounced
//  (the same settle delay the backdrop uses) so scrolling the grid tunes only
//  the channel the user lingers on, through one reused `AetherPlayer`.
//
//  When the viewer Selects the channel that is previewing, the session is
//  handed to the full-screen player via `takeHandoff` instead of tuning a
//  second time — no double tuner grab, no audio stutter. All video output
//  goes through a single shared `AetherVideoSurfaceView` render surface.
//

import SwiftUI
import Combine
import AetherEngine

@MainActor
final class GuideEmbeddedPreview: ObservableObject {

    /// The render surface for the embedded preview box, owned HERE (strong
    /// reference) rather than by the SwiftUI representable that hosts it.
    /// Presenting a full-screen modal removes the guide from the hierarchy,
    /// which dismantles the representable's view; with the surface owned by
    /// the view it would be unbound at that moment and the engine would have
    /// no presenting surface left when the guide returns — a black flash at
    /// the embedded box until the next decoded frame lands. One surface that
    /// outlives the guide's view lifecycle keeps the engine's picture attached
    /// continuously across the guide ↔ full-screen swap.
    let sharedSurface = AetherPlayerView()

    /// The playing surface, non-nil once a tune has produced a load. Drives
    /// whether the guide shows the embedded video box at all.
    @Published private(set) var player: AetherPlayer?

    /// The channel whose stream has actually started playing in the embedded
    /// box — set the moment a load succeeds, cleared whenever the preview
    /// stops, re-tunes, or hands the session away. The guide uses it to gate
    /// the crisp top-left artwork, which fades in only after real playback
    /// begins (2s dwell, 2.5s dissolve), never during a tune's loading window.
    @Published private(set) var playingChannelID: String?

    /// The focused programme's artwork URL while its stream loads. While set,
    /// the guide overlays the artwork on the embedded box in place of the
    /// engine's black loading surface, so moving focus never flashes black:
    /// the art holds until the first frames replace it. Cleared the moment
    /// the stream starts, and on every teardown path.
    @Published private(set) var loadingArtworkURL: URL?

    /// The hovered tile's artwork when the tile is NOT the currently-airing
    /// programme on its channel. A past tile never tunes — the preview box
    /// simply holds its artwork (same size, fade and curvature as the video
    /// surface) until focus returns to a live tile, which tunes again and
    /// clears this. A future tile holds its artwork too, but arms a pending
    /// tune (`futureTuneTask`) that fires the moment the now line catches up
    /// with the tile's start time — at which point the box switches to the
    /// live stream on its own.
    @Published private(set) var staticArtworkURL: URL?

    /// How long focus must rest on a channel before the preview tunes it.
    /// Matches the backdrop settle delay: crossing the grid with the remote
    /// must not fire a tune per row.
    private let settleDelay = Duration.milliseconds(300)

    /// The engine player behind `player`. Kept across re-tunes: an in-place
    /// `loadLive` on the same player is exactly what the full-screen player
    /// does when switching channels.
    private var enginePlayer: AetherPlayer?
    /// The channel the engine player is (or was last asked to be) tuned to.
    private var tunedChannelID: String?
    /// The channel focus last moved to. A focus move onto the SAME channel
    /// must not cancel an in-flight load: cancelling it would leave
    /// `tunedChannelID` set with nothing playing, and the settle's `tune()`
    /// would skip the channel as "already tuned" — the fast-dial black box.
    private var lastFocusChannelID: String?
    /// Monotonic tune-generation token. Every `tune()` stamps a new one and
    /// every load task captures it. Task cancellation is cooperative: a
    /// superseded task's in-flight resolve/load may still complete or throw
    /// on its own schedule, long after a newer tune owns the shared player.
    /// Every side effect on shared state (the player, the keepalive, the
    /// latches) is gated behind this token, so a stale task can never kill
    /// the session of the tune that replaced it — without it, fast channel
    /// dialing lets a stale `keepalive.stop()` or latch reset leave the box
    /// permanently black.
    private var tuneGeneration = 0
    /// Plex tuner keepalive for the current tune. Replaced with a fresh
    /// instance on handoff, so the guide's `stop()` never ends a session it
    /// gave away.
    private var keepalive = PlexLiveTimelineKeepalive()
    private var tuneTask: Task<Void, Never>?
    /// The resolve+load task `tune()` spawns. Tracked (and cancelled on every
    /// teardown path) so a tune abandoned mid-flight — focus moved, preview
    /// stopped, or the viewer selecting the channel before the stream was
    /// fetched — can never leave a half-loaded engine player behind, nor a
    /// dangling Plex grab when its grab is released as "superseded".
    private var tuneLoadTask: Task<Void, Never>?
    /// A tune armed for a FUTURE tile: focus resting on a programme that has
    /// not started yet holds its artwork, and this task fires at the
    /// programme's start time — the moment the now line catches up with the
    /// tile — tuning the channel's live stream through the normal `tune()`
    /// path (so the artwork→video swap and the info bar's band fade follow).
    /// Any newer focus move, handoff, adoption or `stop()` cancels it, so
    /// only the tile focus last rested on can ever fire.
    private var futureTuneTask: Task<Void, Never>?

    // MARK: - Focus

    /// Called on every guide focus move. Schedules a tune for `channel` once
    /// focus rests; any pending tune is replaced. When `suppressedChannelID`
    /// is set (the corner player is already playing a channel with sound),
    /// focus on that channel does not tune a second copy of it. `program` is
    /// the focused tile's programme: a tile airing right now tunes the live
    /// stream, a past tile never tunes, and a future tile holds its artwork
    /// until the now line catches up with its start time, at which point the
    /// tune fires on its own (see `focusOutcome` and `futureTuneTask`).
    func focusMoved(to channel: UnifiedChannel?, program: UnifiedProgram?,
                    suppressedChannelID: String?, artworkURL: URL? = nil) {
        tuneTask?.cancel()
        tuneTask = nil
        futureTuneTask?.cancel()
        futureTuneTask = nil
        // Only interrupt an in-flight LOAD when focus moved to a different
        // channel (see `lastFocusChannelID`). Re-focusing the channel that is
        // already tuning or playing must let its load finish.
        if channel?.id != lastFocusChannelID {
            lastFocusChannelID = channel?.id
            tuneLoadTask?.cancel()
            tuneLoadTask = nil
            // Retire the cancelled tune's generation NOW, not when the settle
            // task fires: a load completing in the interim must not publish
            // state for the channel focus just left.
            tuneGeneration += 1
        }
        guard let channel else { return }
        if let suppressedChannelID, channel.id == suppressedChannelID { return }
        tuneTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.settleDelay ?? .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Liveness is judged against the wall clock at settle time: a tile
            // airing right now tunes; a past tile holds its artwork; a future
            // tile holds its artwork AND arms a tune for its start time.
            let now = Date()
            switch Self.focusOutcome(for: program, now: now) {
            case .tune:
                self?.tune(to: channel, artworkURL: artworkURL)
            case .staticArtwork:
                self?.showStaticArtwork(artworkURL)
            case .futureTune(let startsAt):
                self?.showStaticArtwork(artworkURL)
                self?.scheduleFutureTune(to: channel, startsAt: startsAt, artworkURL: artworkURL)
            }
        }
    }

    /// What the embedded box should do when focus rests on a tile.
    enum FocusOutcome {
        /// The tile (or a nil programme, treated like a live edge) is airing
        /// right now: tune the channel's live stream.
        case tune
        /// The tile is a past programme: hold its artwork, never tune.
        case staticArtwork
        /// The tile is a future programme: hold its artwork for now and arm
        /// a tune that fires at `startsAt` — when the now line catches up.
        case futureTune(startsAt: Date)
    }

    /// Pure classification of a focused tile against the wall clock. Kept
    /// static and free of actor state so it can be unit-tested.
    static func focusOutcome(for program: UnifiedProgram?, now: Date) -> FocusOutcome {
        guard let program else { return .tune }
        if program.startTime <= now && program.endTime > now { return .tune }
        if program.startTime > now { return .futureTune(startsAt: program.startTime) }
        return .staticArtwork
    }

    /// Arms the tune for a future tile: sleeps until `startsAt` — the moment
    /// the now line reaches the tile — then tunes the channel's live stream
    /// through the normal `tune()` path. A newer focus move, handoff,
    /// adoption or `stop()` cancels the task, so only the tile focus last
    /// rested on can ever fire. If the programme is over by fire time (a
    /// very short tile), the tune simply lands on the live edge.
    private func scheduleFutureTune(to channel: UnifiedChannel, startsAt: Date, artworkURL: URL?) {
        futureTuneTask?.cancel()
        let delay = max(0, startsAt.timeIntervalSinceNow)
        futureTuneTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.futureTuneTask = nil
            self.tune(to: channel, artworkURL: artworkURL)
        }
    }

    /// The hovered tile is a past programme (or a future one, whose tune is
    /// armed separately): any preview session ends and the box holds the
    /// tile's artwork. Returning focus to a live tile runs the normal tune
    /// path again (the tuner state was released here, so the revisit
    /// re-tunes cleanly).
    private func showStaticArtwork(_ url: URL?) {
        tuneTask?.cancel()
        tuneTask = nil
        tuneLoadTask?.cancel()
        tuneLoadTask = nil
        futureTuneTask?.cancel()
        futureTuneTask = nil
        tuneGeneration += 1
        keepalive.stop()
        enginePlayer?.stop()
        enginePlayer = nil
        tunedChannelID = nil
        player = nil
        playingChannelID = nil
        loadingArtworkURL = nil
        staticArtworkURL = url
    }

    private func tune(to channel: UnifiedChannel, artworkURL: URL?) {
        // Already on this channel with something playing or loading: nothing to
        // do, and re-tuning would drop the picture the user is watching. The
        // self-heal exception: the latch says "tuned" but NOTHING is playing
        // and no load is in flight (a fast-dial cancellation once left the box
        // black) — tune again instead of latching.
        if channel.id == tunedChannelID {
            guard player == nil, playingChannelID == nil, tuneLoadTask == nil else {
                return
            }
        }
        // Stamp this tune with a new generation: every side effect on shared
        // state below is gated behind it, so a superseded task never touches
        // what the newer tune owns.
        tuneGeneration += 1
        let generation = tuneGeneration
        tunedChannelID = channel.id
        // The new channel is not yet playing: the info bar's band fades out
        // until this tune's stream starts (the bar fades it back in).
        playingChannelID = nil
        // A live tile is back: any held artwork (past/future hover) gives way
        // to the tune. The programme's art covers the box while the engine
        // loads — black until the first frames arrive.
        staticArtworkURL = nil
        loadingArtworkURL = artworkURL
        let player = enginePlayer ?? AetherPlayer()
        enginePlayer = player

        tuneLoadTask?.cancel()
        tuneLoadTask = Task { @MainActor [weak self, weak player] in
            guard let self, let player else { return }
            let resolved: URL?
            do {
                // Resolve performs the Plex tune step for cloud-EPG/DVB channels;
                // other sources pass straight through.
                resolved = try await LiveTVDataStore.shared.resolveStreamURL(for: channel)
            } catch {
                // A failed tune must not latch: a later focus revisit retries.
                // Only while this tune is still the latest generation.
                if self.tuneGeneration == generation {
                    self.tunedChannelID = nil
                    self.loadingArtworkURL = nil
                }
                return
            }
            guard !Task.isCancelled, self.tuneGeneration == generation,
                  self.tunedChannelID == channel.id else {
                // Superseded mid-resolve: release whatever it tuned. When the
                // superseding tune is for the SAME channel, keep the grab:
                // `release` reports the session stopped server-side, and the
                // resolve may have handed back the very session URL the newer
                // tune is about to play.
                if let resolved, self.tunedChannelID != channel.id {
                    PlexLiveTimelineKeepalive.release(resolved, sourceID: channel.sourceId)
                }
                return
            }
            guard let url = resolved else {
                return
            }

            // Start the keepalive before the load, or a failed load leaves a
            // Plex grab held for 300s (same order as the multiview slots).
            self.keepalive.start(url: url, sourceID: channel.sourceId)
            // A Plex direct-play grant is a playlist, which the raw live path
            // refuses; force the engine demuxer for those.
            let forceEngineDemux = url.path.hasPrefix("/livetv/sessions/")
            do {
                try await player.loadLive(url: url,
                                          headers: LiveTVClientIdentity.streamHeaders(for: channel),
                                          forceEngineDemux: forceEngineDemux,
                                          role: .multiviewSlot)
            } catch {
                // Only the latest generation may tear down shared state: a
                // superseded task must not stop the keepalive (or reset the
                // latch) of the tune that replaced it.
                if self.tuneGeneration == generation {
                    self.keepalive.stop()
                    self.tunedChannelID = nil
                    self.loadingArtworkURL = nil
                } else if let resolved, self.tunedChannelID != channel.id {
                    // A different channel owns the box now: release this tune's
                    // grab so the server does not hold it for 300s.
                    PlexLiveTimelineKeepalive.release(resolved, sourceID: channel.sourceId)
                }
                return
            }
            guard self.tuneGeneration == generation else {
                // Replaced by a newer tune while loading. The newer tune owns
                // the shared player and keepalive: do NOT stop them here (that
                // was the other half of the black-box latch).
                return
            }
            player.setMuted(false)
            player.play()
            // The stream is playing: the artwork overlay yields to the video.
            self.loadingArtworkURL = nil
            self.player = player
            self.playingChannelID = channel.id
        }
    }

    // MARK: - Handoff

    /// Hands the previewing session to the full-screen player when it is
    /// playing exactly `channel`; returns nil otherwise. The keepalive is
    /// replaced with a fresh idle instance, so the guide may still call
    /// `stop()` afterwards without ending the handed-off session.
    func takeHandoff(for channel: UnifiedChannel) -> LiveTVSessionHandoff? {
        tuneTask?.cancel()
        tuneTask = nil
        tuneLoadTask?.cancel()
        tuneLoadTask = nil
        futureTuneTask?.cancel()
        futureTuneTask = nil
        tuneGeneration += 1
        // Only a COMPLETED tune may be handed off: `self.player` is set the
        // moment the load succeeds. Handing off a still-loading engine player
        // would gift the full-screen player a surface that never paints — its
        // aborted tune then releases the grab as "superseded" (the black-screen
        // bug) — so a half-fetched tune must fall through to selectChannel's
        // normal path, which resolves and loads a fresh session.
        guard let enginePlayer, player != nil, tunedChannelID == channel.id else { return nil }
        let handoff = LiveTVSessionHandoff(channel: channel,
                                           player: enginePlayer,
                                           keepalive: keepalive,
                                           isNativeHLSRoute: enginePlayer.isOnNativeLiveRoute)
        // Give the session away: the full-screen player owns it now.
        self.enginePlayer = nil
        self.tunedChannelID = nil
        self.player = nil
        self.playingChannelID = nil
        self.loadingArtworkURL = nil
        self.staticArtworkURL = nil
        self.keepalive = PlexLiveTimelineKeepalive()
        return handoff
    }

    // MARK: - Adoption

    /// Takes over a running session — e.g. the one a full-screen player hands
    /// back when the viewer presses Back — and keeps it playing in the
    /// embedded preview box. No re-tune, no gap in the picture, and no
    /// picture-in-picture corner player: the Back destination is this box.
    func adopt(_ session: LiveTVSessionHandoff) {
        tuneTask?.cancel()
        tuneTask = nil
        tuneLoadTask?.cancel()
        tuneLoadTask = nil
        futureTuneTask?.cancel()
        futureTuneTask = nil
        tuneGeneration += 1
        // Only one tuner at a time: whatever was previewing before yields.
        enginePlayer?.stop()
        keepalive.stop()
        enginePlayer = session.player
        tunedChannelID = session.channel.id
        keepalive = session.keepalive
        player = session.player
        // A handed-back session is already playing: no artwork needed.
        playingChannelID = session.channel.id
        loadingArtworkURL = nil
        staticArtworkURL = nil
    }

    // MARK: - Teardown

    /// End the preview session: leaving the guide, backgrounding, or opening
    /// a full-screen player. Idempotent, and safe right after a handoff.
    func stop() {
        tuneTask?.cancel()
        tuneTask = nil
        tuneLoadTask?.cancel()
        tuneLoadTask = nil
        futureTuneTask?.cancel()
        futureTuneTask = nil
        tuneGeneration += 1
        keepalive.stop()
        enginePlayer?.stop()
        enginePlayer = nil
        tunedChannelID = nil
        player = nil
        playingChannelID = nil
        loadingArtworkURL = nil
        staticArtworkURL = nil
    }
}
