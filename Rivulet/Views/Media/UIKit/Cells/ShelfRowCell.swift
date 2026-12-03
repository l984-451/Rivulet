// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// One horizontal shelf row hosting its own collection view. Not an orthogonal section: measured
// on tvOS, its focus landings pin a tile to the raw screen edge and ignore every inset. The row
// scrolls itself from didUpdateFocus (contentOffset.x = firstVisibleColumn × pitch), so tiles rest
// on the MediaRowMetrics grid.

import Sentry
import UIKit

final class ShelfRowCell: UICollectionViewCell {
    static let reuseID = "ShelfRowCell"

    enum TileKind {
        case continueWatching
        case poster
        case music   // 1:1 square (same width as poster)
        case live    // Live TV Browse card (16:9, four across)
        case homeLive // the same card on Home, at Home's margin
        case person  // cast or crew circle (CastCollectionCell), poster width
        case episode // Search's episode card (EpisodeCollectionCell), the detail page's rail

        /// The cell: the lockup's frame, not its resting artwork.
        var tileWidth: CGFloat { tile?.frame.width ?? MediaRowMetrics.liveWidth }
        var tileHeight: CGFloat { tile?.frame.height ?? MediaRowMetrics.liveHeight }
        /// The grid tile behind the kind; nil for Live TV, which has frame
        /// numbers of its own.
        private var tile: MediaRowMetrics.Tile? {
            switch self {
            case .continueWatching: return MediaRowMetrics.continueWatching
            case .poster:           return MediaRowMetrics.poster
            case .music:            return MediaRowMetrics.music
            case .person:           return MediaRowMetrics.person
            case .episode:          return EpisodeCollectionCell.searchTile
            case .live, .homeLive:  return nil
            }
        }
        /// Spacing between cell frames.
        var gap: CGFloat { tile?.gap ?? MediaRowMetrics.liveGap }
        var fullCount: Int {
            switch self {
            case .continueWatching: return MediaRowMetrics.cwFullCount
            case .episode:          return 4
            case .poster, .music, .person: return MediaRowMetrics.posterFullCount
            case .live, .homeLive:  return MediaRowMetrics.liveFullCount
            }
        }
        var pitch: CGFloat { tileWidth + gap }
        /// How far a focused tile grows above its resting artwork.
        var focusRise: CGFloat { (tile?.growth.height ?? MediaRowMetrics.focusGrowth) / 2 }
        /// Inset of the first cell frame: it rests the artwork on the margin.
        var leading: CGFloat { tile?.leading ?? margin }
        /// The row's margin, where its header and its artwork rest.
        var margin: CGFloat { self == .live ? MediaRowMetrics.liveLeading : MediaRowMetrics.rowLeading }
    }

    // MARK: Callbacks to the owning controller (reset on every configure)

    /// Dequeues + configures the cell for an item index. The skeleton
    /// placeholder (when active) is the LAST index.
    var cellProvider: ((UICollectionView, IndexPath) -> UICollectionViewCell)?
    var onSelect: ((Int) -> Void)?
    /// Identity of the item the provider's bound data holds at an index; recorded on each tile as it is vended.
    var tileIdentity: ((Int) -> String?)?
    /// Identity of the item the owner's live data holds at an index, checked at press time.
    var liveIdentity: ((Int) -> String?)?
    /// A press found a tile that disagrees with the live data: the owner rebinds the row.
    var onStale: (() -> Void)?
    var onWillDisplayItem: ((Int) -> Void)?
    /// Select long-press on a tile (the tile action menu). Driven by our own
    /// recognizer — the system context-menu path never engages on tvOS 26
    /// (see TileMenuPopupViewController's header).
    var onLongPressItem: ((Int) -> Void)?
    /// Focus landed on a tile (Live TV Browse describes it in its header).
    var onFocusItem: ((Int) -> Void)?
    /// Reports resting offsets so the owner can restore them across reuse.
    var onOffsetChanged: ((CGFloat) -> Void)?
    /// The header text over this row when it lives outside the cell (Home's section header).
    var liftingHeader: (() -> UIView?)?
    private weak var liftedHeader: UIView?
    /// The focused tile and the offset the row rests at, kept for `refreshHeaderLift`.
    private var liftFocus: (item: Int?, offset: CGFloat) = (nil, 0)

