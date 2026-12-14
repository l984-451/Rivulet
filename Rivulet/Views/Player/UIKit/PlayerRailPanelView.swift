// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlayerRailPanelView.swift
//  Rivulet
//
//  The one floating glass popup shared by every rail button, cloned from AVKit's
//  tvOS 26 tool menus (measured with DEBUG `AVKitScrubProbe`). Menu dismisses;
//  content owns its own internal focus.
//

import UIKit

/// Rail-panel content with its own Menu handling (Insights going back from an
/// actor to the cast). The panel asks it before dismissing; the content cannot
/// use its own `pressesBegan`, since focus may sit on the panel itself.
protocol RailPanelMenuHandling {
    /// Return true if this content fully handled Menu itself (e.g. animated
    /// back to a sub-list) and the panel should stay open. Return false to
    /// let the panel dismiss as normal.
    func handleMenuPress() -> Bool
}

final class PlayerRailPanelView: UIView {
    typealias MenuSlide = (outgoing: PlayerRailPanelView, offset: CGFloat)

    /// Height available to panel CONTENT at the panel's full size. Content that
    /// wants a constant panel (rather than one that grows and shrinks with what
    /// it happens to be showing) constrains itself to this.
    static var fullContentHeight: CGFloat { Metrics.maxHeight - Metrics.padding * 2 }

