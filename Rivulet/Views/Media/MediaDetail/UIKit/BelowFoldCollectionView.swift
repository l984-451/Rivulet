// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//  The detail's below-fold rows: a compositional collection of horizontal sections fed by
//  BelowFoldContentLoader. Its vertical scroll drives the hero fades through `onScroll`; at
//  rest a large top inset leaves the primary row peeking at the bottom.

import UIKit

// nonisolated + Sendable: required to be diffable identifiers under the
// project's SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor (matches HomeSectionID).
nonisolated enum BelowFoldSectionKind: Hashable, Sendable {
    case episodes
    case trailers
    case extras
    case collection
    case related
    case cast
    case about
    case info
}

nonisolated enum BelowFoldItem: Hashable, Sendable {
    case episode(String)
    /// Boundary marker between seasons in the flat rail, keyed by the season
    /// ref itemID it introduces. Structural only — never a focus stop.
    case seasonDivider(String)
    /// Marks where the episodes that have not aired begin. Never a focus stop.
    case upcomingDivider
    /// A dated episode that has not aired, keyed by `UpcomingEpisode.id`.
    case upcoming(String)
    case trailer(String)
    case extra(String)
    /// The whole Related row as ONE item — a ShelfRowCell hosting its own
    /// horizontal collection view, so the row matches the home/library
    /// shelves exactly (geometry, peeks, pitch-aligned landings, glide).
    case relatedShelf
    /// The collection row, hosted exactly like `.relatedShelf`.
    case collectionShelf
    case cast(String)
    case about       // single full-width card block
    case info        // single full-width columns block
}

final class BelowFoldCollectionView: UIView, UICollectionViewDelegate {

    /// The first row's FRAME peek at rest: Apple's 40 of artwork, plus the half of
    /// `focusGrowth` a lockup rests its artwork below its frame top.
    private static let episodePeek: CGFloat = 40 + MediaRowMetrics.focusGrowth / 2
    /// Where every row's content rests in the untransformed collection: under
    /// the collapsed card's metadata. The host pulls the collection left on
    /// expand, which lands it on the expanded margin. Sections measure from
    /// the collection's edges, not its safe area, which changes with the state.
    static let rowLeading: CGFloat = PreviewCarouselGeometry.collapsedChromeInset
    /// The collection is wider than the screen by that pull, so this ends a
    /// row's content on the expanded margin; rails still scroll past it.
    private static let rowTrailing: CGFloat = PreviewCarouselGeometry.expandedChromeInset
    private static let episodeWidth: CGFloat = EpisodeCell.cardWidth
    /// Spacing between episode cards (and season dividers).
    static let episodeGap: CGFloat = MediaRowMetrics.tileGap
    /// The thumb frame plus the text block below it.
    private static let episodeHeight: CGFloat = EpisodeCell.thumbHeight + EpisodeCell.textBlockHeight
    private static let trailerWidth: CGFloat = EpisodeCell.cardWidth
    // The trailer frame: 410 x 278 artwork plus the focus reserve, title inside.
    private static let trailerHeight: CGFloat = EpisodeCell.trailerThumbHeight
    private static let castWidth: CGFloat = CastCell.circleSize   // cell == circle; labels overflow into the gap

    /// contentOffset.y + adjustedContentInset.top (0 at rest, grows as scrolled).
    var onScroll: ((CGFloat) -> Void)?
    var onDetailsTopChanged: ((CGFloat) -> Void)?
    private var isSyncingDetailsTop = false
    private var appliedPosterFocusInset: CGFloat = 0
    private var lowerRowsOffset: CGFloat = 0
    /// Fires when focus lands on an episode cell (the episode), or nil for any
    /// other cell / focus leaving. Drives season-pill tracking in the container.
    var onEpisodeFocused: ((MediaItem?) -> Void)?
    /// Episode thumb Select → play the episode.
    var onPlayEpisode: ((MediaItem) -> Void)?
    /// Trailer / extra Select → play that video (by Plex ratingKey).
    var onPlayTrailer: ((BelowFoldTrailer) -> Void)?
    /// Related or collection-row poster Select (the trailing collection tile
    /// included) → open that item's detail page (blur-fade).
    var onShowRelatedDetails: ((MediaItem) -> Void)?
    /// Episode description Select → open the episode detail page.
    var onShowEpisodeDetails: ((MediaItem) -> Void)?
    /// Held Select on an episode → its tile menu, anchored at the thumb's window frame.
    var onEpisodeMenu: ((MediaItem, CGRect) -> Void)?
    /// Cast / crew cell Select → open the person detail page.
    var onSelectPerson: ((MediaPerson) -> Void)?
    /// Selecting the About cards opens the matching popup (synopsis / advisory).
    var onSelectSynopsis: ((MediaItemDetail) -> Void)?
    var onSelectAdvisory: ((ContentAdvisory) -> Void)?
    /// An upcoming card's Select opens its description; there is nothing to play.
    var onSelectUpcoming: ((UpcomingEpisode) -> Void)?
    /// The loader's seasons, published as soon as they land, with the index of
    /// the season it resolved as selected. The container builds the season pills
    /// from this instead of fetching `/children` a second time of its own.
    var onSeasonsLoaded: (([MediaItem], Int) -> Void)?

    /// Which sub-target of the focused episode card is focused (thumb vs
    /// description). Set from the cell's focus reporting.
    private(set) var focusedEpisodeKind: EpisodeFocusKind = .none
    /// When the episode thumb last took focus; see `episodeThumbJustTookFocus`.
    private var lastThumbFocusTime: CFTimeInterval = 0

    private var collectionView: FocusScrollControlledCollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<BelowFoldSectionKind, BelowFoldItem>!
    private var sectionKinds: [BelowFoldSectionKind] = []

    private let loader = BelowFoldContentLoader()
    private var loadToken: UInt64 = 0
    /// Last item handed to `configure`/`configureEpisodesOnly`. Held so a
    /// watch-state refresh can re-run the episode fetch without the host
    /// having to re-plumb the item (issue #228).
    private var configuredItem: MediaItem?
    /// True while `configureEpisodesOnly` is fetching; `onEpisodesApplied`
    /// fires once when its snapshot is in, so the host's fade waits for content.
    private(set) var isLoadingEpisodes = false
    var onEpisodesApplied: (() -> Void)?
    var onLateInitialFocusReady: (() -> Void)?

    private var episodesByID: [String: MediaItem] = [:]
    /// Soonest first; empty until TMDB answers.
    private var upcoming: [UpcomingEpisode] = []
    private var trailersByID: [String: BelowFoldTrailer] = [:]
    private var extrasByID: [String: BelowFoldTrailer] = [:]
    private var castEntriesByID: [String: CastEntry] = [:]
    private var multiSeason = false
    /// A one-season show titles its rail with the season instead of a pill, as Apple's does.
    private var singleSeasonTitle: String?
    /// Full detail for the About + Information/Languages/Accessibility blocks.
    private var detail: MediaItemDetail?
    /// SHOW detail for episode/season opens (the About card describes the show);
    /// nil for movies/show-level (use `detail`).
    private var showDetail: MediaItemDetail?

