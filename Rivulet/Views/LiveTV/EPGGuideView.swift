// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  EPGGuideView.swift
//  Rivulet
//
//  Live TV guide grid: a virtualized UICollectionView with a sticky channel
//  column, a sticky time ruler and a "now" line. Selection goes back to SwiftUI
//  through `onSelect`.
//

import SwiftUI
import UIKit

// MARK: - Theme

/// Colors and layout metrics for the guide, matching the PlexGuide look.
enum EPGTheme {
    // MARK: Colors
    static let background = Color(red: 0.10, green: 0.10, blue: 0.115)
    static let surface = Color(red: 0.21, green: 0.21, blue: 0.23)
    /// Channel column box: lighter than the background, darker than guide cells.
    static let columnFill = Color(red: 0.17, green: 0.17, blue: 0.19)
    /// Shared corner radius for every guide box (timeline, date, logo, cells)
    /// and the rounded clip where cells tuck under the column / ruler. Large
    /// enough that the continuous curve reads as a squircle.
    static let columnCorner: CGFloat = 14
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.55)

    // MARK: Guide layout metrics (in points)
    /// Horizontal density of the timeline. Tuned so ~4 hours of programming is
    /// visible at once.
    static let pointsPerMinute: CGFloat = 7.5
    /// Width of the sticky channel column on the left.
    static let channelColumnWidth: CGFloat = 129
    /// Pitch of each unfocused channel row (row top to row top). Unfocused rows
    /// fill their slot edge-to-edge, leaving the shared `cellSpacing` gap
    /// between rows — the same tight gap as between grid columns.
    static let rowHeight: CGFloat = 78
    /// Visual height of a focused (hovered) row. The grid is a push
    /// (accordion): the hovered row's slot grows to this height and the rows
    /// below shift down to make room — nothing overlaps its neighbours.
    static let focusedRowHeight: CGFloat = 94
    /// Height of the sticky timeline header.
    static let timelineHeight: CGFloat = 54
    /// Height of the slim rounded boxes inside the timeline / date row.
    static let timelineBoxHeight: CGFloat = 34
    /// The guide's own page margin. It ignores the safe area and sits this
    /// far in from the leading, trailing and top edges.
    static let pageMargin: CGFloat = 52
    /// The corner player after Back: 16:9 in 16pt width steps, top-right at
    /// the page margin. The info bar's poster shares its height.
    static let miniPlayerSize = CGSize(width: 528, height: 297)
    /// Height of the fixed info bar (top layer) the grid scrolls beneath: the
    /// page margin, the poster / corner-player band, and a small gap.
    static let infoBarHeight: CGFloat = pageMargin + miniPlayerSize.height + 11
    /// Height of the UIKit category pills between the info bar and time ruler.
    static let categoryBarHeight: CGFloat = 64
    /// Where the guide block (category pills, time ruler, rows) begins, as a
    /// fraction of the display height: the guide lives in the bottom half.
    static let guideTopFraction: CGFloat = 0.5
    /// Gap between the info bar and the time ruler.
    static let rulerGap: CGFloat = 0
    /// Extra gap between the time ruler and the first row.
    static let gridTopGap: CGFloat = 0
    /// Screen Y where the time ruler / corner pin.
    static var rulerTop: CGFloat { infoBarHeight + rulerGap }
    /// Top content inset of the grid (first row rests below the ruler + fade).
    static var gridTopInset: CGFloat { rulerTop + timelineHeight + gridTopGap }
    /// Vertical gap between rows / horizontal gap between cells.
    static let cellSpacing: CGFloat = 4
    /// Longest the timeline grows, starting at the current half hour.
    static let timelineSpanHours = LiveTVDataStore.epgMaxHoursAhead
    /// EPG hours fetched up front when the guide first opens. Small so the grid
    /// paints fast; the store fills in the rest in the background.
    static let initialGuideHours: Int = 6
}

// MARK: - Program helpers

private extension UnifiedProgram {
    var start: Date { startTime }
    var stop: Date { endTime }
    func isLive(at date: Date = Date()) -> Bool { date >= startTime && date < endTime }
}

// MARK: - SwiftUI wrapper

