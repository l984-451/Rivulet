// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Full-width cells for `.search` mode: SearchRecentsCell (the empty-query "Recently Searched" row,
// #292, under My Requests when Seerr is set up), SearchStateCell (searching, error, no results) and
// SearchTabBarCell (the results' tabs). All are unfocusable containers; their controls take focus.
// `.searchPrompt` hosts the recents and My Requests, and is blank with neither.

import UIKit

// MARK: - Recently Searched

@MainActor
final class SearchRecentsCell: UICollectionViewCell {
    static let reuseID = "SearchRecentsCell"

    var onRecentSelected: ((MediaItem) -> Void)?
    /// My Requests (Seerr's request history); the button shows only when this is set.
    var onRequestsSelected: ((CGRect) -> Void)? {
        didSet { updateRequestsButton() }
    }

    /// The Apple TV app's recent-search card. Its corner radius is our own.
    private enum Metrics {
        static let cardWidth: CGFloat = MediaRowMetrics.gridWidth(columns: 3)
        static let cardHeight: CGFloat = 170   // card 560x170, measured on device (tvOS 27)
        static let cardSpacing: CGFloat = MediaRowMetrics.tileGap
        /// Poster inset inside the card. The poster is the card's full height
        /// minus this top and bottom, at the 2:3 poster ratio.
        static let posterInset: CGFloat = 20
        static let posterHeight: CGFloat = cardHeight - posterInset * 2
        static let posterWidth: CGFloat = (cardHeight - posterInset * 2) * 2 / 3
        static let posterToText: CGFloat = 20
        static let cardRadius: CGFloat = 28
        static let posterRadius: CGFloat = 9
        /// Gap below the keyboard's separator: the search controller leaves ~43pt, this adds the rest of
        /// the Apple TV app's ~57pt. The only top spacing; `contentInset.top` is 0 in search mode.
        static let topPadding: CGFloat = 17
        static let headerFont = UIFont.systemFont(ofSize: 31, weight: .semibold)
        /// Header baseline to card top is 21.5, measured on device (tvOS 27).
        static let headerToRow: CGFloat = 21.5 + headerFont.descender
    }

    private let headerLabel = UILabel()
    private let requestsButton = FocusableActionButton()
    private let requestsLabel = UILabel()
    /// The recents header sits under My Requests while it shows, at the top otherwise.
    private var headerTopToCell: NSLayoutConstraint!
    private var headerTopToRequests: NSLayoutConstraint!
    private let cardScroll = UIScrollView()
    private let cardStack = UIStackView()
    /// One per visible card, cancelled on reconfigure/reuse.
    private var artworkTasks: [Task<Void, Never>] = []
    private var recentItems: [MediaItem] = []

