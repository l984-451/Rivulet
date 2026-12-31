// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  GuideLayoutView.swift
//  Rivulet
//
//  UHF-style Live TV guide host. Three layers: the UIKit-backed EPG grid
//  (bottom, virtualized, with its own pinned channel column + time ruler +
//  now-line), the info bar on top, and the embedded hover preview after Back.
//  The grid is `EPGGuide` (see EPGGuideView.swift), ported from PlexGuide and
//  fed by Rivulet's `LiveTVDataStore`.
//

import SwiftUI
import Combine
import UIKit

struct GuideLayoutView: View {
    /// Optional source ID to filter channels. nil = show all sources.
    var sourceIdFilter: String?

    @StateObject private var dataStore = LiveTVDataStore.shared

    /// Selected category tab. nil = "All Channels"; otherwise an M3U group title.
    @State private var selectedGroup: String?

    /// Channels for the current source, before category filtering.
    private var sourceChannels: [UnifiedChannel] {
        if let sourceId = sourceIdFilter {
            return dataStore.channels.filter { $0.sourceId == sourceId }
        }
        return dataStore.channels
    }

    /// Tab title for favourites: Rivulet's, from any source, then the source's
    /// own (Plex account favourites). Not a `groupTitle`: a favourite keeps
    /// its tuner group too, and this tab sorts by the order the user arranged
    /// rather than by channel number.
    static let favouritesTab = String(localized: "Favorites")

    /// Tabs that lead the bar regardless of source order, in this order. A list
    /// the user curated outranks a source's own grouping — burying "Favourites"
    /// under F is the kind of correctness that reads as a bug.
    private static let pinnedGroups = [favouritesTab]

    /// Source tabs, by name, for a combined guide of two or more sources.
    /// Sources that share a name share a tab.
    private var sourceTabs: [String: Set<String>] {
        guard sourceIdFilter == nil else { return [:] }
        let present = Set(dataStore.channels.map(\.sourceId))
        let tabs = dataStore.sources
            .filter { present.contains($0.id) }
            .reduce(into: [String: Set<String>]()) { $0[$1.displayName, default: []].insert($1.id) }
        return tabs.count > 1 ? tabs : [:]
    }

    /// Category tabs: Favorites, then each source by name (#377),
    /// then group titles in the source's own order (#568). Groups come from an M3U's
    /// `group-title` and, for Plex, the DVR's tuner name. A source wins a name
    /// it shares with a group.
    private var groupTitles: [String] {
        let tabs = sourceTabs
        return Self.tabTitles(
            groups: LiveGroupOrder.titles(in: sourceChannels, sourceOrder: dataStore.sources.map(\.id)),
            sourceNames: dataStore.sources.map(\.displayName).filter { tabs[$0] != nil },
            // Offered only when there are favourites, so no empty tab.
            hasFavorites: !dataStore.favorites(in: sourceChannels).isEmpty)
    }

    nonisolated static func tabTitles(groups: [String], sourceNames: [String], hasFavorites: Bool) -> [String] {
        var seen: Set<String> = []
        let sources = sourceNames.filter { seen.insert($0).inserted }
        let named = Set(groups.filter { !$0.isEmpty })
        let pinned = pinnedGroups.filter { hasFavorites || named.contains($0) }
        var restSeen: Set<String> = []
        let rest = groups.filter {
            !$0.isEmpty && !sources.contains($0) && !pinned.contains($0) && restSeen.insert($0).inserted
        }
        return pinned + sources.filter { !pinned.contains($0) } + rest
    }

    /// Channels shown in the grid for the current `groupTitles`.
    private var channels: [UnifiedChannel] { channels(for: groupTitles) }

