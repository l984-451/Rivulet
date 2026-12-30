// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Long-press action menu for poster tiles: a glass panel at the pressed tile over a dimmed backdrop.
// Hand-built because UIKit context menus never engage on tvOS 26; driven by `TileLongPress`.
// Each row owns Select through a press-typed tap (a bare control's primaryAction misses Select).

import UIKit

/// One tappable entry in the tile long-press menu. Plain data + closure —
/// deliberately not UIAction, whose handler cannot be invoked publicly.
struct TileMenuAction {
    let title: String
    let systemImage: String
    var destructive: Bool = false
    /// Smaller gray lines under the title, one label each.
    var details: [String] = []
    let handler: () -> Void
    /// Set on a row that waits on the server: it shows a spinner until this answers with the real row.
    private(set) var resolve: (@MainActor @Sendable () async -> TileMenuAction)?
    /// Every title the row may end up with, so the panel is wide enough before it knows.
    private(set) var sizingTitles: [String] = []
    /// A checkbox: pressing it runs the handler, and the menu stays open.
    private(set) var checked: (@MainActor () -> Bool)?
    /// Read again after each checkbox press.
    private(set) var liveTitle: (@MainActor () -> String)?
    private(set) var enabled: (@MainActor () -> Bool)?

    /// A literal `title` is extracted to the string catalog; a server's text goes through `verbatim:`.
    init(title: String.LocalizationValue, systemImage: String, destructive: Bool = false, handler: @escaping () -> Void) {
        self.init(verbatim: String(localized: title), systemImage: systemImage, destructive: destructive, handler: handler)
    }

    init(verbatim title: String, systemImage: String, destructive: Bool = false, handler: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.destructive = destructive
        self.handler = handler
    }

    /// A row that shows `title` and a spinner until `resolve` returns the real action.
    static func pending(title: String.LocalizationValue, sizedFor titles: [String],
                        resolve: @escaping @MainActor @Sendable () async -> TileMenuAction) -> TileMenuAction {
        var action = TileMenuAction(title: title, systemImage: "", handler: {})
        action.resolve = resolve
        action.sizingTitles = titles
        return action
    }

    /// Select runs `toggle` and the menu stays open; the box follows `checked`.
    static func checkbox(verbatim title: String, checked: @escaping @MainActor () -> Bool,
                         toggle: @escaping () -> Void) -> TileMenuAction {
        var action = TileMenuAction(verbatim: title, systemImage: "circle", handler: toggle)
        action.checked = checked
        return action
    }

    /// A row that follows the menu's checkboxes: its title, and whether it can be pressed. `sizedFor` lists
    /// the titles it may show.
    static func live(systemImage: String, sizedFor titles: [String], title: @escaping @MainActor () -> String,
                     enabled: @escaping @MainActor () -> Bool, handler: @escaping () -> Void) -> TileMenuAction {
        var action = TileMenuAction(verbatim: titles.first ?? "", systemImage: systemImage, handler: handler)
        action.sizingTitles = titles
        action.liveTitle = title
        action.enabled = enabled
        return action
    }

    /// The same row, dimmed; Select does nothing.
    var disabled: TileMenuAction {
        var action = self
        action.enabled = { false }
        return action
    }
}

/// What a menu is about, shown above its actions: the programme a Live TV
/// menu acts on, with its time and a few lines of description. Optional; tile
/// menus leave it out.
struct TileMenuHeader {
    let title: String
    var detail: String? = nil
    var summary: String? = nil
}

/// Installs the select long-press that opens tile menus. One shared
/// permissive delegate: the recognizer must be allowed to run alongside
/// the collection view's own press recognizers or the system's
/// select-press recognition forces it to fail before it can begin.
@MainActor
enum TileLongPress {
    static let minimumPressDuration: TimeInterval = 0.6

