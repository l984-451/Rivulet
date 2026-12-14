// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SwiftUI
import Testing
import UIKit
@testable import Rivulet

@MainActor
func makeTestPlayerController(_ vm: UniversalPlayerViewModel) -> PlayerContainerViewController {
    PlayerContainerViewController(rootView: Color.black, viewModel: vm, inputCoordinator: PlaybackInputCoordinator())
}

@MainActor
func trackRows(in view: UIView) -> [CardTrackRowButton] {
    if let row = view as? CardTrackRowButton { return [row] }
    return view.subviews.flatMap(trackRows)
}

@MainActor
final class PlayerResultGate<Value: Sendable> {
    private var result: Value?
    private var continuation: CheckedContinuation<Value, Never>?

    func wait() async -> Value {
        if let result { return result }
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilRequested(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitForPlayerCondition(sourceLocation: sourceLocation) { continuation != nil }
    }

    func resolve(_ value: Value) {
        guard result == nil else { return }
        result = .some(value)
        continuation?.resume(returning: value)
        continuation = nil
    }
}