struct EPGGuide: UIViewRepresentable {
    let channels: [UnifiedChannel]
    let programsByChannel: [String: [UnifiedProgram]]
    let timelineStart: Date
    let totalMinutes: Int
    let now: Date
    let categoryTitles: [String]
    let selectedCategory: String?
    let onCategorySelect: (String?) -> Void
    var onFocus: (UnifiedChannel?, UnifiedProgram?) -> Void
    var onSelect: (UnifiedChannel, UnifiedProgram?) -> Void
    /// Transparent overlay mode: see-through cells over an ambient backdrop.
    var transparent: Bool = true
    /// Space reserved above the time ruler (the info bar lives there).
    var topInset: CGFloat? = nil
    /// Put focus on this channel's live programme. A new token re-requests the
    /// same channel (the guide uses it when the player closes).
    var focusRequest: EPGFocusRequest? = nil
    /// While the full-screen player covers the grid, the timeline keeps
    /// advancing with the clock, so dismissing it lands on a grid that is
    /// already where it belongs — no catch-up roll.
    var timeFollowing: Bool = false
    /// Long-press (held Select) on a programme: the programme menu. The frame
    /// is the pressed cell's, in window coordinates.
    var onLongPress: ((UnifiedChannel, UnifiedProgram?, CGRect?) -> Void)? = nil
    /// Programmes set to record, marked in their cells.
    var recordingProgramIds: Set<String> = []
    /// An extra pill at the end of the category bar that opens something
    /// rather than filtering (Recordings).
    var categoryActionTitle: String? = nil
    var onCategoryAction: (() -> Void)? = nil
    /// The channel still playing in the corner, and what Select on it does.
    var miniSession: LiveTVSessionHandoff? = nil
    var onMiniPlayerSelect: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EPGContainerView {
        let layout = EPGLayout()
        // The info bar's height insets the WHOLE collection view down, so a
        // focused cell can never be obscured by the info bar (the focus engine
        // keeps cells within the CV's bounds).
        let infoBarInset = topInset ?? (transparent ? 0 : EPGTheme.infoBarHeight)
        layout.topOffset = 0
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.contentInsetAdjustmentBehavior = .never
        cv.contentInset = UIEdgeInsets(top: layout.gridTopInset,
                                       left: EPGTheme.channelColumnWidth,
                                       bottom: 120, right: 60)
        cv.showsVerticalScrollIndicator = false
        cv.showsHorizontalScrollIndicator = false
        cv.bounces = false
        // Focus memory is kept by the coordinator in channel + time terms, not
        // by the collection view as an index path. An index path goes stale on
        // every reload: when the timeline start moves forward, programmes that
        // ended drop out of each row and the remembered item then names a show
        // hours later (issue #317).
        cv.remembersLastFocusedIndexPath = false
        cv.dataSource = context.coordinator
        cv.delegate = context.coordinator
        cv.register(ProgramCellView.self, forCellWithReuseIdentifier: ProgramCellView.reuseID)
        cv.register(ChannelColumnView.self,
                    forSupplementaryViewOfKind: EPGLayout.kindChannel,
                    withReuseIdentifier: ChannelColumnView.reuseID)
        cv.register(TimeRulerView.self,
                    forSupplementaryViewOfKind: EPGLayout.kindTime,
                    withReuseIdentifier: TimeRulerView.reuseID)
        cv.register(CornerView.self,
                    forSupplementaryViewOfKind: EPGLayout.kindCorner,
                    withReuseIdentifier: CornerView.reuseID)

        context.coordinator.collectionView = cv
        context.coordinator.apply(self, to: layout)

        // Play/Pause jumps back to the now-airing programme.
        let jump = UITapGestureRecognizer(target: context.coordinator,
                                          action: #selector(Coordinator.jumpToNow))
        jump.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        cv.addGestureRecognizer(jump)

        // Held Select opens the programme menu, the same long-press every
        // other surface uses for its menus.
        cv.addGestureRecognizer(TileLongPress.makeRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))))

        let container = EPGContainerView()
        container.contentTopInset = infoBarInset
        container.install(collectionView: cv)
        // The guide follows the clock while it is on screen: entering the
        // window hierarchy starts follow-with-idle-resume, leaving stops it.
        container.onWindowAttachmentChange = { [weak coordinator = context.coordinator] attached in
            coordinator?.setIdleFollowActive(attached)
        }
        container.configureCategories(
            titles: categoryTitles,
            selected: selectedCategory,
            onSelect: onCategorySelect,
            actionTitle: categoryActionTitle,
            onAction: onCategoryAction)
        container.setTransparent(transparent)
        return container
    }

    func updateUIView(_ uiView: EPGContainerView, context: Context) {
        context.coordinator.parent = self
        guard let cv = context.coordinator.collectionView,
              let layout = cv.collectionViewLayout as? EPGLayout else { return }
        uiView.configureCategories(
            titles: categoryTitles,
            selected: selectedCategory,
            onSelect: onCategorySelect,
            actionTitle: categoryActionTitle,
            onAction: onCategoryAction)
        let onFocus = onFocus
        uiView.setMiniSession(miniSession, onSelect: onMiniPlayerSelect,
                              onFocus: { onFocus($0, nil) })
        context.coordinator.updateRecordingMarks(recordingProgramIds)
        context.coordinator.apply(self, to: layout)
        uiView.setClock(now)
        if let request = focusRequest, request != context.coordinator.handledFocusRequest {
            context.coordinator.handledFocusRequest = request
            context.coordinator.requestLiveFocus(channelId: request.channelId)
        }
        // Stop following only after the exit focus request above has landed,
        // so the timeline keeps the position the follow mode held.
        context.coordinator.setClockFollowing(timeFollowing)
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var parent: EPGGuide
        weak var collectionView: UICollectionView?
        private(set) var sections: [UnifiedChannel] = []
        private(set) var programs: [[UnifiedProgram]] = []
        private var lastSignature: Int = 0
        /// The newest data a build has not started on, and whether one runs.
        private var wanted: EPGGuide?
        private var isBuilding = false
        /// A focus request made while a build is pending; it lands once the rows do.
        private var deferredFocusChannelId: String?
        private(set) var installCount = 0
        var hasDeferredFocus: Bool { deferredFocusChannelId != nil }
        /// The timeline the installed rows were built for. Not `parent`'s, which
        /// is ahead of the grid while a build runs.
        private var gridStart = Date()
        private var gridMinutes = 0
        private var currentSection = 0
        private var pendingFocus: IndexPath?
        var didRestScroll = false
        /// The committed horizontal offset. The timeline only moves sideways on a
        /// deliberate left/right move (or drag); during channel changes and when
        /// focus enters the grid the offset is pinned here, so a programme wider
        /// than the screen can't drag the guide away from the current time.
        private var lockedX: CGFloat = 0
        private var lockedXInitialized = false
        /// While `Date() < freeScrollUntil` the timeline may scroll horizontally.
        private var freeScrollUntil: Date = .distantPast
        private(set) var currentFocusedIsLive = false
        private var lastTimelineStart: Date?
        var handledFocusRequest: EPGFocusRequest?

        /// The time a vertical move keeps. Up/Down should land on what airs at
        /// the same time on the next channel; the focus engine instead picks by
        /// geometry, and from a wide programme that is often a show far to the
        /// right (issue #317). Set by horizontal moves only.
        private var anchorTime: Date?

        /// Last focused cell in data terms, so it survives reloads that move
        /// index paths (see `remembersLastFocusedIndexPath` above).
        private var lastFocusedChannelId: String?

        init(_ parent: EPGGuide) { self.parent = parent }

        /// Rebuilds the rows when the data changed. A small guide builds in place;
        /// a large one builds off the main actor, and the newest data wins.
        func apply(_ p: EPGGuide, to layout: EPGLayout) {
            // Signature to detect data changes. Includes logoURL so a late
            // channel-logo patch triggers a reload, and per-channel programme
            // counts and ends so EPG arriving AFTER the channels (Rivulet loads
            // them separately) reloads the grid and the rows populate.
            var sig = Hasher()
            var work = 0
            sig.combine(p.channels.count)
            for c in p.channels {
                let guide = p.programsByChannel[c.id]
                sig.combine(c.id)
                sig.combine(c.logoURL)
                sig.combine(guide?.count ?? 0)
                sig.combine(guide?.first?.id)
                sig.combine(guide?.last?.id)
                work += max(guide?.count ?? 0, 1)
            }
            sig.combine(p.timelineStart)
            sig.combine(p.totalMinutes)
            let signature = sig.finalize()
            // Focus moves and the clock tick land here too: rebuilding every row
            // each time hung the main thread on lineups of thousands of channels.
            guard signature != lastSignature else {
                // Likely just `now` advanced: move the now-line without a reload.
                layout.now = p.now
                layout.invalidateLayout()
                return
            }
            lastSignature = signature

            if work <= Self.inlineBuildLimit, !isBuilding {
                wanted = nil
                install(Self.rows(for: p), for: p)
            } else {
                wanted = p
                startBuild()
            }
        }

        /// Programmes (placeholders included) a build may hold and still run on
        /// the main actor: a few milliseconds.
        private static let inlineBuildLimit = 4_000

        static func rows(for p: EPGGuide) -> EPGGridRows {
            EPGGridRows.build(channels: p.channels, programsByChannel: p.programsByChannel,
                              timelineStart: p.timelineStart, totalMinutes: p.totalMinutes,
                              pointsPerMinute: EPGTheme.pointsPerMinute,
                              leadingInset: EPGTheme.channelColumnWidth,
                              placeholderTitle: String(localized: "No guide data available."))
        }

        /// One build at a time: a result that newer data has overtaken is dropped
        /// and the newest data builds next, so a burst of chunks costs one rebuild.
        private func startBuild() {
            guard !isBuilding, let p = wanted else { return }
            wanted = nil
            isBuilding = true
            let channels = p.channels, guide = p.programsByChannel
            let start = p.timelineStart, minutes = p.totalMinutes
            let ppm = EPGTheme.pointsPerMinute, inset = EPGTheme.channelColumnWidth
            let title = String(localized: "No guide data available.")
            Task { [weak self] in
                let built = await Task.detached(priority: .userInitiated) {
                    EPGGridRows.build(channels: channels, programsByChannel: guide,
                                      timelineStart: start, totalMinutes: minutes,
                                      pointsPerMinute: ppm, leadingInset: inset,
                                      placeholderTitle: title)
                }.value
                guard let self else { return }
                isBuilding = false
                if wanted == nil { install(built, for: p) } else { startBuild() }
            }
        }

        /// Hands finished rows to the layout and reloads. The scroll fix-ups the
        /// old inline path made after a reload live here.
        private func install(_ built: EPGGridRows, for p: EPGGuide) {
            guard let cv = collectionView, let layout = cv.collectionViewLayout as? EPGLayout else { return }
            installCount += 1
            let timelineMoved = lastTimelineStart.map { $0 != p.timelineStart } ?? false
            sections = p.channels
            programs = built.programs
            lastTimelineStart = p.timelineStart
            gridStart = p.timelineStart
            gridMinutes = p.totalMinutes
            layout.configure(rows: built.spans,
                             channelCount: p.channels.count,
                             totalMinutes: p.totalMinutes,
                             timelineStart: p.timelineStart,
                             now: parent.now)
            cv.reloadData()
            if parent.transparent, !didRestScroll {
                didRestScroll = true
                cv.contentOffset = CGPoint(x: -EPGTheme.channelColumnWidth, y: -layout.gridTopInset)
            } else if timelineMoved {
                // The grid now starts at a later half hour, so every x shifted.
                // Keep "now" at the left edge rather than leaving the offset
                // where it was, which reads as a jump hours to the right.
                resetHorizontalScroll()
            }
            if let channelId = deferredFocusChannelId {
                deferredFocusChannelId = nil
                focusLiveProgramme(channelId: channelId)
            }
        }

        /// Focuses the channel's live programme now, or once the pending rows land.
        func requestLiveFocus(channelId: String) {
            if isBuilding || wanted != nil {
                deferredFocusChannelId = channelId
            } else {
                focusLiveProgramme(channelId: channelId)
            }
        }

        func numberOfSections(in collectionView: UICollectionView) -> Int { programs.count }

        func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            programs[safe: section]?.count ?? 0
        }

        func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: ProgramCellView.reuseID, for: indexPath) as! ProgramCellView
            cell.transparent = parent.transparent
            if let program = programs[safe: indexPath.section]?[safe: indexPath.item] {
                cell.configure(program, isRecording: recordingIds.contains(program.id))
            }
            return cell
        }

        func collectionView(_ cv: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
            switch kind {
            case EPGLayout.kindChannel:
                let v = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: ChannelColumnView.reuseID, for: indexPath) as! ChannelColumnView
                if let channel = sections[safe: indexPath.section] { v.configure(channel, transparent: parent.transparent) }
                return v
            case EPGLayout.kindTime:
                let v = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: TimeRulerView.reuseID, for: indexPath) as! TimeRulerView
                v.configure(start: gridStart, totalMinutes: gridMinutes, transparent: parent.transparent)
                return v
            default:
                let v = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: CornerView.reuseID, for: indexPath) as! CornerView
                v.configure(date: gridStart, transparent: parent.transparent)
                return v
            }
        }

        // Focus → update the info bar; hold the timeline's horizontal position
        // across channel changes so wide programmes don't drag the guide sideways.
        func collectionView(_ cv: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            guard let ip = context.nextFocusedIndexPath,
                  let channel = sections[safe: ip.section],
                  let program = programs[safe: ip.section]?[safe: ip.item] else { return }
            let now = parent.now
            currentSection = ip.section
            currentFocusedIsLive = program.isLive(at: now)
            lastFocusedChannelId = channel.id
            if deferredFocusChannelId != channel.id { deferredFocusChannelId = nil }
            parent.onFocus(channel, program)

            // Row emphasis is a push (accordion): assigning the highlighted
            // section invalidates the layout, the hovered row's slot grows to
            // `EPGTheme.focusedRowHeight` and every row below shifts down to
            // make room. The regenerated attributes re-apply the highlight to
            // the visible cells (and their logo tiles) via `apply(_:)`, so
            // every cell of the hovered row grows identically.
            if let layout = cv.collectionViewLayout as? EPGLayout {
                layout.highlightedSection = ip.section
            }

            let prev = context.previouslyFocusedIndexPath
            let sameChannel = (prev != nil && prev!.section == ip.section)
            // A move along the row (or a fresh landing) sets the time Up/Down
            // will keep: the programme's start, or now if it is on air.
            if sameChannel || anchorTime == nil || prev == nil {
                anchorTime = program.isLive(at: now) ? now : program.start
            }
            if sameChannel {
                freeScrollUntil = Date().addingTimeInterval(0.6)
                // Browsing the timeline sideways pauses idle following.
                noteUserScroll()
            } else {
                freeScrollUntil = .distantPast
                if let layout = cv.collectionViewLayout as? EPGLayout {
                    let inset = layout.rulerBottomInset
                    let rowH = EPGTheme.rowHeight
                    let margin = rowH
                    // Accordion layout: row tops come from the layout itself,
                    // not a uniform pitch — the hovered row is taller, so every
                    // row below it sits lower than `section * rowHeight`.
                    let rowTop = layout.rowTop(ip.section)
                    let rowBottom = rowTop + layout.rowSlotHeight(ip.section)
                    let visibleTop = cv.contentOffset.y + inset
                    let visibleBottom = cv.contentOffset.y + cv.bounds.height - cv.contentInset.bottom
                    var targetY = cv.contentOffset.y
                    if rowTop - margin < visibleTop {
                        targetY = rowTop - inset - margin
                    } else if rowBottom + margin > visibleBottom {
                        let rows = ((rowBottom + margin - visibleBottom) / rowH).rounded(.up)
                        targetY = cv.contentOffset.y + rows * rowH
                    }
                    targetY = max(targetY, -cv.contentInset.top)
                    if abs(targetY - cv.contentOffset.y) > 0.5 || abs(lockedX - cv.contentOffset.x) > 0.5 {
                        cv.setContentOffset(CGPoint(x: lockedX, y: targetY), animated: true)
                    }
                }
            }
        }

        /// Holds Left on a row's first programme (`item == 0`) so focus does not
        /// escape to the sidebar. Vetoed here rather than in `pressesBegan` so
        /// swipes are caught too. The timeline starts at the current half hour
        /// and never loads the past, so there is nothing to the left.
        func collectionView(_ collectionView: UICollectionView,
                            shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
            if context.focusHeading == .up || context.focusHeading == .down {
                return shouldAllowVerticalMove(context, in: collectionView)
            }
            guard context.focusHeading == .left,
                  let prev = context.previouslyFocusedIndexPath,
                  prev.item == 0
            else { return true }

            // Only swallow the move when focus is actually leaving the grid. If
            // the engine already found another cell inside the collection view
            // it has picked a sensible neighbour and we stay out of its way.
            let nextIsInside = context.nextFocusedView?.isDescendant(of: collectionView) ?? false
            guard !nextIsInside else { return true }

            // A plain no-op. Only `.left` headings reach here, so Up, Down and
            // Right at this same cell are untouched, and Menu is not a focus
            // heading at all and still escapes to the sidebar as usual.
            return false
        }

        // Snap horizontal scrolling so a full 30-min cell sits next to the date.
        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            targetContentOffset.pointee.x = Coordinator.focusScrollTargetX(
                proposed: targetContentOffset.pointee.x, lockedX: lockedX,
                isHorizontalMove: Date() < freeScrollUntil)
            if let layout = collectionView?.collectionViewLayout as? EPGLayout {
                let inset = layout.rulerBottomInset
                let y = targetContentOffset.pointee.y
                // Snap to the nearest row top. The grid is an accordion, so row
                // tops are no longer uniform multiples of the row pitch.
                targetContentOffset.pointee.y = layout.snappedRowY(y + inset) - inset
            }
        }

        /// Where a focus scroll ends horizontally. tvOS routes every focus
        /// scroll through `scrollViewWillEndDragging`, Up/Down included, with
        /// its own x to show more of a wide programme, and the scroll reports
        /// decelerating, so `scrollViewDidScroll` would adopt it as the held
        /// x and the guide would creep sideways row by row. Only a move along
        /// the row may change x.
        static func focusScrollTargetX(proposed: CGFloat, lockedX: CGFloat,
                                       isHorizontalMove: Bool) -> CGFloat {
            isHorizontalMove ? snappedX(for: proposed) : lockedX
        }

        /// Offset whose left grid edge lands on a 30-minute boundary.
        static func snappedX(for x: CGFloat) -> CGFloat {
            let slot = 30 * EPGTheme.pointsPerMinute
            let colW = EPGTheme.channelColumnWidth
            let snappedLeft = ((x + colW) / slot).rounded() * slot
            return snappedLeft - colW
        }

        // Update the date box as the visible time crosses into another day.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let cv = collectionView else { return }
            if !lockedXInitialized { lockedX = cv.contentOffset.x; lockedXInitialized = true }
            if cv.isDragging || cv.isDecelerating {
                // User-driven scroll: browsing pauses idle following.
                noteUserScroll()
                lockedX = cv.contentOffset.x
            } else if Date() < freeScrollUntil {
                lockedX = cv.contentOffset.x
            } else if abs(cv.contentOffset.x - lockedX) > 0.5 {
                cv.contentOffset.x = lockedX
            }
            let minutesIn = (cv.contentOffset.x + EPGTheme.channelColumnWidth) / EPGTheme.pointsPerMinute
            let leftDate = gridStart.addingTimeInterval(Double(minutesIn) * 60)
            if let corner = cv.supplementaryView(forElementKind: EPGLayout.kindCorner,
                                                 at: IndexPath(item: 0, section: 0)) as? CornerView {
                corner.configure(date: leftDate, transparent: parent.transparent)
            }
        }

        func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard let channel = sections[safe: indexPath.section] else { return }
            let now = parent.now
            let row = programs[safe: indexPath.section] ?? []
            let current = row.first { $0.isLive(at: now) } ?? row.last { $0.start <= now }
            // Hand selection back to SwiftUI, which launches Rivulet's player.
            parent.onSelect(channel, current)
        }

        /// Programme ids currently marked as recording.
        private var recordingIds: Set<String> = []

        /// Re-mark the visible cells when what is set to record changes. No
        /// reload: that would drop focus for a change to a dot.
        func updateRecordingMarks(_ ids: Set<String>) {
            guard ids != recordingIds else { return }
            recordingIds = ids
            guard let cv = collectionView else { return }
            for indexPath in cv.indexPathsForVisibleItems {
                guard let cell = cv.cellForItem(at: indexPath) as? ProgramCellView,
                      let program = programs[safe: indexPath.section]?[safe: indexPath.item] else { continue }
                cell.setRecording(ids.contains(program.id))
            }
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began,
                  let cv = collectionView,
                  let indexPath = TileLongPress.focusedCell(in: cv),
                  let channel = sections[safe: indexPath.section] else { return }
            let program = programs[safe: indexPath.section]?[safe: indexPath.item]
            let frame = cv.cellForItem(at: indexPath).map { $0.convert($0.bounds, to: nil) }
            parent.onLongPress?(channel, program, frame)
        }

        // Play/Pause → move focus to the now-playing programme in the current row.
        @objc func jumpToNow() {
            guard currentSection < programs.count,
                  let item = liveItem(inSection: currentSection) else { return }
            anchorTime = parent.now
            requestFocus(IndexPath(item: item, section: currentSection))
        }

        /// Focus entering the grid lands on the last channel the viewer was on,
        /// at the programme airing now, resolved against the data as it is NOW
        /// rather than an index path from before the last reload.
        func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
            defer { pendingFocus = nil }
            if let pendingFocus { return pendingFocus }
            guard let channelId = lastFocusedChannelId,
                  let section = sections.firstIndex(where: { $0.id == channelId }),
                  let item = programIndex(inSection: section, covering: anchorTime ?? parent.now) else { return nil }
            return IndexPath(item: item, section: section)
        }

        // MARK: Focus placement

        /// Veto the engine's geometric choice for Up/Down when it is not the
        /// programme airing at the anchor time, and move focus there instead.
        ///
        /// The redirect lands a runloop later, and the engine keeps offering
        /// candidates meanwhile. Once every cell is vetoed its last offer is to
        /// leave the grid, which on the Guide is the sidebar; with a row in that
        /// direction, that offer is redirected like any other.
        private func shouldAllowVerticalMove(_ context: UICollectionViewFocusUpdateContext,
                                             in collectionView: UICollectionView) -> Bool {
            guard let prev = context.previouslyFocusedIndexPath,
                  let section = Self.verticalTargetSection(
                    from: prev.section, engineSection: context.nextFocusedIndexPath?.section,
                    movingDown: context.focusHeading == .down, sectionCount: programs.count)
            else { return true }
            let leavingGrid = context.nextFocusedIndexPath == nil
            let next = context.nextFocusedIndexPath ?? IndexPath(item: -1, section: section)
            let anchor = clampedAnchor(in: collectionView)
            guard let desired = programIndex(inSection: next.section, covering: anchor),
                  desired != next.item else { return true }
            let target = IndexPath(item: desired, section: next.section)
            // Only redirect to a cell that exists right now; otherwise the veto
            // would eat the swipe. The engine's own pick is in the same row, so
            // the row is realized, and the anchor is inside the visible window.
            // Leaving the grid is never the better outcome, so that is vetoed
            // even when the redirect cannot land.
            guard collectionView.cellForItem(at: target) != nil else { return !leavingGrid }
            requestFocus(target)
            return false
        }

        /// The row an Up/Down move goes to, or nil when it is not one this
        /// guide steers: a move along the row, or leaving the grid at the top
        /// (to the category pills) or bottom edge. `engineSection` nil means the
        /// engine is offering a view outside the grid.
        nonisolated static func verticalTargetSection(from section: Int, engineSection: Int?,
                                                      movingDown: Bool, sectionCount: Int) -> Int? {
            if let engineSection { return engineSection == section ? nil : engineSection }
            let next = section + (movingDown ? 1 : -1)
            return (0..<sectionCount).contains(next) ? next : nil
        }

        /// The anchor, kept inside the visible time window and never in the past.
        private func clampedAnchor(in collectionView: UICollectionView) -> Date {
            let now = parent.now
            var anchor = max(anchorTime ?? now, now)
            let ppm = Double(EPGTheme.pointsPerMinute)
            let leftMinutes = Double(collectionView.contentOffset.x + EPGTheme.channelColumnWidth) / ppm
            let rightMinutes = leftMinutes + Double(collectionView.bounds.width - EPGTheme.channelColumnWidth) / ppm
            let left = gridStart.addingTimeInterval(leftMinutes * 60)
            let right = gridStart.addingTimeInterval(rightMinutes * 60)
            if anchor < left { anchor = left }
            if anchor > right { anchor = right }
            return anchor
        }

        /// The row's programme airing at `date`, else the nearest one to it.
        private func programIndex(inSection section: Int, covering date: Date) -> Int? {
            guard let row = programs[safe: section], !row.isEmpty else { return nil }
            if let hit = row.firstIndex(where: { $0.start <= date && $0.stop > date }) { return hit }
            return row.indices.min {
                abs(row[$0].start.timeIntervalSince(date)) < abs(row[$1].start.timeIntervalSince(date))
            }
        }

        private func liveItem(inSection section: Int) -> Int? {
            programIndex(inSection: section, covering: parent.now)
        }

        private func requestFocus(_ indexPath: IndexPath) {
            guard let cv = collectionView,
                  let container = cv.superview as? EPGContainerView else {
                pendingFocus = indexPath
                collectionView?.setNeedsFocusUpdate()
                return
            }
            container.focusGridCell(at: indexPath, in: cv)
        }

        /// Scroll `channelId`'s row into view at the live edge of the timeline
        /// and put focus on its programme airing now. Used when the player
        /// closes, so the guide comes back on the channel that was playing.
        func focusLiveProgramme(channelId: String) {
            guard let cv = collectionView,
                  let layout = cv.collectionViewLayout as? EPGLayout,
                  let section = sections.firstIndex(where: { $0.id == channelId }),
                  let item = liveItem(inSection: section) else { return }
            lastFocusedChannelId = channelId
            anchorTime = parent.now
            currentSection = section

            // Row a little below the top of the grid, timeline back at "now".
            // Row tops come from the accordion layout, not a uniform pitch.
            let rowH = EPGTheme.rowHeight
            let inset = layout.rulerBottomInset
            let maxY = max(-cv.contentInset.top,
                           layout.collectionViewContentSize.height - cv.bounds.height + cv.contentInset.bottom)
            let targetY = min(max(layout.rowTop(section) - inset - rowH, -cv.contentInset.top), maxY)
            // While a follow mode holds the timeline at "now" (full-screen
            // player on top, or idle-resume following while the guide is on
            // screen), keep that position instead of snapping back to the
            // timeline start — exiting then lands with no roll.
            if !followsClock && !idleFollowActive {
                lockedX = -EPGTheme.channelColumnWidth
            }
            cv.setContentOffset(CGPoint(x: lockedX, y: targetY), animated: false)
            cv.layoutIfNeeded()
            requestFocus(IndexPath(item: item, section: section))
        }

        /// Back to the start of the timeline (the current half hour).
        func resetHorizontalScroll() {
            guard let cv = collectionView else { return }
            lockedX = -EPGTheme.channelColumnWidth
            cv.contentOffset.x = lockedX
        }

        // MARK: Clock following

        /// While following, the timeline keeps advancing with the clock: the
        /// half hour holding "now" stays pinned to the grid's left edge. Two
        /// modes drive this:
        ///
        /// - **Full screen** (`followsClock`): the player covers the grid, so
        ///   following never pauses — dismissing the player lands on a grid
        ///   that is already where it belongs.
        /// - **Idle-resume** (`idleFollowActive`, while the guide is on
        ///   screen): following pauses while the user browses the timeline and
        ///   resumes `idleResumeCooldown` seconds after the last user scroll,
        ///   so hours on the embedded player still leave the grid at "now"
        ///   without yanking anyone mid-browse.
        private var clockFollowTimer: Timer?
        private(set) var followsClock = false
        private var idleFollowActive = false
        /// When the last user-driven horizontal scroll/drag happened.
        private var lastUserScroll = Date.distantPast
        /// How long after the user stops browsing the timeline following resumes.
        private static let idleResumeCooldown: TimeInterval = 30
        /// Follow tick cadence. The timeline moves in half-hour steps and the
        /// guide's own tick is 30 s, so this pins the now-slot without any
        /// perceptible lag and costs next to nothing.
        private static let followTickInterval: TimeInterval = 30

        func setClockFollowing(_ enabled: Bool) {
            guard enabled != followsClock else { return }
            followsClock = enabled
            refreshClockFollowTimer()
        }

        /// Called when the guide's container enters or leaves the window
        /// hierarchy; while attached (and not under full screen) the grid
        /// follows the clock with idle-resume.
        func setIdleFollowActive(_ active: Bool) {
            guard active != idleFollowActive else { return }
            idleFollowActive = active
            refreshClockFollowTimer()
        }

        /// Stamps the browsing time: user drag, deceleration, and horizontal
        /// focus moves all route through here to pause idle following.
        func noteUserScroll() {
            lastUserScroll = Date()
        }

        /// Whether idle-resume following is paused because the user browsed the
        /// timeline within the cooldown window. Full-screen following never
        /// pauses, so it is never reported as paused.
        func idleFollowPaused(at date: Date = Date()) -> Bool {
            idleFollowActive && !followsClock
                && date < lastUserScroll.addingTimeInterval(Self.idleResumeCooldown)
        }

        private func refreshClockFollowTimer() {
            guard followsClock || idleFollowActive else {
                clockFollowTimer?.invalidate()
                clockFollowTimer = nil
                return
            }
            guard clockFollowTimer == nil else { return }
            followClockTick()
            clockFollowTimer = Timer.scheduledTimer(withTimeInterval: Self.followTickInterval, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.followClockTick() }
            }
        }

        func followClockTick() {
            guard followsClock || idleFollowActive, let cv = collectionView,
                  let layout = cv.collectionViewLayout as? EPGLayout else { return }
            // Idle-resume mode yields to the user's browsing; full screen does not.
            if idleFollowPaused() { return }
            // Keep the now-line current while the grid is covered.
            layout.now = Date()
            layout.invalidateLayout()
            // Pin the 30-minute slot holding "now" at the grid's left edge.
            let slot = 30 * EPGTheme.pointsPerMinute
            let minutesFromStart = max(0, Date().timeIntervalSince(gridStart) / 60)
            let x = floor(minutesFromStart / 30) * slot - EPGTheme.channelColumnWidth
            let maxX = max(-EPGTheme.channelColumnWidth,
                           cv.contentSize.width - cv.bounds.width + cv.contentInset.right)
            lockedX = min(max(x, -EPGTheme.channelColumnWidth), maxX)
            if abs(cv.contentOffset.x - lockedX) > 0.5 {
                cv.setContentOffset(CGPoint(x: lockedX, y: cv.contentOffset.y), animated: false)
            }
        }

        deinit {
            clockFollowTimer?.invalidate()
        }
    }
}