    private final class SimultaneousDelegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }

    private static let sharedDelegate = SimultaneousDelegate()

    static func makeRecognizer(target: Any?, action: Selector) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer(target: target, action: action)
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        recognizer.minimumPressDuration = minimumPressDuration
        recognizer.delegate = sharedDelegate
        return recognizer
    }

    /// Select for a view that also opens a menu on hold: fires on release, and
    /// never once `longPress` has claimed the press.
    static func makeSelectTap(target: Any?, action: Selector,
                              yieldingTo longPress: UILongPressGestureRecognizer) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer(target: target, action: action)
        tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        tap.cancelsTouchesInView = false
        tap.delegate = sharedDelegate
        tap.require(toFail: longPress)
        return tap
    }

    /// The collection-view cell that currently has focus, resolved from the
    /// engine's focused view (focus can sit on the cell or a subview).
    /// Not `UIScreen.focusedView`: this app's focus is scene-based, and that
    /// accessor raises an assertion (crashed Live TV Browse's `viewWillAppear`).
    static func focusedCell(in collectionView: UICollectionView) -> IndexPath? {
        var view = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem as? UIView
        while let current = view {
            if let cell = current as? UICollectionViewCell,
               let indexPath = collectionView.indexPath(for: cell) {
                return indexPath
            }
            view = current.superview
        }
        return nil
    }
}

/// Where the tile menu sits: beside the tile, right of it when there is room. Top edges line up, or,
/// when the panel would run off the bottom, bottom edges, so it grows upward like the system menu.
/// A panel taller than the safe area is cut to it; the popup scrolls its rows.
enum TileMenuPlacement {
    static func place(panel fullPanel: CGSize, beside tile: CGRect?, in bounds: CGRect)
        -> (frame: CGRect, anchor: CGPoint) {
        let safe = bounds.insetBy(dx: 80, dy: 50)
        let panel = CGSize(width: fullPanel.width, height: min(fullPanel.height, safe.height))
        let gap: CGFloat = 19.5
        guard let tile else {
            let origin = CGPoint(x: bounds.midX - panel.width / 2, y: bounds.midY - panel.height / 2)
            return (CGRect(origin: origin, size: panel), CGPoint(x: 0.5, y: 0.5))
        }
        var origin = CGPoint(x: tile.maxX + gap, y: tile.minY)
        var anchor = CGPoint(x: 0, y: 0)
        if origin.x + panel.width > safe.maxX {
            origin.x = tile.minX - gap - panel.width
            anchor.x = 1
        }
        if origin.y + panel.height > safe.maxY {
            origin.y = tile.maxY - panel.height
            anchor.y = 1
        }
        origin.x = min(max(origin.x, safe.minX), safe.maxX - panel.width)
        origin.y = min(max(origin.y, safe.minY), safe.maxY - panel.height)
        return (CGRect(origin: origin, size: panel), anchor)
    }
}

final class TileMenuPopupViewController: UIViewController {

    /// Action groups, run together as Apple's menu does; only a header gets a divider.
    private let sections: [[TileMenuAction]]
    private let header: TileMenuHeader?
    /// The pressed tile's frame in window coordinates. The popup is
    /// full-screen, so window coords map 1:1 onto its view. The panel
    /// top-aligns with the tile and sits beside it.
    private let sourceFrame: CGRect?
    private var firstRow: MenuRowButton?
    private var rows: [MenuRowButton] = []
    private var panel: UIVisualEffectView!
    /// Takes the panel's place, corner anchor and scale. UIKit re-hosts a glass view's layer, and
    /// with those on the effect view the rows drew away from the panel on a 4K 1st gen (#486).
    private let panelHolder = UIView()
    /// The dim the backdrop animates to.
    private let dimColor = UIColor.black.withAlphaComponent(0.30)
    private(set) var isDismissing = false

