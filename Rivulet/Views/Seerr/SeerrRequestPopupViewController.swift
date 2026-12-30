// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The Seerr request popup: a short list of destination servers and, once Advanced is opened, two columns:
// the servers on the left and the quality profiles of the server that has focus on the right. The shared
// tile menu is a single column, so this is a small panel of its own in the same style (glass panel,
// MenuRowButton rows, grow-from-the-tile entrance, TileMenuPlacement).

import UIKit

final class SeerrRequestPopupViewController: UIViewController {
    private let options: SeerrDestinationMenu
    private let sourceFrame: CGRect?
    private let choose: @MainActor (SeerrQualityOption) -> Void

    private var expanded = false
    /// The server whose profiles the right column shows.
    private var shownServer: SeerrDestination
    private var serverRows: [Int: MenuRowButton] = [:]
    private var profileRows: [MenuRowButton] = []
    private var preferredRow: MenuRowButton?
    private var isDismissing = false

    private let panelHolder = UIView()
    private var panel: UIVisualEffectView!
    private let leftStack = UIStackView()
    private let rightStack = UIStackView()
    private let leftScroll = UIScrollView()
    private let rightScroll = UIScrollView()
    private let divider = UIView()
    private var leftWidth: NSLayoutConstraint!
    private var rightWidth: NSLayoutConstraint!
    private let dimColor = UIColor.black.withAlphaComponent(0.30)

    private let rowHeight: CGFloat = 66
    private let panelInset: CGFloat = 16
    private let panelVerticalInset: CGFloat = 21