    /// The focused card's item and window frame, for its long-press menu.
    var focusedRecent: (item: MediaItem, frame: CGRect)? {
        guard let index = cardStack.arrangedSubviews.firstIndex(where: \.isFocused),
              let item = recentItems[safe: index] else { return nil }
        let card = cardStack.arrangedSubviews[index]
        return (item, card.convert(card.bounds, to: nil))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        backgroundColor = .clear

        // Matches the shelf row headers (ShelfRowCell) so Search reads as the
        // same page as Home, not a separate design.
        headerLabel.text = String(localized: "Recently Searched")
        headerLabel.font = Metrics.headerFont
        headerLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        cardStack.axis = .horizontal
        cardStack.spacing = Metrics.cardSpacing
        cardStack.alignment = .center
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        // clipsToBounds off so the focused card's scale is not cut off at the
        // scroller's edges.
        cardScroll.showsHorizontalScrollIndicator = false
        // The stack carries the margin; the safe area would add 80 more.
        cardScroll.contentInsetAdjustmentBehavior = .never
        cardScroll.clipsToBounds = false
        cardScroll.addSubview(cardStack)
        cardScroll.translatesAutoresizingMaskIntoConstraints = false

        // The search state's Try Again pill, with a symbol.
        let requestsIcon = UIImageView(image: UIImage(systemName: "clock.arrow.circlepath"))
        requestsIcon.tintColor = .white
        requestsIcon.preferredSymbolConfiguration = .init(pointSize: 26, weight: .medium)
        requestsLabel.text = String(localized: "My Requests")
        requestsLabel.font = .systemFont(ofSize: 26, weight: .medium)
        requestsLabel.textColor = .white
        let requestsContent = UIStackView(arrangedSubviews: [requestsIcon, requestsLabel])
        requestsContent.spacing = 12
        requestsContent.alignment = .center
        requestsContent.isUserInteractionEnabled = false
        requestsContent.translatesAutoresizingMaskIntoConstraints = false
        requestsButton.layer.cornerRadius = 16
        requestsButton.translatesAutoresizingMaskIntoConstraints = false
        requestsButton.addSubview(requestsContent)
        requestsButton.invertOnFocus = [requestsIcon, requestsLabel]
        requestsButton.onPrimaryAction = { [weak self] in
            guard let self else { return }
            self.onRequestsSelected?(self.requestsButton.convert(self.requestsButton.bounds, to: nil))
        }
        requestsButton.isHidden = true

        contentView.addSubview(requestsButton)
        contentView.addSubview(headerLabel)
        contentView.addSubview(cardScroll)

        headerTopToCell = headerLabel.topAnchor.constraint(
            equalTo: contentView.topAnchor, constant: Metrics.topPadding)
        headerTopToRequests = headerLabel.topAnchor.constraint(
            equalTo: requestsButton.bottomAnchor, constant: Metrics.topPadding + 20)

        NSLayoutConstraint.activate([
            requestsButton.topAnchor.constraint(
                equalTo: contentView.topAnchor, constant: Metrics.topPadding + 20),
            requestsButton.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: MediaRowMetrics.rowLeading),
            requestsContent.leadingAnchor.constraint(equalTo: requestsButton.leadingAnchor, constant: 32),
            requestsContent.trailingAnchor.constraint(equalTo: requestsButton.trailingAnchor, constant: -32),
            requestsContent.topAnchor.constraint(equalTo: requestsButton.topAnchor, constant: 18),
            requestsContent.bottomAnchor.constraint(equalTo: requestsButton.bottomAnchor, constant: -18),

            headerTopToCell,
            headerLabel.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: MediaRowMetrics.rowLeading),

            // Full-bleed scroller: cards scroll past both screen edges, and the
            // row's left margin comes from the stack's own leading inset, the
            // way the shelf rows do it.
            cardScroll.topAnchor.constraint(
                equalTo: headerLabel.bottomAnchor, constant: Metrics.headerToRow),
            cardScroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardScroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardScroll.heightAnchor.constraint(equalToConstant: Metrics.cardHeight),
            cardScroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -40),