/// A request for the guide to focus a channel's live programme. The token makes
/// a repeat request for the same channel distinct.
struct EPGFocusRequest: Equatable {
    let channelId: String
    let token: UUID
}

// Note: `Array.subscript(safe:)` is defined in MultiStreamViewModel.swift and
// reused here.

// MARK: - Row build

/// The grid's rows for one data snapshot. Pure value work, so it runs off the
/// main actor; `programs[i]` is the row `spans[i]` lays out.
nonisolated struct EPGGridRows: Sendable {
    let spans: [[EPGLayout.Span]]
    let programs: [[UnifiedProgram]]

    static func build(channels: [UnifiedChannel], programsByChannel: [String: [UnifiedProgram]],
                      timelineStart: Date, totalMinutes: Int,
                      pointsPerMinute ppm: CGFloat, leadingInset: CGFloat,
                      placeholderTitle: String) -> EPGGridRows {
        let total = Double(totalMinutes)
        let minStart = -Double(leadingInset) / Double(ppm)
        var spans: [[EPGLayout.Span]] = []
        var programs: [[UnifiedProgram]] = []
        spans.reserveCapacity(channels.count)
        programs.reserveCapacity(channels.count)

        for channel in channels {
            let guide = programsByChannel[channel.id] ?? []
            let row = guide.isEmpty
                ? placeholderPrograms(channelId: channel.id, title: placeholderTitle,
                                      from: timelineStart, spanMinutes: totalMinutes)
                : guide
            // Ranges index into the row, so building them copies no programme.
            var ranges: [(cs: Double, ce: Double, index: Int)] = []
            ranges.reserveCapacity(row.count)
            var sorted = true
            for index in row.indices {
                let startMin = row[index].startTime.timeIntervalSince(timelineStart) / 60
                let endMin = row[index].endTime.timeIntervalSince(timelineStart) / 60
                guard endMin > 0, startMin < total else { continue }
                let cs = max(minStart, startMin)
                if let last = ranges.last, cs < last.cs { sorted = false }
                ranges.append((cs, min(total, endMin), index))
            }
            if !sorted { ranges.sort { $0.cs < $1.cs } }

            var rowSpans: [EPGLayout.Span] = []
            rowSpans.reserveCapacity(ranges.count)
            for (idx, r) in ranges.enumerated() {
                let x = CGFloat(r.cs) * ppm
                var w = CGFloat(r.ce - r.cs) * ppm
                if idx + 1 < ranges.count {
                    w = min(w, CGFloat(ranges[idx + 1].cs) * ppm - x)
                }
                rowSpans.append(EPGLayout.Span(x: x, width: max(w, 2)))
            }
            spans.append(rowSpans)
            // A row that is all in range and in order is the guide's own array.
            programs.append(sorted && ranges.count == row.count ? row : ranges.map { row[$0.index] })
        }
        return EPGGridRows(spans: spans, programs: programs)
    }

    /// 4-hour "No guide data available." blocks spanning the timeline, so a
    /// channel with no guide data still has cells to focus and select. Block
    /// boundaries come from the timeline start, so ids stay stable.
    static func placeholderPrograms(channelId: String, title: String, from start: Date, spanMinutes: Int) -> [UnifiedProgram] {
        let blockSeconds: TimeInterval = 4 * 3600
        let end = start.addingTimeInterval(TimeInterval(spanMinutes * 60))
        var programs: [UnifiedProgram] = []
        var blockStart = start
        while blockStart < end {
            let blockEnd = blockStart.addingTimeInterval(blockSeconds)
            programs.append(UnifiedProgram(
                id: "\(channelId):placeholder:\(Int(blockStart.timeIntervalSince1970))",
                channelId: channelId,
                title: title,
                startTime: blockStart,
                endTime: blockEnd
            ))
            blockStart = blockEnd
        }
        return programs
    }
}

