// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MusicBrowseViewController.swift
//  Rivulet
//
//  The Music library's content pane: one collection view for every sidebar
//  destination. Four 320pt columns at x 440 / 800 / 1160 / 1520 under a header
//  at y 60, or the Songs list. Sorting and filtering are the server's, so they
//  hold across every page. Measured from Apple Music on tvOS 26.
//

import UIKit
import Combine

@MainActor
final class MusicBrowseViewController: UIViewController, UICollectionViewDelegate, SidebarTabReselecting {
    private nonisolated enum Item: Hashable, Sendable {
        case header
        case entry(MediaItemRef)
    }

    private let listing: MusicLibraryListing
    private var destination: MusicLibraryDestination { listing.destination }
    private var entries: [MusicLibraryEntry] { listing.entries }
    private var observers = Set<AnyCancellable>()

    /// The shell's one-shot-aim collection: toggling `remembersLastFocusedIndexPath` does not
    /// drop a remembered path, so a fresh list aims its entry instead (`aimEntry`).
    private lazy var collectionView = SidebarCollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
    private let playButton = MusicChrome.pill(title: String(localized: "Play"), symbol: "play.fill")
    private let shuffleButton = MusicChrome.pill(title: String(localized: "Shuffle"), symbol: "shuffle")
    private let filterButton = MusicChrome.pill(title: nil, symbol: "line.3.horizontal.decrease")
    private let sortButton = MusicChrome.pill(title: nil, symbol: "arrow.up.arrow.down")
    private lazy var failureView = MusicChrome.failureView { [weak self] in self?.reload() }

    /// The provider and this library as it knows it; nil until the registry has one.
    var source: (provider: any MusicProvider, library: MediaLibrary)? { listing.source }

