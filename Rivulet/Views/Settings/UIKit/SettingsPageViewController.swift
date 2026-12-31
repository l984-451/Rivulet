// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  SettingsPageViewController.swift
//  Rivulet
//
//  One Settings page's ROW LIST (right pane content only). The container
//  (`SettingsContainerViewController`) owns the title, the persistent left
//  description panel, the page stack, the directional transition, and the
//  Left/Menu handling. This VC just renders the rows for its page and reports
//  taps (`onPush`) + row focus (`onFocusRow`).
//

import Combine
import UIKit

@MainActor
final class SettingsPageViewController: UIViewController, SidebarTabReselecting {

    let page: SettingsPage
    /// A navigation row was selected → container pushes this page.
    var onPush: ((SettingsPage) -> Void)?
    /// A picker option was chosen → container pops back to the parent.
    var onPop: (() -> Void)?
    /// Pops this page and the one below it (a form opened from a picker).
    var onPopTwo: (() -> Void)?
    /// A row gained focus → container updates the left description panel.
    /// `section` is the caption of the row's group, nil in the unheaded leading block.
    var onFocusRow: ((_ id: String?, _ section: String?) -> Void)?

    private(set) var collectionView: UICollectionView!
    private var rows: [SettingsRowItem] = []
    private static let cellID = SettingsCell.reuseID

    /// Tracks the focused row so a grab (hold Select) knows which row to act on.
    private var focusedIndexPath: IndexPath?
    /// Move mode for a grabbed row: Up/Down slide it, Select drops it.
    private var reorder: GrabReorderController!
    /// Reads a held Select on every remote type, including a repeating IR remote's press train.
    private var selectHold: SelectHoldRecognizer!
    /// A Select on a reorderable row, held back until its press train ends: on a repeating
    /// IR remote the first press of a hold would otherwise toggle the row before the hold is read.
    private var pendingSelectID: String?
    private var speechModelState: AnyCancellable?
    private var homeRowsUpdates: AnyCancellable?
    private var seerrUpdates: AnyCancellable?