// MARK: - Container (collection view + fade under the column)

final class EPGContainerView: UIView {
    private var collectionView: UICollectionView?
    private let categoryBar = GuideCategoryBarView()
    /// The current time, at the right end of the category row (issue #318).
    private let clockLabel = UILabel()
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()
    private var clockTimer: Timer?
    private weak var pendingGridFocusTarget: UIView?
    private weak var pendingCategoryFocusTarget: UIView?
    private var pendingMiniPlayerFocus = false
    private var gridUpSwipeBinding: DirectionalInputBinding?
    /// The channel still playing after Back, in the corner (issue #318).
    private let miniPlayer = LiveMiniPlayerView()
    private var onMiniPlayerSelect: (() -> Void)?
    private var onMiniPlayerFocus: ((UnifiedChannel) -> Void)?
    private var miniChannel: UnifiedChannel?
    private let timeFade = CAGradientLayer()
    private let bottomFade = CAGradientLayer()
    private let rightFade = CAGradientLayer()
    /// The grid starts this far below the top, so the info bar above it can never
    /// obscure a focused cell.
    var contentTopInset: CGFloat = 0 { didSet { setNeedsLayout() } }
    /// Fired when the view enters or leaves the window hierarchy, so the
    /// coordinator can start/stop clock following (with idle-resume) along
    /// with the guide's visibility.
    var onWindowAttachmentChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowAttachmentChange?(window != nil)
    }

    /// Transparent overlay mode hides the page-coloured fades (they'd dim video).
    func setTransparent(_ t: Bool) {
        timeFade.isHidden = t
        bottomFade.isHidden = t
        rightFade.isHidden = t
    }

    func install(collectionView cv: UICollectionView) {
        self.collectionView = cv
        addSubview(cv)
        addSubview(categoryBar)
        clockLabel.font = .monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        clockLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        clockLabel.textAlignment = .right
        clockLabel.isUserInteractionEnabled = false
        addSubview(clockLabel)
        setClock(Date())
        // The guide's own tick is every 30s; the clock wants the minute to turn
        // on time, so it keeps its own.
        clockTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.setClock(Date()) }
        }
        categoryBar.onMoveDown = { [weak self] in self?.moveFocusIntoGrid() }
        gridUpSwipeBinding = DirectionalInputBinding(
            gatedSwipesOn: cv,
            directions: [.up],
            shouldHandle: { [weak cv] direction in
                guard direction == .up, let cv,
                      let focused = UIFocusSystem.focusSystem(for: cv)?.focusedItem as? UICollectionViewCell,
                      let indexPath = cv.indexPath(for: focused)
                else { return false }
                return indexPath.section == 0
            },
            onSwipe: { [weak self] _ in
                self?.moveFocusToCategories()
            })

        miniPlayer.isFocusable = true
        miniPlayer.isHidden = true
        let select = UITapGestureRecognizer(target: self, action: #selector(selectMiniPlayer))
        select.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        miniPlayer.addGestureRecognizer(select)
        addSubview(miniPlayer)

        let bg = UIColor(EPGTheme.background)

        timeFade.colors = [bg.cgColor, bg.withAlphaComponent(0).cgColor]
        timeFade.startPoint = CGPoint(x: 0.5, y: 0)
        timeFade.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(timeFade)

        bottomFade.colors = [bg.withAlphaComponent(0).cgColor, bg.cgColor]
        bottomFade.startPoint = CGPoint(x: 0.5, y: 0)
        bottomFade.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(bottomFade)

        rightFade.colors = [bg.withAlphaComponent(0).cgColor, bg.cgColor]
        rightFade.startPoint = CGPoint(x: 0, y: 0.5)
        rightFade.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(rightFade)
    }

    func configureCategories(
        titles: [String],
        selected: String?,
        onSelect: @escaping (String?) -> Void,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        categoryBar.configure(titles: titles, selected: selected, onSelect: onSelect,
                              actionTitle: actionTitle, onAction: onAction)
    }

    func setClock(_ date: Date) {
        let text = Self.clockFormatter.string(from: date)
        if clockLabel.text != text { clockLabel.text = text }
    }

    /// Shows `session` in the corner, or hides the corner player when nil.
    func setMiniSession(_ session: LiveTVSessionHandoff?, onSelect: (() -> Void)?,
                        onFocus: ((UnifiedChannel) -> Void)? = nil) {
        onMiniPlayerSelect = onSelect
        onMiniPlayerFocus = onFocus
        miniChannel = session?.channel
        if let session {
            miniPlayer.show(session)
            miniPlayer.isHidden = false
        } else if !miniPlayer.isHidden {
            miniPlayer.release()
            miniPlayer.isHidden = true
        }
    }

    @objc private func selectMiniPlayer() {
        onMiniPlayerSelect?()
    }

    /// The header follows focus onto the corner player: its channel, not the
    /// programme focused before it.
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === miniPlayer, let miniChannel {
            onMiniPlayerFocus?(miniChannel)
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            MenuPressInterceptor.resign(self)
        } else {
            MenuPressInterceptor.register(self)
        }
        if newWindow == nil {
            clockTimer?.invalidate()
            clockTimer = nil
        } else if clockTimer == nil {
            setClock(Date())
            clockTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.setClock(Date()) }
            }
        }
    }

    /// Put focus on one programme cell once the focus update in progress (if
    /// any) has finished. UIKit ignores a focus request made from inside a
    /// focus delegate callback, and ignores `setNeedsFocusUpdate` unless the
    /// requesting environment contains focus, so this asks as the container,
    /// which contains the whole grid.
    func focusGridCell(at indexPath: IndexPath, in cv: UICollectionView) {
        DispatchQueue.main.async { [weak self, weak cv] in
            guard let self, let cv, self.pendingGridFocusTarget == nil else { return }
            cv.layoutIfNeeded()
            guard let cell = cv.cellForItem(at: indexPath) else { return }
            self.pendingGridFocusTarget = cell
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            self.pendingGridFocusTarget = nil
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if pendingMiniPlayerFocus { return [miniPlayer] }
        if let pendingGridFocusTarget {
            return [pendingGridFocusTarget]
        }
        if let pendingCategoryFocusTarget {
            return [pendingCategoryFocusTarget]
        }
        return super.preferredFocusEnvironments
    }

    /// Complete the category-to-grid handoff after the directional focus update
    /// that requested it has ended. Calling `updateFocusIfNeeded` inline from a
    /// focus delegate is ignored by UIKit because an update is already active.
    private func moveFocusIntoGrid() {
        guard pendingGridFocusTarget == nil, let cv = collectionView else { return }
        cv.layoutIfNeeded()
        pendingGridFocusTarget = firstVisibleProgramCell(in: cv) ?? cv

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            self.pendingGridFocusTarget = nil
        }
    }

    /// Hands focus from the top programme row back to the last category pill.
    /// Returns false when that pill is not on screen; the caller must then let
    /// the press through, or Up dead-ends.
    @discardableResult
    func moveFocusToCategories() -> Bool {
        guard pendingCategoryFocusTarget == nil,
              let target = categoryBar.preferredFocusTarget()
        else { return false }
        pendingCategoryFocusTarget = target

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            self.pendingCategoryFocusTarget = nil
        }
        return true
    }

    /// Prefer the programme crossing the visible timeline's leading edge in
    /// the first visible channel row. This is the natural "current programme"
    /// landing point even when an almost-finished cell is only a few points wide.
    private func firstVisibleProgramCell(in cv: UICollectionView) -> UIView? {
        let visible = cv.indexPathsForVisibleItems
        guard let firstSection = visible.map(\.section).min() else { return nil }
        let entryX = cv.contentOffset.x + EPGTheme.channelColumnWidth + EPGTheme.cellSpacing

        let target = visible
            .filter { $0.section == firstSection }
            .min { lhs, rhs in
                distance(from: entryX, to: cv.layoutAttributesForItem(at: lhs)?.frame)
                    < distance(from: entryX, to: cv.layoutAttributesForItem(at: rhs)?.frame)
            }
        return target.flatMap { cv.cellForItem(at: $0) }
    }

    private func distance(from x: CGFloat, to frame: CGRect?) -> CGFloat {
        guard let frame else { return .greatestFiniteMagnitude }
        if frame.minX...frame.maxX ~= x { return 0 }
        return min(abs(x - frame.minX), abs(x - frame.maxX))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let clockWidth: CGFloat = 170
        // The guide block hugs the bottom of the display: it occupies the
        // bottom `EPGTheme.guideTopFraction` (a half), with the info bar /
        // backdrop band left above it.
        let blockTop = (bounds.height * EPGTheme.guideTopFraction).rounded()
        categoryBar.frame = CGRect(
            x: 0,
            y: blockTop,
            width: max(bounds.width - clockWidth, 0),
            height: EPGTheme.categoryBarHeight)
        clockLabel.frame = CGRect(
            x: bounds.width - clockWidth,
            y: blockTop,
            width: clockWidth - EPGTheme.pageMargin,
            height: EPGTheme.categoryBarHeight)
        collectionView?.frame = CGRect(x: 0, y: blockTop + EPGTheme.categoryBarHeight,
                                       width: bounds.width,
                                       height: max(bounds.height - blockTop - EPGTheme.categoryBarHeight, 0))
        // `bounds`/`center`, not `frame`: the focused corner player is scaled.
        miniPlayer.bounds = CGRect(origin: .zero, size: EPGTheme.miniPlayerSize)
        miniPlayer.center = CGPoint(x: bounds.width - EPGTheme.pageMargin - EPGTheme.miniPlayerSize.width / 2,
                                    y: EPGTheme.pageMargin + EPGTheme.miniPlayerSize.height / 2)
        let top = EPGTheme.rulerTop + EPGTheme.timelineHeight
        timeFade.frame = CGRect(x: 0, y: top, width: bounds.width, height: 16)
        bottomFade.frame = CGRect(x: 0, y: bounds.height - 70, width: bounds.width, height: 70)
        rightFade.frame = CGRect(x: bounds.width - 48, y: top, width: 48, height: bounds.height - top)
    }
}

extension EPGContainerView: MenuBackHandling, SidebarTabReselecting {
    func reselectSidebarTab() {
        guard let collectionView else { return }
        ScrollToTopTransition.perform(in: collectionView) {
            scrollGridToTop()
            pendingMiniPlayerFocus = !miniPlayer.isHidden
            pendingCategoryFocusTarget = categoryBar.preferredFocusTarget()
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            pendingMiniPlayerFocus = false
            pendingCategoryFocusTarget = nil
        }
    }

    /// Menu returns the grid to its top, as below a library's top row, and
    /// focuses the corner player, or the pills when there is none. From the
    /// corner player or the pills it declines, so the sidebar opens.
    func handleMenuBack() -> Bool {
        // Focus must be in this guide: a player or menu presented over it holds
        // focus in its own views, and Menu keeps its meaning there.
        guard let system = UIFocusSystem.focusSystem(for: self),
              let focused = system.focusedItem as? UIView,
              focused.isDescendant(of: self), !focused.isDescendant(of: miniPlayer)
        else { return false }
        // Requested from this view, which holds focus: a request aimed at the
        // corner player is ignored, since it doesn't (#334). Before the scroll,
        // which can take the focused cell away.
        if !miniPlayer.isHidden {
            pendingMiniPlayerFocus = true
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            pendingMiniPlayerFocus = false
            // The guide-error banner over the corner can make it unfocusable.
            if system.focusedItem === miniPlayer {
                scrollGridToTop()
                return true
            }
        }
        guard let cv = collectionView, focused.isDescendant(of: cv),
              moveFocusToCategories() else { return false }
        // Queued behind the pills' async focus move.
        DispatchQueue.main.async { [weak self] in self?.scrollGridToTop() }
        return true
    }