    /// Channels shown in the grid: source-filtered, then category-filtered
    /// against an already-computed tab list.
    private func channels(for categories: [String]) -> [UnifiedChannel] {
        // A tab whose channels vanished on a refresh (favourites are best
        // effort, and a lineup can change) falls back to everything. Filtering
        // to nothing would replace the grid AND its tab bar with a spinner and
        // leave no way to pick another tab.
        guard let group = selectedGroup, categories.contains(group) else { return sourceChannels }

        // Favourites is a view over the flags, not a group match, and it keeps
        // the user's arrangement instead of the merged channel-number sort
        // every other tab inherits.
        if group == Self.favouritesTab {
            return dataStore.favorites(in: sourceChannels)
        }
        if let ids = sourceTabs[group] {
            return sourceChannels.filter { ids.contains($0.sourceId) }
        }

        return sourceChannels.filter {
            $0.groupTitle?.trimmingCharacters(in: .whitespacesAndNewlines) == group
        }
    }

    /// Timeline width in minutes, tracking the loaded EPG window so the grid
    /// grows as the store fills in more programming. Floors at the initial load
    /// so the first paint has room, and never runs past the placeholder ceiling.
    private var totalMinutes: Int {
        let floor = EPGTheme.initialGuideHours * 60
        let ceiling = EPGTheme.timelineSpanHours * 60
        guard let through = dataStore.epgLoadedThrough else { return floor }
        let loaded = Int(through.timeIntervalSince(timelineStart) / 60)
        return min(max(floor, loaded), ceiling)
    }

    // Guide state
    @State private var timelineStart = Date()
    @State private var now = Date()
    @State private var focusedChannel: UnifiedChannel?
    @State private var focusedProgram: UnifiedProgram?
    /// Set when the player closes, so the grid comes back on the channel that
    /// was playing (issue #317).
    @State private var gridFocusRequest: EPGFocusRequest?
    /// While the full-screen player covers the guide, the grid's timeline keeps
    /// advancing with the clock underneath, so dismissing the player lands on
    /// a grid that is already at the current programme — no catch-up roll.
    @State private var guideClockFollowing = false

    /// Legacy picture-in-picture corner channel (issue #318). Back now adopts
    /// into the embedded preview instead, so this stays nil on this flow; the
    /// plumbing remains for any surface that still offers a corner player.
    @State private var miniSession: LiveTVSessionHandoff?

    /// The embedded hover preview: the top half of the screen plays whatever
    /// channel the guide's focus rests on. Selecting that channel hands the
    /// session to the full-screen player instead of tuning twice.
    @StateObject private var embeddedPreview = GuideEmbeddedPreview()

    // Backdrop transition state. Each image is one layer (wash plus crisp
    // artwork), and the incoming layer fades in over the outgoing one.
    @State private var outgoingBackdropImage: UIImage?
    @State private var incomingBackdropImage: UIImage?
    @State private var backdropProgress: Double = 1

    /// The crisp top-left artwork's dissolve state — the ritual the retired
    /// info-bar band wore: 0 while the focused channel is still tuning, 1 once
    /// its stream has been playing for the 2s dwell and the 2.5s fade has run.
    /// Only live-playing tiles ever show it.
    @State private var liveArtOpacity: Double = 0
    @State private var liveArtFadeTask: Task<Void, Never>?

    /// Whether the embedded preview is currently playing the focused channel's
    /// live stream. The crisp top-left artwork exists only under this gate:
    /// past/future tiles never tune a stream, so their art never surfaces here.
    private var livePreviewPlaying: Bool {
        embeddedPreview.playingChannelID != nil && embeddedPreview.playingChannelID == focusedChannel?.id
    }