    init(page: SettingsPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        if page == .seerr {
            seerrUpdates = NotificationCenter.default.publisher(for: SeerrSettings.didChangeNotification)
                .sink { [weak self] _ in
                    SettingsContent.beginSeerrEditing()
                    self?.reloadRows()
                }
        }
        rows = currentRows()

        // Row metrics measured off tvOS Settings at 4K: 80pt pitch, a 66.5pt
        // capsule, 13.5pt between capsules. 72 + 8 spacing gives the same 80pt
        // pitch, and SettingsCell's 3pt inset each side lands a 66pt capsule
        // with a 14pt gap — within half a point of Apple on all three.
        let rowHeight: CGFloat = 72
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                            heightDimension: .absolute(rowHeight)))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                       heightDimension: .absolute(rowHeight)),
                                                     subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 8
        section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 24, bottom: 24, trailing: 24)
        // Insets from the bounds, not the safe area: the container places the pane.
        section.contentInsetsReference = .none
        // Apple's leading caption takes 44.5 pt above the first row, not a full 80 pt slot.
        let layout = UICollectionViewCompositionalLayout { [weak self] _, _ in
            section.contentInsets.top = self?.rows.first?.isHeader == true ? 12 - 35.5 : 12
            return section
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(SettingsCell.self, forCellWithReuseIdentifier: Self.cellID)
        collectionView.register(SettingsHeaderCell.self, forCellWithReuseIdentifier: SettingsHeaderCell.reuseID)
        collectionView.remembersLastFocusedIndexPath = true
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // Apple-Home-style reorder. Hold Select to grab a reorderable row; it
        // lifts + wiggles, Up/Down slides it (any distance), Select drops it.
        // tvOS has no UICollectionView reorder gesture, so drive it manually.
        // Not a UILongPressGestureRecognizer: a repeating IR remote sends a held
        // Select as a train of short presses, which resets it on every release.
        selectHold = SelectHoldRecognizer(minimumHoldDuration: 0.6)
        selectHold.onHold = { [weak self] in self?.handleSelectHold() }
        selectHold.onTrainEnd = { [weak self] held in self?.handleSelectTrainEnd(held: held) }
        collectionView.addGestureRecognizer(selectHold)

        // The same move from any remote without a hold: Play/Pause on a
        // reorderable row picks it up, Up/Down moves it, Select or Play/Pause drops it.
        let playPause = UITapGestureRecognizer(target: self, action: #selector(handlePlayPause))
        playPause.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        playPause.delegate = self
        collectionView.addGestureRecognizer(playPause)

        reorder = GrabReorderController(
            view: collectionView, axis: .vertical, count: { [weak self] in self?.rows.count ?? 0 },
            canMove: { [weak self] from, to in
                // Only slide within the reorderable run (don't pass Add All / Remove All).
                guard let rows = self?.rows else { return false }
                return rows[to].isReorderable && rows[to].reorderGroup == rows[from].reorderGroup
            },
            onStep: { [weak self] from, to in self?.moveRow(from: from, to: to) },
            onDrop: { [weak self] _, final in
                (self?.collectionView.cellForItem(at: IndexPath(item: final, section: 0)) as? SettingsCell)?
                    .setReordering(false)
            })

        // Kick off any background load this page needs (e.g. fetch Plex Home
        // users) and refresh the list when it arrives.
        SettingsContent.prepareAsync(for: page) { [weak self] in self?.reloadRows() }

        // The speech model's download progress updates in place (Content Filtering, Generated Subtitles).
        if page == .contentFilter || page == .playback {
            speechModelState = SpeechModelStore.shared.$state
                .dropFirst()
                .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self] _ in self?.refreshVisibleValues() }
        }

        // Home Rows: a favorites or playlist row just switched on can move once
        // its row has loaded. Never mid-move: the list would shift under the grab.
        if page == .homeRows {
            homeRowsUpdates = PersonalHomeRows.shared.$rows
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, !reorder.isMoving else { return }
                    reloadRows()
                }
        }
    }

    /// The focused row, when it can be picked up.
    private var focusedReorderableRow: IndexPath? {
        guard let ip = focusedIndexPath, ip.item < rows.count, rows[ip.item].isReorderable else { return nil }
        return ip
    }

    private func beginMove(at ip: IndexPath) {
        reorder.begin(at: ip.item)
        (collectionView.cellForItem(at: ip) as? SettingsCell)?.setReordering(true)
    }

    private func handleSelectHold() {
        pendingSelectID = nil                 // the held press never selects
        guard !reorder.isMoving, let ip = focusedReorderableRow else { return }
        beginMove(at: ip)
        reorder.swallowsNextSelect = true     // the grab hold's release must not toggle
        reorder.holdsSelect = true            // nor may its repeated presses drop
    }

    private func handleSelectTrainEnd(held: Bool) {
        if reorder.holdsSelect {
            reorder.holdsSelect = false
            reorder.swallowsNextSelect = false // the release already came and went
        }
        guard let id = pendingSelectID else { return }
        pendingSelectID = nil
        guard !held, !reorder.isMoving, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        performSelect(at: IndexPath(item: index, section: 0))
    }

    @objc private func handlePlayPause() {
        if reorder.isMoving {
            reorder.drop(swallowingSelect: false)
        } else if let ip = focusedReorderableRow {
            beginMove(at: ip)
        }
    }

    private func moveRow(from: Int, to: Int) {
        rows[from].onReorder?(to < from)       // persist the single-step move
        let moved = rows.remove(at: from)
        rows.insert(moved, at: to)
        let toPath = IndexPath(item: to, section: 0)
        collectionView.performBatchUpdates { collectionView.moveItem(at: IndexPath(item: from, section: 0), to: toPath) }
        focusedIndexPath = toPath
    }

    private var hasAppeared = false
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // On RE-appearance (e.g. returning from a presented modal like the
        // Plex sign-in sheet), rebuild rows so the page reflects new state
        // (Connect → Sign Out) and refreshed values. Skip the first appear
        // (rows are already fresh from viewDidLoad).
        if hasAppeared { reloadRows() }
        hasAppeared = true
    }



    /// The group of the row that last held focus, for a page returned to by a pop.
    /// Kept when focus leaves the page, unlike `focusedIndexPath`.
    private(set) var focusedSection: String?

    private func section(of id: String) -> String? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return rows[..<index].last(where: \.isHeader)?.id
    }

    /// The row models for this page from current manager/UserDefaults state.
    /// Falls back to a single focusable placeholder for empty pages so
    /// focus always has a target (never a focusless page).
    private func currentRows() -> [SettingsRowItem] {
        let rows = SettingsContent.rows(for: page)
        guard rows.isEmpty else { return rows }
        return [SettingsRowItem(id: "placeholder_\(page)",
                                title: "\(page.title) — coming soon",
                                kind: .action(destructive: false, handler: { _ in }))]
    }

    /// Re-apply the dimmed state of every visible row after a toggle, since one
    /// row's value can disable another. Deliberately NOT a `reloadData()` — that
    /// recreates the focused cell mid-press and drops focus on tvOS.
    private func refreshDimmedRows() {
        guard let collectionView else { return }
        for cell in collectionView.visibleCells {
            guard let cell = cell as? SettingsCell,
                  let path = collectionView.indexPath(for: cell),
                  path.item < rows.count else { continue }
            cell.setDimmed(!rows[path.item].isEnabled())
        }
    }

    /// Re-read every visible row's value in place, keeping focus where it is.
    private func refreshVisibleValues() {
        guard let collectionView else { return }
        for cell in collectionView.visibleCells {
            guard let cell = cell as? SettingsCell,
                  let path = collectionView.indexPath(for: cell),
                  path.item < rows.count else { continue }
            let item = rows[path.item]
            cell.configure(title: item.title, value: item.valueText, showsChevron: item.showsChevron,
                           destructive: item.isDestructive, showsCheckmark: item.showsCheckmark,
                           dimmed: !item.isEnabled(), busy: item.isBusy())
        }
    }

    /// Rebuild rows from current state and reload the list. For action rows
    /// that mutate this page's OWN data and need the list to refresh in place
    /// (e.g. Libraries' Add All / Remove All).
    func reloadRows() {
        let oldIDs = rows.map(\.id)
        let focusedID = focusedIndexPath.flatMap { oldIDs.indices.contains($0.item) ? oldIDs[$0.item] : nil }
        let newRows = currentRows()
        let newIDs = newRows.map(\.id)
        guard let collectionView else {
            rows = newRows
            return
        }
        // Rows that moved (Home Rows: a toggle sends its row across "Hidden
        // from Home") move as cells, so focus moves with the focused one. A
        // full reload left focus on the old index, which could be a header.
        guard oldIDs != newIDs, Set(oldIDs).count == oldIDs.count, Set(newIDs).count == newIDs.count else {
            rows = newRows
            collectionView.reloadData()
            return
        }
        let path: (Int) -> IndexPath = { IndexPath(item: $0, section: 0) }
        collectionView.performBatchUpdates({
            // Swapped inside the update: a list with a load pending reads its
            // count first, and that count has to be the old one.
            rows = newRows
            collectionView.deleteItems(at: oldIDs.indices.filter { !newIDs.contains(oldIDs[$0]) }.map(path))
            collectionView.insertItems(at: newIDs.indices.filter { !oldIDs.contains(newIDs[$0]) }.map(path))
            for (from, id) in oldIDs.enumerated() {
                if let to = newIDs.firstIndex(of: id), to != from { collectionView.moveItem(at: path(from), to: path(to)) }
            }
        }, completion: { [weak self] _ in self?.refreshVisibleValues() })
        focusedIndexPath = focusedID.flatMap { newIDs.firstIndex(of: $0) }.map(path)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        collectionView == nil ? super.preferredFocusEnvironments : [collectionView]
    }

    func reselectSidebarTab() {
        let first = rows.firstIndex(where: \.isFocusable).map { IndexPath(item: $0, section: 0) }
        SidebarReselection.returnToTop(in: collectionView, focusing: first)
    }
}

