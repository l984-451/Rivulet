// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// How Dolby Vision Profile 7 plays (#811). Per device, never synced: it depends on the TV.
/// Applies from the next title.
enum DolbyVisionProfile7Mode: String, CaseIterable {
    /// Profile 8.1 with the FEL's luma folded into the RPU curves. The default.
    case foldCurves
    /// Plain Profile 8.1 conversion.
    case standard
    /// The HDR10 base layer, for every Dolby Vision title.
    case hdr10
    /// Both layers composed. Self-builds only (`dualLayerBuilt`).
    case dualLayer

    static let key = "dolbyVisionProfile7Mode"
    /// The old Dolby Vision FEL toggle, replaced by `.dualLayer`.
    static let legacyFELKey = "dolbyVisionFEL"

    var title: String {
        switch self {
        case .foldCurves: String(localized: "FEL Curves")
        case .standard: String(localized: "Standard")
        case .hdr10: "HDR10"
        case .dualLayer: String(localized: "Dual Layer")
        }
    }

    /// The options a picker lists.
    static func choices(dualLayerBuilt: Bool) -> [DolbyVisionProfile7Mode] {
        allCases.filter { $0 != .dualLayer || dualLayerBuilt }
    }

    /// The engine's load fields as plain values, so the mapping tests without the engine.
    struct HostValues: Equatable {
        var foldsCurves: Bool
        var baseLayerOnly: Bool
        var dualLayer: Bool
    }

    /// `.dualLayer` without a dual-layer build plays as the default.
    func hostValues(dualLayerBuilt: Bool) -> HostValues {
        switch self {
        case .foldCurves: HostValues(foldsCurves: true, baseLayerOnly: false, dualLayer: false)
        case .standard: HostValues(foldsCurves: false, baseLayerOnly: false, dualLayer: false)
        case .hdr10: HostValues(foldsCurves: false, baseLayerOnly: true, dualLayer: false)
        case .dualLayer:
            dualLayerBuilt ? HostValues(foldsCurves: false, baseLayerOnly: false, dualLayer: true)
                           : DolbyVisionProfile7Mode.foldCurves.hostValues(dualLayerBuilt: false)
        }
    }

    /// The saved choice. The first read after the old FEL toggle moves a stored On to Dual Layer
    /// and removes the toggle (Off was the engine default anyway).
    static func current(defaults: UserDefaults = .standard) -> DolbyVisionProfile7Mode {
        if let raw = defaults.string(forKey: key), let mode = DolbyVisionProfile7Mode(rawValue: raw) { return mode }
        guard let legacy = defaults.object(forKey: legacyFELKey) as? Bool else { return .foldCurves }
        defaults.removeObject(forKey: legacyFELKey)
        guard legacy else { return .foldCurves }
        defaults.set(DolbyVisionProfile7Mode.dualLayer.rawValue, forKey: key)
        return .dualLayer
    }
}