            cardStack.leadingAnchor.constraint(
                equalTo: cardScroll.contentLayoutGuide.leadingAnchor,
                constant: MediaRowMetrics.rowLeading),
            cardStack.trailingAnchor.constraint(
                equalTo: cardScroll.contentLayoutGuide.trailingAnchor,
                constant: -MediaRowMetrics.rowLeading),
            cardStack.centerYAnchor.constraint(equalTo: cardScroll.frameLayoutGuide.centerYAnchor),
            cardScroll.contentLayoutGuide.heightAnchor.constraint(
                equalTo: cardScroll.frameLayoutGuide.heightAnchor)
        ])
    }

    /// The cell is the collection view's focus item, but it is a big empty area
    /// and should never hold focus itself — redirect straight into the cards.
    /// (A collection view enumerates focus items as CELLS, so a non-focusable
    /// cell would hide the cards from the engine entirely.)
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        var targets: [UIFocusEnvironment] = requestsButton.isHidden ? [] : [requestsButton]
        if !cardScroll.isHidden { targets += cardStack.arrangedSubviews }
        return targets.isEmpty ? super.preferredFocusEnvironments : targets
    }

    private func updateRequestsButton() {
        let shows = onRequestsSelected != nil
        requestsButton.isHidden = !shows
        // Off before on, so the two never hold at once.
        (shows ? headerTopToCell : headerTopToRequests).isActive = false
        (shows ? headerTopToRequests : headerTopToCell).isActive = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelArtwork()
    }

    private func cancelArtwork() {
        artworkTasks.forEach { $0.cancel() }
        artworkTasks.removeAll()
    }

    func configure(recentItems: [MediaItem]) {
        cancelArtwork()
        self.recentItems = recentItems
        cardStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let hasRecents = !recentItems.isEmpty
        headerLabel.isHidden = !hasRecents
        cardScroll.isHidden = !hasRecents
        guard hasRecents else { return }

        for item in recentItems {
            let (card, poster) = Self.makeCard(for: item)
            card.onPrimaryAction = { [weak self] in self?.onRecentSelected?(item) }
            cardStack.addArrangedSubview(card)
            guard let url = item.artwork.poster else { continue }
            // @MainActor class, so the task inherits the main actor and the
            // assignment needs no hop. Cancelled on reuse via `artworkTasks`.
            artworkTasks.append(Task { [weak poster] in
                let image = await ImageCacheManager.shared.image(for: url)
                guard !Task.isCancelled else { return }
                poster?.image = image
            })
        }
        cardScroll.layoutIfNeeded()
    }

    /// One Recently Searched card: poster, title, "Movie · 1977". `.glass` focus, since a white
    /// inversion under a colour poster reads as a bug. Returns the poster view to fill async.
    private static func makeCard(for item: MediaItem) -> (FocusableActionButton, UIImageView) {
        let button = FocusableActionButton()
        button.focusStyle = .glass
        button.translatesAutoresizingMaskIntoConstraints = false
        button.layer.cornerRadius = Metrics.cardRadius

        let poster = UIImageView()
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = Metrics.posterRadius
        poster.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        poster.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = item.title
        title.font = .preferredFont(forTextStyle: .body)
        title.textColor = .white
        title.numberOfLines = 2
        title.lineBreakMode = .byTruncatingTail

        let subtitle = UILabel()
        subtitle.text = subtitleText(for: item)
        subtitle.font = .preferredFont(forTextStyle: .caption2)
        subtitle.textColor = UIColor.white.withAlphaComponent(0.5)
        subtitle.numberOfLines = 2
        subtitle.lineBreakMode = .byTruncatingTail

        let text = UIStackView(arrangedSubviews: [title, subtitle])
        text.axis = .vertical
        text.spacing = 0
        text.alignment = .leading
        text.isUserInteractionEnabled = false
        text.translatesAutoresizingMaskIntoConstraints = false

        button.addSubview(poster)
        button.addSubview(text)

        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Metrics.cardWidth),
            button.heightAnchor.constraint(equalToConstant: Metrics.cardHeight),

            poster.leadingAnchor.constraint(
                equalTo: button.leadingAnchor, constant: Metrics.posterInset),
            poster.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            poster.widthAnchor.constraint(equalToConstant: Metrics.posterWidth),
            poster.heightAnchor.constraint(equalToConstant: Metrics.posterHeight),

            text.leadingAnchor.constraint(
                equalTo: poster.trailingAnchor, constant: Metrics.posterToText),
            text.trailingAnchor.constraint(
                lessThanOrEqualTo: button.trailingAnchor, constant: -Metrics.posterInset),
            text.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])

        return (button, poster)
    }

    /// "Movie · 1977" / "TV Show". Apple puts a genre in the middle slot;
    /// `MediaItem` carries no genre, and fetching one per card would be a
    /// metadata round trip per recent, so the kind and year are the whole line.
    private static func subtitleText(for item: MediaItem) -> String {
        var parts: [String] = []
        switch item.kind {
        case .movie: parts.append(String(localized: "Movie"))
        case .show: parts.append(String(localized: "TV Show"))
        case .season: parts.append(String(localized: "Season"))
        case .episode: parts.append(String(localized: "Episode"))
        case .collection: parts.append(String(localized: "Collection"))
        case .playlist: parts.append(String(localized: "Playlist"))
        case .person, .unknown: break
        }
        if let year = item.year { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Searching / error / no-results states

@MainActor
final class SearchStateCell: UICollectionViewCell {
    static let reuseID = "SearchStateCell"

    enum State {
        case searching
        case error(message: String)
        case noResults

        /// Only the error state renders Try Again, so only it is worth making
        /// the cell focusable for.
        var hasFocusableAction: Bool {
            if case .error = self { return true }
            return false
        }
    }

    var onRetry: (() -> Void)?

    private let spinner = UIActivityIndicatorView(style: .large)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let retryButton = FocusableActionButton()
    private let retryLabel = UILabel()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        backgroundColor = .clear

        spinner.color = .white

        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        titleLabel.font = .systemFont(ofSize: 48, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        messageLabel.font = .systemFont(ofSize: 25, weight: .regular)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.preferredMaxLayoutWidth = 520

        retryLabel.text = String(localized: "Try Again")
        retryLabel.font = .systemFont(ofSize: 26, weight: .medium)
        retryLabel.textColor = .white
        retryLabel.translatesAutoresizingMaskIntoConstraints = false
        retryButton.layer.cornerRadius = 16
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.addSubview(retryLabel)
        retryButton.invertOnFocus = [retryLabel]
        retryButton.onPrimaryAction = { [weak self] in self?.onRetry?() }
        NSLayoutConstraint.activate([
            retryLabel.leadingAnchor.constraint(equalTo: retryButton.leadingAnchor, constant: 32),
            retryLabel.trailingAnchor.constraint(equalTo: retryButton.trailingAnchor, constant: -32),
            retryLabel.topAnchor.constraint(equalTo: retryButton.topAnchor, constant: 18),
            retryLabel.bottomAnchor.constraint(equalTo: retryButton.bottomAnchor, constant: -18)
        ])

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(messageLabel)
        stack.addArrangedSubview(retryButton)
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 140),
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -40)
        ])
    }

    /// Same redirect as `SearchRecentsCell`: the cell is the focus item the
    /// collection view offers, Try Again is what should actually take focus.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        retryButton.isHidden ? super.preferredFocusEnvironments : [retryButton]
    }

    func configure(state: State) {
        switch state {
        case .searching:
            spinner.isHidden = false
            spinner.startAnimating()
            iconView.isHidden = true
            titleLabel.text = String(localized: "Searching")
            messageLabel.isHidden = true
            retryButton.isHidden = true
        case .error:
            spinner.stopAnimating()
            spinner.isHidden = true
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "exclamationmark.triangle")?
                .withConfiguration(UIImage.SymbolConfiguration(pointSize: 48, weight: .light))
            // The Apple TV app's wording.
            titleLabel.text = String(localized: "Search Not Available")
            messageLabel.isHidden = false
            messageLabel.text = String(localized: "This request wasn’t completed. Wait a moment and try again.")
            retryButton.isHidden = false
        case .noResults:
            spinner.stopAnimating()
            spinner.isHidden = true
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "sparkles")?
                .withConfiguration(UIImage.SymbolConfiguration(pointSize: 48, weight: .light))
            titleLabel.text = String(localized: "No Results")
            messageLabel.isHidden = false
            messageLabel.text = String(localized: "Try a different title or check your spelling.")
            retryButton.isHidden = true
        }
    }
}