    /// Top row, timeline back at now.
    private func scrollGridToTop() {
        guard let cv = collectionView else { return }
        (cv.delegate as? EPGGuide.Coordinator)?.resetHorizontalScroll()
        cv.contentOffset.y = -cv.contentInset.top
        cv.layoutIfNeeded()
    }
}

// MARK: - UIKit category bar

/// Native category pills hosted beside the native programme collection view.
/// Keeping both focusable regions in one UIKit environment lets tvOS move Down
/// into the guide and Up back to the filters without a cross-framework bridge.
final class GuideCategoryBarView: UIView {
    private struct Item: Equatable {
        let title: String
        let group: String?
        /// An action pill (Recordings): opens something instead of filtering.
        var isAction = false
    }

    private var items: [Item] = []
    private var selectedGroup: String?
    private var onSelect: ((String?) -> Void)?
    private var onAction: (() -> Void)?
    private var lastFocusedIndexPath: IndexPath?
    var onMoveDown: (() -> Void)?
    private var downSwipeBinding: DirectionalInputBinding?
    /// Fades the pills out at the row's ends: the sign that more scroll into
    /// view, and what keeps them off the clock. A mask, not a painted gradient,
    /// because the guide's artwork shows through this row.
    private let edgeMask = CAGradientLayer()
    /// Short enough that a focused pill the engine scrolls in rests clear of it.
    private static let edgeFadeWidth: CGFloat = 72
    /// Room around the row for the focused pill's growth and shadow.
    private static let maskOverhang: CGFloat = 40

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 14
        layout.minimumInteritemSpacing = 14
        layout.sectionInset = UIEdgeInsets(
            top: 10,
            left: EPGTheme.cellSpacing,
            bottom: 10,
            right: 60)

        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        // The focused pill grows past the bar.
        view.clipsToBounds = false
        view.contentInsetAdjustmentBehavior = .never
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = false
        view.remembersLastFocusedIndexPath = true
        view.dataSource = self
        view.delegate = self
        view.register(
            GuideCategoryPillCell.self,
            forCellWithReuseIdentifier: GuideCategoryPillCell.reuseIdentifier)
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(collectionView)
        edgeMask.startPoint = CGPoint(x: 0, y: 0.5)
        edgeMask.endPoint = CGPoint(x: 1, y: 0.5)
        layer.mask = edgeMask
        downSwipeBinding = DirectionalInputBinding(
            gatedSwipesOn: collectionView,
            directions: [.down],
            shouldHandle: { [weak self] direction in
                guard let self else { return false }
                let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView
                return direction == .down
                    && (focused?.isDescendant(of: self.collectionView) ?? false)
            },
            onSwipe: { [weak self] _ in
                self?.onMoveDown?()
            })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        collectionView.frame = bounds
        // The fade reads the content size, which the first pass has yet to measure.
        collectionView.layoutIfNeeded()
        updateEdgeMask()
    }

    /// How strongly each end fades, from 0 to 1: nothing beyond that end means
    /// no fade, and it reaches full strength once a fade's width is out of view.
    nonisolated static func edgeFades(offsetX: CGFloat, contentWidth: CGFloat, width: CGFloat,
                                      fadeWidth: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        let hiddenTrailing = contentWidth - width - offsetX
        return (leading: min(max(offsetX / fadeWidth, 0), 1),
                trailing: min(max(hiddenTrailing / fadeWidth, 0), 1))
    }

    private func updateEdgeMask() {
        let fades = Self.edgeFades(offsetX: collectionView.contentOffset.x,
                                   contentWidth: collectionView.contentSize.width,
                                   width: bounds.width, fadeWidth: Self.edgeFadeWidth)
        let overhang = Self.maskOverhang
        // Open above, below and to the left, but it ends at the row's right
        // edge, where the clock starts.
        let maskWidth = bounds.width + overhang
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = CGRect(x: -overhang, y: -overhang,
                                width: maskWidth, height: bounds.height + 2 * overhang)
        edgeMask.colors = [UIColor.white.withAlphaComponent(1 - fades.leading).cgColor,
                           UIColor.white.cgColor, UIColor.white.cgColor,
                           UIColor.white.withAlphaComponent(1 - fades.trailing).cgColor]
        if maskWidth > 0 {
            edgeMask.locations = [overhang / maskWidth, (overhang + Self.edgeFadeWidth) / maskWidth,
                                  (maskWidth - Self.edgeFadeWidth) / maskWidth, 1].map { NSNumber(value: Double($0)) }
        }
        CATransaction.commit()
    }

    func configure(
        titles: [String],
        selected: String?,
        onSelect: @escaping (String?) -> Void,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        var nextItems = [Item(title: String(localized: "All Channels"), group: nil)]
            + titles.map { Item(title: $0, group: $0) }
        if let actionTitle {
            nextItems.append(Item(title: actionTitle, group: nil, isAction: true))
        }
        let itemsChanged = items != nextItems
        let selectionChanged = selectedGroup != selected

        items = nextItems
        selectedGroup = selected
        self.onSelect = onSelect
        self.onAction = onAction

        if itemsChanged {
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            updateEdgeMask()
        } else if selectionChanged {
            refreshVisiblePills()
        }
    }

    private func refreshVisiblePills() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = items[safe: indexPath.item],
                  let cell = collectionView.cellForItem(at: indexPath) as? GuideCategoryPillCell
            else { continue }
            cell.configure(title: item.title, selected: !item.isAction && item.group == selectedGroup)
        }
    }

    /// Up from the grid lands on the current category, never on Recordings.
    func preferredFocusTarget() -> UIView? {
        collectionView.layoutIfNeeded()
        let selectedIndex = items.firstIndex { !$0.isAction && $0.group == selectedGroup }
            .map { IndexPath(item: $0, section: 0) }
        let targetIndex = selectedIndex ?? lastFocusedIndexPath ?? IndexPath(item: 0, section: 0)
        return collectionView.cellForItem(at: targetIndex)
    }

    /// Like the season pills, focusing a category switches to it, so the
    /// focused pill and the selected one are the same pill. The Recordings
    /// action opens on Select only.
    nonisolated static func selectsOnFocus(isAction: Bool, group: String?, selected: String?) -> Bool {
        !isAction && group != selected
    }
}

extension GuideCategoryBarView: UICollectionViewDataSource,
                                UICollectionViewDelegate,
                                UICollectionViewDelegateFlowLayout {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateEdgeMask()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: GuideCategoryPillCell.reuseIdentifier,
            for: indexPath) as! GuideCategoryPillCell
        if let item = items[safe: indexPath.item] {
            cell.configure(title: item.title, selected: !item.isAction && item.group == selectedGroup)
        }
        cell.onDeclinedDownPress = { [weak self] in
            self?.onMoveDown?()
        }
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        guard let title = items[safe: indexPath.item]?.title else { return .zero }
        let font = UIFont.systemFont(ofSize: GuideCategoryPillCell.fontSize, weight: .semibold)
        // A few points of slack: a label sized to the exact measured width
        // can still need a fraction more and truncate.
        let width = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 4
            + GuideCategoryPillCell.horizontalPadding * 2
        return CGSize(width: width, height: 44)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = items[safe: indexPath.item] else { return }
        if item.isAction {
            onAction?()
            return
        }
        // Focus already switched the category; Select goes to its channels.
        onMoveDown?()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
        with coordinator: UIFocusAnimationCoordinator
    ) {
        guard let next = context.nextFocusedIndexPath else { return }
        lastFocusedIndexPath = next
        if let item = items[safe: next.item],
           Self.selectsOnFocus(isAction: item.isAction, group: item.group, selected: selectedGroup) {
            onSelect?(item.group)
        }
    }
}

/// A capsule like `SeasonPillView` (the show detail's season pills), at the
/// guide's smaller type. Focus switches the category, so a focused pill is
/// also the selected one; what shows that the bar HAS focus is the focused
/// look: solid white, raised and shadowed. With focus in the grid the
/// selected category is a frosted capsule.
final class GuideCategoryPillCell: UICollectionViewCell {
    static let reuseIdentifier = "GuideCategoryPillCell"
    static let fontSize: CGFloat = 24
    static let horizontalPadding: CGFloat = 22

    private let titleLabel = UILabel()
    /// The capsule. Focus scales THIS, never `contentView`: the cell lays
    /// `contentView` out by setting its frame, and a frame set on a scaled
    /// view shrinks its bounds, which squeezed the label and cut the title.
    /// Auto Layout positions `pill` by bounds and center, so its scale holds.
    private let pill = UIView()
    private var selectedCategory = false
    var onDeclinedDownPress: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        pill.layer.cornerCurve = .continuous
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOffset = CGSize(width: 0, height: 8)
        pill.layer.shadowRadius = 14
        pill.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pill)
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byClipping
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            pill.topAnchor.constraint(equalTo: contentView.topAnchor),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: Self.horizontalPadding),
            titleLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -Self.horizontalPadding),
            titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The cell's height, not the pill's: Auto Layout has not sized the
        // pill yet at this point, and it always fills the cell.
        pill.layer.cornerRadius = bounds.height / 2
    }

    override var isHighlighted: Bool {
        didSet { pill.alpha = isHighlighted ? 0.75 : 1 }
    }

    /// Discrete arrows reach the focused responder only when the focus engine
    /// declines to move. That is precisely the dead-end handoff we need here;
    /// touch-remotes use the gated swipe twin installed on the category bar.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .downArrow }) {
            onDeclinedDownPress?()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    func configure(title: String, selected: Bool) {
        titleLabel.text = title
        selectedCategory = selected
        applyAppearance(focused: isFocused)
    }

    override func didUpdateFocus(
        in context: UIFocusUpdateContext,
        with coordinator: UIFocusAnimationCoordinator
    ) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.animateFocusChange(gained: focused) { self.applyAppearance(focused: focused) }
    }

    private func applyAppearance(focused: Bool) {
        // One weight for every state: the width is measured at semibold.
        titleLabel.font = .systemFont(ofSize: Self.fontSize, weight: .semibold)
        if focused {
            pill.backgroundColor = .white
            titleLabel.textColor = .black
        } else if selectedCategory {
            pill.backgroundColor = UIColor.white.withAlphaComponent(0.22)
            titleLabel.textColor = .white
        } else {
            pill.backgroundColor = .clear
            titleLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        }
        pill.layer.shadowOpacity = focused ? 0.35 : 0
        pill.transform = focused ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
    }
}

// MARK: - Custom layout

/// Cell attributes that also carry how far to push the title in so it stays
/// visible when the cell is partly tucked under the column / off the left edge.
final class EPGCellAttributes: UICollectionViewLayoutAttributes {
    var titleInset: CGFloat = 0
    var leftClip: CGFloat = 0
    var topClip: CGFloat = 0
    var pastWidth: CGFloat = 0
    /// True for attributes whose section (channel row) currently holds focus;
    /// the whole focused row shows artwork at full height this way.
    var rowHighlighted: Bool = false

    override func copy(with zone: NSZone? = nil) -> Any {
        let c = super.copy(with: zone) as! EPGCellAttributes
        c.titleInset = titleInset
        c.leftClip = leftClip
        c.topClip = topClip
        c.pastWidth = pastWidth
        c.rowHighlighted = rowHighlighted
        return c
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? EPGCellAttributes else { return false }
        return super.isEqual(object) && o.titleInset == titleInset
            && o.leftClip == leftClip && o.topClip == topClip
            && o.pastWidth == pastWidth && o.rowHighlighted == rowHighlighted
    }
}

final class EPGLayout: UICollectionViewLayout {
    nonisolated struct Span: Sendable { let x: CGFloat; let width: CGFloat }

    override class var layoutAttributesClass: AnyClass { EPGCellAttributes.self }

    static let kindChannel = "channel"
    static let kindTime = "time"
    static let kindCorner = "corner"

    private var rows: [[Span]] = []
    private var channelCount = 0
    private var totalMinutes = 0
    private var timelineStart = Date()
    var now = Date()
    /// Section (channel row) whose focus is current. Changing it recomputes
    /// the accordion row bases and invalidates the layout: the hovered row's
    /// slot becomes `EPGTheme.focusedRowHeight` tall and the rows below shift
    /// down to make room. Item attributes for that row are also stamped
    /// `rowHighlighted` so every cell in it highlights.
    var highlightedSection: Int = -1 {
        didSet {
            guard oldValue != highlightedSection else { return }
            recomputeRowBases()
            invalidateLayout()
        }
    }
    /// Cumulative content-Y of each section's slot top, in the same coordinate
    /// space the coordinator uses (`contentOffset.y + rulerBottomInset`).
    private var rowBases: [CGFloat] = []

