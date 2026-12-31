// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The detail page's Request pill: for a title the library doesn't have,
// it takes Play's place and shows Seerr's state. A movie is requested in place; a show opens its
// season list. `MediaDetailChromeView` puts it first in its metadata-only action row.

import Combine
import UIKit

@MainActor
enum SeerrRequestPill {
    /// The pill for `item`, or nil when Seerr is off, the profile is restricted, or the item is in a library.
    static func make(for item: MediaItem) -> FocusableActionButton? {
        guard let request = SeerrRequestModel(item: item) else { return nil }
        let view = View(request)
        let pill = view.build()
        // The button keeps the view alive through this closure; the view holds the button weakly.
        pill.onPrimaryAction = {
            guard let pill = view.button, let host = view.host, request.isLoaded, !request.isRequesting,
                  request.canRequest, host.presentedViewController == nil else { return }
            SeerrRequestFlow.start(request, title: item.title, from: host, sourceFrame: pill.convert(pill.bounds, to: nil))
        }
        return pill
    }

    @MainActor
    private final class View {
        let request: SeerrRequestModel
        weak var button: FocusableActionButton?
        private weak var icon: UIImageView?
        private weak var label: UILabel?
        private var changes: AnyCancellable?
        private var loadTask: Task<Void, Never>?

        init(_ request: SeerrRequestModel) { self.request = request }

        deinit { loadTask?.cancel() }

        var host: UIViewController? {
            guard let button else { return nil }
            return sequence(first: button as UIResponder, next: \.next).first { $0 is UIViewController } as? UIViewController
        }

        /// Same geometry as the detail page's Play and Watchlist pills: centered icon and title,
        /// at least `HeroPillButton.pillWidth` wide.
        func build() -> FocusableActionButton {
            let pill = FocusableActionButton()
            pill.translatesAutoresizingMaskIntoConstraints = false
            pill.layer.cornerRadius = HeroPillButton.buttonHeight / 2
            pill.layer.cornerCurve = .continuous
            let icon = UIImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.tintColor = .white
            icon.contentMode = .scaleAspectFit
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = HeroPillButton.titleFont
            label.textColor = .white
            let content = UIStackView(arrangedSubviews: [icon, label])
            content.translatesAutoresizingMaskIntoConstraints = false
            content.axis = .horizontal
            content.alignment = .center
            content.spacing = HeroPillButton.iconGap
            pill.addSubview(content)
            let resting = pill.widthAnchor.constraint(equalToConstant: HeroPillButton.pillWidth)
            resting.priority = .defaultLow
            NSLayoutConstraint.activate([
                pill.widthAnchor.constraint(greaterThanOrEqualToConstant: HeroPillButton.pillWidth),
                resting,
                pill.heightAnchor.constraint(equalToConstant: HeroPillButton.buttonHeight),
                content.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
                content.leadingAnchor.constraint(greaterThanOrEqualTo: pill.leadingAnchor, constant: HeroPillButton.sidePadding),
                content.trailingAnchor.constraint(lessThanOrEqualTo: pill.trailingAnchor, constant: -HeroPillButton.sidePadding),
                icon.widthAnchor.constraint(equalToConstant: 24),
                icon.heightAnchor.constraint(equalToConstant: 24),
            ])
            pill.invertOnFocus = [icon, label]
            button = pill
            self.icon = icon
            self.label = label
            render()
            // `objectWillChange` comes before the change; the main queue's next turn sees it made.
            changes = request.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.render() }
            loadTask = Task { [request] in await request.load() }
            return pill
        }

        private func render() {
            icon?.image = UIImage(systemName: request.state.symbolName)
            label?.text = request.buttonTitle
            button?.accessibilityLabel = request.buttonTitle
        }
    }
}