// MARK: - Result tabs

/// The results' tabs (Top Results, Movies, TV Shows, Live TV, Episodes & Seasons), centred between
/// two hairlines as in the Apple TV app's search. A system segmented control: on tvOS a segment is
/// selected as focus reaches it, so moving along the bar switches the page below, with no click.
@MainActor
final class SearchTabBarCell: UICollectionViewCell {
    static let reuseID = "SearchTabBarCell"

    /// A segment was selected (focus moved onto it).
    var onSelect: ((SearchTab) -> Void)?

    private let control = UISegmentedControl()
    private let leadingRule = UIView()
    private let trailingRule = UIView()
    private var tabs: [SearchTab] = []
    /// Tabs that arrived while focus was on the bar. Swapping segments under focus moves the
    /// segment the user is on, so they wait until focus leaves.
    private var pending: (tabs: [SearchTab], selected: SearchTab)?

    private enum Metrics {
        static let ruleGap: CGFloat = 24
        static let verticalPadding: CGFloat = 20
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        control.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
        control.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(control)

        for rule in [leadingRule, trailingRule] {
            rule.backgroundColor = UIColor.white.withAlphaComponent(0.15)
            rule.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(rule)
        }

        NSLayoutConstraint.activate([
            control.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            control.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.verticalPadding),
            control.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Metrics.verticalPadding),

