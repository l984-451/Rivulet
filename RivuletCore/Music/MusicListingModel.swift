// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MusicListingModel.swift
//  Rivulet
//
//  SwiftUI's view of a MusicLibraryListing, for iOS and Mac.
//

import Combine
import Foundation

@MainActor
final class MusicListingModel: ObservableObject {
    let listing: MusicLibraryListing
    @Published private(set) var entries: [MusicLibraryEntry] = []
    @Published private(set) var destination: MusicLibraryDestination
    @Published private(set) var countText: String?
    @Published private(set) var failed = false
    /// True from a reset until the first page (or a failure) arrives.
    @Published private(set) var isLoading = true
    @Published private(set) var sort: MusicSort
    @Published private(set) var filter: MusicListFilter = .all
    @Published private(set) var isReversed = false
    @Published private(set) var letterIndex: LibraryAlphabetIndex?

    var isFavoritesOnly: Bool { filter == .favorites }

    /// Takes over `listing.onChange`, which has one owner. Starts on `destination`.
    init(listing: MusicLibraryListing, destination: MusicLibraryDestination = .recentlyAdded, filter: MusicListFilter = .all) {
        self.listing = listing
        self.destination = destination
        sort = listing.sort
        listing.onChange = { [weak self] _ in self?.mirror() }
        listing.onIndexChange = { [weak self] in self?.letterIndex = self?.listing.letterIndex }
        listing.show(destination, filter: filter)
    }

    func show(_ destination: MusicLibraryDestination) { listing.show(destination) }
    func setSort(_ sort: MusicSort, reversed: Bool = false) { listing.setSort(sort, reversed: reversed) }
    func setFilter(_ filter: MusicListFilter) { listing.setFilter(filter) }
    func setFavoritesOnly(_ on: Bool) { listing.setFavoritesOnly(on) }
    func setQuery(_ text: String) { listing.setQuery(text) }
    func loadThrough(_ offset: Int) async { await listing.loadThrough(offset) }
    func refresh() { listing.refresh() }
    func playAll(shuffled: Bool) { listing.playAll(shuffled: shuffled) }
    func playSong(at index: Int) { listing.playSong(at: index) }

    /// Call as `entries[index]` appears.
    func loadMoreIfNeeded(displaying index: Int) { listing.loadMoreIfNeeded(displaying: index) }

    private func mirror() {
        entries = listing.entries
        destination = listing.destination
        countText = listing.countText
        failed = listing.hasFailed
        isLoading = listing.total == nil && !listing.hasFailed
        sort = listing.sort
        filter = listing.listFilter
        isReversed = listing.isReversed
    }
}