    private let colW = EPGTheme.channelColumnWidth
    private let rowH = EPGTheme.rowHeight
    private let headerH = EPGTheme.timelineHeight
    var topOffset: CGFloat = EPGTheme.infoBarHeight
    private var rulerTop: CGFloat { topOffset + EPGTheme.rulerGap }
    var gridTopInset: CGFloat { rulerTop + EPGTheme.timelineHeight + EPGTheme.gridTopGap }
    var rulerBottomInset: CGFloat { rulerTop + headerH }
    private let ppm = EPGTheme.pointsPerMinute
    private let gap = EPGTheme.cellSpacing

    override init() {
        super.init()
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(rows: [[Span]], channelCount: Int, totalMinutes: Int,
                   timelineStart: Date, now: Date) {
        self.rows = rows
        self.channelCount = channelCount
        self.totalMinutes = totalMinutes
        self.timelineStart = timelineStart
        self.now = now
        // A reload can shrink the section count out from under the highlight.
        if highlightedSection >= channelCount { highlightedSection = -1 }
        recomputeRowBases()
        invalidateLayout()
    }

    /// Visual height of a section's slot: the hovered row grows, the rest stay
    /// tight. This is what makes the grid an accordion — neighbouring rows are
    /// pushed apart by the layout, they never overlap.
    func rowSlotHeight(_ section: Int) -> CGFloat {
        section == highlightedSection ? EPGTheme.focusedRowHeight : rowH - gap * 2
    }

    /// Content-Y of a section's slot top (accordion-aware). Callers add `gap`
    /// for the item frame itself.
    func rowTop(_ section: Int) -> CGFloat {
        guard !rowBases.isEmpty else { return 0 }
        return rowBases[min(max(section, 0), rowBases.count - 1)]
    }

    /// Snaps a base-space Y (the coordinator's `contentOffset.y + inset`) to
    /// the nearest row top. With no hovered row the bases are uniform multiples
    /// of `rowHeight`, matching a uniform-pitch snap exactly.
    func snappedRowY(_ y: CGFloat) -> CGFloat {
        guard !rowBases.isEmpty else { return y }
        let idx = sectionIndex(forContentY: y)
        let top = rowBases[idx]
        let next = idx + 1 < rowBases.count ? rowBases[idx + 1] : top + rowSlotHeight(idx) + gap * 2
        return abs(y - top) <= abs(y - next) ? top : next
    }

    /// Index of the section whose slot contains content-Y `y` (binary search
    /// over the ascending row bases).
    private func sectionIndex(forContentY y: CGFloat) -> Int {
        guard !rowBases.isEmpty else { return 0 }
        var lo = 0, hi = rowBases.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rowBases[mid] <= y { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Recomputes the cumulative slot-top offsets of every section.
    private func recomputeRowBases() {
        rowBases.removeAll(keepingCapacity: true)
        rowBases.reserveCapacity(max(channelCount, 0))
        var y: CGFloat = 0
        for s in 0..<channelCount {
            rowBases.append(y)
            y += rowSlotHeight(s) + gap * 2
        }
    }

    private var contentWidth: CGFloat { CGFloat(totalMinutes) * ppm }
    private var contentHeight: CGFloat {
        guard channelCount > 0 else { return 0 }
        return (rowBases.last ?? 0) + rowSlotHeight(channelCount - 1) + gap * 2
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: contentWidth, height: contentHeight)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let span = rows[safe: indexPath.section]?[safe: indexPath.item] else { return nil }
        let frameX = span.x + gap
        let frameY = rowTop(indexPath.section) + gap
        let width = max(span.width - gap * 2, 1)
        let height = rowSlotHeight(indexPath.section)
        let a = EPGCellAttributes(forCellWith: indexPath)
        a.frame = CGRect(x: frameX, y: frameY, width: width, height: height)
        a.zIndex = 0
        a.rowHighlighted = indexPath.section == highlightedSection
        let nowX = CGFloat(now.timeIntervalSince(timelineStart) / 60) * ppm
        a.pastWidth = min(max(nowX - frameX, 0), width)
        if let off = collectionView?.contentOffset {
            let visibleLeft = off.x + colW + gap
            let raw = visibleLeft - frameX
            a.titleInset = min(max(0, raw), max(0, width - 120))
            a.leftClip = min(max(0, raw), width)
            let visibleTop = off.y + rulerTop + headerH + gap
            a.topClip = min(max(0, visibleTop - frameY), height)
        }
        return a
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let cv = collectionView else { return nil }
        let off = cv.contentOffset
        let a = EPGCellAttributes(forSupplementaryViewOfKind: elementKind, with: indexPath)
        switch elementKind {
        case Self.kindChannel:
            // Use the exact same vertical frame as the programme cells. Keeping
            // the row inset in layout attributes (rather than applying it later
            // inside the supplementary view) avoids a subtle top-row rounding /
            // clipping mismatch at the pinned ruler edge.
            let frameY = rowTop(indexPath.section) + gap
            a.frame = CGRect(x: off.x, y: frameY, width: colW, height: rowSlotHeight(indexPath.section))
            a.zIndex = 10
            a.rowHighlighted = indexPath.section == highlightedSection
            let visibleTop = off.y + rulerTop + headerH + gap
            a.topClip = min(max(0, visibleTop - frameY), a.frame.height)
        case Self.kindTime:
            a.frame = CGRect(x: 0, y: off.y + rulerTop, width: contentWidth, height: headerH)
            a.zIndex = 12
            a.leftClip = max(0, colW + off.x)
        case Self.kindCorner:
            a.frame = CGRect(x: off.x, y: off.y + rulerTop, width: colW, height: headerH)
            a.zIndex = 20
        default:
            return nil
        }
        return a
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard channelCount > 0 else { return nil }
        var result: [UICollectionViewLayoutAttributes] = []

        let first = max(0, sectionIndex(forContentY: rect.minY))
        let last = min(channelCount - 1, sectionIndex(forContentY: rect.maxY))
        if last >= first {
            for s in first...last {
                for (i, span) in (rows[safe: s] ?? []).enumerated() where span.x <= rect.maxX && (span.x + span.width) >= rect.minX {
                    if let a = layoutAttributesForItem(at: IndexPath(item: i, section: s)) { result.append(a) }
                }
                if let c = layoutAttributesForSupplementaryView(ofKind: Self.kindChannel, at: IndexPath(item: 0, section: s)) {
                    result.append(c)
                }
            }
        }
        if let t = layoutAttributesForSupplementaryView(ofKind: Self.kindTime, at: IndexPath(item: 0, section: 0)) { result.append(t) }
        if let cor = layoutAttributesForSupplementaryView(ofKind: Self.kindCorner, at: IndexPath(item: 0, section: 0)) { result.append(cor) }
        return result
    }
}

// MARK: - Cells

final class ProgramCellView: UICollectionViewCell, KeepsUpAtTop {
    static let reuseID = "ProgramCellView"
    private let titleLabel = UILabel()
    /// The guide's second line: episode title, else episode number (#434).
    private let subtitleLabel = UILabel()
    /// "NEW" or "LIVE" badge beside the second line (#429).
    private let tagLabel = PaddingLabel()
    private lazy var detailRow = UIStackView(arrangedSubviews: [subtitleLabel, tagLabel])
    /// Small in-cell artwork ahead of the title (Plex-style), loaded async.
    private let thumbView = UIImageView()
    private let textRow = UIStackView()
    private var thumbLoadTask: Task<Void, Never>?
    private var currentThumbURL: URL?
    /// Whether this cell's programme has in-cell artwork at all. Only the
    /// focused row shows it; every other row is text-only, which is what makes
    /// the hovered row easy to pick out.
    private var hasThumbArt = false
    /// Whether this cell's row currently holds focus.
    private var rowFocused = false
    /// Current in-cell artwork aspect (width/height), mirrored from the width
    /// constraint so the title leading can follow it.
    private var thumbAspectMultiplier: CGFloat = 4.0 / 3.0
    /// Leading inset the layout asks for so content clears the pinned channel
    /// column (programme cells that began before the timeline start extend
    /// under it). Applied in both `apply` and `configureThumb`, whichever
    /// runs last, so the title and artwork stay in step.
    private var titleInsetFromLayout: CGFloat = 0
    private var thumbLeading: NSLayoutConstraint!
    /// Width of the in-cell artwork box; its multiplier follows the loaded
    /// image so portrait posters hug the box (touching the cell's left edge)
    /// instead of being pillarboxed inside a fixed 4:3 frame.
    private var thumbWidthConstraint: NSLayoutConstraint!
    private let stack = UIStackView()
    private let card = UIView()
    private var stackLeading: NSLayoutConstraint!
    private let baseLeading: CGFloat = 14
    /// Leading inset for the title stack; pushed past the in-cell artwork.
    private var textLeadingBase: CGFloat = 14

    /// Hide text below this width so short programmes stay blank (no overlap).
    private let minTextWidth: CGFloat = 96

    /// Height of the in-cell artwork: the focused row's full height — the
    /// artwork touches the cell's top and bottom edges. Artwork only ever
    /// shows on a focused row, so it tracks `focusedRowHeight`, not the
    /// tighter unfocused slot.
    private static var thumbHeight: CGFloat {
        EPGTheme.focusedRowHeight
    }

    /// The title leading follows the row state: a focused row clears its
    /// artwork box (thumb width + 12pt gap), an unfocused row lays its text
    /// out full width.
    private func updateTextLeading() {
        textLeadingBase = (rowFocused && hasThumbArt)
            ? Self.thumbHeight * thumbAspectMultiplier + 12
            : baseLeading
        stackLeading.constant = textLeadingBase + titleInsetFromLayout
    }

    /// Size the artwork box to an image's aspect (clamped at 4:3 landscape).
    /// Portrait posters therefore exactly fill the box and touch the cell's
    /// left edge; the title stack's leading follows the new width.
    private func applyThumbAspect(_ aspect: CGFloat?) {
        let multiplier: CGFloat
        if let aspect, aspect > 0, aspect.isFinite {
            multiplier = min(aspect, 4.0 / 3.0)
        } else {
            multiplier = 4.0 / 3.0
        }
        thumbAspectMultiplier = multiplier
        // NSLayoutConstraint.multiplier is read-only once created, so swap the
        // constraint object when the ratio changes.
        if abs(thumbWidthConstraint.multiplier - multiplier) > 0.0005 {
            thumbWidthConstraint.isActive = false
            thumbWidthConstraint = thumbView.widthAnchor.constraint(equalTo: thumbView.heightAnchor, multiplier: multiplier)
            thumbWidthConstraint.isActive = true
        }
        updateTextLeading()
    }

    /// When true (overlay), cells are see-through over the video.
    var transparent = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = .clear
        card.layer.cornerRadius = EPGTheme.columnCorner
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        elapsedLayer.backgroundColor = UIColor(white: 1, alpha: 0.07).cgColor
        elapsedLayer.isHidden = true
        card.layer.insertSublayer(elapsedLayer, at: 0)

        titleLabel.font = .systemFont(ofSize: 23, weight: .semibold)
        titleLabel.textColor = UIColor(EPGTheme.textPrimary)
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 19, weight: .regular)
        subtitleLabel.textColor = UIColor(EPGTheme.textSecondary)
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail

        tagLabel.font = .systemFont(ofSize: 15, weight: .bold)
        tagLabel.insets = UIEdgeInsets(top: 3, left: 7, bottom: 3, right: 7)
        tagLabel.layer.cornerRadius = 5
        tagLabel.layer.cornerCurve = .continuous
        tagLabel.clipsToBounds = true
        tagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailRow.spacing = 8
        detailRow.alignment = .center

        // The thumbnail keeps its size while the title truncates around it.
        thumbView.contentMode = .scaleAspectFit
        thumbView.clipsToBounds = true
        thumbView.layer.cornerRadius = 10
        thumbView.layer.cornerCurve = .continuous
        thumbView.isHidden = true

        textRow.spacing = 12
        textRow.alignment = .center
        textRow.addArrangedSubview(titleLabel)
        // The thumbnail bleeds flush to the cell's left, top and bottom
        // edges, filling the row height; its width follows a landscape
        // 4:3 ratio of its height (4 wide, 3 tall) — the native art ratio,
        // so images fit entirely without cropping (fit, not fill).
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(thumbView)
        thumbLeading = thumbView.leadingAnchor.constraint(equalTo: card.leadingAnchor)
        thumbWidthConstraint = thumbView.widthAnchor.constraint(equalTo: thumbView.heightAnchor, multiplier: 4.0 / 3.0)
        NSLayoutConstraint.activate([
            thumbLeading,
            thumbView.topAnchor.constraint(equalTo: card.topAnchor),
            thumbView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            thumbWidthConstraint,
        ])

        stack.axis = .vertical
        stack.spacing = 2
        stack.alignment = .leading
        stack.addArrangedSubview(textRow)
        stack.addArrangedSubview(detailRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        stackLeading = stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: baseLeading)
        // The card fills its cell exactly; the cell's own height comes from the
        // accordion layout attributes (the hovered row's slot is taller and the
        // neighbouring rows are pushed apart), so no in-cell inset tricks.
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stackLeading,
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private let elapsedLayer = CALayer()
    private var pastWidth: CGFloat = 0

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        let attrs = layoutAttributes as? EPGCellAttributes
        titleInsetFromLayout = attrs?.titleInset ?? 0
        stackLeading.constant = textLeadingBase + titleInsetFromLayout
        thumbLeading.constant = titleInsetFromLayout
        leftClip = attrs?.leftClip ?? 0
        topClip = attrs?.topClip ?? 0
        pastWidth = attrs?.pastWidth ?? 0
        applyRowHighlight(attrs?.rowHighlighted ?? false)
        applyClip()
        applyElapsed()
    }