            leadingRule.leadingAnchor.constraint(equalTo: contentView.leadingAnchor,
                                                 constant: MediaRowMetrics.rowLeading),
            leadingRule.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -Metrics.ruleGap),
            leadingRule.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            leadingRule.heightAnchor.constraint(equalToConstant: 1),

            trailingRule.leadingAnchor.constraint(equalTo: control.trailingAnchor, constant: Metrics.ruleGap),
            trailingRule.trailingAnchor.constraint(equalTo: contentView.trailingAnchor,
                                                   constant: -MediaRowMetrics.rowTrailing),
            trailingRule.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            trailingRule.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The cell is the collection's focus item; focus goes straight on to the selected segment.
    override var preferredFocusEnvironments: [UIFocusEnvironment] { [control] }

    var containsFocus: Bool {
        guard let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView else { return false }
        return focused.isDescendant(of: self)
    }

    func configure(tabs: [SearchTab], selected: SearchTab) {
        guard tabs != self.tabs else {
            select(selected)
            return
        }
        if containsFocus {
            pending = (tabs, selected)
            return
        }
        pending = nil
        self.tabs = tabs
        control.removeAllSegments()
        for (index, tab) in tabs.enumerated() {
            control.insertSegment(withTitle: tab.title, at: index, animated: false)
        }
        select(selected)
    }

    private func select(_ tab: SearchTab) {
        guard let index = tabs.firstIndex(of: tab), control.selectedSegmentIndex != index else { return }
        control.selectedSegmentIndex = index
    }

    @objc private func segmentChanged() {
        guard tabs.indices.contains(control.selectedSegmentIndex) else { return }
        onSelect?(tabs[control.selectedSegmentIndex])
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let pending, !containsFocus else { return }
        configure(tabs: pending.tabs, selected: pending.selected)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onSelect = nil
        pending = nil
    }
}

// MARK: - Top Results card

/// A Top Results card, as the Apple TV app's search draws them: a frosted rounded card with the
/// poster on the left, the title (two lines) and a grey detail line. A guide program says whether
/// it is on now in red; its image keeps the 2:3 slot without being cropped (`showLive`).
@MainActor
final class SearchLockupCell: UICollectionViewCell {
    static let reuseID = "SearchLockupCell"
    static let height: CGFloat = 184

    private let card = UIView()
    /// The 2:3 slot: a colour field, the artwork, and for a guide program its channel's logo.
    private let slot = UIView()
    private let field = UIImageView()
    private let thumbnail = UIImageView()
    private let logo = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private var imageTask: Task<Void, Never>?
    /// What the slot is drawing, so a reused cell drops a load that finishes for its last result.
    private var shownKey: String?

