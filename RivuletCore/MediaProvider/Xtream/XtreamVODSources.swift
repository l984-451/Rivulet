// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  XtreamVODSources.swift
//  Rivulet
//
//  Which Xtream Live TV sources offer their films and series: all of them,
//  unless switched off on the source's page. One provider per source, kept
//  while its login is unchanged so its lists stay in memory.
//

import Foundation

@MainActor
enum XtreamVODSources {
    /// Source ids whose films and series are switched off. Stored as the exceptions, so a new source is on.
    static let disabledKey = "xtreamVODDisabledSources"

    /// Told when a switch changes; the app repopulates the registry and reloads its servers.
    static var onChanged: (() -> Void)?

    static func isEnabled(_ sourceID: String, defaults: UserDefaults = .standard) -> Bool {
        !(defaults.stringArray(forKey: disabledKey) ?? []).contains(sourceID)
    }

    static func setEnabled(_ enabled: Bool, for sourceID: String, defaults: UserDefaults = .standard) {
        var disabled = Set(defaults.stringArray(forKey: disabledKey) ?? [])
        if enabled { disabled.remove(sourceID) } else { disabled.insert(sourceID) }
        defaults.set(disabled.sorted(), forKey: disabledKey)
        onChanged?()
    }

    // MARK: - Content languages

    /// The viewer's film and series languages for every Xtream source. Unset follows the
    /// device's languages, with Multi first and English as a fallback.
    static let languagesKey = "xtreamVODContentLanguages"

    static func languages(defaults: UserDefaults = .standard) -> XtreamVODLanguages {
        guard let saved = defaults.stringArray(forKey: languagesKey) else { return .defaults() }
        return XtreamVODLanguages(origins: saved)
    }

    static func setLanguages(_ languages: XtreamVODLanguages, defaults: UserDefaults = .standard) {
        defaults.set(languages.origins, forKey: languagesKey)
        changed()
    }

    /// The languages used by every catalog listing. Keeping this as a separate read makes
    /// the provider's filtering explicit and leaves room for another presentation choice.
    static func shownLanguages(defaults: UserDefaults = .standard) -> XtreamVODLanguages {
        languages(defaults: defaults)
    }

    /// Posted when the central language selection changes, for screens listing titles.
    static let languagesChanged = Notification.Name("XtreamVODSources.languagesChanged")

    private static func changed() {
        onChanged?()
        NotificationCenter.default.post(name: languagesChanged, object: nil)
    }

    /// The origins each source's unfiltered titles carry, once its lists have loaded.
    static var availableOrigins: [String: [(origin: String, count: Int)]] = [:]

    /// Every source's origins together, most common first.
    static var allAvailableOrigins: [(origin: String, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in availableOrigins.values.joined() { counts[entry.origin, default: 0] += entry.count }
        return counts.map { ($0.key, $0.value) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }

    /// Whether any enabled Xtream source can offer films and series.
    static func offersLanguages(store: LiveTVDataStore? = nil) -> Bool {
        (store ?? .shared).xtreamSources.contains { isEnabled($0.id) }
    }

    /// Loads each source's lists once so Settings can offer the languages actually present.
    static func loadAvailableOrigins() async {
        for provider in providers() where availableOrigins[provider.id] == nil {
            _ = try? await provider.libraries()
        }
    }

    private static var built: [String: (account: XtreamAccount, name: String, provider: XtreamVODProvider)] = [:]

    /// A provider for each switched-on Xtream source in Live TV.
    static func providers(store: LiveTVDataStore? = nil) -> [XtreamVODProvider] {
        let sources = (store ?? .shared).xtreamSources.filter { isEnabled($0.id) }
        var next: [String: (account: XtreamAccount, name: String, provider: XtreamVODProvider)] = [:]
        for source in sources {
            if let kept = built[source.id], kept.account == source.account, kept.name == source.name {
                next[source.id] = kept
            } else {
                next[source.id] = (source.account, source.name,
                                   XtreamVODProvider(sourceID: source.id, displayName: source.name, account: source.account))
            }
        }
        built = next
        return sources.compactMap { next[$0.id]?.provider }
    }
}
