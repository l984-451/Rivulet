// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Home row section headers. `.swiftUIInfiniteRow`: 31pt semibold, white 0.49 (MediaRowMetrics).
// `.pageTitle`, a collection page's own title: 30pt bold, full white. Neither shows a count.

import UIKit

@MainActor
final class HubHeaderView: UICollectionReusableView {
    static let reuseID = "HubHeaderView"

    enum Style {
        case swiftUIInfiniteRow
        case pageTitle
    }

    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let badge = SourceBadgeView(style: .inline)
    private let stack = UIStackView()
    private var stackBottom: NSLayoutConstraint!
    private var liftRevision = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        liftRevision += 1
        stack.layer.removeAllAnimations()
        stack.transform = .identity
    }

    func applyShelfLift(_ target: ShelfHeaderLift.Target?, in collectionView: UICollectionView,
                        with coordinator: UIFocusAnimationCoordinator? = nil) {
        var rise: CGFloat = 0
        if let target, target.rise != 0 {
            layoutIfNeeded()
            let textFrame = superview == nil
                ? stack.convert(stack.bounds, to: self).offsetBy(dx: frame.minX, dy: frame.minY)
                : stack.convert(stack.bounds, to: collectionView)
            rise = target.rise(over: textFrame)
        }
        liftRevision += 1
        if let coordinator {
            let revision = liftRevision
            ShelfHeaderLift.animate(rise, on: stack, with: coordinator) { [weak self] in
                self?.liftRevision == revision
            }
        } else {
            stack.layer.removeAllAnimations()
            UIView.performWithoutAnimation {
                stack.transform = CGAffineTransform(translationX: 0, y: -rise)
            }
        }
    }

    private func setUp() {
        backgroundColor = .clear

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.isHidden = true

        stack.axis = .horizontal
        stack.spacing = 12
        stack.alignment = .lastBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(badge)
        // A long row title must squeeze the title, never the badge.
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(countLabel)
        addSubview(stack)

        stackBottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            // Leading 0: the section's contentInsets.leading already insets the
            // header (supplementariesFollowContentInsets defaults to true), so 0
            // here makes the title align exactly with the row's first card. A
            // non-zero value double-insets the header to the right of the cards.
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -48),
            stackBottom
        ])
    }

    /// Configure with `title`. Count parameters are accepted for call-site
    /// compatibility but row headers intentionally do not display amounts.
    /// `sourceBadge` names the row's server; nil (always set, so a reused
    /// header drops the last row's) hides it.
    func configure(title: String,
                   style: Style,
                   loadedCount: Int? = nil,
                   totalCount: Int? = nil,
                   pageSize: Int = 24,
                   sourceBadge: String? = nil,
                   color: UIColor? = nil) {
        switch style {
        case .swiftUIInfiniteRow:
            titleLabel.font = MediaRowMetrics.headerFont
            titleLabel.textColor = color ?? MediaRowMetrics.headerColor
        case .pageTitle:
            titleLabel.font = .systemFont(ofSize: MediaRowMetrics.sectionTitleSize, weight: .bold)
            titleLabel.textColor = .white
        }
        titleLabel.text = title
        // Rests the baseline `headerBaselineInset` above the header's bottom edge.
        stackBottom.constant = -titleLabel.font.descender - MediaRowMetrics.headerBaselineInset
        badge.text = sourceBadge

        countLabel.text = nil
        countLabel.isHidden = true
    }

    /// The badge's text while it shows (tests).
    var sourceBadgeText: String? { badge.isHidden ? nil : badge.text }
}

@MainActor
enum ShelfHeaderLift {
    struct Target {
        let frame: CGRect
        let rise: CGFloat

        func rise(over text: CGRect) -> CGFloat {
            frame.minX < text.maxX && frame.maxX > text.minX ? rise : 0
        }
    }

    struct State<Section: Equatable> {
        private var focused: (section: Section, rowID: ObjectIdentifier, target: Target)?

        mutating func update(section: Section, row: ShelfRowCell, target: Target?,
                             in collectionView: UICollectionView, with coordinator: UIFocusAnimationCoordinator? = nil,
                             header: (Section) -> HubHeaderView?) {
            if let target {
                let target = Target(frame: row.convert(target.frame, to: collectionView), rise: target.rise)
                if let previous = focused, previous.section != section {
                    header(previous.section)?.applyShelfLift(nil, in: collectionView, with: coordinator)
                }
                focused = (section, ObjectIdentifier(row), target)
                header(section)?.applyShelfLift(target, in: collectionView, with: coordinator)
            } else if focused?.section == section, focused?.rowID == ObjectIdentifier(row) {
                focused = nil
                header(section)?.applyShelfLift(nil, in: collectionView, with: coordinator)
            }
        }

        func display(_ header: HubHeaderView, section: Section, in collectionView: UICollectionView) {
            header.applyShelfLift(focused?.section == section ? focused?.target : nil, in: collectionView)
        }
    }

    static func animate(_ rise: CGFloat, on view: UIView, with coordinator: UIFocusAnimationCoordinator,
                        isCurrent: @escaping () -> Bool = { true }) {
        let transform = CGAffineTransform(translationX: 0, y: -rise)
        guard view.transform != transform else { return }
        let changes: (UIFocusAnimationContext) -> Void = { [weak view] _ in
            guard isCurrent() else { return }
            view?.transform = transform
        }
        if rise > 0 {
            coordinator.addCoordinatedFocusingAnimations(changes, completion: nil)
        } else {
            coordinator.addCoordinatedUnfocusingAnimations(changes, completion: nil)
        }
    }
}
