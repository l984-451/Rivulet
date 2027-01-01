// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit

final class HeroCreditsView: UIStackView {
    private static let preferredWidth: CGFloat = 410
    private static let creditFont = UIFont.systemFont(ofSize: 25, weight: .medium)
    /// Apple's whites, measured: the names at 0.5, "Starring" and "Director" at 0.3.
    private static let nameAlpha: CGFloat = 0.5
    private static let labelAlpha: CGFloat = 0.3
    private static let paragraphStyle: NSParagraphStyle = {
        // Apple's Starring line pitch.
        let lineHeight: CGFloat = 32.5
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private let castLabel = UILabel()
    private let directorLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        axis = .vertical
        // Apple starts the Director line 30 pt below the cast's last, not a full 32.5.
        spacing = -2.5
        let preferredWidth = widthAnchor.constraint(equalToConstant: Self.preferredWidth)
        preferredWidth.priority = .init(999)
        preferredWidth.isActive = true

        for label in [castLabel, directorLabel] {
            label.textAlignment = .natural
            label.lineBreakMode = Self.paragraphStyle.lineBreakMode
            label.isHidden = true
            addArrangedSubview(label)
        }
        castLabel.numberOfLines = 3
        directorLabel.numberOfLines = 2
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func setCredits(cast: [MediaPerson] = [], directors: [MediaPerson] = []) {
        render(castLabel, prefix: String(localized: "Starring "), names: cast.prefix(3).map(\.name))
        let directorNames = directors.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        render(directorLabel, prefix: String(localized: "Director") + " ", names: directorNames)
    }

    private func render(_ label: UILabel, prefix: String, names: [String]) {
        label.isHidden = names.isEmpty
        guard !names.isEmpty else {
            label.attributedText = nil
            return
        }

        let text = NSMutableAttributedString(string: prefix + names.joined(separator: ", "), attributes: [
            .font: Self.creditFont,
            .foregroundColor: UIColor.white.withAlphaComponent(Self.nameAlpha),
            .paragraphStyle: Self.paragraphStyle
        ])
        text.addAttribute(.foregroundColor, value: UIColor.white.withAlphaComponent(Self.labelAlpha),
                          range: NSRange(prefix.startIndex..<prefix.endIndex, in: prefix))
        label.attributedText = text
    }
}