    /// Present with `animated: false` — entrance/exit run in-controller so
    /// the panel can grow from / shrink to the tile's corner.
    init(sections: [[TileMenuAction]], sourceFrame: CGRect? = nil, header: TileMenuHeader? = nil) {
        self.sections = sections.filter { !$0.isEmpty }
        self.header = header
        self.sourceFrame = sourceFrame
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Layout constants, matched against a screenshot of the system menu
    // (1920x1080), tvOS 27: 66pt row pitch (`MenuRowButton`), no group dividers,
    // glass panel with 16pt content inset, panel corner 50.
    private static let panelInset: CGFloat = 16
    private static let maximumWidth: CGFloat = 680
    /// For rows with details, whose titles are file names.
    private static let maximumDetailWidth: CGFloat = 900
    /// Above the first row and below the last: Apple's first row centre sits 54 down.
    private let panelVerticalInset: CGFloat = 21
    private let dividerVerticalPad: CGFloat = 8

    override func viewDidLoad() {
        super.viewDidLoad()

        // The system menu dims the UI behind the panel; content stays
        // visible (no blur). Starts clear; the entrance animates it in.
        view.backgroundColor = .clear

        var arranged: [UIView] = []
        let headerView = header.map(Self.makeHeaderView)
        if let headerView {
            arranged.append(headerView)
            if !sections.isEmpty { arranged.append(DividerView()) }
        }
        for section in sections {
            for action in section {
                let row = MenuRowButton(action: action) { [weak self] handler in
                    guard action.checked != nil else {
                        self?.animateOut { handler() }
                        return
                    }
                    handler()
                    self?.rows.forEach { $0.refresh() }
                }
                rows.append(row)
                if firstRow == nil { firstRow = row }
                arranged.append(row)
            }
        }

        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let effect: UIVisualEffect
        if #available(tvOS 26.0, *) { effect = UIGlassEffect() }
        else { effect = UIBlurEffect(style: .regular) }
        panel = UIVisualEffectView(effect: effect)
        panel.layer.cornerRadius = 50
        panel.layer.cornerCurve = .continuous
        panel.clipsToBounds = true
        // The focus engine scrolls this when a menu is taller than the screen.
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: panel.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: panelVerticalInset),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -panelVerticalInset),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Self.panelInset),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Self.panelInset),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -Self.panelInset * 2),
        ])

        // Panel size: rows + dividers, wide enough for the longest title. A
        // header asks for a wider panel so its description reads as prose.
        let actions = sections.joined()
        let dividerCount = headerView != nil && !sections.isEmpty ? 1 : 0
        let minimumWidth: CGFloat = headerView == nil ? 450 : 620
        let maximumWidth = actions.contains { !$0.details.isEmpty } ? Self.maximumDetailWidth : Self.maximumWidth
        let panelWidth = min(max(Self.widestRowWidth(for: Array(actions)) + Self.panelInset * 2, minimumWidth), maximumWidth)
        var headerHeight: CGFloat = 0
        if let headerView {
            headerHeight = ceil(headerView.systemLayoutSizeFitting(
                CGSize(width: panelWidth - Self.panelInset * 2, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height)
        }
        let panelHeight = actions.reduce(0) { $0 + MenuRowButton.height(detailLines: $1.details.count) }
            + CGFloat(dividerCount) * (1 + dividerVerticalPad * 2)
            + headerHeight
            + panelVerticalInset * 2

        let placement = TileMenuPlacement.place(panel: CGSize(width: panelWidth, height: panelHeight),
                                                beside: sourceFrame, in: view.bounds)
        panelHolder.frame = placement.frame
        panel.frame = panelHolder.bounds
        panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        panelHolder.addSubview(panel)
        view.addSubview(panelHolder)

        // The system menu grows out of the tile-side corner and shrinks back into it.
        let anchor = placement.anchor
        let frame = panelHolder.frame
        panelHolder.layer.anchorPoint = anchor
        panelHolder.layer.position = CGPoint(x: frame.minX + frame.width * anchor.x,
                                             y: frame.minY + frame.height * anchor.y)

        // Entrance start state; animated in viewDidAppear.
        panelHolder.transform = CGAffineTransform(scaleX: 0.02, y: 0.02)
        panel.alpha = 0

        // Menu cancels (rows own Select via their own recognizers).
        let menuTap = UITapGestureRecognizer(target: self, action: #selector(menuPressed))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menuTap)
    }

    /// Title, a detail line, and up to four lines of summary, inset to line up
    /// with the row titles below.
    private static func makeHeaderView(_ header: TileMenuHeader) -> UIView {
        let title = UILabel()
        title.text = header.title
        title.font = .systemFont(ofSize: 32, weight: .bold)
        title.textColor = .white
        title.numberOfLines = 2

        let stack = UIStackView(arrangedSubviews: [title])
        stack.axis = .vertical
        stack.spacing = 8
        stack.alignment = .fill

        if let detail = header.detail, !detail.isEmpty {
            let label = UILabel()
            label.text = detail
            label.font = .systemFont(ofSize: 22, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.65)
            label.numberOfLines = 2
            stack.addArrangedSubview(label)
        }
        if let summary = header.summary, !summary.isEmpty {
            let label = UILabel()
            label.text = summary
            label.font = .systemFont(ofSize: 21, weight: .regular)
            label.textColor = UIColor.white.withAlphaComponent(0.8)
            label.numberOfLines = 4
            stack.setCustomSpacing(14, after: stack.arrangedSubviews.last ?? title)
            stack.addArrangedSubview(label)
        }

        let container = UIView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 26),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -26),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])
        return container
    }

    private static func widestRowWidth(for actions: [TileMenuAction]) -> CGFloat {
        var widest: CGFloat = 0
        func measure(_ text: String, _ font: UIFont) {
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            widest = max(widest, MenuRowButton.contentWidth(forTitleWidth: width))
        }
        for action in actions {
            ([action.title] + action.sizingTitles).forEach { measure($0, MenuRowButton.titleFont) }
            action.details.forEach { measure($0, MenuRowButton.detailFont) }
        }
        return ceil(widest)
    }

    /// Whether every title shows in full in a menu of plain rows.
    static func fitsPlainRows(_ titles: [String]) -> Bool {
        let rows = titles.map { TileMenuAction(verbatim: $0, systemImage: "", handler: {}) }
        return widestRowWidth(for: rows) + panelInset * 2 <= maximumWidth
    }

    @objc private func menuPressed() { animateOut() }

    /// Shrink back into the tile's corner, then tear down. `completion`
    /// runs after the dismissal (action handlers).
    func animateOut(completion: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        let exit = UIViewPropertyAnimator(duration: 0.22, curve: .easeIn) {
            self.panelHolder.transform = CGAffineTransform(scaleX: 0.02, y: 0.02)
            self.panel.alpha = 0
            self.view.backgroundColor = .clear
        }
        exit.addCompletion { _ in
            self.dismiss(animated: false) { completion?() }
        }
        exit.startAnimation()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [firstRow].compactMap { $0 }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Grow out of the tile's corner (the anchor set in viewDidLoad).
        let entrance = UIViewPropertyAnimator(duration: 0.42, dampingRatio: 0.82) {
            self.panelHolder.transform = .identity
            self.view.backgroundColor = self.dimColor
        }
        // The panel fades in faster than it grows, like the system menu.
        UIViewPropertyAnimator(duration: 0.15, curve: .easeOut) {
            self.panel.alpha = 1
        }.startAnimation()
        entrance.startAnimation()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
}