    /// Focused tile index in this row, nil off-row or on the skeleton. Play/Pause bubbles to the
    /// owning controller with no per-tile callback, so the controller reads it from here.
    func focusedItemIndex() -> Int? {
        guard let indexPath = TileLongPress.focusedCell(in: rowCollectionView),
              indexPath.item < realCount, tileMatchesData(at: indexPath.item)
        else { return nil }
        return indexPath.item
    }

    /// What each live tile was vended for, so a press can tell a tile that shows one item
    /// from an index that now resolves to another.
    private let vendedIdentity = NSMapTable<UICollectionViewCell, NSString>.weakToStrongObjects()

    /// False when the tile at `index` shows a different item than the live data holds there. The
    /// row is then forced to reload and the caller must not act.
    private func tileMatchesData(at index: Int) -> Bool {
        guard let liveIdentity else { return true }
        let shown = rowCollectionView.cellForItem(at: IndexPath(item: index, section: 0))
            .flatMap { vendedIdentity.object(forKey: $0) as String? }
        guard let shown, let live = liveIdentity(index), shown != live else { return true }
        // The known cause is fixed (`batchUpdatesInFlight`); this is the evidence for any other.
        if SentryBridge.admit("shelfTileStale", limit: 5) {
            SentryBridge.log(.warn, "Shelf tile disagreed with its row", attributes: [
                "kind": "\(tileKind)", "index": index, "realCount": realCount,
                "cells": rowCollectionView.numberOfItems(inSection: 0),
                "batches": batchUpdatesInFlight, "deferred": deferredApply != nil,
                "tracked": (superview as? UICollectionView)?.indexPath(for: self) != nil,
            ])
        }
        forceReload = true
        onStale?()
        return false
    }

    /// Tiles the owner reconfigured in place show the bound data again.
    func recordVisibleTileIdentities() {
        for cell in rowCollectionView.visibleCells {
            guard let index = rowCollectionView.indexPath(for: cell)?.item else { continue }
            record(tileIdentity?(index), for: cell)
        }
    }

    private func record(_ identity: String?, for cell: UICollectionViewCell) {
        if let identity { vendedIdentity.setObject(identity as NSString, forKey: cell) }
        else { vendedIdentity.removeObject(forKey: cell) }
    }

    // MARK: State

    private(set) var rowCollectionView: UICollectionView!
    private let flow = UICollectionViewFlowLayout()
    private var tileKind: TileKind = .poster
    /// Real item count (excludes the skeleton placeholder).
    private var realCount = 0
    private var hasSkeleton = false
    /// Identity of the configured content; a change forces a full reload.
    private var contentToken: Int = 0
    /// False until the first configure after init/reuse. Distinguishes an
    /// in-place content change (cross-dissolved) from binding a freshly
    /// (re)used cell (instant).
    private var hasBoundContent = false
    /// How far this cell extends PAST the visible panel on each side (the
    /// expanded detail's below-fold is translated/widened off-screen by a
    /// constant pull). The shelf margin + equation are panel-relative: the
    /// overshoot is simply added to the inner content insets so tiles, peeks
    /// and landings line up with the panel exactly like the home rows.
    private var panelOvershoot: (left: CGFloat, right: CGFloat) = (0, 0)
    /// Extra tile height under the artwork for a title line (`PosterCaption`); 0 without one.
    private var captionHeight: CGFloat = 0

    /// Optional in-cell header title (the below-fold Related row draws its
    /// "Related" header here so it self-aligns with the tiles; the home rows
    /// keep using the section's supplementary header and leave this nil).
    var headerTitle: String? {
        didSet {
            headerLabel.text = headerTitle
            let show = !(headerTitle?.isEmpty ?? true)
            headerLabel.isHidden = !show
            headerHeightConstraint.constant = show ? Self.headerHeight : 0
        }
    }

    static let headerHeight: CGFloat = 44

    /// The in-cell header's opacity: a detail page's first row fades its title in with the scroll.
    var headerAlpha: CGFloat = 1 {
        didSet { headerLabel.alpha = headerAlpha }
    }