    private func applyElapsed() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = min(pastWidth, bounds.width)
        elapsedLayer.frame = CGRect(x: 0, y: 0, width: max(w, 0), height: bounds.height)
        elapsedLayer.isHidden = w <= 0.5
        CATransaction.commit()
    }

    private var leftClip: CGFloat = 0
    private var topClip: CGFloat = 0
    private let clipMask = CAShapeLayer()
    private func applyClip() {
        guard transparent, bounds.width > 0, bounds.height > 0,
              (leftClip > 0 || topClip > 0) else {
            contentView.layer.mask = nil
            return
        }
        let rect = CGRect(x: leftClip, y: topClip,
                          width: max(bounds.width - leftClip, 0),
                          height: max(bounds.height - topClip, 0))
        // All four corners: the unclipped ones coincide with the card's own,
        // and this initializer (unlike `byRoundingCorners:`) draws the same
        // continuous curve as `cornerCurve = .continuous`.
        clipMask.path = UIBezierPath(roundedRect: rect, cornerRadius: EPGTheme.columnCorner).cgPath
        contentView.layer.mask = clipMask
    }

    func configure(_ program: UnifiedProgram, isRecording: Bool = false) {
        titleLabel.text = program.displayTitle
        // The second line (episode title, else episode number) stays hidden
        // for movies: their EPG episode ids are machine codes like
        // "MV00362455.0000", not useful text.
        let detail = program.isMovie ? nil : program.guideDetail
        let tag = program.isMovie ? nil : program.guideTag
        subtitleLabel.text = detail
        subtitleLabel.isHidden = detail == nil
        tagLabel.text = tag
        tagLabel.isHidden = tag == nil
        detailRow.isHidden = subtitleLabel.isHidden && tagLabel.isHidden
        configureThumb(for: program)
        setRecording(isRecording)
        applyFocus(false)
    }

    /// Plex-style in-cell artwork: the widest art the EPG offers for the
    /// programme, aspect-filled into the thumbnail. Reused cells get
    /// reconfigured rapidly; the load is tracked by URL and cancelled on
    /// change so a slow response can never land on the wrong cell.
    private func configureThumb(for program: UnifiedProgram) {
        let nextURL = program.landscapeURL ?? program.posterURL ?? program.iconURL
        currentThumbURL = nextURL
        hasThumbArt = nextURL != nil
        thumbView.image = nil
        thumbView.isHidden = true
        thumbLoadTask?.cancel()
        thumbLoadTask = nil
        // Only the focused row shows the artwork, and its title stack clears
        // it: the thumb width + 12pt gap (see updateTextLeading).
        // configure() may run after apply(), so update the constraints here as
        // well, keeping the layout's channel-column inset so cells under the
        // column still show art. The box ratio resets to 4:3 until the image
        // loads and reports its own aspect (see applyThumbAspect).
        if abs(thumbWidthConstraint.multiplier - 4.0 / 3.0) > 0.0005 {
            thumbWidthConstraint.isActive = false
            thumbWidthConstraint = thumbView.widthAnchor.constraint(equalTo: thumbView.heightAnchor, multiplier: 4.0 / 3.0)
            thumbWidthConstraint.isActive = true
        }
        thumbAspectMultiplier = 4.0 / 3.0
        updateTextLeading()
        thumbLeading.constant = titleInsetFromLayout
        guard let url = nextURL else { return }
        thumbLoadTask = Task { [weak self] in
            let image = await ImageCacheManager.shared.image(for: url, quality: .thumb)
            guard let self,
                  !Task.isCancelled,
                  self.currentThumbURL == url
            else { return }
            self.thumbView.image = image
            // Artwork shows only on the focused row; an unfocused row is text-only.
            self.thumbView.isHidden = image == nil || !self.rowFocused
            if let image, image.size.height > 0 {
                self.applyThumbAspect(image.size.width / image.size.height)
            }
            self.thumbLoadTask = nil
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbLoadTask?.cancel()
        thumbLoadTask = nil
        currentThumbURL = nil
        thumbView.image = nil
        thumbView.isHidden = true
        if abs(thumbWidthConstraint.multiplier - 4.0 / 3.0) > 0.0005 {
            thumbWidthConstraint.isActive = false
            thumbWidthConstraint = thumbView.widthAnchor.constraint(equalTo: thumbView.heightAnchor, multiplier: 4.0 / 3.0)
            thumbWidthConstraint.isActive = true
        }
        textLeadingBase = baseLeading
        titleInsetFromLayout = 0
        thumbLeading.constant = 0
        rowFocused = false
        hasThumbArt = false
    }

    /// A red dot in the top-right corner while the programme is set to record.
    private let recordingDot = UIView()

    func setRecording(_ recording: Bool) {
        if recordingDot.superview == nil {
            recordingDot.backgroundColor = .systemRed
            recordingDot.layer.cornerRadius = 6
            recordingDot.isUserInteractionEnabled = false
            recordingDot.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(recordingDot)
            NSLayoutConstraint.activate([
                recordingDot.widthAnchor.constraint(equalToConstant: 12),
                recordingDot.heightAnchor.constraint(equalToConstant: 12),
                recordingDot.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                recordingDot.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            ])
        }
        recordingDot.isHidden = !recording
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        stack.isHidden = bounds.width < minTextWidth
        applyClip()
        applyElapsed()
    }

    override var canBecomeFocused: Bool { true }

    /// An Up arrow reaches the focused cell only after the focus engine has
    /// declined it. At section zero, hand it back to the category collection;
    /// all other presses continue through the normal responder chain.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .upArrow }),
           let cv = enclosingCollectionView,
           cv.indexPath(for: self)?.section == 0,
           let container = enclosingEPGContainer,
           container.moveFocusToCategories() {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    private var enclosingCollectionView: UICollectionView? {
        var view = superview
        while let current = view {
            if let collection = current as? UICollectionView { return collection }
            view = current.superview
        }
        return nil
    }

    private var enclosingEPGContainer: EPGContainerView? {
        var view = superview
        while let current = view {
            if let container = current as? EPGContainerView { return container }
            view = current.superview
        }
        return nil
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = (context.nextFocusedView == self)
        // Losing focus is instant: a coordinated unfocus leaves the old
        // programme's white card fading behind the move (ghosting).
        coordinator.animateFocusChange(gained: focused) { self.applyFocus(focused) }
    }

    private func applyFocus(_ focused: Bool) {
        // Focus colours only — row state (height, artwork) lives in
        // applyRowHighlight so it can cover the whole hovered row.
        // Unfocused: the app's glass row tint (faint white fill, hairline
        // edge), not a live UIGlassEffect per cell, which would re-sample the
        // backdrop under ~50 scrolling cells every frame.
        card.backgroundColor = focused ? UIColor(white: 0.96, alpha: 1) : UIColor(white: 1, alpha: 0.08)
        card.layer.borderWidth = focused ? 0 : 1
        card.layer.borderColor = UIColor(white: 1, alpha: 0.1).cgColor
        titleLabel.textColor = focused ? UIColor(white: 0.08, alpha: 1) : .white
        subtitleLabel.textColor = focused ? UIColor(white: 0.08, alpha: 0.6) : UIColor(white: 1, alpha: 0.7)
        tagLabel.textColor = focused ? UIColor(white: 0.08, alpha: 0.8) : .white
        tagLabel.backgroundColor = focused ? UIColor(white: 0, alpha: 0.1) : UIColor(white: 1, alpha: 0.2)
    }

    /// Row state, applied to every cell of the hovered row by the layout's
    /// `rowHighlighted` attribute stamp: the hovered row's slot is taller (the
    /// accordion layout pushes the neighbouring rows apart) and shows artwork;
    /// all other rows stay text-only and tighter. The height itself comes from
    /// the layout attributes, never from in-cell inset tricks, so every cell of
    /// the hovered row grows identically.
    func applyRowHighlight(_ on: Bool) {
        guard on != rowFocused else { return }
        rowFocused = on
        // Artwork belongs to the hovered row alone: every other row is text
        // only, so the hovered row reads as the odd one out at a glance.
        thumbView.isHidden = !(on && thumbView.image != nil)
        updateTextLeading()
    }
}

final class ChannelColumnView: UICollectionReusableView {
    static let reuseID = "ChannelColumnView"
    private let occluder = UIView()   // opaque; rounded only on the right
    private let box = UIView()        // coloured logo box; rounded all corners
    private let logo = UIImageView()
    /// Channel number under the logo (issue #318).
    private let numberLabel = UILabel()
    /// The channel's name, in place of a logo it does not have. Without this a
    /// playlist with no `tvg-logo` gave the column nothing to identify a row by.
    private let nameLabel = UILabel()
    private var logoLoadTask: Task<Void, Never>?
    private var currentLogoURL: URL?
    private var logoHeight: NSLayoutConstraint!
    private var logoTopCons: NSLayoutConstraint!
    private var numberBottomCons: NSLayoutConstraint!
    private var nameOnLogoCons: NSLayoutConstraint!
    /// Row state, stamped by the layout's `rowHighlighted` attribute in
    /// `apply(_:)`: the logo always shows in the grid, but only the hovered
    /// row's tile carries the channel number under it — the tighter rows
    /// never squeeze both into the same space.
    private var rowFocused = false
    /// Whether this channel has a channel number at all; decides the fixed
    /// logo height (room for the number or not), independent of focus.
    private var hasNumber = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        occluder.backgroundColor = UIColor(EPGTheme.background)
        occluder.layer.cornerRadius = EPGTheme.columnCorner
        occluder.layer.cornerCurve = .continuous
        occluder.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        occluder.layer.masksToBounds = true
        occluder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(occluder)

        box.backgroundColor = UIColor(EPGTheme.columnFill)
        box.layer.cornerRadius = EPGTheme.columnCorner
        box.layer.cornerCurve = .continuous
        box.layer.masksToBounds = true
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)

        logo.contentMode = .scaleAspectFit
        logo.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(logo)

        numberLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        numberLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        numberLabel.textAlignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(numberLabel)

        nameLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 2
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.8
        nameLabel.isHidden = true
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(nameLabel)

        logoHeight = logo.heightAnchor.constraint(equalToConstant: 62)
        logoTopCons = logo.topAnchor.constraint(equalTo: box.topAnchor, constant: 8)
        numberBottomCons = numberLabel.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6)
        nameOnLogoCons = nameLabel.centerYAnchor.constraint(equalTo: logo.centerYAnchor)
        let gap = EPGTheme.cellSpacing
        NSLayoutConstraint.activate([
            numberLabel.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            numberLabel.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            nameLabel.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            nameOnLogoCons,
            occluder.topAnchor.constraint(equalTo: topAnchor),
            occluder.bottomAnchor.constraint(equalTo: bottomAnchor),
            occluder.leadingAnchor.constraint(equalTo: leadingAnchor),
            occluder.trailingAnchor.constraint(equalTo: trailingAnchor),

            // The box fills the view exactly; the view's own height comes from
            // the accordion layout attributes (the hovered row's slot is
            // taller), so the logo tiles stay aligned with their rows.
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: gap),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -gap),

            logo.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            logoTopCons,
            logo.widthAnchor.constraint(equalToConstant: 86),
            logoHeight,
        ])
        updateRowVisuals()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Row state, applied by the layout's `rowHighlighted` stamp: the logo
    /// always shows in the grid; only the hovered row's tile carries the
    /// channel number under it, so the tighter rows never squeeze both into
    /// the same space.
    func applyRowHighlight(_ on: Bool) {
        guard on != rowFocused else { return }
        rowFocused = on
        updateRowVisuals()
    }

    private func updateRowVisuals() {
        // The logo shows on every row at a fixed size per channel (room for
        // the number below it, or not); only the focused row — which the
        // accordion layout makes taller — shows the number as well.
        logoHeight.constant = hasNumber ? 52 : 70
        numberLabel.isHidden = !rowFocused || !hasNumber
        numberBottomCons.isActive = rowFocused && hasNumber
        // The name stands in for a logo the source never provided (or that
        // failed to load); it is independent of row focus.
        nameLabel.isHidden = currentLogoURL != nil && (logo.image != nil || logoLoadTask != nil)
    }

    func configure(_ channel: UnifiedChannel, transparent: Bool = false) {
        occluder.backgroundColor = transparent ? .clear : UIColor(EPGTheme.background)
        box.backgroundColor = transparent ? UIColor(white: 0, alpha: 0.28) : UIColor(EPGTheme.columnFill)

        // Number under the logo when the source has one; the logo takes the
        // whole box when it does not. Only the focused row shows the number
        // (see updateRowVisuals).
        let number = channel.channelNumber.map(String.init)
        hasNumber = number != nil
        numberLabel.text = number
        numberLabel.isHidden = true
        nameLabel.text = channel.name

        // Reused cells get reconfigured rapidly during fast guide scrolling.
        // Track the URL each in-flight load belongs to and cancel on change,
        // so a slow response can never land its logo on the wrong channel.
        let nextLogoURL = channel.logoURL
        if let nextLogoURL,
           currentLogoURL == nextLogoURL,
           logo.image != nil || logoLoadTask != nil {
            updateRowVisuals()
            return
        }

        logoLoadTask?.cancel()
        logoLoadTask = nil
        logo.image = nil
        currentLogoURL = nextLogoURL
        // Set the row state only after the logo load state is current, so
        // the name fallback never flashes while a logo is loading.
        updateRowVisuals()
        guard let url = currentLogoURL else { return }

        logoLoadTask = Task { [weak self] in
            let image = await ImageCacheManager.shared.image(for: url, quality: .logo)?.legibleChannelLogo
            guard let self,
                  !Task.isCancelled,
                  self.currentLogoURL == url
            else { return }
            self.logo.image = image
            // A logo that failed to load identifies nothing; show the name.
            self.updateRowVisuals()
            self.logoLoadTask = nil
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        logoLoadTask?.cancel()
        logoLoadTask = nil
        currentLogoURL = nil
        logo.image = nil
    }

    private var topClip: CGFloat = 0
    private let clipMask = CAShapeLayer()
    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        let attrs = layoutAttributes as? EPGCellAttributes
        topClip = attrs?.topClip ?? 0
        applyRowHighlight(attrs?.rowHighlighted ?? false)
        applyClip()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        applyClip()
    }
    private func applyClip() {
        let gap = EPGTheme.cellSpacing
        guard topClip > 0.5, bounds.height > 0 else { layer.mask = nil; return }
        let rect = CGRect(x: gap, y: topClip,
                          width: max(bounds.width - gap * 2, 0),
                          height: max(bounds.height - topClip, 0))
        let r = EPGTheme.columnCorner
        clipMask.path = UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                                     cornerRadii: CGSize(width: r, height: r)).cgPath
        layer.mask = clipMask
    }
}