    /// Drives the crisp top-left artwork's dissolve — the same ritual the
    /// retired info-bar band wore: once the channel has been playing for 2s,
    /// the artwork fades in over 2.5s; stopping (focus move to a non-live tile,
    /// a re-tune, leaving the guide) hides it immediately. A re-appear with
    /// playback already running — e.g. Back from full screen — shows it at
    /// once, with no repeat of the entrance ritual.
    private func scheduleLiveArtDissolve(playing: Bool, animated: Bool = true) {
        liveArtFadeTask?.cancel()
        liveArtFadeTask = nil
        guard playing else {
            liveArtOpacity = 0
            return
        }
        guard animated else {
            liveArtOpacity = 1
            return
        }
        liveArtFadeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 2.5)) { liveArtOpacity = 1 }
        }
    }

    /// How long focus has to rest on a programme before its backdrop loads.
    /// Holding a direction to cross the guide should not fire an image load or
    /// a transition per channel.
    private let backdropSettleDelay = Duration.milliseconds(300)
    private let backdropFadeDuration = 0.35

    private let tick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        // Both derived once per body pass: every focus move on the category
        // pills and every 30 s tick used to recompute the tab list and the
        // filtered lineup half a dozen times (RIVULET-77, RIVULET-78).
        let categories = groupTitles
        let visibleChannels = channels(for: categories)
        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // No custom base: when the focused programme has no artwork the
                // stock system background (the same one Settings uses) shows
                // through. When artwork exists, `ambiance` paints it on top.
                ambiance

                // The embedded hover preview: the full top half of the display,
                // right-justified, 16:9. It sits under the guide's own layers,
                // so the info bar floats over it.
                // The hovered tile is a past/future programme (not airing):
                // nothing tunes — the box holds that tile's artwork instead,
                // same geometry, fade and corner curvature as the video box.
                if embeddedPreview.player == nil, let staticArtworkURL = embeddedPreview.staticArtworkURL {
                    let previewSize = Self.embeddedPreviewSize(in: geo.size)
                    PreviewArtworkOverlay(url: staticArtworkURL, size: previewSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
                }
                if let previewPlayer = embeddedPreview.player {
                    let previewSize = Self.embeddedPreviewSize(in: geo.size)
                    // 2.5% edge fade all around (fully transparent at the very
                    // edge, ramping to opaque over the outer 2.5%), with the
                    // same corner curvature as the guide grid's cells.
                    ZStack {
                        AetherVideoSurfaceView(player: previewPlayer,
                                               edgeFade: 0.025,
                                               edgeFadeCornerRadius: EPGTheme.columnCorner,
                                               sharedSurface: embeddedPreview.sharedSurface)
                            .frame(width: previewSize.width, height: previewSize.height)
                        // The focused programme's artwork while its stream
                        // loads: a focus move swaps art for video, never a
                        // flash of black.
                        if let artworkURL = embeddedPreview.loadingArtworkURL {
                            PreviewArtworkOverlay(url: artworkURL, size: previewSize)
                        }
                        // The platform spinner over the loading artwork, so
                        // the viewer knows the frame is live, not frozen.
                        if embeddedPreview.loadingArtworkURL != nil {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .shadow(radius: 6)
                        }
                    }
                    .frame(width: previewSize.width, height: previewSize.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
                }

                if visibleChannels.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // The info bar, category pills and channel column all start
                    // `cellSpacing` into this, so they line up on the page margin.
                    guideContent(channels: visibleChannels, categories: categories, containerSize: geo.size)
                        .padding(.leading, EPGTheme.pageMargin - EPGTheme.cellSpacing)
                }

                // EPG failure banner — surfaced so an empty guide doesn't look
                // like a Rivulet bug when the cause is a broken third-party EPG.
                if !dataStore.epgIssues.isEmpty {
                    EPGIssueBanner(issues: dataStore.epgIssues)
                        .padding(.horizontal, EPGTheme.pageMargin)
                        .padding(.top, EPGTheme.pageMargin)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }

            }
        }
        // Margins come from `EPGTheme.pageMargin`, like the rest of the app,
        // not from the tvOS safe area (80pt leading, 60pt top).
        .ignoresSafeArea()
        .onAppear(perform: setupStartTime)
        // The crisp top-left artwork only exists for live-playing tiles, and
        // only once the stream has run for the 2s dwell — the ritual the
        // retired info-bar band wore. A re-appear with playback already
        // running (Back from full screen) shows it at once.
        .onAppear { scheduleLiveArtDissolve(playing: livePreviewPlaying, animated: false) }
        .onChange(of: livePreviewPlaying) { _, playing in scheduleLiveArtDissolve(playing: playing) }
        .task {
            if dataStore.channels.isEmpty { await dataStore.loadChannels() }
            if dataStore.epg.isEmpty {
                await dataStore.loadEPG(startDate: timelineStart, hours: EPGTheme.initialGuideHours)
            }
            seedFocus()
            // Open with the first channel selected and its stream already
            // playing: request the grid's focus on that channel's live
            // programme (focus ring, info bar and preview tune follow the
            // normal focus path), and tune the preview directly as well, in
            // case the focus engine considers the cell already focused and
            // fires no transition.
            if let first = focusedChannel {
                gridFocusRequest = EPGFocusRequest(channelId: first.id, token: UUID())
                let liveProgram = dataStore.getCurrentProgram(for: first)
                embeddedPreview.focusMoved(to: first,
                                          program: liveProgram,
                                          suppressedChannelID: miniSession?.channel.id,
                                          artworkURL: Self.backdropURL(for: liveProgram))
            }
            await dataStore.refreshScheduledRecordings()
        }
        // Only the first population seeds: when a group filter merely changes
        // the visible count, the info bar stays on its empty placeholder —
        // tab hover selects no event (it seeds nothing either; see above).
        .onChange(of: visibleChannels.count) { old, new in
            if old == 0, new > 0 { seedFocus(channels: visibleChannels) }
        }
        // The EPG lands after the channels (and often after the first seed):
        // re-derive the focused channel's programme the moment it arrives, so
        // the info bar never sits on its "Select a programme" placeholder.
        .onChange(of: dataStore.epg.count) { _, _ in seedFocus(channels: visibleChannels) }
        .onChange(of: categories) { _, titles in
            // The tab went away (its last favorite removed): All Channels,
            // focus kept on the channel that was focused.
            guard let group = selectedGroup, !titles.contains(group) else { return }
            selectedGroup = nil
            if let channel = focusedChannel {
                gridFocusRequest = EPGFocusRequest(channelId: channel.id, token: UUID())
            }
        }
        .onReceive(tick) { t in now = t }
        // Backgrounding ends the corner channel too: its tune expires (#390).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            miniSession?.stop()
            miniSession = nil
            embeddedPreview.stop()
        }
        .onDisappear {
            // Leaving the guide (another tab, a full-screen page) ends the
            // corner player. Opening the player takes the session first, so
            // this never stops a channel that is being handed back.
            liveArtFadeTask?.cancel()
            liveArtFadeTask = nil
            miniSession?.stop()
            miniSession = nil
            embeddedPreview.stop()
        }
    }

    // MARK: - Guide (grid + info bar)

    /// The embedded preview box's size: top-justified, trailing-justified,
    /// 16:9, `EPGTheme.guideTopFraction` of the container's height. Shared
    /// with the full-screen player's zoom transition (`entryZoomRect`) so
    /// both agree on the geometry.
    static func embeddedPreviewSize(in container: CGSize) -> CGSize {
        let height = max(0, container.height * EPGTheme.guideTopFraction)
        return CGSize(width: height * 16.0 / 9.0, height: height)
    }

    private func guideContent(channels: [UnifiedChannel], categories: [String], containerSize: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            // Under the grid's container, which draws nothing in this band
            // except the corner player: above it, the bar would make that
            // player unfocusable.
            GuideInfoBar(channel: focusedChannel, program: focusedProgram,
                        canvasHeight: containerSize.height, canvasWidth: containerSize.width)
                .frame(height: EPGTheme.infoBarHeight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)

            EPGGuide(
                channels: channels,
                programsByChannel: dataStore.epg,
                timelineStart: timelineStart,
                totalMinutes: totalMinutes,
                now: now,
                categoryTitles: categories,
                // A tab that went away (the last favorite removed) shows All Channels.
                selectedCategory: selectedGroup.flatMap { categories.contains($0) ? $0 : nil },
                onCategorySelect: { group in
                    guard selectedGroup != group else { return }
                    selectedGroup = group
                    // Hovering a tab must not touch the info bar: it keeps
                    // showing the programme focus last landed on. Only focus
                    // moving onto a grid tile (onFocus) changes it.
                },
                onFocus: { channel, program in
                    focusedChannel = channel
                    // nil from the corner player: what that channel airs now.
                    let tileProgram = program ?? channel.flatMap { dataStore.getCurrentProgram(for: $0) }
                    focusedProgram = tileProgram
                    // The channel already playing in the corner is not tuned a
                    // second time by the hover preview. A tile airing right now
                    // tunes the live stream (its art covers the box while the
                    // engine loads); a past/future tile never tunes — the box
                    // simply holds that tile's artwork.
                    embeddedPreview.focusMoved(to: channel,
                                              program: tileProgram,
                                              suppressedChannelID: miniSession?.channel.id,
                                              artworkURL: Self.backdropURL(for: tileProgram))
                },
                onSelect: { channel, _ in selectChannel(channel, containerSize: containerSize) },
                transparent: true,                 // dark see-through boxes + rounded clipping
                // Reserve the info bar + category bar above the ruler.
                topInset: EPGTheme.infoBarHeight + EPGTheme.categoryBarHeight,
                focusRequest: gridFocusRequest,
                timeFollowing: guideClockFollowing,
                onLongPress: { channel, program, frame in
                    presentProgramMenu(channel: channel, program: program, frame: frame)
                },
                recordingProgramIds: dataStore.recordingProgramIds(in: dataStore.epg),
                categoryActionTitle: dataStore.hasRecordingSources ? String(localized: "Recordings") : nil,
                onCategoryAction: { presentRecordings() },
                miniSession: miniSession,
                onMiniPlayerSelect: { miniSession.map { selectChannel($0.channel, containerSize: containerSize) } }
            )
        }
    }

    /// What the backdrop shows for the focused programme: its declared 16:9
    /// image, else whatever art it has (a portrait poster fills the same way),
    /// else nothing (the stock settings background).
    static func backdropURL(for program: UnifiedProgram?) -> URL? {
        program.flatMap { $0.landscapeURL ?? $0.iconURL ?? $0.posterURL }
    }

    /// The outgoing layer stays opaque under an incoming image, so the page
    /// behind never shows through mid-fade (two layers at 50% each cover only
    /// 75%, which read as a dip to black). With no incoming image it fades out.
    static func outgoingBackdropOpacity(progress: Double, hasIncoming: Bool) -> Double {
        hasIncoming ? 1 : 1 - progress
    }

    /// A constant full-screen layer. The backdrop image is drawn INSIDE it as an
    /// overlay, so toggling the image (as focus moves between programmes with and
    /// without a backdrop) never changes this layer's geometry — which is what
    /// was nudging the grid. With no programme art the stock settings
    /// background shows through the clear.
    private var ambiance: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                if let outgoingBackdropImage {
                    backdropLayer(outgoingBackdropImage, size: geo.size)
                        .opacity(Self.outgoingBackdropOpacity(progress: backdropProgress,
                                                              hasIncoming: incomingBackdropImage != nil))
                }

                if let incomingBackdropImage {
                    backdropLayer(incomingBackdropImage, size: geo.size)
                        .opacity(backdropProgress)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
        }
        .ignoresSafeArea()
        .task(id: Self.backdropURL(for: focusedProgram)) {
            await transitionBackdrop(to: Self.backdropURL(for: focusedProgram))
        }
    }

    /// The wash with the crisp artwork over it, crossfaded as one layer so the
    /// artwork never blinks out ahead of the wash. The crisp layer hugs the
    /// top-leading corner: the top-trailing corner belongs to the embedded
    /// preview video box.
    private func backdropLayer(_ image: UIImage, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            blurredBackdrop(image, size: size)
            crispArtwork(image, size: size)
        }
    }

    private func blurredBackdrop(_ image: UIImage, size: CGSize) -> some View {
        // Existing main-branch treatment: the source image is blurred and
        // stretched across the guide, with the same readability scrims.
        backdropImage(image)
            .frame(width: size.width, height: size.height)
            .clipped()
            .blur(radius: 70, opaque: true)
            .overlay(
                LinearGradient(
                    colors: [Color.black.opacity(0.72), Color.black.opacity(0.05)],
                    startPoint: .leading, endPoint: .trailing)
            )
            .overlay(
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.65)],
                    startPoint: .top, endPoint: .bottom)
            )
    }

    private func crispArtwork(_ image: UIImage, size: CGSize) -> some View {
        // The crisp layer spans from the top of the screen down to the guide's
        // top edge (the 50% mark), and from the screen's left edge to the 50%
        // horizontal mark — the embedded preview video starts there. The frame
        // is that fixed band, so `scaledToFill` zooms the artwork to cover its
        // width: a 2:3 (or 4:3) poster fills the band edge-to-edge, cropping
        // vertically instead of leaving bars on the left and right.
        let height = size.height * EPGTheme.guideTopFraction
        let width = size.width * 0.5
        return backdropImage(image)
            .frame(width: width, height: height)
            .clipped()
            // The light blur this artwork wore before the liquid-glass pass:
            // enough to soften artwork that carries its own text (logos,
            // titles) so the info text stays readable on top, without melting
            // it into the backdrop.
            .blur(radius: 5, opaque: false)
            .mask(
                LinearGradient(colors: [.white, .clear],
                               startPoint: .leading, endPoint: .trailing)
            )
            .mask(
                LinearGradient(stops: [
                    .init(color: .white, location: 0.0),
                    .init(color: .white, location: 0.45),
                    .init(color: .clear, location: 1.0)
                ], startPoint: .top, endPoint: .bottom)
            )
            // Live-only, post-playback: the artwork dissolves in 2s after the
            // stream starts (over 2.5s), and hides the moment focus leaves a
            // live tile — the ritual the retired info-bar band wore.
            .opacity(liveArtOpacity)
    }

    private func transitionBackdrop(to newURL: URL?) async {
        // Settle first, and mutate nothing before it. `.task(id:)` cancels this
        // on every focus change, so anything written ahead of the first suspend
        // survives a cancel while the rest of the transition never runs.
        // Returning here instead leaves the current backdrop exactly as it is.
        do {
            try await Task.sleep(for: backdropSettleDelay)
        } catch {
            return
        }

        let newImage = await loadBackdrop(newURL)
        guard !Task.isCancelled else { return }

        // Same image (a programme change on one channel can reuse its art):
        // nothing to fade.
        guard newImage !== incomingBackdropImage else { return }

        // Seed the crossfade without animating: the outgoing layer at full
        // opacity, the incoming at zero. A plain assignment here can be
        // coalesced into the animation below and jump straight to the new image.
        var seed = Transaction()
        seed.disablesAnimations = true
        withTransaction(seed) {
            // Continue from the most recently shown image, rather than briefly
            // restoring an older programme's.
            outgoingBackdropImage = incomingBackdropImage ?? outgoingBackdropImage
            incomingBackdropImage = newImage
            backdropProgress = 0
        }

        withAnimation(.easeInOut(duration: backdropFadeDuration)) {
            backdropProgress = 1
        }

        do {
            try await Task.sleep(for: .seconds(backdropFadeDuration))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }

        // Drop the outgoing layer so only one blurred layer stays composited.
        outgoingBackdropImage = nil
    }

    private func loadBackdrop(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        return await ImageCacheManager.shared.image(for: url)
    }

    private func backdropImage(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
    }

    // MARK: - Selection

    private func selectChannel(_ channel: UnifiedChannel, containerSize: CGSize = .zero) {
        // Live TV plays through Aether (same OSD as Aether VOD): HLS goes
        // straight to AVPlayer, everything else is remuxed by the engine.
        // Presented as a full-screen modal so it escapes the guide's
        // TabView / safe-area insets.
        guard let top = LiveProgramMenu.topViewController() else { return }

        // The corner player's channel comes back full screen as it is, with
        // no new tune. Any other channel replaces it.
        var adopting: LiveTVSessionHandoff?
        if let mini = miniSession {
            miniSession = nil
            if mini.channel.id == channel.id {
                adopting = mini
            } else {
                mini.stop()
            }
        }

        // The hover preview's session rides into full screen the same way,
        // when it is previewing exactly this channel; otherwise it is ended.
        // `takeHandoff` keeps the guide's keepalive idle afterwards, so the
        // unconditional `stop()` below can never end a handed-off session.
        if adopting == nil, let handoff = embeddedPreview.takeHandoff(for: channel) {
            adopting = handoff
        }
        embeddedPreview.stop()

        let player = LiveTVAetherPlayerViewController(channel: channel, adopting: adopting)
        if containerSize.width > 0 {
            // The zoom transition grows the player out of the embedded preview
            // box on entry and collapses Back into it (see the player's
            // `entryZoomRect`).
            let size = Self.embeddedPreviewSize(in: containerSize)
            player.entryZoomRect = CGRect(x: containerSize.width - size.width, y: 0,
                                          width: size.width, height: size.height)
        }
        presentPlayer(player, from: top)
    }

    /// The same player and multiview What's On opens, wired the same way.
    /// `animated: false` when multiview has just grown a tile full screen.
    private func presentPlayer(_ vc: LiveTVAetherPlayerViewController, from top: UIViewController,
                               animated: Bool = true) {
        // The under-layer guide keeps advancing with the clock while the
        // player covers it, so exiting never needs a catch-up roll.
        guideClockFollowing = true
        vc.modalPresentationStyle = .fullScreen
        vc.onMinimize = { session in
            // Back in the full-screen player resumes the session in the guide's
            // embedded preview box — no re-tune, no picture-in-picture corner.
            embeddedPreview.adopt(session)
        }
        vc.onOpenMultiview = { session in
            presentMultiview(adopting: session, adding: nil, fromPlayer: true)
        }
        vc.onWatchWithScores = { [weak vc] in
            vc?.openMultiview { presentMultiview(adopting: $0, adding: nil, fromPlayer: true, scores: true) }
        }
        vc.onDismiss = { lastChannel in
            // The viewer may have changed channels in the player; land on the
            // one that was on screen, at the programme airing now.
            if !channels.contains(where: { $0.id == lastChannel.id }) {
                selectedGroup = nil
            }
            gridFocusRequest = EPGFocusRequest(channelId: lastChannel.id, token: UUID())
            guideClockFollowing = false
        }
        // The zoom transition supplies its own animation; the system's modal
        // animation would double up on it.
        if vc.entryZoomRect != nil {
            // Overlay mode: the guide stays mounted as the live under-layer,
            // so both zoom transitions composite over live content instead of
            // a black window background.
            vc.presentAsOverlay(on: top)
        } else {
            top.present(vc, animated: animated)
        }
    }

    /// Multiview with `session` (the player's channel, or the corner one) and
    /// `channel`. A tile taken full screen comes back in the player.
    /// `fromPlayer`: the full-screen player just closed without animation, and
    /// multiview takes over its picture (see `entersFromFullScreen`).
    private func presentMultiview(adopting session: LiveTVSessionHandoff?, adding channel: UnifiedChannel?,
                                  fromPlayer: Bool = false, scores: Bool = false) {
        // Multiview opens its own tuners; the hover preview yields.
        embeddedPreview.stop()
        guard let top = LiveProgramMenu.topViewController() else {
            session?.stop()
            return
        }
        let multiview = LiveMultiviewViewController(adopting: session, adding: channel,
                                                    sourceIdFilter: sourceIdFilter)
        multiview.entersFromFullScreen = fromPlayer
        multiview.startsWithScores = scores
        multiview.onWatchFullScreen = { session in
            guard let top = LiveProgramMenu.topViewController() else {
                session.stop()
                return
            }
            presentPlayer(LiveTVAetherPlayerViewController(channel: session.channel, adopting: session),
                          from: top, animated: false)
        }
        top.present(multiview, animated: !fromPlayer)
    }

    // MARK: - Programme menu and recordings

    private func presentProgramMenu(channel: UnifiedChannel, program: UnifiedProgram?, frame: CGRect?) {
        guard let top = LiveProgramMenu.topViewController() else { return }
        LiveProgramMenu.present(
            program: program,
            channel: channel,
            from: top,
            sourceFrame: frame,
            onWatch: { channel in selectChannel(channel) },
            onMultiview: { channel in
                // The corner channel joins as the first tile, as on What's On.
                let corner = miniSession
                miniSession = nil
                presentMultiview(adopting: corner, adding: channel)
            }
        )
    }

    private func presentRecordings() {
        guard let top = LiveProgramMenu.topViewController() else { return }
        miniSession?.stop()
        miniSession = nil
        embeddedPreview.stop()
        let recordings = LiveRecordingsViewController()
        recordings.modalPresentationStyle = .fullScreen
        top.present(recordings, animated: true)
    }

    // MARK: - Helpers

    private func setupStartTime() {
        let cal = Calendar.current
        let nowDate = Date()
        let minute = cal.component(.minute, from: nowDate)
        timelineStart = cal.date(bySettingHour: cal.component(.hour, from: nowDate),
                                 minute: (minute / 30) * 30, second: 0, of: nowDate) ?? nowDate
    }

    private func seedFocus() {
        seedFocus(channels: channels)
    }

    /// Seeding from a list the caller already computed: the count-change site
    /// passes the body's, so it never recomputes the tabs and lineup (RIVULET-AF).
    private func seedFocus(channels visible: [UnifiedChannel]) {
        guard let first = visible.first else {
            focusedChannel = nil
            focusedProgram = nil
            return
        }
        if focusedChannel == nil {
            focusedChannel = first
        }
        // Always (re)derive the focused channel's programme: the EPG can
        // land after the seed, and a stale nil left the info bar on its
        // "Select a programme" placeholder until focus moved.
        if let channel = focusedChannel {
            focusedProgram = dataStore.getCurrentProgram(for: channel)
                ?? dataStore.epg[channel.id]?.first { $0.endTime > timelineStart }
        }
    }
}

