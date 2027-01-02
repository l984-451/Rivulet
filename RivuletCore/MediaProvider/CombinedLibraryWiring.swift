// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// Installs the default-off combined provider and rebuilds it when the setting changes.
@MainActor
enum CombinedLibraryWiring {
    private static var observer: NSObjectProtocol?
    private static var afterChange: (() -> Void)?

    static func install(afterChange: (() -> Void)? = nil) {
        // Tests own the registry and must not read the device's accounts or start catalog requests.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        Self.afterChange = afterChange
        MediaProviderRegistry.includesCombinedLibrary = CombinedLibrarySettings.isOn()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: CombinedLibrarySettings.changedNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in refresh() }
        }
    }

    static func refresh() {
        MediaProviderRegistry.includesCombinedLibrary = CombinedLibrarySettings.isOn()
        MediaProviderRegistry.shared.populateFromCurrentAuth()
        afterChange?()
    }
}