    private struct CastEntry { let person: MediaPerson; let subtitle: String? }

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        collectionView = FocusScrollControlledCollectionView(frame: bounds, collectionViewLayout: makeLayout())
        collectionView.topBand = detailsTopY
        collectionView.onFocusScrollRequest = { [weak self] target in
            guard let self, self.offsetLink != nil else { return false }
            let activeTarget = CGFloat((self.offsetMotion?.target ?? .infinity) / self.offsetMotionScale)
            if self.collectionView.focusedCellIsTopSection
                || abs(target - activeTarget) < 1 { return true }
            self.cancelSlide()
            return false
        }
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.showsVerticalScrollIndicator = false
        // Off: it beats the preferred index path, so Down from a pill would land on season 1.
        collectionView.remembersLastFocusedIndexPath = false
        collectionView.register(EpisodeCollectionCell.self, forCellWithReuseIdentifier: EpisodeCollectionCell.reuseID)
        collectionView.register(EpisodeCollectionCell.self, forCellWithReuseIdentifier: EpisodeCollectionCell.trailerReuseID)
        collectionView.register(SeasonDividerCell.self, forCellWithReuseIdentifier: SeasonDividerCell.reuseID)
        collectionView.register(TrailerCollectionCell.self, forCellWithReuseIdentifier: TrailerCollectionCell.reuseID)
        collectionView.register(ShelfRowCell.self, forCellWithReuseIdentifier: ShelfRowCell.reuseID)
        collectionView.register(CastCollectionCell.self, forCellWithReuseIdentifier: CastCollectionCell.reuseID)
        collectionView.register(AboutCollectionCell.self, forCellWithReuseIdentifier: AboutCollectionCell.reuseID)
        collectionView.register(InfoColumnsCollectionCell.self, forCellWithReuseIdentifier: InfoColumnsCollectionCell.reuseID)
        collectionView.register(
            BelowFoldSectionHeader.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: BelowFoldSectionHeader.reuseID
        )
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        configureDataSource()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("BelowFoldCollectionView is not Storyboard-backed") }

    /// The collection, or when restoring a shelf row (Related) the host cell itself, whose
    /// armed `preferredFocusEnvironments` lands the tile. Its index path would restart at item 0.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let shelf = armedShelfRestoreCell { return [shelf] }
        return [collectionView]
    }

    /// Shelf-host cell armed for focus restore, consumed by the next focus update.
    private weak var armedShelfRestoreCell: ShelfRowCell?

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        // Small top inset = where episodes land in details (so the focus engine
        // aligns them there). The carousel-stable peek offset is provided by the
        // large TOP INSET on the episodes section (see makeLayout), not by this.
        syncDetailsTop()
        // Position the rail at the carousel item's season BEFORE first render
        // (no visible scroll). Retry until the orthogonal scroller is built.
        if pendingInitialScroll != nil {
            collectionView.layoutIfNeeded()   // ensure the orthogonal scroller exists
            positionInitialEpisodeIfReady()
        }
    }

    private func positionInitialEpisodeIfReady() {
        guard let target = pendingInitialScroll,
              scrollOrthogonalEpisodes(toItem: target.item, epSection: target.section, animated: false) else { return }
        pendingInitialScroll = nil
    }

    /// Moves the inset and focus band to `detailsTopY`, keeping the rows where they are on screen.
    private func syncDetailsTop() {
        let topInset = detailsTopY
        let oldInset = collectionView.contentInset.top
        let posterInset = primaryPosterFocusInset
        let oldPosterInset = appliedPosterFocusInset
        guard !isSyncingDetailsTop, oldInset != topInset || oldPosterInset != posterInset else { return }
        let oldY = collectionView.contentOffset.y
        let oldDetailsY = slideTargetY(.details, topInset: oldInset, posterInset: oldPosterInset)
        let newDetailsY = slideTargetY(.details, topInset: topInset, posterInset: posterInset)
        let y: CGFloat
        if oldInset == 0 {
            y = -topInset
        } else if offsetLink == nil, abs(oldY - oldDetailsY) < 0.5 {
            y = newDetailsY
        } else {
            y = oldY - (topInset - oldInset)
        }
        offsetMotion?.retarget(
            to: Double(offsetDestination == .details ? newDetailsY : -topInset) * offsetMotionScale,
            shiftingPositionBy: Double(y - oldY) * offsetMotionScale
        )
        isSyncingDetailsTop = true
        appliedPosterFocusInset = posterInset
        collectionView.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        collectionView.topBand = topInset
        collectionView.collectionViewLayout.invalidateLayout()
        collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        isSyncingDetailsTop = false
        onDetailsTopChanged?(scrollOffsetFromHero)
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        let layout = UICollectionViewCompositionalLayout { [weak self] index, env in
            guard let self, self.sectionKinds.indices.contains(index) else { return nil }
            // The first section's large top inset is both the peek and the scroll
            // distance the Down slide and hero fades ride on.
            let isPrimary = (index == 0)
            let peek = max(0, self.bounds.height - Self.episodePeek - self.detailsTopY)
            switch self.sectionKinds[index] {
            // Episodes: LEFT-aligned (ATV+), first card at the metadata inset.
            // The collection's small contentInset.top (= detailsTopY)
            // lets the focus engine land them at ~detailsTopY in details.
            case .episodes:
                let titled = self.singleSeasonTitle != nil
                return self.episodesRailSection(
                    topInset: isPrimary ? (titled ? max(0, peek - 8) : peek) : 0,
                    sectionBottomInset: 36,
                    header: titled
                )
            case .trailers:
                return self.shelfSection(
                    itemW: Self.trailerWidth,
                    itemH: Self.trailerHeight,
                    gap: MediaRowMetrics.tileGap,
                    // Titled even as a movie's first row, as Apple's; the header pad comes out of the peek.
                    header: true,
                    topInset: isPrimary ? max(0, peek - 8) : 0,
                    headerTopInset: 8,
                    headerHeight: 44,
                    // Measured on device, tvOS 27: 105 from card bottom to the next header baseline.
                    sectionBottomInset: 91.5
                )
            case .extras:
                return self.shelfSection(
                    itemW: Self.trailerWidth,
                    itemH: Self.trailerHeight,
                    gap: MediaRowMetrics.tileGap,
                    // Titled even as a movie's first row, as Apple's; the header pad comes out of the peek.
                    header: true,
                    topInset: isPrimary ? max(0, peek - 8) : 0,
                    headerTopInset: 8,
                    headerHeight: 44,
                    // Measured on device, tvOS 27: 105 from card bottom to the next header baseline.
                    sectionBottomInset: 91.5
                )
            case .related, .collection:
                // As the primary row (also the collection row's case), lift by the header
                // and 8 pt pad so the 40 pt peek strip shows posters, not the title.
                let relatedLift = ShelfRowCell.headerHeight + 8
                return self.homeShelfHostSection(
                    topInset: isPrimary ? max(0, peek - relatedLift) : 0,
                    sectionBottomInset: isPrimary ? 36 : 56
                )
            case .cast:
                return self.shelfSection(
                    itemW: Self.castWidth,
                    itemH: 355,
                    gap: MediaRowMetrics.tileGap,   // six across on the grid, the seventh peeking
                    header: true,
                    // When Cast leads, use the full peek so the slide and focus land at the same offset.
                    topInset: isPrimary ? peek : 0,
                    headerTopInset: 0,
                    headerHeight: 72,
                    headerBaseline: BelowFoldSectionHeader.castBaseline
                )
            case .about:
                return self.fullWidthSection(height: AboutCollectionCell.height, topInset: isPrimary ? peek : 24)
            case .info:
                // Sized to its rows, so a short title leaves no empty band below them.
                let columnsWidth = env.container.contentSize.width - Self.rowLeading - Self.rowTrailing
                let height = self.detail.map { InfoColumnsCollectionCell.height(for: $0, columnsWidth: columnsWidth) } ?? 605
                let section = self.fullWidthSection(height: height, band: true)
                if self.sectionKinds.first == .about {
                    // A short footer still needs enough scrollable space to land About at the focus band.
                    let aboutHeight = AboutCollectionCell.height + Self.aboutBottomInset
                    section.contentInsets.bottom = max(0, self.bounds.height - self.detailsTopY - aboutHeight - height)
                }
                return section
            }
        }
        return layout
    }

    /// One full-width ShelfRowCell, not an orthogonal section, so the row scrolls and lands
    /// exactly like Home's. Alignment happens inside the cell via panelOvershoot.
    private func homeShelfHostSection(topInset: CGFloat = 0,
                                      sectionBottomInset: CGFloat = 56) -> NSCollectionLayoutSection {
        // The ShelfRowCell draws its own header (self-aligned with the tiles),
        // so there's NO supplementary header — just one full-width item tall
        // enough for the header + the row.
        let rowHeight = ShelfRowCell.headerHeight + MediaRowMetrics.posterHeight + MediaRowMetrics.focusGrowthPadding
            + MediaRowMetrics.posterCaptionSpace
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                              heightDimension: .absolute(rowHeight))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsetsReference = .none
        section.contentInsets = .init(
            top: 8 + topInset,
            leading: 0,
            bottom: sectionBottomInset,
            trailing: 0
        )
        return section
    }

    private static let aboutBottomInset: CGFloat = 56

    /// A single full-width block (About / Info columns) — no orthogonal scroll,
    /// left/right gutters matching the rails.
    private func fullWidthSection(height: CGFloat, band: Bool = false,
                                  topInset: CGFloat = 24) -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
            subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsetsReference = .none
        section.contentInsets = .init(top: topInset, leading: Self.rowLeading, bottom: Self.aboutBottomInset,
                                      trailing: Self.rowTrailing)
        if band {
            // The cell paints the band itself, so it spans the whole collection
            // width and insets its own content.
            section.contentInsets = .zero
        }
        return section
    }

    /// A custom group, since episode cards and dividers differ in width. Frames come
    /// eagerly from `cachedEpisodes`, so season scrolls and landings read exact attributes.
    private func episodesRailSection(topInset: CGFloat, sectionBottomInset: CGFloat,
                                     header: Bool) -> NSCollectionLayoutSection {
        let gap = Self.episodeGap
        var frames: [CGRect] = []
        var x: CGFloat = 0
        for railItem in cachedEpisodes {
            let w = Self.dividerWidth(railItem) ?? Self.episodeWidth
            frames.append(CGRect(x: x, y: 0, width: w, height: Self.episodeHeight))
            x += w + gap
        }
        let total = max(x - gap, 1)
        let group = NSCollectionLayoutGroup.custom(layoutSize: .init(
            widthDimension: .absolute(total), heightDimension: .absolute(Self.episodeHeight))
        ) { _ in
            frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) }
        }
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.contentInsetsReference = .none
        section.contentInsets = .init(
            top: (header ? 8 : 0) + topInset,
            leading: Self.rowLeading,
            bottom: sectionBottomInset,
            trailing: Self.rowTrailing
        )
        if header {
            // Placed as `shelfSection` places its header.
            let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top,
                absoluteOffset: CGPoint(x: 0, y: topInset))
            headerItem.contentInsets = .zero
            section.boundarySupplementaryItems = [headerItem]
        }
        return section
    }

    private func shelfSection(
        itemW: CGFloat,
        itemH: CGFloat,
        gap: CGFloat,
        header: Bool,
        topInset: CGFloat = 0,
        headerTopInset: CGFloat = 16,
        headerHeight: CGFloat = 44,
        sectionBottomInset: CGFloat = 56,
        headerBaseline: CGFloat = BelowFoldSectionHeader.cardBaseline
    ) -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .absolute(itemW), heightDimension: .absolute(itemH)))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .absolute(itemW), heightDimension: .absolute(itemH)),
            subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = gap
        section.contentInsetsReference = .none
        section.contentInsets = .init(
            top: (header ? headerTopInset : 0) + topInset,
            leading: Self.rowLeading,
            bottom: sectionBottomInset,
            trailing: Self.rowTrailing
        )
        if header {
            let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(headerHeight)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top,
                // The section's top inset does not move its header. Offset, the
                // header sits above that point and reserves no height of its own.
                absoluteOffset: CGPoint(x: 0, y: topInset))
            // Do not apply the row leading again here. The section already owns
            // the leading inset; adding it to the boundary header double-indents
            // titles away from their cards.
            headerItem.contentInsets = .zero
            section.boundarySupplementaryItems = [headerItem]
        }
        return section
    }

    // MARK: - Data source

    private func configureDataSource() {
        dataSource = UICollectionViewDiffableDataSource<BelowFoldSectionKind, BelowFoldItem>(
            collectionView: collectionView
        ) { [weak self] cv, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            switch item {
            case .episode(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: EpisodeCollectionCell.reuseID, for: indexPath) as! EpisodeCollectionCell
                if let ep = self.episodesByID[id] {
                    cell.configure(episode: ep, showSeasonPrefix: self.multiSeason)
                    // Per-cell focus drives season-pill tracking (fires on every
                    // horizontal move; the collection's didUpdateFocus does not).
                    cell.onFocused = { [weak self] focused in
                        guard let self, focused else { return }
                        self.clearPendingInitialFocus()
                        self.restoreInitialFocusScrollAfterUpdate()
                        self.onEpisodeFocused?(ep)
                    }
                    // Two focus stops: thumb = play, description = detail page.
                    cell.onPlay = { [weak self] in self?.onPlayEpisode?(ep) }
                    cell.onShowDetails = { [weak self] in self?.onShowEpisodeDetails?(ep) }
                    cell.onLongPress = { [weak self] frame in self?.onEpisodeMenu?(ep, frame) }
                    cell.onFocusKind = { [weak self] kind in
                        guard let self else { return }
                        if kind == .thumb { self.lastThumbFocusTime = CACurrentMediaTime() }
                        self.focusedEpisodeKind = kind
                    }
                }
                return cell
            case .seasonDivider(let seasonID):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SeasonDividerCell.reuseID, for: indexPath) as! SeasonDividerCell
                cell.configure(label: self.railDividerLabels[seasonID] ?? "·")
                return cell
            case .upcomingDivider:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SeasonDividerCell.reuseID, for: indexPath) as! SeasonDividerCell
                cell.configureUpcoming()
                return cell
            case .upcoming(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: EpisodeCollectionCell.reuseID, for: indexPath) as! EpisodeCollectionCell
                if let episode = self.upcoming.first(where: { $0.id == id }) {
                    let art = (self.showDetail ?? self.detail)?.item.artwork
                    cell.configure(upcoming: episode, fallbackArt: art?.backdrop ?? art?.thumbnail ?? art?.poster)
                    cell.onFocused = { [weak self] focused in
                        guard let self, focused else { return }
                        self.clearPendingInitialFocus()
                        self.restoreInitialFocusScrollAfterUpdate()
                        // The pills stay on the season the card follows.
                        self.onEpisodeFocused?(self.episodeBeforeUpcoming)
                    }
                    cell.onPlay = { [weak self] in self?.onSelectUpcoming?(episode) }
                    cell.onShowDetails = cell.onPlay
                    cell.onFocusKind = { [weak self] kind in
                        guard let self else { return }
                        if kind == .thumb { self.lastThumbFocusTime = CACurrentMediaTime() }
                        self.focusedEpisodeKind = kind
                    }
                }
                return cell
            case .trailer(let id):
                // Trailers reuse the EpisodeCollectionCell so they match episodes
                // exactly (TVCardView thumbnail + sheen + frosted focus panel).
                let cell = cv.dequeueReusableCell(withReuseIdentifier: EpisodeCollectionCell.trailerReuseID, for: indexPath) as! EpisodeCollectionCell
                cell.onFocused = nil   // trailers don't drive season-pill tracking
                if let trailer = self.trailersByID[id] {
                    cell.configure(trailer: trailer)
                    cell.onPlay = { [weak self] in self?.onPlayTrailer?(trailer) }
                }
                return cell
            case .extra(let id):
                // Extras render exactly like trailers (same cell + playback path).
                let cell = cv.dequeueReusableCell(withReuseIdentifier: EpisodeCollectionCell.trailerReuseID, for: indexPath) as! EpisodeCollectionCell
                cell.onFocused = nil
                if let extra = self.extrasByID[id] {
                    cell.configure(trailer: extra)
                    cell.onPlay = { [weak self] in self?.onPlayTrailer?(extra) }
                }
                return cell
            case .collectionShelf:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: ShelfRowCell.reuseID, for: indexPath) as! ShelfRowCell
                let row = self.collectionRow
                self.configurePosterShelf(cell, section: .collection, title: row?.title ?? "",
                                          items: row?.members ?? [], trailing: row?.collection)
                cell.headerAlpha = indexPath.section == 0 ? self.firstHeaderAlpha : 1
                return cell
            case .relatedShelf:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: ShelfRowCell.reuseID, for: indexPath) as! ShelfRowCell
                self.configurePosterShelf(cell, section: .related, title: String(localized: "Related"),
                                          items: self.relatedItems, trailing: nil)
                cell.headerAlpha = indexPath.section == 0 ? self.firstHeaderAlpha : 1
                return cell
            case .cast(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: CastCollectionCell.reuseID, for: indexPath) as! CastCollectionCell
                if let e = self.castEntriesByID[id] { cell.configure(person: e.person, fallbackSubtitle: e.subtitle) }
                return cell
            case .about:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: AboutCollectionCell.reuseID, for: indexPath) as! AboutCollectionCell
                cell.onSelectSynopsis = { [weak self] d in self?.onSelectSynopsis?(d) }
                cell.onSelectAdvisory = { [weak self] a in self?.onSelectAdvisory?(a) }
                // About always describes the SHOW (show detail for episodes/seasons).
                if let d = self.showDetail ?? self.detail { cell.configure(detail: d) }
                return cell
            case .info:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: InfoColumnsCollectionCell.reuseID, for: indexPath) as! InfoColumnsCollectionCell
                if let d = self.detail { cell.configure(detail: d) }
                return cell
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard let self, kind == UICollectionView.elementKindSectionHeader,
                  self.sectionKinds.indices.contains(indexPath.section) else { return nil }
            let header = cv.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: BelowFoldSectionHeader.reuseID, for: indexPath) as! BelowFoldSectionHeader
            switch self.sectionKinds[indexPath.section] {
            case .trailers: header.configure(title: String(localized: "Trailers"))
            case .extras:  header.configure(title: String(localized: "Extras"))
            case .related: header.configure(title: String(localized: "Related"))
            case .cast:    header.configure(title: String(localized: "Cast & Crew"), baseline: BelowFoldSectionHeader.castBaseline)
            case .episodes: header.configure(title: self.singleSeasonTitle ?? "")
            case .collection, .about, .info: header.configure(title: "")
            }
            header.titleAlpha = indexPath.section == 0 && self.firstRowIsShelf ? self.firstHeaderAlpha : 1
            return header
        }
    }

    /// Both poster shelves (Collection, Related); every tile opens through `onShowRelatedDetails`.
    /// The content token hashes ratingKeys and watch state, so a refresh reloads only when a glyph moved.
    private func configurePosterShelf(_ cell: ShelfRowCell,
                                      section: BelowFoldSectionKind,
                                      title: String,
                                      items: [MediaItem],
                                      trailing: MediaItem?) {
        let tiles = items + (trailing.map { [$0] } ?? [])
        var hasher = Hasher()
        for tile in tiles {
            hasher.combine(tile.ref.itemID)
            hasher.combine(tile.userState.isPlayed)
            hasher.combine(tile.userState.viewOffset)
        }
        cell.cellProvider = { innerCV, ip in
            let poster = innerCV.dequeueReusableCell(withReuseIdentifier: PosterCell.reuseID, for: ip) as! PosterCell
            if ip.item < tiles.count {
                poster.configure(item: tiles[ip.item])
                poster.setCaption(MediaRowMetrics.showsPosterTitles ? PosterCaption.text(for: tiles[ip.item]) : nil)
            }
            return poster
        }
        let identity: (Int) -> String? = { tiles[safe: $0].map { "\($0.ref.providerID)|\($0.ref.itemID)" } }
        cell.tileIdentity = identity
        cell.liveIdentity = identity
        cell.onStale = { [weak self, weak cell] in
            guard let self, let cell else { return }
            if section == .collection {
                let row = self.collectionRow
                self.configurePosterShelf(cell, section: .collection, title: row?.title ?? "",
                                          items: row?.members ?? [], trailing: row?.collection)
            } else {
                self.configurePosterShelf(cell, section: .related, title: String(localized: "Related"),
                                          items: self.relatedItems, trailing: nil)
            }
        }
        cell.onSelect = { [weak self] idx in
            guard let self, idx < tiles.count else { return }
            self.onShowRelatedDetails?(tiles[idx])
        }
        cell.onWillDisplayItem = nil
        cell.onLongPressItem = nil
        cell.onOffsetChanged = { [weak self] offset in self?.shelfOffsets[section] = offset }
        // Rests under the collapsed metadata; the expand pull lands it on the margin.
        cell.headerTitle = title
        cell.configure(
            kind: .poster,
            realCount: tiles.count,
            hasSkeleton: false,
            contentToken: hasher.finalize(),
            initialOffset: shelfOffsets[section] ?? 0,
            panelOvershoot: (left: Self.rowLeading - MediaRowMetrics.rowLeading, right: 0),
            captionHeight: MediaRowMetrics.posterCaptionSpace
        )
    }

    // MARK: - Configure (fetch + populate)

    /// Load + render the below-fold for `item`. `detail` (if the chrome already
    /// fetched it) supplies cast without a second round-trip.
    func configure(item: MediaItem, detail: MediaItemDetail?) {
        pendingLateInitialFocus = nil
        loadToken &+= 1
        let token = loadToken
        configuredItem = item
        isLoadingEpisodes = false
        // A title not in the library has no server; its rows come in one by one.
        if let updates = MetadataOnlyBelowFold.updates(for: item, detail: detail) {
            Task { [weak self] in
                for await content in updates {
                    guard let self, self.loadToken == token else { return }
                    self.show(partial: content)
                }
                guard let self, self.loadToken == token else { return }
                self.loadRatings(token: token)
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let content = await self.loader.load(for: item, detail: detail)
            guard self.loadToken == token else { return }
            let hadRows = !self.sectionKinds.isEmpty
            self.ingest(content)
            self.applySnapshot()
            // The load can finish after the user entered the rail; don't move it under them.
            if self.focusedRowPath == nil {
                self.scrollToInitialEpisode(item: content.initialEpisode ?? item)
                self.retryEntryFocus(allowRowFallback: !hadRows)
            }
            self.loadRatings(token: token)
            self.loadUpcoming(token: token)
            // Chained after ingest, which would otherwise overwrite it with the partial detail.
            let advisory = await self.loader.loadAdvisory(for: item)
            guard self.loadToken == token, let advisory else { return }
            self.applyContentAdvisory(advisory)
        }
    }

    /// Shows what is known so far of a title not in the library. The row the user is in keeps its tiles
    /// and its place on screen, whatever arrives above it.
    func show(partial update: BelowFoldContent) {
        var content = update
        let hadRows = !sectionKinds.isEmpty
        let focused = focusedRowPath
        switch focused.flatMap({ sectionKinds[safe: $0.section] }) {
        case .cast:
            let people = cachedCastOrder.compactMap { entry in castEntriesByID[entry.0].map { (entry.0, $0.person) } }
            content.directors = people.filter { $0.0.hasPrefix("dir:") }.map(\.1)
            content.cast = people.filter { $0.0.hasPrefix("cast:") }.map(\.1)
        case .related:
            content.related = relatedItems
        default:
            break
        }
        let offsets = shelfOffsets
        ingest(content)
        if hadRows { shelfOffsets = offsets }
        applySnapshot(redrawing: true)
        if focused != nil {
            collectionView.keepFocusedCellInPlace()
        } else {
            retryEntryFocus(allowRowFallback: !hadRows)
        }
    }

    private func retryEntryFocus(allowRowFallback: Bool) {
        if offsetFocusReady != nil {
            if offsetLink == nil { handOffEntryFocusIfReady() }
            return
        }
        guard let ready = onLateInitialFocusReady else { return }
        if pendingInitialFocus != nil {
            guard prepareInitialFocusScroll() else { return }
        } else {
            guard allowRowFallback, !sectionKinds.isEmpty else { return }
            collectionView.layoutIfNeeded()
        }
        let request = offsetRequest
        ready()
        if offsetRequest == request { restoreInitialFocusScrollAfterUpdate() }
    }

    /// Patch the About cell with the rich advisory after it arrives, without a
    /// full snapshot rebuild (focus-preserving). No-op if About isn't present.
    private func applyContentAdvisory(_ advisory: ContentAdvisory) {
        guard detail != nil else { return }
        // Set on whichever detail the About card renders (show detail for
        // episodes/seasons, else the item detail).
        if showDetail != nil { showDetail?.contentAdvisory = advisory }
        else { detail?.contentAdvisory = advisory }
        var snapshot = dataSource.snapshot()
        guard snapshot.sectionIdentifiers.contains(.about) else { return }
        snapshot.reconfigureItems([.about])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    /// Adds the upcoming episodes to the rail once TMDB answers.
    private func loadUpcoming(token: UInt64) {
        guard let show = showDetail ?? detail, !cachedEpisodes.isEmpty else { return }
        Task { [weak self] in
            let next = await UpcomingEpisode.load(for: show)
            guard let self, self.loadToken == token else { return }
            let owned = Array(self.episodesByID.values)
            // A season's own page lists that season alone.
            let season = self.configuredItem?.kind == .season ? self.configuredItem?.seasonNumber : nil
            self.upcoming = next.excluding(owned).filter { season == nil || $0.season == season }
            let rail = Self.rail(self.cachedEpisodes, adding: self.upcoming, after: self.episodeBeforeUpcoming?.ref.itemID)
            guard rail != self.cachedEpisodes else { return }
            self.cachedEpisodes = rail
            self.applySnapshot()
        }
    }

    /// The last episode of the newest season in the rail, wherever the server puts its specials.
    private var episodeBeforeUpcoming: MediaItem? {
        let owned = cachedEpisodes.compactMap { item -> MediaItem? in
            if case let .episode(id) = item { episodesByID[id] } else { nil }
        }
        let newest = owned.compactMap(\.seasonNumber).max()
        return owned.last { $0.seasonNumber == newest }
    }

    /// The rail with `upcoming` behind its own divider, right after the episode `id`.
    static func rail(_ rail: [BelowFoldItem], adding upcoming: [UpcomingEpisode], after id: String?) -> [BelowFoldItem] {
        guard !upcoming.isEmpty, let id, let index = rail.firstIndex(of: .episode(id)) else { return rail }
        var rail = rail
        rail.insert(contentsOf: [.upcomingDivider] + upcoming.map { .upcoming($0.id) }, at: index + 1)
        return rail
    }

    /// A divider's width in the rail; nil for a card.
    private static func dividerWidth(_ item: BelowFoldItem) -> CGFloat? {
        switch item {
        case .seasonDivider: SeasonDividerCell.cardWidth
        case .upcomingDivider: SeasonDividerCell.upcomingWidth
        default: nil
        }
    }

    /// Merges the ratings Worker's scores into the About card's detail. The
    /// provider's own scores win per source.
    private func loadRatings(token: UInt64) {
        guard let target = showDetail ?? detail else { return }
        Task { [weak self] in
            let extra = await RatingsClient.shared.ratings(for: target)
            guard let self, self.loadToken == token, !extra.isEmpty else { return }
            if let current = self.showDetail?.ratings {
                self.showDetail?.ratings = MediaRating.ordered(current + extra)
            } else if let current = self.detail?.ratings {
                self.detail?.ratings = MediaRating.ordered(current + extra)
            }
            var snapshot = self.dataSource.snapshot()
            guard snapshot.sectionIdentifiers.contains(.about) else { return }
            snapshot.reconfigureItems([.about])
            await self.dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    /// Episodes-only load for the carousel-stable peek (per page) — skips the
    /// heavier cast/related fetch until expand.
    func configureEpisodesOnly(item: MediaItem) {
        pendingLateInitialFocus = nil
        loadToken &+= 1
        let token = loadToken
        // A different item: empty the rail now, so the previous show's
        // episodes never sit under this card while the fetch runs.
        let itemChanged = configuredItem?.ref != item.ref
        configuredItem = item
        isLoadingEpisodes = false
        let showRef: MediaItemRef?
        switch item.kind {
        case .show: showRef = item.ref
        case .episode: showRef = item.grandparentRef
        default: showRef = nil
        }
        guard let provider = MediaProviderRegistry.shared.provider(for: item.ref.providerID) else {
            ingestEpisodesOnly([]); applySnapshot(); return
        }
        if itemChanged { ingestEpisodesOnly([]); applySnapshot() }
        // A movie fetches nothing here, so its fade does not wait.
        isLoadingEpisodes = showRef != nil || item.kind == .season
        Task { [weak self] in
            // A standalone page's `configure` has already replaced this load.
            guard let self, self.loadToken == token else { return }
            // Fetched together: the rail's fade waits on both.
            async let target: MediaItem? = item.kind == .show
                ? EpisodePicker.resolvePlayTarget(for: item, provider: provider) : nil
            let eps: [MediaItem]
            if let showRef {
                eps = (try? await provider.allEpisodes(of: showRef)) ?? []
            } else if item.kind == .season {
                eps = (try? await provider.children(of: item.ref)) ?? []
            } else {
                eps = []
            }
            let playTarget = await target
            guard self.loadToken == token else { return }
            self.ingestEpisodesOnly(eps)
            self.applySnapshot()
            let initialEpisode = eps.first { $0.ref == playTarget?.ref }
            self.scrollToInitialEpisode(item: initialEpisode ?? item)
            self.isLoadingEpisodes = false
            // Realize the cells now, so the fade starts over a built rail.
            self.collectionView.layoutIfNeeded()
            let applied = self.onEpisodesApplied
            self.onEpisodesApplied = nil
            applied?()
        }
    }

    /// Re-reads the rail's watch state (#228) and reconfigures the same identifiers in place.
    /// A re-apply is an empty diff and never redraws; reconfiguring keeps focus.
    func refreshWatchState() {
        guard let item = configuredItem else { return }
        let showRef: MediaItemRef?
        switch item.kind {
        case .show: showRef = item.ref
        case .episode: showRef = item.grandparentRef
        default: showRef = nil
        }
        guard let provider = MediaProviderRegistry.shared.provider(for: item.ref.providerID) else { return }
        // Its own token, so it cannot cancel a `configure`; landing checks both.
        refreshToken &+= 1
        let refresh = refreshToken
        let load = loadToken
        // Nothing to repaint in the carousel-stable episodes-only phase
        // (`ingestEpisodesOnly` clears both), so skip /related and the
        // collection fetch. Read before the await: the stores can change under it.
        let hasShelves = collectionRow != nil || !cachedRelated.isEmpty
        Task { [weak self] in
            guard let self else { return }
            let eps: [MediaItem]
            if let showRef {
                eps = (try? await provider.allEpisodes(of: showRef)) ?? []
            } else if item.kind == .season {
                eps = (try? await provider.children(of: item.ref)) ?? []
            } else {
                eps = []
            }
            guard self.refreshToken == refresh, self.loadToken == load else { return }
            if !eps.isEmpty { self.applyRefreshedEpisodes(eps) }
            // Collection and Related tiles carry watch glyphs too. Same call
            // and same kinds as the loader's collection row; it runs after the
            // rail repaint so the rail never waits on a second GET.
            guard hasShelves, item.kind == .movie || item.kind == .show,
                  let fresh = try? await provider.related(for: item.ref, kind: item.kind),
                  self.refreshToken == refresh, self.loadToken == load else { return }
            self.applyRefreshedShelves(fresh)
        }
    }

    private var refreshToken: UInt64 = 0

    /// Reconfigures the two shelf cells in place with refreshed items; only watch state is news.
    // ponytail: a refresh never adds or removes a row, so a collection or
    // Related row that appears or empties between load and refresh waits for
    // the next open; insert/delete with a focus hand-off if that ever matters.
    private func applyRefreshedShelves(_ fresh: RelatedContent) {
        var snapshot = dataSource.snapshot()
        let present = snapshot.itemIdentifiers
        var targets: [BelowFoldItem] = []
        if present.contains(.collectionShelf), let row = collectionRow,
           let members = fresh.collection?.members, !members.isEmpty {
            collectionRow = CollectionRow(title: row.title, members: members, collection: row.collection)
            targets.append(.collectionShelf)
        }
        if present.contains(.relatedShelf), !fresh.items.isEmpty {
            relatedItems = fresh.items
            targets.append(.relatedShelf)
        }
        guard !targets.isEmpty else { return }
        snapshot.reconfigureItems(targets)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    /// Swap freshly-fetched episodes into the lookup and reconfigure only the
    /// identifiers whose content actually changed.
    private func applyRefreshedEpisodes(_ episodes: [MediaItem]) {
        var changed: [BelowFoldItem] = []
        for episode in Self.uniqueEpisodes(episodes) {
            let id = episode.ref.itemID
            guard let existing = episodesByID[id] else { continue }
            guard existing != episode else { continue }
            episodesByID[id] = episode
            changed.append(.episode(id))
        }
        // An episode the server no longer lists was deleted: animate it out of the rail.
        let fresh = Set(episodes.map(\.ref.itemID))
        let gone = Set(episodesByID.keys).subtracting(fresh)
        var snapshot = dataSource.snapshot()
        var entryChanged = false
        if !gone.isEmpty {
            let pruned = Self.prunedRail(cachedEpisodes, removing: gone)
            let dropped = Set(cachedEpisodes).subtracting(pruned)
            if let target = pendingInitialFocus,
               let episode = dataSource.itemIdentifier(for: target) {
                let updatedTarget = pruned.firstIndex(of: episode).map { IndexPath(item: $0, section: target.section) }
                if updatedTarget != target {
                    pendingInitialFocus = updatedTarget
                    pendingInitialScroll = updatedTarget
                    pendingLateInitialFocus = nil
                    currentSeasonFirstEpisode = updatedTarget
                    entryChanged = true
                }
            }
            gone.forEach { episodesByID[$0] = nil }
            cachedEpisodes = pruned
            snapshot.deleteItems(Array(dropped.intersection(snapshot.itemIdentifiers)))
        }
        // Only reconfigure identifiers the snapshot still holds — a refresh can
        // land after the rail has been re-configured for a different show.
        let present = Set(snapshot.itemIdentifiers)
        let targets = changed.filter { present.contains($0) }
        guard !targets.isEmpty || !gone.isEmpty else { return }
        if !targets.isEmpty { snapshot.reconfigureItems(targets) }
        let load = loadToken
        let request = offsetRequest
        dataSource.apply(snapshot, animatingDifferences: !gone.isEmpty) { [weak self] in
            guard entryChanged, let self, self.loadToken == load, self.offsetRequest == request else { return }
            self.collectionView.layoutIfNeeded()
            self.positionInitialEpisodeIfReady()
            self.retryEntryFocus(allowRowFallback: true)
        }
    }

    /// A server can list an episode twice (RIVULET-4O, RIVULET-EQ) and snapshot identifiers
    /// must be unique. The first copy wins, so load and refresh agree.
    static func uniqueEpisodes(_ episodes: [MediaItem]) -> [MediaItem] {
        var ids: Set<String> = []
        return episodes.filter { ids.insert($0.ref.itemID).inserted }
    }

    /// The rail without the given episodes; a season divider left with no episode after it goes too.
    static func prunedRail(_ rail: [BelowFoldItem], removing gone: Set<String>) -> [BelowFoldItem] {
        let kept = rail.filter { if case let .episode(id) = $0 { return !gone.contains(id) } else { return true } }
        return kept.enumerated().compactMap { index, item in
            guard case .seasonDivider = item else { return item }
            let next = kept.dropFirst(index + 1).first
            if case .episode = next, index > 0 { return item }
            return nil
        }
    }

    private func ingestEpisodesOnly(_ episodes: [MediaItem]) {
        // Match the full-ingest label format: a multi-season show shows "S01E01"
        // prefixes, not "Episode N". (Derived from the episodes themselves since
        // the lighter peek load doesn't fetch the seasons list.)
        multiSeason = Set(episodes.compactMap { $0.seasonNumber }).count > 1
        episodesByID = Dictionary(episodes.map { ($0.ref.itemID, $0) }, uniquingKeysWith: { a, _ in a })
        cachedEpisodes = buildRailItems(from: episodes)
        // Cast/related/about are loaded only on expand.
        upcoming = []
        trailersByID = [:]; extrasByID = [:]; castEntriesByID = [:]
        cachedTrailers = []; cachedExtras = []; cachedRelated = []; cachedCastOrder = []
        collectionRow = nil; shelfOffsets = [:]
        detail = nil
    }

    private var focusedRowPath: IndexPath? {
        guard let focused = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem as? UIView else { return nil }
        return collectionView.ownedCell(containing: focused)?.indexPath
    }

    private func ingest(_ content: BelowFoldContent) {
        let focusedEpisodeID: String?
        if let path = focusedRowPath,
           case let .episode(id) = dataSource.itemIdentifier(for: path) {
            focusedEpisodeID = id
        } else {
            focusedEpisodeID = nil
        }
        detail = content.detail
        showDetail = content.showDetail
        upcoming = []
        multiSeason = content.seasons.count > 1
        singleSeasonTitle = content.seasons.count == 1 ? SeasonPillView.seasonLabel(for: content.seasons[0]) : nil
        episodesByID = Dictionary(content.episodes.map { ($0.ref.itemID, $0) }, uniquingKeysWith: { a, _ in a })
        trailersByID = Dictionary(content.trailers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        extrasByID = Dictionary(content.extras.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var entries: [String: CastEntry] = [:]
        cachedCastOrder = []
        // Two credits can share an identifier, which trips the snapshot's uniqueness
        // assertion (RIVULET-4R). First occurrence wins.
        var seenCastIDs = Set<String>()
        for d in content.directors {
            let id = "dir:\(d.id)"
            guard seenCastIDs.insert(id).inserted else { continue }
            entries[id] = CastEntry(person: d, subtitle: String(localized: "Director"))
            cachedCastOrder.append((id, .cast(id)))
        }
        for c in content.cast {
            let id = "cast:\(c.id)"
            guard seenCastIDs.insert(id).inserted else { continue }
            entries[id] = CastEntry(person: c, subtitle: c.role)
            cachedCastOrder.append((id, .cast(id)))
        }
        castEntriesByID = entries
        cachedEpisodes = buildRailItems(from: content.episodes)
        cachedTrailers = content.trailers.map { BelowFoldItem.trailer($0.id) }
        cachedExtras = content.extras.map { BelowFoldItem.extra($0.id) }
        relatedItems = content.related
        cachedRelated = content.related.isEmpty ? [] : [BelowFoldItem.relatedShelf]
        collectionRow = content.collection
        shelfOffsets = [:]

        // The focused episode can already be in a different season when the full load arrives.
        let focusedSeasonIndex = focusedEpisodeID
            .flatMap { episodesByID[$0]?.parentRef }
            .flatMap { ref in content.seasons.firstIndex(where: { $0.ref == ref }) }
        let selectedSeasonIndex = focusedSeasonIndex ?? content.selectedSeason
            .flatMap { sel in content.seasons.firstIndex(where: { $0.ref.itemID == sel.ref.itemID }) } ?? 0
        onSeasonsLoaded?(content.seasons, selectedSeasonIndex)
    }

    /// Build the flat rail: the episodes, with a season divider inserted at each
    /// boundary. A single-season rail gets none — the divider marks a
    /// transition, and with one season there is nothing to transition from.
    private func buildRailItems(from allEpisodes: [MediaItem]) -> [BelowFoldItem] {
        let episodes = Self.uniqueEpisodes(allEpisodes)
        let seasonIDs = Set(episodes.compactMap { $0.parentRef?.itemID })
        guard seasonIDs.count > 1 else {
            railDividerLabels = [:]
            return episodes.map { .episode($0.ref.itemID) }
        }
        var items: [BelowFoldItem] = []
        var labels: [String: String] = [:]
        var prevSeasonID: String?
        var seen: Set<String> = []
        for ep in episodes {
            if let sid = ep.parentRef?.itemID {
                if let prev = prevSeasonID, prev != sid, !seen.contains(sid) {
                    labels[sid] = Self.dividerLabel(for: ep)
                    items.append(.seasonDivider(sid))
                    seen.insert(sid)
                }
                prevSeasonID = sid
            }
            items.append(.episode(ep.ref.itemID))
        }
        railDividerLabels = labels
        return items
    }

    private static func dividerLabel(for episode: MediaItem) -> String {
        guard let n = episode.seasonNumber else { return "·" }
        return n == 0 ? String(localized: "SP") : String(localized: "S\(n)")
    }

    /// season ref itemID → chip label ("S3" / "SP"), for the divider cells.
    private var railDividerLabels: [String: String] = [:]

    /// The flat rail's items: episodes, season dividers, then what's upcoming.
    private var cachedEpisodes: [BelowFoldItem] = []
    private var cachedTrailers: [BelowFoldItem] = []
    private var cachedExtras: [BelowFoldItem] = []
    private var cachedRelated: [BelowFoldItem] = []
    /// Ordered Related items backing the shelf (index == shelf tile index).
    private var relatedItems: [MediaItem] = []
    /// The collection row (Plex's hub title, members, optional trailing
    /// collection tile). nil or no members: no row.
    private var collectionRow: CollectionRow?
    /// Each poster shelf's resting horizontal offset, so a content reload or
    /// a reused host cell does not throw the row back to its first tile.
    private var shelfOffsets: [BelowFoldSectionKind: CGFloat] = [:]
    private var cachedCastOrder: [(String, BelowFoldItem)] = []

    /// `redrawing` also repaints the rows that were there: their identifiers don't change with their content.
    private func applySnapshot(redrawing: Bool = false) {
        let shown = redrawing ? Set(dataSource.snapshot().itemIdentifiers) : []
        var snapshot = NSDiffableDataSourceSnapshot<BelowFoldSectionKind, BelowFoldItem>()
        sectionKinds = []
        func add(_ kind: BelowFoldSectionKind, _ items: [BelowFoldItem]) {
            snapshot.appendSections([kind]); snapshot.appendItems(items, toSection: kind); sectionKinds.append(kind)
        }
        // TV-show order, minus whatever's absent. The FIRST section (Episodes for
        // shows, Trailers for movies) is the primary peek row (gets the big peek
        // inset in makeLayout). Related is always a normal row below Trailers.
        if !cachedEpisodes.isEmpty { add(.episodes, cachedEpisodes) }
        if !cachedTrailers.isEmpty { add(.trailers, cachedTrailers) }
        if !cachedExtras.isEmpty { add(.extras, cachedExtras) }
        if let row = collectionRow, !row.members.isEmpty { add(.collection, [.collectionShelf]) }
        if !cachedRelated.isEmpty { add(.related, cachedRelated) }
        if !cachedCastOrder.isEmpty { add(.cast, cachedCastOrder.map { $0.1 }) }
        // About + Information/Languages/Accessibility — only when the full detail
        // is present (the episodes-only peek load has no detail).
        if detail != nil {
            add(.about, [.about])
            add(.info, [.info])
        }
        if redrawing { snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(shown.contains)) }
        dataSource.apply(snapshot, animatingDifferences: false)
        syncDetailsTop()
        // The primary peek row is section 0 (when any content exists). Drives the
        // focus-scroll "top section" logic for episodes OR a movie's related row.
        collectionView.topSectionIndex = sectionKinds.isEmpty ? nil : 0
    }

    /// Scrolls the rail to the season's first episode, as Apple's does on pill focus. Focus stays put.
    func scrollEpisodesToSeason(seasonRefID: String) {
        guard let epSection = sectionKinds.firstIndex(of: .episodes) else { return }
        guard let itemIdx = cachedEpisodes.firstIndex(where: {
            if case let .episode(id) = $0, let ep = episodesByID[id] {
                return ep.parentRef?.itemID == seasonRefID
            }
            return false
        }) else { return }
        scrollOrthogonalEpisodes(toItem: itemIdx, epSection: epSection, animated: true)
    }

    /// Targets the item's own episode (a season's first), positioned in `layoutSubviews` before first render.
    func scrollToInitialEpisode(item: MediaItem) {
        clearPendingInitialFocus()
        currentSeasonFirstEpisode = nil
        guard let epSection = sectionKinds.firstIndex(of: .episodes) else { return }
        let targetIdx: Int?
        switch item.kind {
        case .episode:
            targetIdx = cachedEpisodes.firstIndex(where: {
                if case let .episode(id) = $0 { return id == item.ref.itemID }
                return false
            })
        case .season:
            targetIdx = cachedEpisodes.firstIndex(where: {
                if case let .episode(id) = $0, let ep = episodesByID[id] {
                    return ep.parentRef?.itemID == item.ref.itemID
                }
                return false
            })
        case .show:
            targetIdx = cachedEpisodes.firstIndex(where: {
                if case .episode = $0 { return true }
                return false
            })
        default:
            return
        }
        guard let idx = targetIdx else { return }
        let target = IndexPath(item: idx, section: epSection)
        pendingInitialScroll = target
        // Land focus here on the first Down into the rail (else the engine focuses
        // item 0 and scrolls back, undoing this).
        pendingInitialFocus = target
        currentSeasonFirstEpisode = target
        // Position within this layout pass so the rail is already there on the
        // first render. If the orthogonal scroller isn't built yet, layoutSubviews
        // retries each pass until it is — always before the frame is shown.
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Drive the orthogonal episode scroller's contentOffset.x to a given episode.
    /// Returns false if the scroller doesn't exist yet (caller may retry).
    @discardableResult
    private func scrollOrthogonalEpisodes(toItem itemIdx: Int, epSection: Int, animated: Bool) -> Bool {
        // Remember this as the Down-from-pills focus target.
        currentSeasonFirstEpisode = IndexPath(item: itemIdx, section: epSection)

        // An orthogonal compositional section scrolls in its OWN embedded scroll
        // view, which `collectionView.scrollToItem` does not drive. Drive that
        // scroller's contentOffset.x directly.
        guard let scroller = orthogonalScrollView(forSection: epSection) else { return false }

        // The section's leading inset is the scroller's contentInset, so its
        // natural resting offset is -contentInset.left (NOT 0).
        let base = -scroller.contentInset.left
        let layout = collectionView.collectionViewLayout
        let delta: CGFloat
        if let attrTarget = layout.layoutAttributesForItem(at: IndexPath(item: itemIdx, section: epSection)),
           let attrFirst = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: epSection)) {
            delta = attrTarget.frame.minX - attrFirst.frame.minX
        } else {
            // Fallback for when the attributes aren't built yet. It cannot assume
            // a fixed pitch any more: the rail mixes episode cards with slimmer
            // dividers, so sum the actual widths up to the target.
            delta = cachedEpisodes.prefix(itemIdx).reduce(CGFloat(0)) { acc, railItem in
                acc + (Self.dividerWidth(railItem) ?? Self.episodeWidth) + Self.episodeGap
            }
        }
        let maxX = max(base, scroller.contentSize.width - scroller.bounds.width + scroller.contentInset.right)
        let clampedX = min(max(base, base + delta), maxX)
        scroller.setContentOffset(CGPoint(x: clampedX, y: scroller.contentOffset.y), animated: animated)
        return true
    }

    /// The embedded UIScrollView backing an orthogonal compositional section.
    /// Found via a currently-visible cell in that section (walk up to the nearest
    /// UIScrollView that isn't the collection view itself).
    private func orthogonalScrollView(forSection section: Int) -> UIScrollView? {
        guard let ip = collectionView.indexPathsForVisibleItems.first(where: { $0.section == section }),
              let cell = collectionView.cellForItem(at: ip) else { return nil }
        var v: UIView? = cell.superview
        while let cur = v {
            if let sv = cur as? UIScrollView, sv !== collectionView { return sv }
            v = cur.superview
        }
        return nil
    }

    func resetScroll() {
        cancelSlide()
        collectionView.setContentOffset(CGPoint(x: 0, y: -detailsTopY), animated: false)
    }

    private static let logoTop = ExpandedDetailContainerView.smallLogoTop
    /// The first row's title fades in with the scroll, as the pills do: Apple's hero shows the row without it
    /// (trailers, a one-season show's episodes, Related).
    var firstHeaderAlpha: CGFloat = 0 {
        didSet {
            let first = IndexPath(item: 0, section: 0)
            (collectionView.cellForItem(at: first) as? ShelfRowCell)?.headerAlpha = firstHeaderAlpha
            guard firstRowIsShelf else { return }
            (collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader,
                                              at: first) as? BelowFoldSectionHeader)?.titleAlpha = firstHeaderAlpha
        }
    }
    /// A titled row leads the page: a movie's trailers or extras, or a one-season show's episodes.
    private var firstRowIsShelf: Bool {
        sectionKinds.first.map(isTitledShelf) ?? false
    }

    private func isTitledShelf(_ kind: BelowFoldSectionKind) -> Bool {
        switch kind {
        case .trailers, .extras: return true
        case .episodes: return singleSeasonTitle != nil
        default: return false
        }
    }

    /// The small logo's fitted height, up to 100. Apple's rows follow the logo's bottom edge.
    var logoHeight: CGFloat = 100 {
        didSet { if logoHeight != oldValue { syncDetailsTop() } }
    }

    /// The season pills' top under a logo this tall (measured on device, tvOS 27: 63 below the logo).
    static func seasonPillTop(logoHeight: CGFloat) -> CGFloat { logoTop + logoHeight + 63 }

    /// Screen-y of the first row's frame top in details, and the collection's contentInset.top,
    /// so the focus engine lands the focused top row here. Measured against the Apple TV app on
    /// device (tvOS 27): episode art 95.5 under the pills, a movie's trailer art 134 under the logo
    /// with its header between. A card frame carries half the focus growth above its art.
    var detailsTopY: CGFloat {
        let reserve = MediaRowMetrics.focusGrowth / 2
        switch sectionKinds.first {
        case .trailers?, .extras?:
            return Self.logoTop + logoHeight + 134 - reserve
        case .episodes? where singleSeasonTitle != nil:
            return Self.logoTop + logoHeight + 134 - reserve
        case .episodes?, nil:
            return Self.seasonPillTop(logoHeight: logoHeight) + 95.5 - reserve
        case .related?, .collection?:
            // Apple's posters rest 171 under the logo (Napoleon, 1997); ours sit 15 under the row's frame.
            return Self.logoTop + logoHeight + 171 - 15
        default:
            // Cast or About first: Apple always leads with trailers or Related, so nothing to measure.
            return Self.logoTop + logoHeight + 64 + 96 - reserve
        }
    }

    private var primaryPosterFocusInset: CGFloat {
        switch sectionKinds.first {
        case .related?, .collection?:
            // The nested flow layout centers poster cells in the shelf's vertical focus padding.
            MediaRowMetrics.focusGrowthPadding / 2
        default: 0
        }
    }

    /// The `onScroll` value at the details rest, where the pills sit at their resting Y.
    var detailsRestOff: CGFloat { max(0, detailsTravel(topInset: detailsTopY, posterInset: primaryPosterFocusInset)) }

    private func detailsTravel(topInset: CGFloat, posterInset: CGFloat) -> CGFloat {
        bounds.height - Self.episodePeek - topInset + posterInset
    }

    /// False until a load lands: Down must not slide into an empty page, where focus has nowhere to go.
    var hasRows: Bool { !sectionKinds.isEmpty }

    /// Whether focus is on the episodes (top) row vs a lower section. Drives the
    /// Up handler: episodes → pills; lower section → let the engine move up.
    var focusIsOnEpisodes: Bool { collectionView.focusedCellIsTopSection }
    /// Same-press guard for the thumb-to-pills lift; also covers description to thumb,
    /// which `episodesJustTookFocus` misses.
    var episodeThumbJustTookFocus: Bool { CACurrentMediaTime() - lastThumbFocusTime < 0.06 }
    /// True while focus is on an episode description (vs a thumb). The VC uses
    /// this to redirect Left/Right to the adjacent episode's thumb.
    var episodeDescriptionFocused: Bool { collectionView.focusedViewIsEpisodeDescription }
    /// One-shot preferred-focus override: the engine focuses this episode cell's
    /// thumb on the next focus update (used for the description→adjacent-thumb
    /// redirect). Cleared by the caller after the update.
    private var armedEpisodeFocusIndexPath: IndexPath?

    /// Arm focus on the episode thumb adjacent (Left/Right) to the focused
    /// description, and reveal it in the orthogonal row. The VC then triggers the
    /// focus update. Returns false if there's no adjacent episode.
    func armAdjacentEpisodeThumb(forward: Bool) -> Bool {
        guard let epSection = sectionKinds.firstIndex(of: .episodes),
              let current = collectionView.focusedEpisodeIndexPath,
              current.section == epSection else { return false }
        let count = collectionView.numberOfItems(inSection: epSection)
        // Step OVER dividers. They occupy rail indices but are not focus
        // stops, so a bare ±1 would arm focus on one and the update would land
        // nowhere.
        func isDivider(_ i: Int) -> Bool {
            cachedEpisodes.indices.contains(i) && Self.dividerWidth(cachedEpisodes[i]) != nil
        }
        var targetItem = current.item + (forward ? 1 : -1)
        while isDivider(targetItem) { targetItem += forward ? 1 : -1 }
        guard targetItem >= 0, targetItem < count else { return false }
        armedEpisodeFocusIndexPath = IndexPath(item: targetItem, section: epSection)
        // The engine scrolls the row; an off-screen target shows a slight catch-up beat.
        return true
    }

    /// Clear the one-shot armed target after the focus update has run.
    func clearArmedEpisodeFocus() { armedEpisodeFocusIndexPath = nil }

    /// True briefly after focus first lands on the episodes row — used to gate the
    /// episodes→pills jump against the same-press arrival from a lower row.
    var episodesJustTookFocus: Bool { collectionView.topSectionJustTookFocus }

    /// Slides the episodes up to the details top on the display link (see `offsetLink`).
    func slideToDetailsTop(animated: Bool, travelDistance: CGFloat? = nil, onReadyForFocus: (() -> Void)? = nil,
                           completion: (() -> Void)? = nil) {
        // Scroll so the first episode lands at detailsTopY — which is the focus
        // engine's preferred position (contentInset.top == detailsTopY), so
        // focus entry and the slide share the same target.
        animateOffsetY(to: .details, animated: animated, travelDistance: travelDistance,
                       onReadyForFocus: onReadyForFocus, completion: completion)
    }

    /// Reverse of slideToDetailsTop: slide the episodes back down to the hero
    /// peek rest (drives the reverse choreography). Completion fires at the end.
    func slideToHeroRest(animated: Bool, travelDistance: CGFloat? = nil, completion: (() -> Void)? = nil) {
        collectionView.cancelFocusScroll()
        animateOffsetY(to: .hero, animated: animated, travelDistance: travelDistance, completion: completion)
    }

    // MARK: - One-clock vertical scroll (CADisplayLink)

    // UIView.animate on contentOffset fires scrollViewDidScroll once (traced), so the
    // hero fade would snap. Setting it per frame keeps the slide and fade on one clock.
    private enum SlideDestination { case details, hero }

    private func slideTargetY(_ destination: SlideDestination, topInset: CGFloat, posterInset: CGFloat) -> CGFloat {
        switch destination {
        case .details: max(0, detailsTravel(topInset: topInset, posterInset: posterInset) - topInset)
        case .hero: -topInset
        }
    }

    private var offsetDestination: SlideDestination = .details
    private var offsetLink: CADisplayLink?
    private var offsetMotion: DetailScrollMotion?
    private var offsetMotionScale: Double = 1
    private var offsetRequest: UInt = 0
    private var offsetCompletion: (() -> Void)?
    private var offsetFocusReady: (() -> Void)?
    private weak var initialFocusScroller: UIScrollView?
    private var initialFocusScrollWasEnabled = false

    private func handOffEntryFocusIfReady() {
        guard let ready = offsetFocusReady, prepareInitialFocusScroll() else { return }
        offsetFocusReady = nil
        let request = offsetRequest
        ready()
        if offsetRequest == request, offsetLink == nil {
            restoreInitialFocusScrollAfterUpdate()
        }
    }

    private func prepareInitialFocusScroll() -> Bool {
        guard let target = pendingInitialFocus else { return true }
        guard realizedFocusTarget(target, in: collectionView) != nil else {
            pendingLateInitialFocus = target
            return false
        }
        pendingLateInitialFocus = nil
        guard initialFocusScroller == nil,
              let scroller = orthogonalScrollView(forSection: target.section) else { return true }
        initialFocusScroller = scroller
        initialFocusScrollWasEnabled = scroller.isScrollEnabled
        // The initial episode is already aligned. Suppress UIKit's second horizontal landing
        // until this focus update returns, then ordinary rail navigation resumes.
        scroller.isScrollEnabled = false
        return true
    }

    private func restoreInitialFocusScroll() {
        initialFocusScroller?.isScrollEnabled = initialFocusScrollWasEnabled
        initialFocusScroller = nil
    }

    private func restoreInitialFocusScrollAfterUpdate() {
        guard initialFocusScroller != nil else { return }
        let request = offsetRequest
        DispatchQueue.main.async { [weak self] in
            guard let self, self.offsetRequest == request else { return }
            self.restoreInitialFocusScroll()
        }
    }

    private func setOffsetY(_ y: CGFloat) {
        collectionView.contentOffset.y = y
    }

    private func retryEntryFocusAtRest(request: UInt) {
        guard offsetRequest == request, collectionView.focusedEpisodeIndexPath == nil else { return }
        retryEntryFocus(allowRowFallback: true)
    }

    private func animateOffsetY(to destination: SlideDestination, animated: Bool, travelDistance: CGFloat?,
                                onReadyForFocus: (() -> Void)? = nil,
                                completion: (() -> Void)?) {
        let targetY = slideTargetY(destination, topInset: detailsTopY, posterInset: primaryPosterFocusInset)
        restoreInitialFocusScroll()
        guard animated else {
            cancelSlide()
            let request = offsetRequest
            setOffsetY(targetY)
            guard offsetRequest == request else { return }
            offsetFocusReady = onReadyForFocus
            handOffEntryFocusIfReady()
            guard offsetRequest == request else { return }
            if destination == .details, onReadyForFocus != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.retryEntryFocusAtRest(request: request)
                }
            }
            completion?()
            return
        }
        offsetRequest &+= 1
        pendingLateInitialFocus = nil
        offsetDestination = destination
        offsetCompletion = completion
        offsetFocusReady = onReadyForFocus
        if offsetLink != nil {
            offsetMotion?.target = Double(targetY) * offsetMotionScale
            return
        }
        collectionView.cancelFocusScroll()
        collectionView.isScrollEnabled = false
        // The driver measures outer hero travel; primary artwork has a shorter geometric path.
        let heroTravel = max(1, travelDistance ?? detailsRestOff)
        let railTravel = max(1, detailsRestOff)
        offsetMotionScale = Double(heroTravel / railTravel)
        offsetMotion = DetailScrollMotion(position: Double(collectionView.contentOffset.y) * offsetMotionScale,
                                          target: Double(targetY) * offsetMotionScale, time: CACurrentMediaTime())
        let link = CADisplayLink(target: self, selector: #selector(stepOffset))
        link.add(to: .main, forMode: .common)
        offsetLink = link
    }

    @objc private func stepOffset(_ link: CADisplayLink) {
        advanceSlide(at: CACurrentMediaTime())
    }

    func advanceSlide(at time: CFTimeInterval) {
        guard let link = offsetLink, var motion = offsetMotion else { return }
        let request = offsetRequest
        let finished = motion.advance(at: time)
        offsetMotion = motion
        let scale = max(1, traitCollection.displayScale)
        let position = CGFloat(motion.position / offsetMotionScale)
        setOffsetY(finished ? CGFloat(motion.target / offsetMotionScale) : (position * scale).rounded() / scale)
        guard offsetLink === link, offsetRequest == request else { return }
        let remaining = abs(motion.target - motion.position) / offsetMotionScale
        let focusRoom = max(0, bounds.height - detailsTopY - max(EpisodeCell.thumbHeight, EpisodeCell.trailerThumbHeight))
        if remaining <= Double(focusRoom) {
            handOffEntryFocusIfReady()
            guard offsetLink === link, offsetRequest == request else { return }
        }
        guard finished else { return }
        stopSlideAnimation()
        restoreInitialFocusScroll()
        collectionView.isScrollEnabled = true
        let done = offsetCompletion
        offsetCompletion = nil
        if offsetDestination == .details { retryEntryFocusAtRest(request: request) }
        guard offsetRequest == request else { return }
        done?()
    }

    // A reset or replacement must not hand focus to the superseded destination.
    private func cancelSlide() {
        offsetRequest &+= 1
        stopSlideAnimation()
        offsetCompletion = nil
        offsetFocusReady = nil
        pendingLateInitialFocus = nil
        restoreInitialFocusScroll()
        collectionView.cancelFocusScroll()
        collectionView.isScrollEnabled = true
    }

    private func stopSlideAnimation() {
        offsetLink?.invalidate()
        offsetLink = nil
        offsetMotion = nil
    }

    deinit { offsetLink?.invalidate() }

    // MARK: - Season-pill → episodes focus entry

    /// Where Down from the pills lands, updated on each pill scroll.
    private var currentSeasonFirstEpisode: IndexPath?
    /// Armed (by the Down-from-pills handler) only for the synchronous focus
    /// update, so normal episode navigation still uses the remembered index path.
    var pillEntryArmed = false
    /// The carousel item's episode, positioned in `layoutSubviews` before first
    /// render so the rail opens on the right season with no visible scroll.
    private var pendingInitialScroll: IndexPath?
    /// One-shot: the episode the first Down-into-rail should focus (the carousel
    /// item's), so the engine doesn't focus item 0 and scroll the rail back.
    /// Cleared once focus lands on an episode.
    private var pendingInitialFocus: IndexPath?
    private var pendingLateInitialFocus: IndexPath?

    func clearPendingInitialFocus() {
        pendingInitialScroll = nil
        pendingInitialFocus = nil
        pendingLateInitialFocus = nil
    }

    // MARK: - Header lift

    /// Apple's Trailers title rises 13 over a focused card under it (measured on device, tvOS 27).
    private static let headerLift: CGFloat = 13
    private weak var liftedHeader: BelowFoldSectionHeader?

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        updateHeaderLift(focused: context.nextFocusedView, coordinator: coordinator)
    }

    /// Lifts a card rail's header while the focused card sits under its text, as the Apple TV app does.
    private func updateHeaderLift(focused: UIView?, coordinator: UIFocusAnimationCoordinator) {
        var header: BelowFoldSectionHeader?
        var overlaps = false
        if let focused, focused.isDescendant(of: collectionView),
           let cell = sequence(first: focused, next: \.superview).first(where: { $0 is UICollectionViewCell }) as? UICollectionViewCell,
           let path = collectionView.indexPath(for: cell),
           sectionKinds.indices.contains(path.section),
           isTitledShelf(sectionKinds[path.section]) {
            header = collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader,
                                                      at: IndexPath(item: 0, section: path.section)) as? BelowFoldSectionHeader
            if let header {
                let tile = focused.convert(focused.bounds, to: header)
                let text = header.textFrame
                overlaps = tile.minX < text.maxX && tile.maxX > text.minX
            }
        }
        if let old = liftedHeader, old !== header {
            coordinator.addCoordinatedAnimations({ old.lift = 0 }, completion: nil)
        }
        liftedHeader = header
        guard let header else { return }
        let lift = overlaps ? Self.headerLift : 0
        guard header.lift != lift else { return }
        coordinator.addCoordinatedAnimations({ header.lift = lift }, completion: nil)
    }

    // MARK: - UICollectionViewDelegate

    /// Episode and trailer cells are unfocusable so the engine targets their thumb
    /// (and an episode's description) directly.
    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        switch dataSource.itemIdentifier(for: indexPath) {
        case .episode, .upcoming, .trailer, .extra: return false
        // Same answer for a different reason: the others defer to focusable
        // subviews, the divider has none and is never a focus stop at all.
        case .seasonDivider, .upcomingDivider: return false
        // The footer's three columns are the focus stops, not the cell.
        case .info: return false
        default: return true
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // Cast / crew cell Select → open the person detail page.
        if case let .cast(id) = dataSource.itemIdentifier(for: indexPath),
           let entry = castEntriesByID[id] {
            onSelectPerson?(entry.person)
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === collectionView else { return }
        guard offsetLink == nil else { return }
        targetContentOffset.pointee = collectionView.focusScrollTarget(proposed: targetContentOffset.pointee)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === collectionView else { return }
        collectionView.endFocusDragging(willDecelerate: decelerate)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === collectionView else { return }
        collectionView.finishFocusScroll()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === collectionView else { return }
        collectionView.finishFocusScroll()
    }

    private var scrollOffsetFromHero: CGFloat {
        max(0, collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView, !isSyncingDetailsTop else { return }
        onScroll?(scrollOffsetFromHero)
    }

    func setLowerRowsOffset(_ offset: CGFloat) {
        guard offset != lowerRowsOffset else { return }
        lowerRowsOffset = offset
        for cell in collectionView.visibleCells {
            guard let indexPath = collectionView.indexPath(for: cell) else { continue }
            cell.transform = lowerRowTransform(for: indexPath)
        }
        let kind = UICollectionView.elementKindSectionHeader
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
            collectionView.supplementaryView(forElementKind: kind, at: indexPath)?.transform =
                CGAffineTransform(translationX: 0, y: lowerRowsOffset)
        }
    }

    private func lowerRowTransform(for indexPath: IndexPath) -> CGAffineTransform {
        guard indexPath.section > 0 else { return .identity }
        return CGAffineTransform(translationX: 0, y: lowerRowsOffset)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        cell.transform = lowerRowTransform(for: indexPath)
        guard pendingInitialScroll?.section == indexPath.section || pendingLateInitialFocus == indexPath else { return }
        let token = loadToken
        let request = offsetRequest
        // Updating scroll or focus here would re-enter UIKit while it is displaying the cell.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadToken == token, self.offsetRequest == request else { return }
            if self.pendingInitialScroll?.section == indexPath.section {
                self.positionInitialEpisodeIfReady()
            }
            guard self.pendingLateInitialFocus == indexPath, self.pendingInitialFocus == indexPath else { return }
            if self.offsetFocusReady != nil {
                self.handOffEntryFocusIfReady()
            } else {
                self.retryEntryFocus(allowRowFallback: false)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplaySupplementaryView view: UICollectionReusableView,
                        forElementKind elementKind: String, at indexPath: IndexPath) {
        view.layer.zPosition = -1
        view.transform = CGAffineTransform(translationX: 0, y: lowerRowsOffset)
    }

    /// Puts a shelf row (Related) back on its tile and arms it, before the focus update
    /// resolves; `indexPathForPreferredFocusedView` is a pure query and cannot.
    func restoreShelfRowFocusIfNeeded(requestingFocus: Bool = true) {
        // The path names the row; the tile is the row's `lastFocusedItemIndex`. Do not pick
        // any shelf with a tile index: a stale one survives until `prepareForReuse`.
        guard let path = collectionView.lastFocusedIndexPath,
              let shelf = collectionView.cellForItem(at: path) as? ShelfRowCell,
              let item = shelf.lastFocusedItemIndex else { return }
        // The row's target cell may not be realized yet (the trace showed
        // cellRealized=false), and prepareFocusRestore silently no-ops when it
        // can't find the cell. Lay the collection out first so the tile exists.
        collectionView.layoutIfNeeded()
        // Position the row's horizontal window and arm the tile...
        if requestingFocus {
            shelf.prepareFocusRestore(on: item)
        } else {
            shelf.armFocusRestore(on: item)
        }
        // ...and route the pending focus update INTO this cell, so the engine
        // asks the row which tile it wants instead of picking the first
        // focusable cell in the whole collection (the primary row).
        armedShelfRestoreCell = shelf
        // Vertical position is NOT set here on purpose: the collection's own
        // didUpdateFocus drives that off the newly focused cell, and adding a
        // second scroll driver here would fight it mid-flight.
    }

    /// Clear the one-shot shelf restore target once focus has resolved.
    func clearArmedShelfRestore() { armedShelfRestoreCell = nil }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        // One-shot targets first; `lastFocusedIndexPath` is the after-modal fallback.
        let candidate = armedEpisodeFocusIndexPath
            ?? pendingInitialFocus
            ?? (pillEntryArmed ? currentSeasonFirstEpisode : nil)
            ?? self.collectionView.lastFocusedIndexPath
        guard let candidate else { return nil }
        return realizedFocusTarget(candidate, in: collectionView)
    }

    /// Nil unless the path's cell exists now: an unrealized one throws
    /// NSInternalInconsistencyException. Called mid-update, so it must not scroll or mutate state.
    private func realizedFocusTarget(_ indexPath: IndexPath, in collectionView: UICollectionView) -> IndexPath? {
        // Stale across a snapshot change — the item may no longer exist at all.
        guard dataSource.itemIdentifier(for: indexPath) != nil else { return nil }
        // Deep episodes live in an orthogonal rail and have no cell until that
        // stretch is scrolled in. Preferring an unrealized path is the crash.
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }

        // A shelf row's path would restart its tiles at item 0;
        // `restoreShelfRowFocusIfNeeded` restores it instead.
        if cell is ShelfRowCell { return nil }
        return indexPath
    }
}
