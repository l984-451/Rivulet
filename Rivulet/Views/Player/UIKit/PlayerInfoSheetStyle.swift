// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlayerInfoSheetStyle.swift
//  Rivulet
//
//  Shared row/section builders and value formatters for the player's info
//  surfaces: the Details pane (`PlayerDetailsPaneView`, media facts and live
//  stats).
//
//  Builders touch UIKit and are `@MainActor`; formatters are pure and
//  `nonisolated` so they are unit-testable off the main actor.
//

import UIKit

enum PlayerInfoSheetStyle {

    /// Sheets hug content at `.defaultHigh`, the same priority as a label's
    /// default compression resistance, and that tie clipped long text instead of
    /// scrolling it. Required resistance breaks the tie.
    @MainActor
    private static func resistVerticalSqueeze(_ label: UILabel) {
        label.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    // MARK: - Row builders

    /// Section heading: the title, then a hairline rule running out to the
    /// sheet's trailing edge so the sections read apart at a glance.
    @MainActor
    static func sectionLabel(_ text: String) -> UIView {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.textColor = UIColor.white.withAlphaComponent(0.5)
        // Explicit, so the stack stretches the rule and not the title. Both
        // default to 250 horizontally, and `.fill` then stretches whichever
        // comes first — which would be the label.
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let rule = UIView()
        rule.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        rule.heightAnchor.constraint(equalToConstant: 2).isActive = true

        let heading = UIStackView(arrangedSubviews: [label, rule])
        heading.axis = .horizontal
        heading.alignment = .center
        heading.spacing = 12
        return heading
    }

    @MainActor
    static func bodyLabel(_ text: String, secondary: Bool) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 20, weight: .regular)
        label.textColor = secondary ? UIColor.white.withAlphaComponent(0.6) : .white
        label.numberOfLines = 0
        resistVerticalSqueeze(label)
        return label
    }

    @MainActor
    static func infoRow(_ label: String, _ value: String) -> UILabel {
        let row = UILabel()
        row.numberOfLines = 0
        row.attributedText = infoRowText(label, value)
        resistVerticalSqueeze(row)
        return row
    }

    /// The "Label: value" attributed string used by every info row. Exposed so
    /// live sheets (Advanced tab) can refresh a row's value in place each tick
    /// with identical styling instead of rebuilding the label.
    ///
    /// The value is set in MONOSPACED DIGITS. On the Advanced tab these values
    /// are rewritten every second, and in the proportional system font each
    /// digit has its own width, so a counter ticking 1 → 8 → 11 visibly
    /// reflows the text after it. Same face, same weight, fixed digit advance.
    @MainActor
    static func infoRowText(_ label: String, _ value: String) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: "\(label): ",
            attributes: [.font: UIFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: UIColor.white.withAlphaComponent(0.6)]
        )
        text.append(NSAttributedString(
            string: value,
            attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 20, weight: .regular), .foregroundColor: UIColor.white]
        ))
        return text
    }
}