    init(menu: SeerrDestinationMenu, sourceFrame: CGRect?,
         choose: @escaping @MainActor (SeerrQualityOption) -> Void) {
        self.options = menu
        self.sourceFrame = sourceFrame
        self.choose = choose
        self.shownServer = menu.servers[0]
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let effect: UIVisualEffect
        if #available(tvOS 26.0, *) { effect = UIGlassEffect() } else { effect = UIBlurEffect(style: .regular) }
        panel = UIVisualEffectView(effect: effect)
        panel.layer.cornerRadius = 50
        panel.layer.cornerCurve = .continuous
        panel.clipsToBounds = true

        for (scroll, stack) in [(leftScroll, leftStack), (rightScroll, rightStack)] {
            stack.axis = .vertical
            stack.alignment = .fill
            stack.translatesAutoresizingMaskIntoConstraints = false
            scroll.showsVerticalScrollIndicator = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: panelVerticalInset),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -panelVerticalInset),
                stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: panelInset),
                stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -panelInset),
                stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -panelInset * 2),
            ])
        }
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        divider.translatesAutoresizingMaskIntoConstraints = false
        let content = panel.contentView
        [leftScroll, divider, rightScroll].forEach { content.addSubview($0) }
        leftWidth = leftScroll.widthAnchor.constraint(equalToConstant: 450)
        rightWidth = rightScroll.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            leftScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            leftScroll.topAnchor.constraint(equalTo: content.topAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            leftWidth,
            divider.leadingAnchor.constraint(equalTo: leftScroll.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -28),
            rightScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            rightScroll.topAnchor.constraint(equalTo: content.topAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            rightWidth,
        ])

        rebuild()
        let placement = TileMenuPlacement.place(panel: measuredPanelSize(), beside: sourceFrame, in: view.bounds)
        panelHolder.frame = placement.frame
        panel.frame = panelHolder.bounds
        panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        panelHolder.addSubview(panel)
        view.addSubview(panelHolder)
        let anchor = placement.anchor
        let frame = panelHolder.frame
        panelHolder.layer.anchorPoint = anchor
        panelHolder.layer.position = CGPoint(x: frame.minX + frame.width * anchor.x, y: frame.minY + frame.height * anchor.y)
        panelHolder.transform = CGAffineTransform(scaleX: 0.02, y: 0.02)
        panel.alpha = 0

        let menuTap = UITapGestureRecognizer(target: self, action: #selector(menuPressed))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menuTap)
    }

    private func action(_ title: String, _ image: String, _ run: @escaping () -> Void) -> TileMenuAction {
        TileMenuAction(verbatim: title, systemImage: image, handler: run)
    }

    /// A row; the popup stays open behind Advanced and Simple.
    private func button(_ action: TileMenuAction, staysOpen: Bool = false) -> MenuRowButton {
        MenuRowButton(action: action) { [weak self] handler in
            if staysOpen { handler() } else { self?.animateOut { handler() } }
        }
    }

    /// Redraws both columns for the current mode and shown server.
    private func rebuild() {
        leftStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        serverRows = [:]
        let options = self.options
        var leftTitles: [String] = []
        func add(_ item: TileMenuAction, server: SeerrDestination? = nil, staysOpen: Bool = false) {
            let row = button(item, staysOpen: staysOpen)
            if let server { serverRows[server.id] = row }
            leftTitles.append(item.title)
            leftStack.addArrangedSubview(row)
        }
        func serverRow(_ server: SeerrDestination, title: String, symbol: String? = nil) -> TileMenuAction {
            action(title, symbol ?? (server.is4K ? "4k.tv" : "tv")) { [choose] in
                if let choice = options.choice(for: server) { choose(choice) }
            }
        }
        if expanded {
            // Every server by name (the only one too), the way back to the short list under them.
            for server in options.servers { add(serverRow(server, title: SeerrDestinationMenu.title(of: server)), server: server) }
            add(action(String(localized: "Simple"), "chevron.up") { [weak self] in self?.closeAdvanced() }, staysOpen: true)
        } else {
            for row in options.rows {
                switch row {
                case .server(let server): add(serverRow(server, title: SeerrDestinationMenu.title(of: server)), server: server)
                case .request(let server): add(serverRow(server, title: String(localized: "Request"), symbol: "plus.circle"), server: server)
                case .advanced:
                    add(action(String(localized: "Advanced"), "slider.horizontal.3") { [weak self] in self?.openAdvanced() }, staysOpen: true)
                }
            }
        }
        leftWidth.constant = Self.width(of: leftTitles)
        rebuildProfiles()
        divider.isHidden = !expanded
        rightScroll.isHidden = !expanded
    }

    /// The right column: the profiles of `shownServer`.
    private func rebuildProfiles() {
        rightStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        profileRows = []
        guard expanded else { rightWidth.constant = 0; return }
        let server = shownServer
        // As wide as the widest server's, so moving between servers doesn't resize the column.
        let titles = options.servers.flatMap { server in
            options.profiles(on: server).map { SeerrDestinationMenu.title(of: $0, on: server) }
        }
        for profile in options.profiles(on: server) {
            let row = button(action(SeerrDestinationMenu.title(of: profile, on: server), "slider.horizontal.3") { [choose] in
                choose(profile)
            })
            profileRows.append(row)
            rightStack.addArrangedSubview(row)
        }
        rightWidth.constant = min(Self.width(of: titles), 560)
    }

    private static func width(of titles: [String]) -> CGFloat {
        let font = MenuRowButton.titleFont
        let widest = titles.map { MenuRowButton.contentWidth(forTitleWidth: ($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        return min(max(ceil(widest) + 32, 450), 680)
    }

    private func measuredPanelSize() -> CGSize {
        let left = CGFloat(leftStack.arrangedSubviews.count) * rowHeight
        let right = CGFloat(rightStack.arrangedSubviews.count) * rowHeight
        let height = max(left, expanded ? right : 0) + panelVerticalInset * 2
        let width = leftWidth.constant + (expanded ? rightWidth.constant + 1 : 0)
        return CGSize(width: width, height: height)
    }

    private func relayout(focus: UIView?) {
        guard !isDismissing else { return }
        preferredRow = focus as? MenuRowButton
        let placement = TileMenuPlacement.place(panel: measuredPanelSize(), beside: sourceFrame, in: view.bounds)
        panelHolder.layer.anchorPoint = placement.anchor
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.panelHolder.frame = placement.frame
            self.panel.frame = self.panelHolder.bounds
            self.view.layoutIfNeeded()
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    // MARK: Modes

    private func openAdvanced() {
        expanded = true
        shownServer = options.servers[0]
        rebuild()
        relayout(focus: serverRows[shownServer.id])
    }

    private func closeAdvanced() {
        expanded = false
        rebuild()
        // Back on Advanced, the last row of the short list.
        relayout(focus: leftStack.arrangedSubviews.last)
    }

    // MARK: Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard expanded, let next = context.nextFocusedView as? MenuRowButton,
              let entry = serverRows.first(where: { $0.value === next }),
              entry.key != shownServer.id,
              let server = options.servers.first(where: { $0.id == entry.key }) else { return }
        shownServer = server
        rebuildProfiles()
        relayout(focus: next)
    }

    /// Left from a profile goes back to the server being shown, whatever row sits beside it.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard expanded, let from = context.previouslyFocusedView as? MenuRowButton, profileRows.contains(where: { $0 === from }),
              let next = context.nextFocusedView as? MenuRowButton, serverRows.values.contains(where: { $0 === next }),
              let current = serverRows[shownServer.id], next !== current else { return true }
        DispatchQueue.main.async { [weak self] in
            self?.preferredRow = current
            self?.setNeedsFocusUpdate()
            self?.updateFocusIfNeeded()
        }
        return false
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let preferredRow { return [preferredRow] }
        return [leftStack.arrangedSubviews.first].compactMap { $0 }
    }

    // MARK: Dismissal

    @objc private func menuPressed() {
        if expanded { closeAdvanced() } else { animateOut() }
    }

    private func animateOut(completion: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        let exit = UIViewPropertyAnimator(duration: 0.22, curve: .easeIn) {
            self.panelHolder.transform = CGAffineTransform(scaleX: 0.02, y: 0.02)
            self.panel.alpha = 0
            self.view.backgroundColor = .clear
        }
        exit.addCompletion { _ in self.dismiss(animated: false) { completion?() } }
        exit.startAnimation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let entrance = UIViewPropertyAnimator(duration: 0.42, dampingRatio: 0.82) {
            self.panelHolder.transform = .identity
            self.view.backgroundColor = self.dimColor
        }
        UIViewPropertyAnimator(duration: 0.15, curve: .easeOut) { self.panel.alpha = 1 }.startAnimation()
        entrance.startAnimation()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
}
