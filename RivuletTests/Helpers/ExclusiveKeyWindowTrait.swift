// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Testing
import UIKit

@MainActor
struct TestKeyWindow {
    private let window: UIWindow
    private let previousKeyWindow: UIWindow?

    init(rootViewController: UIViewController, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                                 sourceLocation: sourceLocation)
        previousKeyWindow = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.rootViewController = rootViewController
    }

    func makeKeyAndVisible() {
        window.makeKeyAndVisible()
    }

    func restorePreviousWindow() {
        window.isHidden = true
        previousKeyWindow?.makeKey()
    }
}

@MainActor
func waitForPlayerCondition(timeout: Duration = .seconds(2),
                            sourceLocation: SourceLocation = #_sourceLocation,
                            _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !predicate(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(predicate(), sourceLocation: sourceLocation)
}

nonisolated struct ExclusiveKeyWindowTrait: TestTrait, TestScoping {
    private static let gate = Gate()

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @concurrent @Sendable () async throws -> Void) async throws {
        try await Self.gate.run(function)
    }

    private actor Gate {
        private var isHeld = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func run(_ function: @concurrent @Sendable () async throws -> Void) async throws {
            await acquire()
            defer { release() }
            try await function()
        }

        private func acquire() async {
            if isHeld {
                await withCheckedContinuation { waiters.append($0) }
            } else {
                isHeld = true
            }
        }

        private func release() {
            if waiters.isEmpty {
                isHeld = false
            } else {
                waiters.removeFirst().resume()
            }
        }
    }
}