    private enum Metrics {
        static let cornerRadius: CGFloat = 24
        static let thumbnailSize = CGSize(width: 96, height: 144)
        /// The channel logo in the band under a wide picture.
        static let logoSize = CGSize(width: 60, height: 22)
        static let padding: CGFloat = 20
        static let focusedScale: CGFloat = 1.04
        static let restingFill = UIColor.white.withAlphaComponent(0.1)
        static let focusedFill = UIColor.white.withAlphaComponent(0.24)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = Metrics.restingFill
        card.layer.cornerRadius = Metrics.cornerRadius
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        // Shadow on the unclipped content view, so the lift reads on focus.
        contentView.layer.shadowColor = UIColor.black.cgColor
        contentView.layer.shadowOpacity = 0
        contentView.layer.shadowRadius = 24
        contentView.layer.shadowOffset = CGSize(width: 0, height: 14)

        slot.clipsToBounds = true
        slot.layer.cornerRadius = 10
        slot.layer.cornerCurve = .continuous
        slot.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        slot.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(slot)
        field.contentMode = .scaleAspectFill
        thumbnail.contentMode = .scaleAspectFill
        logo.contentMode = .scaleAspectFit
        logo.layer.shadowColor = UIColor.black.cgColor
        logo.layer.shadowOpacity = 0.5
        logo.layer.shadowRadius = 3
        logo.layer.shadowOffset = CGSize(width: 0, height: 1)
        for view in [field, thumbnail, logo] {
            view.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(view)
        }

        titleLabel.font = .systemFont(ofSize: 31, weight: .medium)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        detailLabel.font = .systemFont(ofSize: 25, weight: .regular)
        detailLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        detailLabel.numberOfLines = 1
        let text = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        text.axis = .vertical
        text.spacing = 4
        text.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(text)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            slot.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Metrics.padding),
            slot.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            slot.widthAnchor.constraint(equalToConstant: Metrics.thumbnailSize.width),
            slot.heightAnchor.constraint(equalToConstant: Metrics.thumbnailSize.height),

            field.topAnchor.constraint(equalTo: slot.topAnchor),
            field.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
            field.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            thumbnail.topAnchor.constraint(equalTo: slot.topAnchor),
            thumbnail.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
            thumbnail.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            thumbnail.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            // Centred in the band below a picture fitted to the slot's width (16:9: 54 of 144 pt).
            logo.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            logo.centerYAnchor.constraint(equalTo: slot.bottomAnchor, constant: -Metrics.thumbnailSize.height / 6),
            logo.widthAnchor.constraint(equalToConstant: Metrics.logoSize.width),
            logo.heightAnchor.constraint(equalToConstant: Metrics.logoSize.height),