    init(libraryKey: String, libraryTitle: String, providerID: String?) {
        listing = MusicLibraryListing(libraryKey: libraryKey, libraryTitle: libraryTitle, providerID: providerID)
        super.init(nibName: nil, bundle: nil)
        listing.settle = .milliseconds(150)
        listing.focusedRef = { [weak self] in self?.focusedRef }
        listing.onChange = { [weak self] in self?.listingChanged($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - View

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        // A focused first-column tile grows past the pane's left edge.
        collectionView.clipsToBounds = false
        collectionView.contentInsetAdjustmentBehavior = .never
        // The pane is one focus target from the sidebar, so Right lands on a tile, not the header.
        collectionView.remembersLastFocusedIndexPath = true
        collectionView.delegate = self
        collectionView.addGestureRecognizer(
            TileLongPress.makeRecognizer(target: self, action: #selector(handleLongPress(_:))))
        view.addSubview(collectionView)
        configureDataSource()

        view.addSubview(failureView)

        playButton.addAction(UIAction { [weak self] _ in self?.playAll(shuffled: false) }, for: .primaryActionTriggered)
        shuffleButton.addAction(UIAction { [weak self] _ in self?.playAll(shuffled: true) }, for: .primaryActionTriggered)
        filterButton.showsMenuAsPrimaryAction = true
        sortButton.showsMenuAsPrimaryAction = true

        // The Songs list marks the playing row and favorites, as the playlist page does.
        let queue = MusicQueue.shared
        Publishers.Merge3(queue.$currentTrack.map { _ in () }, queue.$playbackState.map { _ in () },
                          queue.$favoriteOverrides.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.queueChanged() }
            .store(in: &observers)

        // For the long-press menus' "Add to Playlist" row.
        Task { await MusicActions.loadPlaylists() }
    }

    // A page opened from a tile covers it; clear any lockup left looking focused.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        MusicLockupCell.resetStaleFocus(in: collectionView)
    }

    // Left for another tab, not covered by a Music page: a Play still fetching its tracks
    // must not open Now Playing over where the user went.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentedViewController == nil { MusicActions.cancelPendingPlay() }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [collectionView] }

    func reselectSidebarTab() {
        aimEntry()
        SidebarReselection.returnToTop(in: collectionView, focusing: collectionView.preferredFocusIndexPath)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let inside = context.nextFocusedView?.isDescendant(of: collectionView) == true
        // tvOS's fast-scroll index bar is the one focusable thing in the collection that is not in a cell.
        let onCell = context.nextFocusedView.map { view in
            sequence(first: view, next: { $0.superview }).contains { $0 is UICollectionViewCell }
        } ?? false
        isFastScrolling = inside && !onCell
        guard inside else {
            // Left from a header button: forget it, so the pane is entered at a tile again.
            if let previous = context.previouslyFocusedView,
               sequence(first: previous, next: { $0.superview }).contains(where: { $0 is MusicHeaderCell }) {
                aimEntry()
            }
            return
        }
        // The lockup that held focus gets no unfocus event when focus leaves the whole collection.
        if context.previouslyFocusedView?.isDescendant(of: collectionView) != true {
            MusicLockupCell.resetStaleFocus(in: collectionView)
        }
        // Under the index bar the remembered path would name a tile far off screen, so it is off
        // until a cell has focus.
        collectionView.remembersLastFocusedIndexPath = onCell
    }

    /// True while the index bar holds focus. Tiles flying past start no artwork load, or the ones
    /// on screen at the end wait behind hundreds; they load when focus is back on a cell.
    private var isFastScrolling = false {
        didSet {
            guard oldValue, !isFastScrolling else { return }
            // After the focus update: no snapshot is applied inside one.
            DispatchQueue.main.async { [weak self] in self?.reconfigureVisible() }
        }
    }

    private func artwork(_ url: URL?) -> URL? { isFastScrolling ? nil : url }

    /// A fresh list is entered at its top-left item, or at its header while it has none, whatever
    /// path the collection remembers: a remembered path with no cell leaves focus on the collection.
    private func aimEntry() {
        let target = entries.isEmpty ? (hasHeader ? IndexPath(item: 0, section: 0) : nil)
                                     : IndexPath(item: 0, section: 1)
        collectionView.preferredFocusIndexPath = target
        // Nothing to land on (Recently Added, still empty): the pane must not take focus at all.
        collectionView.remembersLastFocusedIndexPath = target != nil
    }

    /// The entry under focus, when focus is on a tile or a row.
    private var focusedRef: MediaItemRef? {
        guard let indexPath = TileLongPress.focusedCell(in: collectionView), indexPath.section == 1,
              entries.indices.contains(indexPath.item) else { return nil }
        return entries[indexPath.item].ref
    }

    private var focusIsInCollection: Bool {
        (UIFocusSystem.focusSystem(for: view)?.focusedItem as? UIView)?.isDescendant(of: collectionView) == true
    }

    // MARK: - Destination

    /// Swaps the pane. The old tiles go at once; the fetch waits out a sweep down the sidebar.
    func show(_ destination: MusicLibraryDestination) {
        loadViewIfNeeded()
        listing.show(destination)
    }

    func reload() { listing.reload() }

    /// An account change: the same list refetched under the user, so scroll and focus stay put.
    func refresh() {
        Task { await MusicActions.loadPlaylists() }
        listing.refresh()
    }

    // MARK: - Data

    private func listingChanged(_ change: MusicLibraryListing.Change) {
        switch change {
        case .reset:
            failureView.isHidden = true
            refreshMenus()
            collectionView.collectionViewLayout.invalidateLayout()
            applySnapshot()
            // Not while Sort or Filter holds focus: an aim left set there would pull focus off it later.
            if !focusIsInCollection { aimEntry() }
            collectionView.contentOffset = .zero
        case .failed:
            showFailure()
        case .loaded(let loaded):
            // The account's list may lack the focused tile, or end before the remembered one.
            let lost = loaded.focusedLost ?? (loaded.shrank && !focusIsInCollection)
            if lost {
                collectionView.contentOffset = .zero
                aimEntry()
            }
            applySnapshot()
            // The first page: an entry that was aimed at the empty list's header now goes to a tile.
            if loaded.isFirstPage, !loaded.replaced, !focusIsInCollection { aimEntry() }
        }
    }

    /// Below the header only: anything larger would cover its buttons. With no header the card
    /// spans the pane, so Right from any sidebar row meets its guide and reaches Try Again.
    private func showFailure() {
        failureView.frame = view.bounds.inset(by: UIEdgeInsets(top: hasHeader ? Self.gridTop : 0, left: Self.leading,
                                                               bottom: 0, right: MusicMetrics.margin))
        failureView.isHidden = false
    }

    // MARK: - Collection

    /// The pane starts at x 400; its content at x 440.
    private static let leading: CGFloat = 40
    /// First grid row, 106 below the header's pill top.
    private static let gridTop: CGFloat = MusicMetrics.libraryTop + 106

    private var hasHeader: Bool { destination != .recentlyAdded }
    private var tileLines: Int { destination == .artists || destination == .playlists ? 1 : 2 }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [unowned self] index, _ in
            let rows = destination == .songs
            let section: NSCollectionLayoutSection
            if index == 0 || rows {
                // A song row centres its 90pt thumbnail in 110, so its header ends 10 higher.
                let height = index == 0 ? Self.gridTop - (rows ? 10 : 0) : MusicTrackRowCell.Style.thumbnail.height
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height))
                section = NSCollectionLayoutSection(group: .vertical(layoutSize: size,
                                                                     subitems: [NSCollectionLayoutItem(layoutSize: size)]))
            } else {
                section = MusicLockupCell.gridSection(lines: tileLines)
            }
            // Insets are from the collection's edges; the default reference adds the tvOS safe area.
            section.contentInsetsReference = .none
            section.contentInsets = NSDirectionalEdgeInsets(
                top: index == 1 && !hasHeader ? MusicMetrics.libraryTop : 0, leading: Self.leading,
                bottom: index == 1 ? 60 : 0, trailing: MusicMetrics.margin)
            return section
        }
    }

    private lazy var headerRegistration = UICollectionView.CellRegistration<MusicHeaderCell, Item> {
        [unowned self] cell, _, _ in
        var buttons: [UIButton] = []
        switch destination {
        case .recentlyAdded: break
        // Plex cannot rate a playlist, so there is nothing for a Favorites filter to match.
        case .playlists: buttons = [sortButton]
        case .genre: buttons = [playButton, shuffleButton, sortButton]
        case .artists, .albums, .songs: buttons = [playButton, shuffleButton, filterButton, sortButton]
        }
        cell.configure(layout: .browse, title: destination.title, line2: listing.countText, buttons: buttons)
    }

    private lazy var lockupRegistration = UICollectionView.CellRegistration<MusicLockupCell, Item> {
        [unowned self] cell, indexPath, _ in
        guard entries.indices.contains(indexPath.item) else { return }
        switch entries[indexPath.item] {
        case .album(let album):
            cell.configure(title: album.title, subtitle: album.artistName, artworkURL: artwork(album.artwork.poster),
                           shape: .square)
        case .artist(let artist):
            cell.configure(title: artist.name, subtitle: nil, artworkURL: artwork(artist.artwork.poster),
                           shape: .circle)
        case .playlist(let playlist):
            cell.configure(title: playlist.title, subtitle: nil, artworkURL: artwork(playlist.artworkURL),
                           shape: .square)
        case .track:
            break
        }
    }

    private lazy var rowRegistration = UICollectionView.CellRegistration<MusicTrackRowCell, Item> {
        [unowned self] cell, indexPath, _ in
        guard entries.indices.contains(indexPath.item), case .track(let track) = entries[indexPath.item] else { return }
        let queue = MusicQueue.shared
        let isCurrent = queue.currentTrack?.ref == track.ref
        cell.configure(track: track, style: .thumbnail, number: nil, artist: track.artistName,
                       isCurrent: isCurrent, isPlaying: queue.playbackState == .playing,
                       isFavorite: queue.isFavorite(track), loadsArtwork: !isFastScrolling)
    }

    private func configureDataSource() {
        let header = headerRegistration, lockup = lockupRegistration, row = rowRegistration
        dataSource = UICollectionViewDiffableDataSource<Int, Item>(collectionView: collectionView) {
            [unowned self] collectionView, indexPath, item in
            if item == .header {
                return collectionView.dequeueConfiguredReusableCell(using: header, for: indexPath, item: item)
            }
            return destination == .songs
                ? collectionView.dequeueConfiguredReusableCell(using: row, for: indexPath, item: item)
                : collectionView.dequeueConfiguredReusableCell(using: lockup, for: indexPath, item: item)
        }
    }

    private func applySnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        snapshot.appendSections([0, 1])
        if hasHeader {
            snapshot.appendItems([.header], toSection: 0)
            snapshot.reconfigureItems([.header])
        }
        snapshot.appendItems(entries.map { .entry($0.ref) }, toSection: 1)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func queueChanged() {
        if destination == .songs { reconfigureVisible() }
    }

    private func reconfigureVisible() {
        var snapshot = dataSource.snapshot()
        let visible = collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
        snapshot.reconfigureItems(visible.filter { $0 != .header })
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // The header cell is a container: focus goes through it to its buttons.
    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool { true }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.section == 1, entries.indices.contains(indexPath.item) else { return }
        switch entries[indexPath.item] {
        case .album(let album): MusicPresenter.showAlbum(album, from: self)
        case .artist(let artist): MusicPresenter.showArtist(artist, from: self)
        case .playlist(let playlist): MusicPresenter.showPlaylist(playlist, from: self)
        // The queue is the server's list from this row on, not the pages scrolled into view.
        case .track: listing.playSong(at: indexPath.item)
        }
    }

    // Paging is keyed on display, not focus: after a fast scroll the engine stops issuing focus moves.
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        guard indexPath.section == 1 else { return }
        listing.loadMoreIfNeeded(displaying: indexPath.item)
    }

    // MARK: - Play

    private func playAll(shuffled: Bool) { listing.playAll(shuffled: shuffled) }

    // MARK: - Menus

    private func refreshMenus() {
        let sort = listing.sort
        sortButton.menu = UIMenu(children: destination.sortOptions.map { option in
            UIAction(title: option.title, state: option.sort == sort ? .on : .off) { [weak self] _ in
                self?.listing.setSort(option.sort)
            }
        })
        let favorites = listing.isFavoritesOnly
        filterButton.menu = UIMenu(children: [(String(localized: "All"), false), (String(localized: "Favorites"), true)].map { title, value in
            UIAction(title: title, state: value == favorites ? .on : .off) { [weak self] _ in
                self?.listing.setFavoritesOnly(value)
            }
        })
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began,
              let indexPath = TileLongPress.focusedCell(in: collectionView), indexPath.section == 1,
              entries.indices.contains(indexPath.item),
              let cell = collectionView.cellForItem(at: indexPath) else { return }
        let navigate: (MusicNavigationRequest) -> Void = { [weak self] in MusicPresenter.show($0, from: self) }
        let items = switch entries[indexPath.item] {
        case .album(let album): MusicMenus.album(album, navigate: navigate)
        case .artist(let artist): MusicMenus.artist(artist)
        case .playlist(let playlist): MusicMenus.playlist(playlist)
        case .track(let track): MusicMenus.track(track, screen: .songs, navigate: navigate)
        }
        MusicMenus.presentPopup(items, from: self, sourceFrame: cell.convert(cell.bounds, to: nil))
    }
}
