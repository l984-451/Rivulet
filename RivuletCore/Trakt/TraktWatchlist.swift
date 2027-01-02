// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley
//
//  TraktWatchlist.swift
//  Rivulet
//
//  The viewer's Trakt watchlist as a Discover rail. Owned external-ID matches
//  win over metadata-only fallbacks, and provider order breaks a tie deterministically.
//

import Combine
import Foundation
import Observation

@Observable @MainActor
final class TraktWatchlist {
    static let didChangeNotification = Notification.Name("rivulet.traktWatchlist.changed")

    private(set) var items: [MediaItem] = []
    private(set) var isLoading = false
    private var loadedKey: String?
    private var generation = 0
    private let isAvailable: @MainActor () -> Bool
    private let accountKey: @MainActor () -> Int
    private var lastProviders: [any MediaProvider]?
    private var lastClient: TraktClient?
    private var accountObservation: AnyCancellable?

    init(isAvailable: @escaping @MainActor () -> Bool = {
        TraktConfig.isConfigured && TraktAccount.shared.isSignedIn
    }, accountKey: @escaping @MainActor () -> Int = {
        TraktAccount.shared.generation
    }, generationPublisher: AnyPublisher<Int, Never>? = nil, observesSharedAccount: Bool = true) {
        self.isAvailable = isAvailable
        self.accountKey = accountKey
        let publisher: AnyPublisher<Int, Never>?
        if let generationPublisher {
            publisher = generationPublisher
        } else if observesSharedAccount {
            publisher = TraktAccount.shared.$generation.eraseToAnyPublisher()
        } else {
            publisher = nil
        }
        if let publisher {
            accountObservation = publisher.dropFirst().sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.sharedAccountDidChange() }
            }
        }
    }

    func load(providers: [any MediaProvider], client: TraktClient = .shared, force: Bool = false) async {
        lastProviders = providers
        lastClient = client
        guard isAvailable() else { invalidate(); return }
        let account = accountKey()
        let key = providers.map { $0.sessionKey }.joined(separator: ",") + "|\(account)"
        guard force || key != loadedKey else { return }
        if key != loadedKey {
            loadedKey = nil
            updateItems([])
        }
        generation += 1
        let ticket = generation
        isLoading = true
        defer { if ticket == generation { isLoading = false } }

        let entries = await client.watchlist(force: force, accountGeneration: account)
        guard validate(ticket: ticket, account: account) else { return }
        let mapped = await Self.items(entries, providers: providers)
        guard validate(ticket: ticket, account: account) else { return }
        updateItems(mapped)
        loadedKey = key
    }

    private func sharedAccountDidChange() async {
        invalidate()
        guard let lastProviders, let lastClient else { return }
        await load(providers: lastProviders, client: lastClient, force: true)
    }

    private func invalidate() {
        generation += 1
        loadedKey = nil
        isLoading = false
        updateItems([])
    }

    private func validate(ticket: Int, account: Int) -> Bool {
        guard ticket == generation, !Task.isCancelled else { return false }
        guard isAvailable(), accountKey() == account else { invalidate(); return false }
        return true
    }

    private func updateItems(_ newItems: [MediaItem]) {
        items = newItems
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// Maps watchlist entries in Trakt's order. A provider's external-ID answer is
    /// preferred; a TMDB id supplies a metadata-only tile when no server has it.
    static func items(_ entries: [TraktWatchlistEntry], providers: [any MediaProvider]) async -> [MediaItem] {
        guard !entries.isEmpty else { return [] }
        let matches = entries.map(\.match)
        var owned: [MediaItem] = []
        for provider in providers {
            // A bounded page is supported by every provider; matching itself remains external-ID only.
            owned += (try? await provider.ownedItems(matching: matches, limit: 200)) ?? []
        }

        var result: [MediaItem] = []
        var seenRefs = Set<MediaItemRef>()
        for entry in entries {
            let copy = owned.first { item in
                entry.match.matches(kind: item.kind, ids: item.externalIDs ?? [:])
            }
            let item = copy ?? metadataItem(entry)
            guard let item, seenRefs.insert(item.ref).inserted else { continue }
            result.append(item)
        }
        return result
    }

    private static func metadataItem(_ entry: TraktWatchlistEntry) -> MediaItem? {
        guard let id = entry.title.tmdb else { return nil }
        let type: TMDBMediaType = entry.kind == .movie ? .movie : .tv
        return TMDBMediaMapper.item(TMDBListItem(
            id: id, title: entry.title.title, overview: nil, posterPath: nil, backdropPath: nil,
            releaseDate: entry.title.year.map(String.init), voteAverage: nil, mediaType: type))
    }
}
