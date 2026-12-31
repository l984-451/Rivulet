// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI
import UIKit

/// Reports the window it sits in, by scene id, and every touch in that window.
/// Two windows side by side are both key and both active, so only a touch tells them apart.
struct IOSPlaybackWindowReader: UIViewRepresentable {
    let found: (String) -> Void
    let touched: (String) -> Void

    func makeUIView(context: Context) -> ReaderView { ReaderView(found: found, touched: touched) }
    func updateUIView(_ view: ReaderView, context: Context) {}

    static func dismantleUIView(_ view: ReaderView, coordinator: ()) { view.detach() }

    final class ReaderView: UIView {
        private let found: (String) -> Void
        private let touches = TouchReader()

        init(found: @escaping (String) -> Void, touched: @escaping (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            touches.touched = { [weak self] in
                if let id = self?.sceneID { touched(id) }
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private var sceneID: String? { window?.windowScene?.session.persistentIdentifier }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            window.addGestureRecognizer(touches)
            // Let SwiftUI finish updating before the host's state changes.
            DispatchQueue.main.async { [weak self] in
                if let self, let id = self.sceneID { self.found(id) }
            }
        }

        func detach() { touches.view?.removeGestureRecognizer(touches) }
    }

    /// Sees each touch begin and never claims one.
    private final class TouchReader: UIGestureRecognizer {
        var touched: (() -> Void)?

        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            touched?()
            state = .failed
        }
    }
}