// MARK: - Embedded preview loading artwork

/// The focused programme's artwork shown in the embedded preview box while
/// its stream loads, so moving focus never flashes black: the art holds until
/// the engine's first frames replace it. Masked with the same edge-fade and
/// squircle curvature as the video surface (`EdgeFadeHostView`'s cached mask
/// generator), so the art → video swap is seamless.
private struct PreviewArtworkOverlay: View {
    let url: URL
    let size: CGSize

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .mask(edgeFadeMask)
            } else {
                Color.clear
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: url) {
            image = nil
            image = await ImageCacheManager.shared.image(for: url)
        }
    }

    /// The same 2.5%-all-around fade with the grid cells' corner curvature that
    /// the video surface wears — generated by the engine host's cached mask,
    /// so both layers agree pixel for pixel.
    @ViewBuilder
    private var edgeFadeMask: some View {
        if let mask = EdgeFadeHostView.fadeMaskImage(xFraction: 0.025,
                                                     yFraction: 0.025,
                                                     cornerRadius: EPGTheme.columnCorner,
                                                     width: Int(size.width.rounded()),
                                                     height: Int(size.height.rounded())) {
            Image(decorative: mask, scale: 1)
                .resizable()
                .frame(width: size.width, height: size.height)
        }
    }
}

// MARK: - EPG failure banner

private struct EPGIssueBanner: View {
    let issues: [LiveTVDataStore.EPGFetchIssue]

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.yellow.opacity(0.9))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(issues.count == 1
                     ? "Guide data unavailable"
                     : "Guide data unavailable (\(issues.count) sources)")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)

                ForEach(issues) { issue in
                    Text("\(issue.sourceName): \(issue.reason)")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.white.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
        )
    }
}