    private let headerLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = MediaRowMetrics.headerFont
        l.textColor = MediaRowMetrics.headerColor
        l.isHidden = true
        return l
    }()
    private var headerLeadingConstraint: NSLayoutConstraint!
    private var headerHeightConstraint: NSLayoutConstraint!

    /// True while the preview carousel covers this row: its tiles fly as the
    /// cards, so the real ones stay hidden. `willDisplay` covers reused cells.
    var tilesHiddenForPreview = false {
        didSet {
            for cell in rowCollectionView.visibleCells {
                applyPreviewHiding(to: cell, item: rowCollectionView.indexPath(for: cell)?.item)
            }
        }
    }
    /// Set before `tilesHiddenForPreview`: only this tile hides (Skip Preview flies one tile).
    var previewHiddenItem: Int?

    /// `contentView`, so the cell stays laid out and focusable.
    private func applyPreviewHiding(to cell: UICollectionViewCell, item: Int?) {
        cell.contentView.isHidden = tilesHiddenForPreview && !(cell is PosterSkeletonCell)
            && (previewHiddenItem == nil || item == previewHiddenItem)
    }

    /// Item index to route focus to on the next focus update (preview-dismiss
    /// restoration). One-shot.
    private var pendingFocusIndex: Int?

    /// Item index last focused inside this row, so a caller can restore focus
    /// to it after a modal. The row's own `remembersLastFocusedIndexPath` is
    /// off (the layout ignores it), so without this the row restores to item 0.
    private(set) var lastFocusedItemIndex: Int?

    // Driven offset settle (CADisplayLink), sharing FocusScrollMotion's
    // duration + curve with the vertical focus-scroll so horizontal and
    // vertical row motion feel identical. (The focus coordinator's default
    // animation is much faster and reads as a jump cut.)
    private var offsetLink: CADisplayLink?
    private var animStartX: CGFloat = 0
    private var animTargetX: CGFloat = 0
    private var animStartTime: CFTimeInterval = 0

    private var displayCount: Int { realCount + (hasSkeleton ? 1 : 0) }

    /// Item identities the row was last bound to, to check a removal against.
    private var boundIdentities: [String] = []
    /// Set when the tiles are known to be wrong: the next configure reloads whatever its token says.
    private var forceReload = false

    /// Batch animations running. UIKit drops a `reloadData()` that lands inside one: the row keeps
    /// its old tiles while its count and token say the new content is up. A count, because two
    /// overlap, and the first one ending must not release a reload into the second.
    private var batchUpdatesInFlight = 0
    private var batchUpdateInFlight: Bool { batchUpdatesInFlight > 0 }
    /// A reload that arrived mid-batch, run once the batch completes.
    private var deferredApply: (() -> Void)?

    /// Every batch update goes through here, so a reload can tell one is live.
    private func performRowBatch(_ updates: @escaping () -> Void,
                                 then finish: (() -> Void)? = nil) {
        batchUpdatesInFlight += 1
        rowCollectionView.performBatchUpdates(updates) { [weak self] _ in
            guard let self else { return }
            self.batchUpdatesInFlight = max(0, self.batchUpdatesInFlight - 1)
            finish?()
            guard !self.batchUpdateInFlight else { return }
            let deferred = self.deferredApply
            self.deferredApply = nil
            deferred?()
        }
    }

    // MARK: Init

    override init(frame: CGRect) {
        super.init(frame: frame)

        flow.scrollDirection = .horizontal
        applyMetrics(for: .poster)  // matches the default tileKind
        rowCollectionView = UICollectionView(frame: bounds, collectionViewLayout: flow)
        rowCollectionView.translatesAutoresizingMaskIntoConstraints = false
        rowCollectionView.backgroundColor = .clear
        rowCollectionView.dataSource = self
        rowCollectionView.delegate = self
        // We own the scroll: the engine's focus-scroll is disabled so it can't
        // land at arbitrary offsets, and didUpdateFocus drives pitch-aligned
        // offsets instead. Programmatic offsets still work when disabled.
        rowCollectionView.isScrollEnabled = false
        // The flow layout insets from contentInset and nothing reads margins. Without this, every
        // safe-area change during Home's vertical scroll re-derives margins and invalidates the row's layout.
        rowCollectionView.insetsLayoutMarginsFromSafeArea = false
        // No per-row focus memory: entering a row should land on the tile in
        // the same SCREEN column you came from (the engine's geometric pick),
        // like ATV+ — not on whatever tile this row last had focused.
        rowCollectionView.remembersLastFocusedIndexPath = false
        // The focused tile's scale + the peeking slivers must not clip.
        rowCollectionView.clipsToBounds = false
        clipsToBounds = false
        contentView.clipsToBounds = false

        rowCollectionView.addGestureRecognizer(
            TileLongPress.makeRecognizer(target: self, action: #selector(handleTileLongPress(_:))))

        rowCollectionView.register(PosterCell.self, forCellWithReuseIdentifier: PosterCell.reuseID)
        rowCollectionView.register(ContinueWatchingCell.self, forCellWithReuseIdentifier: ContinueWatchingCell.reuseID)
        rowCollectionView.register(WatchlistPosterCell.self, forCellWithReuseIdentifier: WatchlistPosterCell.reuseID)
        rowCollectionView.register(PosterSkeletonCell.self, forCellWithReuseIdentifier: PosterSkeletonCell.reuseID)
        rowCollectionView.register(LiveCardCell.self, forCellWithReuseIdentifier: LiveCardCell.reuseID)
        rowCollectionView.register(CastCollectionCell.self, forCellWithReuseIdentifier: CastCollectionCell.reuseID)
        rowCollectionView.register(EpisodeCollectionCell.self, forCellWithReuseIdentifier: EpisodeCollectionCell.reuseID)

        contentView.addSubview(headerLabel)
        contentView.addSubview(rowCollectionView)
        headerLeadingConstraint = headerLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: MediaRowMetrics.rowLeading)
        headerHeightConstraint = headerLabel.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: contentView.topAnchor),
            headerLeadingConstraint,
            headerHeightConstraint,
            // Row fills below the header (header height is 0 when no title, so
            // the row reclaims the full cell — home behavior unchanged).
            rowCollectionView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor),
            rowCollectionView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            rowCollectionView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rowCollectionView.widthAnchor.constraint(equalTo: contentView.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The row container itself never takes focus — its tiles do.
    override var canBecomeFocused: Bool { false }

    override func prepareForReuse() {
        super.prepareForReuse()
        pendingFocusIndex = nil
        headerAlpha = 1
        liftedHeader?.transform = .identity
        liftedHeader = nil
        // Belongs to the row this cell WAS showing; carrying it into a
        // different row would restore focus to an unrelated tile index.
        lastFocusedItemIndex = nil
        hasBoundContent = false
        previewHiddenItem = nil
        tilesHiddenForPreview = false
        // A deferred reload belongs to the row this cell WAS showing.
        deferredApply = nil
        batchUpdatesInFlight = 0
        forceReload = false
        vendedIdentity.removeAllObjects()
        offsetLink?.invalidate()
        offsetLink = nil
    }

    // MARK: Configure

    /// Full (re)bind. `contentToken` identifies the content (hash of item
    /// IDs); reload only happens when it changes, so reconfiguring with the
    /// same data is cheap and focus-safe.
    func configure(kind: TileKind,
                   realCount: Int,
                   hasSkeleton: Bool,
                   contentToken: Int,
                   initialOffset: CGFloat,
                   panelOvershoot: (left: CGFloat, right: CGFloat) = (0, 0),
                   captionHeight: CGFloat = 0,
                   contentTokenPrefix: ((Int) -> Int)? = nil,
                   identities: [String] = []) {
        boundIdentities = identities
        let kindChanged = kind != tileKind || panelOvershoot != self.panelOvershoot
            || captionHeight != self.captionHeight
        tileKind = kind
        self.panelOvershoot = panelOvershoot
        self.captionHeight = captionHeight
        if kindChanged {
            applyMetrics(for: kind)
        }

        // A page appended past unchanged tiles grows the row in place: the crossfade
        // reload below flashed every tile on screen at each page during a fast scroll.
        if !kindChanged, !forceReload, hasBoundContent, contentToken != self.contentToken,
           realCount > self.realCount, let contentTokenPrefix,
           contentTokenPrefix(self.realCount) == self.contentToken {
            self.contentToken = contentToken
            updateCounts(realCount: realCount, hasSkeleton: hasSkeleton)
            return
        }

        if kindChanged || forceReload || contentToken != self.contentToken {
            forceReload = false
            // In-place content change on a row the user can see (a refresh
            // reordered Continue Watching, advanced a progress bar, …) gets a
            // cross-dissolve instead of a hard-cut reload. First binds and
            // post-reuse binds stay instant — fading those would flash every
            // row scrolled into view.
            let isVisibleRebind = hasBoundContent && !kindChanged && window != nil
            self.contentToken = contentToken
            self.realCount = realCount
            self.hasSkeleton = hasSkeleton
            hasBoundContent = true
            let applyContent = {
                self.rowCollectionView.reloadData()
                self.rowCollectionView.layoutIfNeeded()
                self.setOffset(clampedTo: initialOffset)
            }
            if batchUpdateInFlight {
                // Reloading now would strand that batch's inserted cells; run
                // the reload from its completion instead. The counts are
                // already committed above, so the deferred pass is current.
                deferredApply = applyContent
            } else if isVisibleRebind {
                UIView.transition(with: rowCollectionView,
                                  duration: 0.35,
                                  options: [.transitionCrossDissolve, .allowUserInteraction],
                                  animations: applyContent)
            } else {
                applyContent()
            }
        } else {
            updateCounts(realCount: realCount, hasSkeleton: hasSkeleton)
        }
    }

    /// Removes one tile with a batch delete, which keeps focus coherent where a crossfade reload
    /// strands it. Falls back to a plain reload when the counts disagree (a racing refresh).
    func animateRemoval(at index: Int, newRealCount: Int, newSkeleton: Bool, contentToken: Int,
                        identities: [String] = []) {
        // The survivors must be exactly the new content, or the batch leaves stale tiles behind.
        var survivors = boundIdentities
        if index >= 0, index < survivors.count { survivors.remove(at: index) }
        let survivorsHold = boundIdentities.isEmpty || survivors == identities
        boundIdentities = identities
        let oldReal = realCount
        let oldSkeleton = hasSkeleton
        self.contentToken = contentToken
        realCount = newRealCount
        hasSkeleton = newSkeleton
        guard index >= 0, index < oldReal, newRealCount == oldReal - 1, survivorsHold,
              rowCollectionView.numberOfItems(inSection: 0) == oldReal + (oldSkeleton ? 1 : 0)
        else {
            let reload = { [rowCollectionView] in
                rowCollectionView!.reloadData()
                rowCollectionView!.layoutIfNeeded()
            }
            if batchUpdateInFlight { deferredApply = reload } else { reload() }
            return
        }
        let keepOffset = rowCollectionView.contentOffset.x
        performRowBatch({ [rowCollectionView] in
            rowCollectionView!.deleteItems(at: [IndexPath(item: index, section: 0)])
            // Reconcile the skeleton placeholder (just past the real items) in
            // the same batch, expressed in old-index space like the delete.
            if oldSkeleton, !newSkeleton {
                rowCollectionView!.deleteItems(at: [IndexPath(item: oldReal, section: 0)])
            } else if !oldSkeleton, newSkeleton {
                rowCollectionView!.insertItems(at: [IndexPath(item: newRealCount, section: 0)])
            }
        }, then: { [weak self] in
            self?.setOffset(clampedTo: keepOffset)
        })
    }

    /// Append-only growth (pagination) without nuking focus: inserts the new
    /// trailing items; the skeleton placeholder (an unchanged trailing item)
    /// shifts to the new end automatically.
    func updateCounts(realCount newReal: Int, hasSkeleton newSkeleton: Bool) {
        guard newReal != realCount || newSkeleton != hasSkeleton else { return }
        let oldReal = realCount
        let oldSkeleton = hasSkeleton
        guard newReal >= oldReal,
              rowCollectionView.numberOfItems(inSection: 0) == oldReal + (oldSkeleton ? 1 : 0)
        else {
            // Shrunk or out of sync — full reload, clamp the offset back into
            // the new range.
            realCount = newReal
            hasSkeleton = newSkeleton
            let reload = { [weak self] in
                guard let self else { return }
                self.rowCollectionView.reloadData()
                self.rowCollectionView.layoutIfNeeded()
                self.setOffset(clampedTo: self.rowCollectionView.contentOffset.x)
            }
            if batchUpdateInFlight { deferredApply = reload } else { reload() }
            return
        }

        realCount = newReal
        hasSkeleton = newSkeleton
        performRowBatch { [rowCollectionView] in
            if newReal > oldReal {
                rowCollectionView!.insertItems(at: (oldReal..<newReal).map { IndexPath(item: $0, section: 0) })
            }
            if oldSkeleton, !newSkeleton {
                rowCollectionView!.deleteItems(at: [IndexPath(item: oldReal, section: 0)])
            } else if !oldSkeleton, newSkeleton {
                rowCollectionView!.insertItems(at: [IndexPath(item: newReal, section: 0)])
            }
        }
    }

    /// Route the next focus update to a specific item (preview-dismiss
    /// restoration): jump the window so the item is visible, then prefer its
    /// cell.
    func prepareFocusRestore(on itemIndex: Int) {
        armFocusRestore(on: itemIndex)
        setNeedsFocusUpdate()
    }

    /// Arm the tile for the next focus resolution without requesting one.
    /// For a caller that still holds focus inside this row: a request would
    /// be honoured at once and spend `pendingFocusIndex` before it is needed.
    func armFocusRestore(on itemIndex: Int) {
        pendingFocusIndex = itemIndex
        prepareFocusRestoreLayout(on: itemIndex)
    }

    /// Jump the row's horizontal window so `itemIndex` is realized/visible
    /// without changing the pending focus target yet. Used while a modal is
    /// still covering Home, so the eventual focus update has no visible
    /// scroll jump when the modal disappears.
    func prepareFocusRestoreLayout(on itemIndex: Int) {
        setOffset(clampedTo: snappedOffset(toShow: itemIndex), animated: false)
        rowCollectionView.layoutIfNeeded()
    }

    /// Clear any stranded focus transforms from visible non-target tiles.
    /// The currently focused Home tile can keep its TVPosterView/TVCardView
    /// visual state after focus moves into a modal; clear it while Home is
    /// still covered so the old tile is not visibly focused beside the new
    /// restore target when the modal disappears.
    func resetVisibleFocusAppearance(except itemIndex: Int?) {
        for cell in rowCollectionView.visibleCells {
            let index = rowCollectionView.indexPath(for: cell)?.item
            guard index != itemIndex else { continue }
            Self.clearFocusAppearance(in: cell)
        }
    }

    static func clearFocusAppearance(in view: UIView) {
        view.layer.removeAllAnimations()
        if !view.transform.isIdentity { view.transform = .identity }
        if !CATransform3DIsIdentity(view.layer.transform) { view.layer.transform = CATransform3DIdentity }
        view.motionEffects.forEach { view.removeMotionEffect($0) }
        view.subviews.forEach { clearFocusAppearance(in: $0) }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let index = pendingFocusIndex,
           let cell = rowCollectionView.cellForItem(at: IndexPath(item: index, section: 0)) {
            pendingFocusIndex = nil
            return [cell]
        }
        return [rowCollectionView]
    }

    /// Window-frame of an item's tile, for preview entry-morphs.
    func frameInWindow(forItem index: Int) -> CGRect? {
        guard let attrs = rowCollectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0)),
              let window = window else { return nil }
        return rowCollectionView.convert(attrs.frame, to: window)
    }

    /// Snapshots of every realized, visible source tile. The owning controller
    /// maps row item indices to preview item indices before presenting the
    /// carousel so the modal can animate the row into carousel geometry.
    func visibleEntrySnapshots(itemIndexMap: [Int: Int]? = nil,
                               afterScreenUpdates: Bool = false) -> [PreviewEntrySnapshot] {
        guard let window else { return [] }
        rowCollectionView.layoutIfNeeded()

        let visible = rowCollectionView.indexPathsForVisibleItems.sorted { $0.item < $1.item }

        let visibleBounds = window.bounds.insetBy(dx: -80, dy: -80)
        // One screen update puts every tile the caller un-hid on the render server; later captures
        // read that state instead of each waiting for a screen update of its own.
        var needsScreenUpdate = afterScreenUpdates
        return visible
            .compactMap { indexPath -> PreviewEntrySnapshot? in
                let targetIndex: Int
                if let itemIndexMap {
                    guard let mappedIndex = itemIndexMap[indexPath.item] else { return nil }
                    targetIndex = mappedIndex
                } else {
                    targetIndex = indexPath.item
                }
                guard indexPath.item < realCount,
                      let cell = rowCollectionView.cellForItem(at: indexPath),
                      cell.convert(cell.bounds, to: window).intersects(visibleBounds)
                else { return nil }
                let snapshot = PreviewEntrySnapshot.capture(
                    cell, itemIndex: targetIndex, in: window, afterScreenUpdates: needsScreenUpdate)
                if snapshot != nil { needsScreenUpdate = false }
                return snapshot
            }
    }

    private func applyMetrics(for kind: TileKind) {
        flow.itemSize = CGSize(width: kind.tileWidth, height: kind.tileHeight + captionHeight)
        flow.minimumLineSpacing = kind.gap
        flow.minimumInteritemSpacing = kind.gap
        flow.sectionInset = UIEdgeInsets(
            top: 0,
            left: kind.leading + panelOvershoot.left,
            bottom: 0,
            right: kind.leading + panelOvershoot.right
        )
        // Nil during init (metrics apply before the header is built).
        headerLeadingConstraint?.constant = kind.margin + panelOvershoot.left
    }

    // MARK: Offset math

    /// First fully-visible column implied by an offset (offsets only ever
    /// hold pitch multiples; rounding guards float fuzz).
    private func column(for offset: CGFloat) -> Int {
        Int((offset / tileKind.pitch).rounded())
    }

    private func maxColumn() -> Int {
        max(0, displayCount - visibleCount)
    }

    /// Tiles fully in view at once: the kind's grid count on a full-width row, fewer on a narrower
    /// one (Search beside its grid keyboard). With the grid count there, focus walked off the
    /// visible edge before the row scrolled.
    private var visibleCount: Int {
        let width = rowCollectionView.bounds.width - panelOvershoot.left - panelOvershoot.right
        guard width > 0 else { return tileKind.fullCount }
        let fit = Int((width - 2 * tileKind.leading + tileKind.gap + 0.5) / tileKind.pitch)
        return min(tileKind.fullCount, max(1, fit))
    }

    /// Smallest window shift that brings `itemIndex` fully into view. While a
    /// settle is in flight the logical position is its TARGET (the visual
    /// offset is mid-glide and would round to a stale column under held
    /// presses).
    private func snappedOffset(toShow itemIndex: Int) -> CGFloat {
        let logicalX = offsetLink != nil ? animTargetX : rowCollectionView.contentOffset.x
        let fCur = column(for: logicalX)
        var f = min(max(fCur, itemIndex - (visibleCount - 1)), itemIndex)
        f = min(max(0, f), maxColumn())
        return CGFloat(f) * tileKind.pitch
    }

    private func setOffset(clampedTo x: CGFloat, animated: Bool = false) {
        offsetLink?.invalidate()
        offsetLink = nil
        let maxOffset = CGFloat(maxColumn()) * tileKind.pitch
        let clamped = min(max(0, x), maxOffset)
        rowCollectionView.setContentOffset(CGPoint(x: clamped, y: 0), animated: animated)
        onOffsetChanged?(clamped)
    }

    /// Driven settle to a pitch-aligned offset: per-frame CADisplayLink with
    /// the shared FocusScrollMotion duration + cubic ease-out. Retargets
    /// continue from the current (mid-flight) position so held presses glide.
    private func animateOffset(to x: CGFloat) {
        offsetLink?.invalidate()
        animStartX = rowCollectionView.contentOffset.x
        animTargetX = x
        animStartTime = CACurrentMediaTime()
        // Weak proxy: CADisplayLink retains its target; a cell deallocated
        // mid-flight would otherwise leak with a live link.
        let link = CADisplayLink(target: LinkProxy(self), selector: #selector(LinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        offsetLink = link
    }

    fileprivate func stepOffset(_ link: CADisplayLink) {
        let t = min(1, (CACurrentMediaTime() - animStartTime) / FocusScrollMotion.settleDuration)
        let e = CGFloat(FocusScrollMotion.ease(t))
        rowCollectionView.contentOffset.x = animStartX + (animTargetX - animStartX) * e
        if t >= 1 {
            link.invalidate()
            if offsetLink === link { offsetLink = nil }
        }
    }

    private final class LinkProxy: NSObject {
        private weak var owner: ShelfRowCell?
        init(_ owner: ShelfRowCell) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.stepOffset(link)
        }
    }
}

