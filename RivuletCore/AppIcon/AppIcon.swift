// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// The home screen icons. The choice is kept here too: asking the system blocks the main thread
/// for seconds on some Apple TVs, so it is asked once per install.
@MainActor
enum AppIcon: String, CaseIterable, Identifiable {
    case standard, simpleColour, simpleWhite, pixel

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: return String(localized: "Default")
        case .simpleColour: return String(localized: "Simple Colour")
        case .simpleWhite: return String(localized: "Simple White")
        case .pixel: return String(localized: "Pixel")
        }
    }

    /// The asset catalog set; nil is the primary icon. iOS declares these in
    /// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`, tvOS in its Info.plist's `CFBundleAlternateIcons`.
    var assetName: String? {
        switch self {
        case .standard: return nil
        case .simpleColour: return "AppIconSimpleColor"
        case .simpleWhite: return "AppIconSimpleWhite"
        case .pixel: return "AppIconPixel"
        }
    }

    nonisolated static let storageKey = "appIcon"

    static var current: AppIcon {
        if let saved = UserDefaults.standard.string(forKey: storageKey).flatMap(AppIcon.init) { return saved }
        let name = HostPlatform.alternateIconName()
        let icon = allCases.first { $0.assetName == name } ?? .standard
        UserDefaults.standard.set(icon.rawValue, forKey: storageKey)
        return icon
    }

    func apply() {
        guard AppIcon.current != self else { return }
        HostPlatform.setAlternateIconName(assetName)
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }
}
