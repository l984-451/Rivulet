// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit

final class ArtworkTrailingBadgesView: UIView {
    private let stack = UIStackView()
    private let dot = UIView()
    private let unwatchedBadge = SourceBadgeView(style: .onArtwork)
    private let editionBadge = SourceBadgeView(style: .onArtwork)

    var editionText: String? { editionBadge.text }
    var unwatchedText: String? { unwatchedBadge.text }
    var showsDot: Bool { dot.alpha > 0 }
    var showsBadges: Bool { stack.alpha > 0 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        stack.axis = .vertical
        stack.alignment = .trailing
        stack.spacing = 6
        stack.addArrangedSubview(unwatchedBadge)
        stack.addArrangedSubview(editionBadge)
        stack.alpha = 0

        dot.alpha = 0
        dot.backgroundColor = UIColor(white: 1, alpha: 0.35)
        dot.layer.cornerRadius = 6
        dot.layer.borderWidth = 1
        dot.layer.borderColor = UIColor(white: 1, alpha: 0.5).cgColor
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.35
        dot.layer.shadowRadius = 3
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)

        for view in [stack, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            dot.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            dot.widthAnchor.constraint(equalToConstant: 12),
            dot.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setEdition(_ edition: String?) {
        editionBadge.text = MediaItem.shortEdition(edition)
    }

    func setUnwatchedCount(_ count: Int?) {
        unwatchedBadge.text = count?.formatted()
    }

    func setFocused(_ focused: Bool) {
        let hasBadge = editionText != nil || unwatchedText != nil
        stack.alpha = focused && hasBadge ? 1 : 0
        stack.transform = focused ? .identity : scaleFromTopTrailing(0.5, size: stack.bounds.size)
        dot.alpha = hasBadge && !focused ? 1 : 0
        dot.transform = focused ? CGAffineTransform(scaleX: 1.8, y: 1.8) : .identity
    }

    private func scaleFromTopTrailing(_ scale: CGFloat, size: CGSize) -> CGAffineTransform {
        let direction: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        return CGAffineTransform(translationX: direction * size.width * (1 - scale) / 2,
                                 y: -size.height * (1 - scale) / 2)
            .scaledBy(x: scale, y: scale)
    }
}