// MARK: - Inner collection plumbing

extension ShelfRowCell: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayCount
    }

    /// The skeleton is the one slot past `realCount`, the same count that sizes the section, so it
    /// is always the trailing tile. Do not ask the owner: a second count stuck skeletons mid-row.
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if hasSkeleton, indexPath.item >= realCount {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: PosterSkeletonCell.reuseID, for: indexPath) as! PosterSkeletonCell
            let layout: PosterSkeletonCell.Layout
            switch tileKind {
            case .continueWatching: layout = .continueWatching
            case .music: layout = .music
            case .poster, .live, .homeLive, .person, .episode: layout = .poster
            }
            cell.configure(layout: layout)
            return cell
        }
        let cell = cellProvider?(collectionView, indexPath)
            ?? collectionView.dequeueReusableCell(withReuseIdentifier: PosterCell.reuseID, for: indexPath)
        record(tileIdentity?(indexPath.item), for: cell)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item < realCount, tileMatchesData(at: indexPath.item) else { return }  // skeleton: ignore
        onSelect?(indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView,
                        willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        applyPreviewHiding(to: cell, item: indexPath.item)
        onWillDisplayItem?(indexPath.item)
    }

    /// Select long-press → tile action menu, from the focused tile.
    @objc private func handleTileLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        guard let indexPath = TileLongPress.focusedCell(in: rowCollectionView),
              indexPath.item < realCount, tileMatchesData(at: indexPath.item) else { return }
        onLongPressItem?(indexPath.item)
    }

    /// The one driver of horizontal scroll: shifts one pitch only when focus crosses the edge of the
    /// N visible columns, on the shared FocusScrollMotion settle.
    func collectionView(_ collectionView: UICollectionView,
                        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        let next = context.nextFocusedIndexPath
        let target = next.map { snappedOffset(toShow: $0.item) } ?? collectionView.contentOffset.x
        updateHeaderLift(focusedItem: next?.item, offset: target, coordinator: coordinator)
        guard let next else { return }
        lastFocusedItemIndex = next.item
        if next.item < realCount { onFocusItem?(next.item) }
        guard abs(target - collectionView.contentOffset.x) > 0.5 else { return }
        animateOffset(to: target)
        onOffsetChanged?(target)
    }

    /// The Apple TV app lifts a row's header by the focused tile's upward growth while that tile's
    /// grown frame overlaps the header text (VideosUI 27 0x202f39f04).
    private func updateHeaderLift(focusedItem: Int?, offset: CGFloat, coordinator: UIFocusAnimationCoordinator) {
        liftFocus = (focusedItem, offset)
        liftHeader(liftingHeader?()) { coordinator.addCoordinatedAnimations($0, completion: nil) }
    }

    /// Moving up, a row takes focus before its header is on screen, so the page passes the header in
    /// as it appears.
    func refreshHeaderLift(header: UIView?) {
        header?.superview?.layoutIfNeeded()
        liftHeader(header) { UIView.animate(withDuration: 0.25, animations: $0) }
    }

    private func liftHeader(_ pageHeader: UIView?, animate: (@escaping () -> Void) -> Void) {
        let (focusedItem, offset) = liftFocus
        let header = pageHeader ?? (headerLabel.isHidden ? nil : headerLabel)
        if let old = liftedHeader, old !== header {
            animate { old.transform = .identity }
        }
        liftedHeader = header
        guard let header else { return }
        var overlaps = false
        if let item = focusedItem,
           let frame = flow.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame {
            // Where the tile will rest once the row has scrolled to `offset`.
            let tile = convert(frame.offsetBy(dx: rowCollectionView.contentOffset.x - offset, dy: 0),
                               from: rowCollectionView)
            let text = header.convert(header.bounds, to: self)
            overlaps = tile.minX < text.maxX && tile.maxX > text.minX
        }
        let transform = overlaps ? CGAffineTransform(translationX: 0, y: -tileKind.focusRise) : .identity
        guard header.transform != transform else { return }
        animate { header.transform = transform }
    }

    /// Keep a Left press at the window edge from escaping to the sidebar
    /// while older items exist offscreen-left (they're virtualized out of the
    /// focus chain). Mirror of the home's orthogonal-row interceptor: block
    /// the escape, shift the window one pitch, and let the engine re-poll.
    func collectionView(_ collectionView: UICollectionView,
                        shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        guard context.focusHeading == .left,
              let prev = context.previouslyFocusedIndexPath,
              prev.item > 0
        else { return true }
        let nextIsInside = context.nextFocusedView?.isDescendant(of: collectionView) ?? false
        guard !nextIsInside else { return true }

        setOffset(clampedTo: snappedOffset(toShow: prev.item - 1), animated: false)
        collectionView.layoutIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.setNeedsFocusUpdate()
            self?.updateFocusIfNeeded()
        }
        return false
    }
}