    fileprivate enum Metrics {
        static let cornerRadius: CGFloat = 54
        static let buttonGap: CGFloat = 20.5
        /// Inset for free-form content. Menus (`CardTrackListView`) fill the platter.
        static let padding: CGFloat = 20
        static let maxHeight: CGFloat = 600
        static let screenMargin: CGFloat = 80
        /// AVKit grows the platter from 10% scale on this spring, both ways.
        static let collapsedScale: CGFloat = 0.1
        static let spring = UISpringTimingParameters(mass: 1, stiffness: 200, damping: 23, initialVelocity: .zero)
        static let springDuration: TimeInterval = 0.677
        static let contentFade: TimeInterval = 0.17
        static let contentFadeCurve = UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.33, y: 0), controlPoint2: CGPoint(x: 0.67, y: 1))
        // AVKit's info pane (device): a 1760-wide area whose bottom sits 52pt above
        // the screen's, 30pt below the risen pills; content starts 14pt down.
        // The pills rise 300; the 334 once used here came from the 1080p simulator.
        static let paneBottomInset: CGFloat = 52
        static let paneHeight: CGFloat = 264
        static let paneContentTop: CGFloat = 14
        static let panePillGap: CGFloat = 30
        static let paneCardRadius: CGFloat = 48
        // The close-on-Up stop above the risen pills, sized and spaced as
        // PauseInsightsView's.
        static let closeCatcherHeight: CGFloat = 10
        static let closeCatcherGap: CGFloat = 30
    }

    /// The risen pill row's top, measured from the screen bottom.
    static let risenPillTop: CGFloat = Metrics.paneBottomInset + Metrics.paneHeight
        + Metrics.panePillGap + PlayerInfoPillButton.regularHeight

    var onDismiss: (() -> Void)?

    /// Fired whenever this panel consumes a `.menu` press. The host arms its
    /// block-next-dismiss guard, since tvOS also echoes Menu as `dismiss(animated:)`.
    var onMenuHandled: (() -> Void)?

    /// Gives the hosted content first refusal on Menu (see `RailPanelMenuHandling`).
    func contentHandlesMenuPress() -> Bool {
        (content as? RailPanelMenuHandling)?.handleMenuPress() ?? false
    }

    private let backgroundEffectView: UIVisualEffectView
    private let content: UIView
    private lazy var maximumHeightConstraint = heightAnchor.constraint(lessThanOrEqualToConstant: Metrics.maxHeight)
    private var didDismiss = false
    private var springAnimator: UIViewPropertyAnimator?
    private var fadeAnimator: UIViewPropertyAnimator?
    private var outgoingSettingsPanel: PlayerRailPanelView?
    var allowsSettingsMenuSwitch = false
    weak var descriptionFocusOverlay: PlayerDescriptionOverlayView?

    /// An info pane (opened from a pill below the bar) rather than a popup.
    private(set) var isPane = false
    private weak var paneRail: PlayerRailView?

    private init(content: UIView, style: Style = .popup, glassEffect: UIGlassEffect = TransportControlButton.glassEffect()) {
        self.content = content
        backgroundEffectView = UIVisualEffectView(effect: glassEffect)
        super.init(frame: .zero)

        backgroundEffectView.clipsToBounds = true
        backgroundEffectView.layer.cornerRadius = Metrics.cornerRadius
        backgroundEffectView.layer.cornerCurve = .continuous


        let padding: CGFloat
        switch style {
        case .popup: padding = content is CardTrackListView ? 0 : Metrics.padding
        case .paneCard: padding = Metrics.padding
        case .paneContent: padding = 0
        }
        if style != .popup {
            backgroundEffectView.layer.cornerRadius = Metrics.paneCardRadius
        }
        if style == .paneContent {
            backgroundEffectView.isHidden = true
        }
        let topInset = style == .paneContent ? Metrics.paneContentTop : padding
        let bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding)
        if style == .paneContent { bottom.priority = .defaultLow }
        [backgroundEffectView, content].forEach {
            addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        NSLayoutConstraint.activate([
            maximumHeightConstraint,

            backgroundEffectView.topAnchor.constraint(equalTo: topAnchor),
            backgroundEffectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundEffectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundEffectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            content.topAnchor.constraint(equalTo: topAnchor, constant: topInset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            bottom,
        ])
    }

    private enum Style {
        case popup
        /// Pane content that draws its own surfaces (AVKit's Info card, card rows).
        case paneContent
        /// Free-form pane content on a glass card.
        case paneCard
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Presentation

    /// Builds the popup in `container` above `button` (right edges aligned) and
    /// grows it in. Passing the rail as `button` anchors to its top-right.
    @discardableResult
    static func present(content: UIView, width: CGFloat, in container: UIView, aboveRail rail: UIView,
                        towards button: UIView,
                        slide: MenuSlide? = nil,
                        glassEffect: UIGlassEffect = TransportControlButton.glassEffect()) -> PlayerRailPanelView {
        let panel = PlayerRailPanelView(content: content, glassEffect: glassEffect)
        panel.sourceButton = button as? TransportControlButton
        panel.sourceButton?.showsMenu = true
        container.addSubview(panel)
        panel.translatesAutoresizingMaskIntoConstraints = false

        // Below every label's compression resistance: when the screen margin
        // wins, the popup gives way, never the rail's own layout.
        let trailing = panel.trailingAnchor.constraint(equalTo: button.trailingAnchor)
        trailing.priority = .defaultLow + 250
        NSLayoutConstraint.activate([
            panel.widthAnchor.constraint(equalToConstant: content is CardTrackListView ? CardTrackListView.menuWidth : width),
            panel.bottomAnchor.constraint(equalTo: button.topAnchor, constant: -Metrics.buttonGap),
            trailing,
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: Metrics.screenMargin),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -Metrics.screenMargin),
        ])
        container.layoutIfNeeded()

        if let slide {
            panel.slideIn(from: slide.outgoing, offset: slide.offset)
        } else {
            panel.animatePopup(isPresenting: true)
            container.setNeedsFocusUpdate()
            container.updateFocusIfNeeded()
        }

        return panel
    }

    /// AVKit's info pane: the area under the risen pills. `cardWidth` puts
    /// free-form content on a glass card that wide; nil gives the content the
    /// full 1760 x 264 area to draw its own surfaces in. `replacing` swaps an
    /// open pane's tab in place, as moving across AVKit's pills does.
    @discardableResult
    static func presentPane(content: UIView, cardWidth: CGFloat?, in container: UIView,
                            rail: PlayerRailView, pill: UIView, riders: [UIView] = [],
                            replacing old: PlayerRailPanelView?) -> PlayerRailPanelView {
        old?.removeWithoutDismissing()
        let panel = PlayerRailPanelView(content: content, style: cardWidth == nil ? .paneContent : .paneCard)
        panel.isPane = true
        panel.paneRail = rail
        panel.riders = riders
        container.addSubview(panel)
        panel.translatesAutoresizingMaskIntoConstraints = false
        var constraints = [
            panel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: PlayerRailView.sideInset),
            panel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Metrics.paneBottomInset),
        ]
        if let cardWidth {
            constraints.append(panel.widthAnchor.constraint(equalToConstant: cardWidth))
        } else {
            constraints += [
                panel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -PlayerRailView.sideInset),
                panel.heightAnchor.constraint(equalToConstant: Metrics.paneHeight),
            ]
        }
        // The gap between the pills and the pane: Down from any pill enters the
        // content, and Up from the content returns to this tab's pill rather
        // than whichever pill sits above (which would switch the tab).
        let guide = UIFocusGuide()
        container.addLayoutGuide(guide)
        guide.preferredFocusEnvironments = [content]
        panel.tabPill = pill
        constraints += [
            guide.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            guide.bottomAnchor.constraint(equalTo: panel.topAnchor),
            guide.heightAnchor.constraint(equalToConstant: Metrics.panePillGap),
        ]
        panel.returnGuide = guide
        // Up from the risen pills (or Insights' sub-tabs) closes the pane, as Up
        // past PauseInsightsView's pills does: nothing else focusable sits above
        // them while a pane is up, so Up was a dead end and only Menu closed it.
        // An invisible stop in the rail, so the lift carries it: a gap above the
        // pill row, from the row's leading edge to the rail's trailing inset (over
        // the sub-tabs too), so Left/Right at either end of the row never pick it.
        let catcher = PaneCloseCatcher()
        catcher.isLive = { [weak panel] in
            guard let panel else { return false }
            return !panel.didDismiss && panel.window != nil
        }
        // Next turn: a focus request made inside this focus update is ignored,
        // and the hosts move focus to the bar in `onDismiss`.
        catcher.onFocus = { [weak panel] in DispatchQueue.main.async { panel?.dismissPanel() } }
        rail.addSubview(catcher)
        catcher.translatesAutoresizingMaskIntoConstraints = false
        constraints += [
            catcher.leadingAnchor.constraint(equalTo: rail.pillRowView.leadingAnchor),
            catcher.trailingAnchor.constraint(equalTo: rail.trailingAnchor, constant: -PlayerRailView.sideInset),
            catcher.bottomAnchor.constraint(equalTo: rail.pillRowView.topAnchor, constant: -Metrics.closeCatcherGap),
            catcher.heightAnchor.constraint(equalToConstant: Metrics.closeCatcherHeight),
        ]
        panel.closeCatcher = catcher
        NSLayoutConstraint.activate(constraints)
        container.layoutIfNeeded()

        // The pills end 30pt above the pane. AVKit raises the whole control
        // block and the pane together from below, on one 0.5s curve.
        let paneTop = panel.frame.minY
        // From the rail's center, which its lift transform leaves alone.
        let restingTop = rail.center.y - rail.bounds.height / 2 + rail.pillRowRestingTop
        let pillHeight = rail.pillRowView.bounds.height
        let lift = restingTop - (paneTop - Metrics.panePillGap - pillHeight)
        panel.paneLift = lift
        if let old, old.paneLift == lift {
            content.alpha = 0
            UIView.animate(withDuration: 0.25) { content.alpha = 1 }
            return panel
        }
        let motion = paneMotion()
        rail.setPaneLift(lift, motion: motion)
        if old == nil { panel.transform = CGAffineTransform(translationX: 0, y: lift) }
        // AVKit fades only its Info card in; custom tabs just ride up.
        if content is PlayerInfoCardView { content.alpha = 0 }
        motion.addAnimations {
            panel.transform = .identity
            content.alpha = 1
            riders.forEach { $0.transform = CGAffineTransform(translationX: 0, y: -lift) }
        }
        motion.startAnimation()
        return panel
    }

    /// AVKit's info pane move: 0.5s on Core Animation's default curve.
    private static func paneMotion() -> UIViewPropertyAnimator {
        UIViewPropertyAnimator(duration: 0.5, timingParameters: UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.25, y: 0.1), controlPoint2: CGPoint(x: 0.25, y: 1)))
    }

    private var returnGuide: UIFocusGuide?
    /// The pane's close-on-Up stop, a subview of the rail.
    private var closeCatcher: UIView?
    func isCloseFocusTarget(_ view: UIView) -> Bool { view === closeCatcher }
    private weak var tabPill: UIView?

    /// Where Up from the content goes: the tab's pill, or the sub-tab showing.
    func setReturnTarget(_ view: UIView) { tabPill = view }
    /// How far the control block rose for this pane.
    private var paneLift: CGFloat = 0
    /// Host views outside the rail (the scrub bar) that rise with it.
    private var riders: [UIView] = []

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil, let returnGuide {
            returnGuide.owningView?.removeLayoutGuide(returnGuide)
        }
        // The close-on-Up stop goes with the return guide.
        if superview == nil {
            closeCatcher?.removeFromSuperview()
            closeCatcher = nil
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let next = context.nextFocusedView else { return }
        if next.isDescendant(of: self) {
            returnGuide?.preferredFocusEnvironments = tabPill.map { [$0] } ?? []
        } else {
            returnGuide?.preferredFocusEnvironments = [content]
        }
    }

    /// A tab switch: the new pane takes over, so this one leaves with no
    /// dismissal side effects.
    private func removeWithoutDismissing() {
        didDismiss = true
        (content as? PlayerInfoCardView)?.cancelMetadataLoads()
        removeFromSuperview()
    }

    /// Scale about the bottom-right corner, the one nearest the button.
    private var collapsedTransform: CGAffineTransform {
        let corner = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        return CGAffineTransform(translationX: corner.x, y: corner.y)
            .scaledBy(x: Metrics.collapsedScale, y: Metrics.collapsedScale)
            .translatedBy(x: -corner.x, y: -corner.y)
    }

    /// AVKit's two clocks: the platter springs, the content fades on a short curve.
    private func animatePopup(isPresenting: Bool, completion: (() -> Void)? = nil) {
        stopPopupAnimations()
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let effect = backgroundEffectView.effect
        if isPresenting {
            content.alpha = 0
            if reduceMotion { backgroundEffectView.effect = nil }
        }
        if reduceMotion {
            transform = .identity
        } else {
            if isPresenting { transform = collapsedTransform }
            let target = isPresenting ? CGAffineTransform.identity : collapsedTransform
            let spring = UIViewPropertyAnimator(duration: Metrics.springDuration, timingParameters: Metrics.spring)
            spring.addAnimations { self.transform = target }
            springAnimator = spring
            spring.startAnimation()
        }

        // Completion rides the content fade, and closing clears the glass with
        // it: the shrunken platter otherwise sat on screen for the rest of the spring.
        let fade = UIViewPropertyAnimator(duration: Metrics.contentFade, timingParameters: Metrics.contentFadeCurve)
        fade.addAnimations {
            self.content.alpha = isPresenting ? 1 : 0
            if reduceMotion || !isPresenting {
                self.backgroundEffectView.effect = isPresenting ? effect : nil
            }
        }
        fade.addCompletion { _ in completion?() }
        fadeAnimator = fade
        fade.startAnimation()
    }

    private func stopPopupAnimations() {
        if springAnimator?.state == .active { springAnimator?.stopAnimation(true) }
        if let fadeAnimator, fadeAnimator.state == .active {
            fadeAnimator.stopAnimation(false)
            fadeAnimator.finishAnimation(at: .current)
        }
        outgoingSettingsPanel?.removeFromSuperview()
        outgoingSettingsPanel = nil
    }

    var visibleMenuHeight: CGFloat { layer.presentation()?.bounds.height ?? bounds.height }

    func addMenuResize(from startHeight: CGFloat, to animator: UIViewPropertyAnimator) {
        guard let menu = content as? CardTrackListView, let container = superview,
              startHeight > 0, abs(bounds.height - startHeight) > 0.5 else { return }
        let start = heightAnchor.constraint(equalToConstant: startHeight)
        // Keep the prepared scroll viewport at its destination size behind the resizing clip.
        UIView.performWithoutAnimation {
            menu.layoutWithFixedMenuPageHeight {
                maximumHeightConstraint.isActive = false
                start.isActive = true
                container.layoutIfNeeded()
                start.isActive = false
                maximumHeightConstraint.isActive = true
            }
        }
        animator.addAnimations { [weak container] in container?.layoutIfNeeded() }
    }

    private func slideIn(from outgoing: PlayerRailPanelView, offset: CGFloat) {
        let outgoingTransform = outgoing.layer.presentation()?.affineTransform() ?? outgoing.transform
        let outgoingContentAlpha = outgoing.content.layer.presentation().map { CGFloat($0.opacity) } ?? outgoing.content.alpha
        outgoing.stopPopupAnimations()
        outgoing.didDismiss = true
        outgoing.sourceButton?.showsMenu = false
        outgoing.isUserInteractionEnabled = false
        outgoingSettingsPanel = outgoing
        outgoing.transform = outgoingTransform
        outgoing.content.alpha = outgoingContentAlpha

        let effect = backgroundEffectView.effect
        backgroundEffectView.effect = nil
        content.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            transform = CGAffineTransform(translationX: offset, y: 0)
            let curve = UISpringTimingParameters(mass: 1, stiffness: 250, damping: 28, initialVelocity: .zero)
            let spring = UIViewPropertyAnimator(duration: 0, timingParameters: curve)
            spring.addAnimations {
                self.transform = .identity
            }
            springAnimator = spring
            spring.startAnimation()
        }

        let fade = UIViewPropertyAnimator(duration: Metrics.contentFade, timingParameters: Metrics.contentFadeCurve)
        fade.addAnimations {
            self.content.alpha = 1
            self.backgroundEffectView.effect = effect
            outgoing.content.alpha = 0
            outgoing.backgroundEffectView.effect = nil
        }
        fade.addCompletion { [weak self, weak outgoing] _ in
            outgoing?.removeFromSuperview()
            self?.outgoingSettingsPanel = nil
        }
        fadeAnimator = fade
        fade.startAnimation()
    }

    /// The info sheet has no row to highlight, so the platter rim brightens instead.
    func setFocusHighlight(_ focused: Bool) {
        layer.cornerRadius = Metrics.cornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = focused ? 1 : 0
        layer.borderColor = UIColor.white.withAlphaComponent(0.3).cgColor
    }

    /// The tool button this menu opened from, greyed while it is up (AVKit).
    private(set) weak var sourceButton: TransportControlButton?

    func settingsMenuSource(for focusedView: UIView) -> TransportControlButton? {
        guard allowsSettingsMenuSwitch, !didDismiss, window != nil,
              focusedView.isDescendant(of: self), let menu = content as? CardTrackListView,
              menu.allowsSettingsMenuSwitch(from: focusedView) else { return nil }
        return sourceButton
    }

    func completeSubtitleSelection(_ trackId: Int?) {
        if (content as? CardTrackListView)?.returnToSubtitleMenu(afterSelecting: trackId) != true {
            dismissPanel()
        }
    }

    func dismissPanel(hidingControls: Bool = false) {
        guard !didDismiss else { return }
        didDismiss = true
        (content as? PlayerInfoCardView)?.cancelMetadataLoads()
        sourceButton?.showsMenu = false
        isUserInteractionEnabled = false
        if isPane {
            let motion = Self.paneMotion()
            if !hidingControls { paneRail?.setPaneLift(nil, motion: motion) }
            motion.addAnimations {
                if !hidingControls {
                    self.transform = CGAffineTransform(translationX: 0, y: self.paneLift)
                }
                self.alpha = 0
                self.riders.forEach { $0.transform = .identity }
            }
            motion.addCompletion { [weak self] _ in self?.removeFromSuperview() }
            motion.startAnimation()
        } else {
            animatePopup(isPresenting: false) { [weak self] in
                self?.removeFromSuperview()
            }
        }
        // The host moves focus and restores state now, not when the spring settles.
        onDismiss?()
    }

    // MARK: - Focus

    /// A pane is never a focus stop itself: its content and the pills are.
    override var canBecomeFocused: Bool { !didDismiss && !isPane }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [content] }

    /// Fences focus inside the panel while it's still in the window
    /// (i.e. hasn't finished its dismiss animation/removal yet) —
    /// mirrors the fullScreenCover-style isolation the rest of the
    /// chrome relies on, scoped here since the panel isn't presented
    /// via a system modal.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        // While collapsing it is still on screen; keep focus from re-entering it.
        if didDismiss { return !(context.nextFocusedView?.isDescendant(of: self) ?? false) }
        guard window != nil else { return true }
        if let next = context.nextFocusedView,
           next.isDescendant(of: self) || descriptionFocusOverlay.map({ next.isDescendant(of: $0) }) == true {
            return true
        }
        // A pane shares focus with the pills (and sub-tabs) that switch it.
        if isPane, let rail = paneRail, let next = context.nextFocusedView, next.isDescendant(of: rail) {
            return true
        }
        return false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            // This is where Menu genuinely arrives while the panel is open:
            // tvOS delivers presses to the FOCUSED view and bubbles them up,
            // and the panel fences focus inside itself, so this override sits
            // on the chain between every focused descendant and the container
            // VC. Content gets first refusal (e.g. Insights' actor state
            // reverse-crossfades back to its list) before the whole panel
            // dismisses.
            onMenuHandled?()
            if !contentHandlesMenuPress() {
                dismissPanel()
            }
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            // Menu is fully consumed at began; an unswallowed ended
            // phase bubbles to the system and peels an extra layer
            // (dismisses the player itself on top of closing the
            // panel) — same trap as the container's own Menu handling.
            return
        }
        super.pressesEnded(presses, with: event)
    }

    /// The pane's close-on-Up stop: PauseInsightsView's invisible focus catcher
    /// (clear but not hidden, so the engine can land on it) with a live gate.
    private final class PaneCloseCatcher: UIView {
        var isLive: () -> Bool = { false }
        var onFocus: (() -> Void)?

        override var canBecomeFocused: Bool { isLive() }

        /// Only an Up move lands here, never a programmatic re-resolution that
        /// happens to fall through to the rail's topmost focus item.
        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            if context.nextFocusedView === self { return context.focusHeading.contains(.up) }
            return super.shouldUpdateFocus(in: context)
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            if context.nextFocusedView === self { onFocus?() }
        }
    }
}