            text.leadingAnchor.constraint(equalTo: slot.trailingAnchor, constant: Metrics.padding),
            text.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Metrics.padding),
            text.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ result: SearchTopResult, now: Date = Date()) {
        switch result {
        case .title(let item):
            titleLabel.text = item.kind == .season ? (item.seriesTitle ?? item.displayTitle) : item.displayTitle
            detailLabel.attributedText = nil
            detailLabel.text = Self.detail(for: item)
            // Episodes and seasons show the show's poster, as the poster tiles do.
            showPoster(item.grandparentArtwork?.poster ?? (item.kind == .season ? item.parentArtwork?.poster : nil)
                       ?? item.artwork.poster)
        case .live(let live):
            titleLabel.text = live.featured.program.displayTitle
            detailLabel.attributedText = Self.detail(for: live, now: now, font: detailLabel.font)
            showLive(live)
        }
    }

    /// A library title's poster, filling the slot.
    private func showPoster(_ url: URL?) {
        guard begin(key: "poster|\(url?.absoluteString ?? "")") else { return }
        thumbnail.contentMode = .scaleAspectFill
        guard let url else { return }
        imageTask = Task { [weak self] in
            let image = await ImageCacheManager.shared.image(for: url)
            guard let self, !Task.isCancelled else { return }
            self.thumbnail.image = image
        }
    }

    /// A guide program in the 2:3 slot, never cropped: a portrait image (a real poster) fills
    /// it; a wide one is shown whole across the slot on a colour field of itself, with the
    /// channel's logo in the band below; with no program image, the logo on its own field. The
    /// image's own shape decides, since many guides declare no icon sizes.
    private func showLive(_ live: LiveSearchResult) {
        let program = live.featured.program
        let art = program.posterURL ?? program.iconURL
        let channelLogo = live.featured.channel.logoURL
        guard begin(key: "live|\(art?.absoluteString ?? "")|\(channelLogo?.absoluteString ?? "")") else { return }
        imageTask = Task { [weak self] in
            guard let art else {
                // No program image: the channel's logo, whole, on a field of its colours.
                guard let channelLogo else { return }
                async let field = LiveCardCell.colorField(for: channelLogo)
                let image = await ImageCacheManager.shared.image(for: channelLogo)
                let fieldImage = await field
                guard let self, !Task.isCancelled else { return }
                self.thumbnail.contentMode = .scaleAspectFit
                self.thumbnail.image = image
                self.field.image = fieldImage
                return
            }
            let image = await ImageCacheManager.shared.image(for: art)
            guard let self, !Task.isCancelled, let image else { return }
            guard image.size.width > image.size.height else {
                self.thumbnail.contentMode = .scaleAspectFill
                self.thumbnail.image = image
                return
            }
            async let field = LiveCardCell.colorField(for: art)
            var logoImage: UIImage?
            if let channelLogo { logoImage = await ImageCacheManager.shared.image(for: channelLogo) }
            let fieldImage = await field
            guard !Task.isCancelled else { return }
            self.thumbnail.contentMode = .scaleAspectFit
            self.thumbnail.image = image
            self.field.image = fieldImage
            self.logo.image = logoImage
        }
    }

    /// Clears the slot for a new image; false when it already shows `key`.
    private func begin(key: String) -> Bool {
        guard key != shownKey else { return false }
        imageTask?.cancel()
        shownKey = key
        thumbnail.image = nil
        field.image = nil
        logo.image = nil
        return true
    }

    /// "Movie · Crime · 2018", "TV Show · Drama · 2019", "Tatort · S2, E5", "Season · Tatort".
    private static func detail(for item: MediaItem) -> String {
        let parts: [String?] = switch item.kind {
        case .movie: [String(localized: "Movie"), item.genres?.first, item.year.map(String.init)]
        case .show: [String(localized: "TV Show"), item.genres?.first, item.year.map(String.init)]
        case .episode: [item.seriesTitle, item.episodeCode]
        case .season: [item.seasonLabel, item.seriesTitle]
        default: [item.year.map(String.init)]
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// "LIVE · Das Erste" or "On Now · Das Erste" in red, else "Sat 20:15 · Das Erste".
    private static func detail(for live: LiveSearchResult, now: Date, font: UIFont) -> NSAttributedString {
        let program = live.featured.program
        let onNow = live.isOnNow(at: now)
        let when = onNow
            ? (program.isLiveAiring ? String(localized: "LIVE") : String(localized: "On Now"))
            : LiveCardItem.startLabel(program, now: now)
        let text = NSMutableAttributedString(
            string: when, attributes: [.foregroundColor: onNow ? UIColor.systemRed : UIColor.white.withAlphaComponent(0.55)])
        text.append(NSAttributedString(string: " · \(live.featured.channel.name)",
                                       attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.55)]))
        text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        return text
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations {
            self.transform = focused ? CGAffineTransform(scaleX: Metrics.focusedScale, y: Metrics.focusedScale) : .identity
            self.card.backgroundColor = focused ? Metrics.focusedFill : Metrics.restingFill
            self.contentView.layer.shadowOpacity = focused ? 0.35 : 0
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        _ = begin(key: "")
        shownKey = nil
    }
}