extension SettingsPageViewController: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        rows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let item = rows[indexPath.item]
        if item.isHeader {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: SettingsHeaderCell.reuseID,
                                                          for: indexPath) as! SettingsHeaderCell
            cell.configure(title: item.title)
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath) as! SettingsCell
        cell.configure(title: item.title, value: item.valueText, showsChevron: item.showsChevron,
                       destructive: item.isDestructive, showsCheckmark: item.showsCheckmark,
                       dimmed: !item.isEnabled(), busy: item.isBusy())
        cell.onFocusGained = { [weak self] in
            guard let self else { return }
            focusedSection = section(of: item.id)
            onFocusRow?(item.id, focusedSection)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        rows[indexPath.item].isFocusable
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // The presses of the Select hold that picked a row up never select.
        if reorder.holdsSelect { return }
        // While a row moves, Select drops it, whichever of this callback and the drop
        // recognizer sees the press first; it must never toggle the moving row.
        if reorder.isMoving { reorder.drop(swallowingSelect: false); return }
        // A grab or a drop just used this Select; swallow the trailing
        // selection so it doesn't also toggle the row.
        if reorder.swallowsNextSelect { reorder.swallowsNextSelect = false; return }
        // On a reorderable row, wait for the press train to end: it may be a hold.
        if rows[indexPath.item].isReorderable, !reorder.isMoving, selectHold.isTrainActive {
            pendingSelectID = rows[indexPath.item].id
            return
        }
        performSelect(at: indexPath)
    }

    private func performSelect(at indexPath: IndexPath) {
        let item = rows[indexPath.item]
        switch item.kind {
        case .navigation(let target), .navigationValue(let target, _):
            onPush?(target)
        case .navigationAction(let target, _, let prepare):
            prepare()
            onPush?(target)
        case .toggle(let get, let set, let didChange):
            set(!get())
            (collectionView.cellForItem(at: indexPath) as? SettingsCell)?.updateValue(get() ? String(localized: "On") : String(localized: "Off"))
            refreshDimmedRows()
            didChange?(get(), self)
        case .cycle(let value, let next):
            next()
            (collectionView.cellForItem(at: indexPath) as? SettingsCell)?.updateValue(value())
            refreshDimmedRows()
        case .action(_, let handler):
            handler(self)
        case .option(_, let select):
            select()
            onPop?()
        case .selectable(_, _, let handler):
            // The handler owns its own list refresh (it may switch synchronously
            // or present a PIN modal and reload on dismiss).
            handler(self)
        case .textEntry(let value, _, let hint, let suggestions, let keyboardType, let isSecure, let contentType, let set):
            let entry = TextEntryViewController(
                title: item.title, message: hint, initialText: value(),
                suggestions: suggestions, keyboardType: keyboardType, isSecure: isSecure,
                contentType: contentType,
                onCommit: { [weak self] text in
                    set(text)
                    // Reload so the row shows the committed value. A Menu
                    // cancel never gets here — the value stays untouched.
                    self?.reloadRows()
                })
            present(entry, animated: true)
        case .info:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView,
                        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        focusedIndexPath = context.nextFocusedIndexPath
    }

    /// While a row is grabbed, lock focus to it so Up/Down slide the row instead
    /// of moving focus to a neighbour.
    func collectionView(_ collectionView: UICollectionView,
                        shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        !reorder.isMoving
    }
}

extension SettingsPageViewController: UIGestureRecognizerDelegate {
    /// Play/Pause is claimed only to pick up or drop a row; elsewhere it passes on.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        reorder.isMoving || focusedReorderableRow != nil
    }
}