// MARK: - Divider

/// Hairline group separator, inset like the system menu's.
private final class DividerView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let line = UIView()
        line.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 1 + 8 * 2),
            line.heightAnchor.constraint(equalToConstant: 1),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Focusable action row

/// A focusable action row matching the system context menu's: SF-symbol
/// glyph leading, then the title. Focused = white capsule with dark
/// content (red capsule for destructive); unfocused = transparent on the
/// glass with white (red for destructive) content. Details go under the
/// title, gray, as the system menu's subtitle does.
private final class MenuRowButton: UIView {

    static let titleFont = UIFont.systemFont(ofSize: 25, weight: .medium)
    static let detailFont = UIFont.systemFont(ofSize: 21, weight: .regular)

    static func height(detailLines: Int) -> CGFloat {
        detailLines == 0 ? 66 : 64 + 28 * CGFloat(detailLines)
    }

    private static let leadingPad: CGFloat = 16
    private static let iconWidth: CGFloat = 40
    private static let iconTitleGap: CGFloat = 14
    private static let trailingPad: CGFloat = 30

    static func contentWidth(forTitleWidth titleWidth: CGFloat) -> CGFloat {
        leadingPad + iconWidth + iconTitleGap + titleWidth + trailingPad
    }

    /// The focus platter is taller than the row pitch: 74pt on a 66pt row.
    private static let highlightOverhang: CGFloat = 8
    private let highlight = UIView()
    private let iconView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let labelView = UILabel()
    private let detailLabels: [UILabel]
    private var destructive: Bool
    private let onPress: (@escaping () -> Void) -> Void
    private var handler: () -> Void
    private var isPending: Bool
    private let action: TileMenuAction