final class TimeRulerView: UICollectionReusableView {
    static let reuseID = "TimeRulerView"
    private var boxes: [UIView] = []
    private var start = Date()
    private var totalMinutes = 0
    private var transparent = false

    func configure(start: Date, totalMinutes: Int, transparent: Bool = false) {
        backgroundColor = transparent ? .clear : UIColor(EPGTheme.background)
        guard start != self.start || totalMinutes != self.totalMinutes || transparent != self.transparent else { return }
        self.start = start
        self.totalMinutes = totalMinutes
        self.transparent = transparent
        boxes.forEach { $0.removeFromSuperview() }
        boxes.removeAll()

        let ppm = EPGTheme.pointsPerMinute
        let gap = EPGTheme.cellSpacing
        let slot = 30
        let fill = transparent ? UIColor(white: 0, alpha: 0.28) : UIColor(EPGTheme.columnFill)
        let boxH = EPGTheme.timelineBoxHeight
        var minute = 0
        while minute < totalMinutes {
            let box = UIView()
            box.backgroundColor = fill
            box.layer.cornerRadius = EPGTheme.columnCorner
            box.layer.cornerCurve = .continuous
            box.frame = CGRect(x: CGFloat(minute) * ppm + gap,
                               y: EPGTheme.timelineHeight - gap - boxH,
                               width: CGFloat(slot) * ppm - gap * 2, height: boxH)
            let label = UILabel()
            label.font = .systemFont(ofSize: 18, weight: .semibold)
            label.textColor = .white
            label.text = start.addingTimeInterval(Double(minute) * 60)
                .formatted(.dateTime.hour().minute())
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
                label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            addSubview(box)
            boxes.append(box)
            minute += slot
        }
    }

    private var leftClip: CGFloat = 0
    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        leftClip = (layoutAttributes as? EPGCellAttributes)?.leftClip ?? 0
        applyClip()
    }
    override func layoutSubviews() { super.layoutSubviews(); applyClip() }
    private func applyClip() {
        guard leftClip > 0, bounds.width > leftClip else { layer.mask = nil; return }
        let m = CALayer()
        m.backgroundColor = UIColor.white.cgColor
        m.frame = CGRect(x: leftClip, y: 0, width: bounds.width - leftClip, height: bounds.height)
        layer.mask = m
    }
}

final class CornerView: UICollectionReusableView {
    static let reuseID = "CornerView"
    private let box = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        box.layer.cornerRadius = EPGTheme.columnCorner
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        label.font = .systemFont(ofSize: 20, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)

        let gap = EPGTheme.cellSpacing
        let boxH = EPGTheme.timelineBoxHeight
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: gap),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -gap),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -gap),
            box.heightAnchor.constraint(equalToConstant: boxH),
            label.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows "TODAY" when the timeline starts today, otherwise the weekday.
    func configure(date d: Date, transparent: Bool = false) {
        box.backgroundColor = transparent ? UIColor(white: 0, alpha: 0.28) : UIColor(EPGTheme.columnFill)
        if Calendar.current.isDateInToday(d) {
            label.text = String(localized: "TODAY")
        } else {
            label.text = d.formatted(.dateTime.weekday(.abbreviated)).uppercased()
        }
    }
}

// MARK: - Info bar

/// Plex-style guide header: a poster + details on the left, scrolling beneath
/// the grid. Uses the focused programme's icon (from XMLTV) or the channel logo.
struct GuideInfoBar: View {
    let channel: UnifiedChannel?
    let program: UnifiedProgram?
    /// Height of the whole canvas (the display), passed in by the layout's
    /// GeometryReader: the event block is bottom-justified in its top half.
    var canvasHeight: CGFloat = 0
    /// Width of the whole canvas: long text wraps at 40% of it, never out to
    /// the 50% edge of the embedded player.
    var canvasWidth: CGFloat = 0

    /// Push applied above the event block (time, title, description) so the
    /// block is bottom-justified in the top half: the reserved description
    /// rows end on the 50% mark (the embedded player's band edge).
    @State private var titlePush: CGFloat = 0

    /// Horizontal wrap width for long text: 40% of the canvas.
    private var wrapWidth: CGFloat { canvasWidth > 0 ? canvasWidth * 0.40 : 820 }

    /// Three lines of the title font: the block the title always occupies,
    /// so the description's position never shifts with the title's length.
    private var titleBlockHeight: CGFloat {
        UIFont.systemFont(ofSize: 44, weight: .bold).lineHeight * 3
    }

    /// Three lines of the description font: always reserved, so the block's
    /// bottom edge (and with it the time/title positions) stays put whether
    /// the description runs one line or three, or is absent.
    private var descriptionBlockHeight: CGFloat {
        UIFont.systemFont(ofSize: 22).lineHeight * 3
    }

    /// Measured heights of the two lines above the title, so the push keeps
    /// the block bottom-justified whatever they render at.
    @State private var measuredHeaderHeight: CGFloat = 0
    @State private var measuredTimeHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            content
                // The zone is the display's width left of the preview box (the
                // top-half 16:9, trailing-justified). No vertical clip: the
                // description's two/three rows must stay visible even when they
                // run wide. Horizontal containment comes from the
                // 40%-of-canvas wrap widths on the text itself.
                .frame(width: Self.textZoneWidth(in: geo.size),
                       height: geo.size.height,
                       alignment: .topLeading)
        }
    }

    /// Width of the band left of the embedded preview box — the info bar's
    /// text zone. Shares the box's geometry (`GuideLayoutView`'s
    /// `embeddedPreviewSize`: the top half's 16:9, trailing-justified).
    static func textZoneWidth(in container: CGSize) -> CGFloat {
        max(0, container.width - GuideLayoutView.embeddedPreviewSize(in: container).width)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 30) {
            // No poster slot: movies used to show their portrait art here
            // while TV events showed nothing, so the info text started at
            // two different X positions. Every event now reads the same.

            // Element order: channel line, event time, title, description.
            // The channel line stays at the top; a measured push moves the
            // event block (time, title, description) down so it is
            // bottom-justified in the top half — the reserved three-line
            // description ends on the 50% mark, and the title may now run
            // three rows. The stack spacing between the block's parts stays
            // 18pt.
            VStack(alignment: .leading, spacing: 18) {
                if let channel {
                    Text(channelLine(channel))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(EPGTheme.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: wrapWidth, alignment: .leading)
                        .background(
                            GeometryReader { g in
                                Color.clear
                                    .onAppear { measuredHeaderHeight = g.size.height }
                                    .onChange(of: g.size.height) { _, h in measuredHeaderHeight = h }
                            }
                        )
                }
                Color.clear
                    .frame(width: 1, height: titlePush)
                if let program {
                    Text(timeRange(program) + (program.year.map { " · \($0)" } ?? ""))
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(EPGTheme.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: wrapWidth, alignment: .leading)
                        .background(
                            GeometryReader { g in
                                Color.clear
                                    .onAppear { measuredTimeHeight = g.size.height }
                                    .onChange(of: g.size.height) { _, h in measuredTimeHeight = h }
                            }
                        )
                }
                // Long titles wrap over three rows. `fixedSize` is essential:
                // the bar's stack is height-constrained, and without it
                // SwiftUI vertically compresses every Text in here to a
                // single truncated line (the mystery "…").
                Text(program?.title ?? String(localized: "Select a programme"))
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(EPGTheme.textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: wrapWidth, alignment: .leading)
                    // Reserve a full three lines' height: the description below
                    // starts at the same Y whether the title is one, two or
                    // three lines.
                    .frame(height: titleBlockHeight, alignment: .top)
                if let desc = program?.description, !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 22))
                        .foregroundStyle(EPGTheme.textPrimary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: wrapWidth, height: descriptionBlockHeight, alignment: .topLeading)
                } else {
                    // Keep the slot reserved even without a description, so
                    // the time/title never shift when one is missing.
                    Color.clear
                        .frame(width: wrapWidth, height: descriptionBlockHeight)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, EPGTheme.cellSpacing)
        .padding(.trailing, 48)
        .padding(.top, EPGTheme.pageMargin)
        .padding(.bottom, 9)
        // A measured line above the title changing height moves the push.
        .onChange(of: measuredHeaderHeight) { _, _ in recomputeTitlePush() }
        .onChange(of: measuredTimeHeight) { _, _ in recomputeTitlePush() }
    }

    /// Re-derives the event block's push whenever a measured line above it
    /// changes height.
    private func recomputeTitlePush() {
        guard canvasHeight > 0 else { return }
        // Bottom-justify the event block (time, title, description) in the
        // top half: its last row — the reserved three-line description —
        // ends on the 50% mark. Above the time line sits the page margin,
        // the channel line, and the two 18pt spacings around the push
        // spacer; within the block, two 18pt spacings separate its parts.
        let aboveTime = EPGTheme.pageMargin + measuredHeaderHeight + 36
        let block = measuredTimeHeight + 36 + titleBlockHeight + descriptionBlockHeight
        // 6pt of breathing room above the grid's top edge, then the whole
        // event block (time, title, description) lifted 20pt as a unit.
        let push = max(0, canvasHeight * EPGTheme.guideTopFraction - 6 - aboveTime - block - 20)
        if push != titlePush { titlePush = push }
    }

    private func channelLine(_ channel: UnifiedChannel) -> String {
        if let number = channel.channelNumber { return "\(number) · \(channel.name)" }
        return channel.name
    }

    private func timeRange(_ program: UnifiedProgram) -> String {
        let f = Date.FormatStyle.dateTime.hour().minute()
        return "\(program.startTime.formatted(f)) — \(program.endTime.formatted(f))"
    }
}
