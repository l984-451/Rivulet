// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Settings > Library > Default Sort (#736): the order a library opens in until it is sorted by hand.
/// Never chosen, each app keeps its own default (Recently Added on tvOS, Title A-Z on iPhone, iPad
/// and Mac). A library that cannot sort the chosen way keeps that default too.
nonisolated enum LibraryDefaultSort {
    static let key = "libraryDefaultSort"

    /// What the setting offers: every sort a library menu can show.
    static let choices: [LibrarySortOption] = LibrarySortOption.allCases

    /// The chosen sort, nil while it was never chosen.
    static var chosen: LibrarySortOption? {
        UserDefaults.standard.string(forKey: key).flatMap(LibrarySortOption.init(rawValue:))
    }

    static func set(_ option: LibrarySortOption) {
        UserDefaults.standard.set(option.rawValue, forKey: key)
    }

    /// The sort for a library never sorted by hand: the chosen one where `offered` has it, else `fallback`.
    static func initial(offered: [LibrarySortOption], fallback: LibrarySortOption,
                        chosen: LibrarySortOption? = chosen) -> LibrarySortOption {
        guard let chosen, offered.contains(chosen) else { return fallback }
        return chosen
    }
}