    override var canBecomeFocused: Bool { true }

    init(action: TileMenuAction, onPress: @escaping (@escaping () -> Void) -> Void) {
        self.destructive = action.destructive
        self.onPress = onPress
        self.handler = action.handler
        self.isPending = action.resolve != nil
        self.action = action
        self.detailLabels = action.details.map { line in
            let label = UILabel()
            label.text = line
            label.font = Self.detailFont
            return label
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let height = Self.height(detailLines: action.details.count)
        // A capsule on a plain row; a taller one stops short of the panel's own corner.
        highlight.layer.cornerRadius = min((height + Self.highlightOverhang) / 2, 40)
        highlight.layer.cornerCurve = .continuous
        highlight.translatesAutoresizingMaskIntoConstraints = false
        highlight.isUserInteractionEnabled = false
        addSubview(highlight)

        iconView.image = UIImage(systemName: action.systemImage)
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        if let resolve = action.resolve {
            spinner.startAnimating()
            Task { [weak self] in
                let resolved = await resolve()
                self?.apply(resolved)
            }
        }

        labelView.text = action.title
        labelView.font = Self.titleFont
        labelView.textAlignment = .left
        labelView.numberOfLines = 1
        // A long file name keeps its end, where the release group is.
        if !detailLabels.isEmpty { labelView.lineBreakMode = .byTruncatingMiddle }
        let text = UIStackView(arrangedSubviews: [labelView] + detailLabels)
        text.axis = .vertical
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)

        applyUnfocusedAppearance()
        refresh()

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            highlight.leadingAnchor.constraint(equalTo: leadingAnchor),
            highlight.trailingAnchor.constraint(equalTo: trailingAnchor),
            highlight.centerYAnchor.constraint(equalTo: centerYAnchor),
            highlight.heightAnchor.constraint(equalToConstant: height + Self.highlightOverhang),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leadingPad),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconWidth),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: Self.iconTitleGap),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.trailingPad),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(pressed))
        tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        addGestureRecognizer(tap)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() {
        guard !isPending, action.enabled?() != false else { return }
        onPress(handler)
    }

    /// Redraws what follows the menu's checkboxes.
    func refresh() {
        if let title = action.liveTitle { labelView.text = title() }
        if let checked = action.checked {
            iconView.image = UIImage(systemName: checked() ? "checkmark.circle.fill" : "circle")
        }
        alpha = action.enabled?() == false ? 0.4 : 1
    }

    /// The pending row becomes the real one in place.
    private func apply(_ action: TileMenuAction) {
        isPending = false
        handler = action.handler
        destructive = action.destructive
        spinner.stopAnimating()
        iconView.image = UIImage(systemName: action.systemImage)
        labelView.text = action.title
        isFocused ? applyFocusedAppearance() : applyUnfocusedAppearance()
    }

    private func applyUnfocusedAppearance() {
        highlight.backgroundColor = .clear
        let content: UIColor = destructive ? .systemRed : .white
        labelView.textColor = content.withAlphaComponent(isPending ? 0.5 : 1)
        detailLabels.forEach { $0.textColor = content.withAlphaComponent(0.6) }
        iconView.tintColor = content
        spinner.color = content
    }

    private func applyFocusedAppearance() {
        highlight.backgroundColor = destructive ? .systemRed : .white
        let content: UIColor = destructive ? .white : .black
        labelView.textColor = content.withAlphaComponent(isPending ? 0.5 : 1)
        detailLabels.forEach { $0.textColor = content.withAlphaComponent(0.6) }
        iconView.tintColor = content
        spinner.color = content
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                 with coordinator: UIFocusAnimationCoordinator) {
        let focused = context.nextFocusedView === self
        coordinator.animateFocusChange(gained: focused) {
            focused ? self.applyFocusedAppearance() : self.applyUnfocusedAppearance()
        }
    }
}
