// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Settings > Servers > Seerr > Sign In with Quick Connect: the code to enter in Jellyfin, shown large,
// while the app asks Seerr every 3 seconds (5 minutes at most) whether it has been entered.

import UIKit

final class SeerrQuickConnectViewController: UIViewController {
    private let client: SeerrClient
    private let code: SeerrQuickConnect
    /// The session once the code is entered; nil on Cancel.
    private let onFinish: (Result<SeerrSession?, Error>) -> Void
    private var polling: Task<Void, Never>?
    private var cancelButton: PopupPillButton!
    private var finished = false

    init(client: SeerrClient, code: SeerrQuickConnect, onFinish: @escaping (Result<SeerrSession?, Error>) -> Void) {
        self.client = client
        self.code = code
        self.onFinish = onFinish
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.6)

        let effect: UIVisualEffect
        if #available(tvOS 26.0, *) { effect = UIGlassEffect() }
        else { effect = UIBlurEffect(style: .regular) }
        let blur = UIVisualEffectView(effect: effect)
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.layer.cornerRadius = 38
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        view.addSubview(blur)

        let title = label(String(localized: "Quick Connect"), font: .systemFont(ofSize: 34, weight: .bold), alpha: 1)
        let codeLabel = label(code.code, font: .monospacedDigitSystemFont(ofSize: 120, weight: .heavy), alpha: 1)
        codeLabel.accessibilityLabel = code.code.map(String.init).joined(separator: " ")
        let message = label(String(localized: "Enter this code in Jellyfin > Settings > Quick Connect on a device that’s already signed in."),
                            font: .systemFont(ofSize: 26, weight: .regular), alpha: 0.85)
        let waiting = label(String(localized: "Waiting for the code…"),
                            font: .systemFont(ofSize: 22, weight: .regular), alpha: 0.6)
        cancelButton = PopupPillButton(title: String(localized: "Cancel"), destructive: false) { [weak self] in
            self?.finish(.success(nil))
        }

        let stack = UIStackView(arrangedSubviews: [title, codeLabel, message, waiting, cancelButton])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 20
        stack.setCustomSpacing(36, after: waiting)
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)

        let pad: CGFloat = 56
        NSLayoutConstraint.activate([
            blur.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            blur.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            blur.widthAnchor.constraint(equalToConstant: 900),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: pad),
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: pad),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -pad),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -pad),
            cancelButton.heightAnchor.constraint(equalToConstant: 72),
        ])

        let menuTap = UITapGestureRecognizer(target: self, action: #selector(menuPressed))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menuTap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        guard polling == nil else { return }
        let client = client, secret = code.secret
        polling = Task { [weak self] in
            do {
                guard let session = try await client.waitForQuickConnect(secret: secret) else {
                    throw SeerrError.quickConnectTimedOut
                }
                self?.finish(.success(session))
            } catch is CancellationError {
                self?.finish(.success(nil))
            } catch {
                self?.finish(.failure(error))
            }
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [cancelButton].compactMap { $0 } }

    @objc private func menuPressed() { finish(.success(nil)) }

    private func finish(_ result: Result<SeerrSession?, Error>) {
        guard !finished else { return }
        finished = true
        polling?.cancel()
        dismiss(animated: true) { [onFinish] in onFinish(result) }
    }

    private func label(_ text: String, font: UIFont, alpha: CGFloat) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = .white.withAlphaComponent(alpha)
        label.numberOfLines = 0
        label.textAlignment = .center
        return label
    }
}
