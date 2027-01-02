// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// What every app asks of Seerr outside a request itself: whether it is on, what a title asks it
// for, search results to request, a title's trailer and recommendations, and the quality profiles
// a request can name.

import Foundation
import os

@MainActor
enum SeerrCatalog {
    static let log = Logger(subsystem: "com.rivulet.app", category: "Seerr")
    static let didRequestNotification = Notification.Name("SeerrCatalogDidRequest")

    struct RequestUpdate: Sendable {
        let kind: SeerrTitle.Kind
        let tmdbID: Int
        let availability: SeerrAvailability
    }

    static func notifyRequested(kind: SeerrTitle.Kind, tmdbID: Int, availability: SeerrAvailability) {
        NotificationCenter.default.post(
            name: didRequestNotification,
            object: RequestUpdate(kind: kind, tmdbID: tmdbID, availability: availability)
        )
    }

    private(set) static var sessionExpired = false
    private static var expiryShown = false

    static func expired(_ credential: SeerrCredential?, at base: URL) {
        guard case .session = credential, let current = SeerrSettings.saved.credentials,
              current.base == base, current.credential == credential else { return }
        sessionExpired = true
    }

    static func takeExpiryNotice() -> Bool {
        guard sessionExpired, !expiryShown else { return false }
        expiryShown = true
        return true
    }

    static func sessionRenewed() {
        sessionExpired = false
        expiryShown = false
    }

    static var isAvailable: Bool {
        SeerrSettings.isConfigured && !PlexUserProfileManager.shared.isRestrictedProfile
    }

    /// What a title not in the library asks Seerr for, or nil for anything else.
    static func target(_ item: MediaItem) -> (kind: SeerrTitle.Kind, tmdbID: Int)? {
        guard item.isMetadataOnly, let id = item.tmdbID else { return nil }
        switch item.kind {
        case .movie: return (.movie, id)
        case .show: return (.tv, id)
        default: return nil
        }
    }

    /// A library outage only takes over the entire search page if Seerr has no matches either.
    static func searchError(_ libraryError: String?, titles: [SeerrTitle]) -> String? {
        titles.isEmpty ? libraryError : nil
    }

    /// Seerr's results for `query`, minus what is already available. A Seerr that is down or
    /// misconfigured gives none; the library's own results don't depend on it.
    static func search(_ query: String) async -> [SeerrTitle] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isAvailable, let client = SeerrClient.configured else { return [] }
        do {
            let revision = SeerrSettings.revision
            let titles = try await client.search(trimmed)
            guard isAvailable, revision == SeerrSettings.revision, !Task.isCancelled else { return [] }
            return SeerrTitle.requestable(titles)
        } catch is CancellationError {
            return []
        } catch {
            log.error("Seerr search failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// More Like This: the catalog's titles or Seerr's, whichever come first, then Seerr's, which are closer matches.
    static func relatedUpdates(to item: MediaItem) -> AsyncStream<[MediaItem]> {
        let source = MetadataSourceRegistry.shared.source(for: item.ref.providerID)
        let client = SeerrClient.configured, target = target(item)
        return relatedUpdates(
            catalog: { (try? await source?.recommendations(for: item.ref)) ?? [] },
            seerr: {
                guard let client, let target else { return [] }
                return ((try? await client.recommendations(target.kind, target.tmdbID)) ?? []).map(\.mediaItem)
            })
    }

    static func relatedUpdates(catalog: @escaping @MainActor () async -> [MediaItem],
                               seerr: @escaping @MainActor () async -> [MediaItem]) -> AsyncStream<[MediaItem]> {
        AsyncStream { continuation in
            let work = Task {
                await withTaskGroup(of: (isSeerr: Bool, titles: [MediaItem]).self) { group in
                    group.addTask { (false, await catalog()) }
                    group.addTask { (true, await seerr()) }
                    for await answer in group where !answer.titles.isEmpty {
                        continuation.yield(answer.titles)
                        if answer.isSeerr { group.cancelAll(); break }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// Whether a signed-in server has the movie, by its TMDB id. A server that takes longer than `limit`
    /// counts as not having it, so the Request button never waits on one that is down.
    static func isMovieOwned(_ tmdbID: Int, on servers: [any MediaProvider]? = nil,
                             limit: Duration = .seconds(3)) async -> Bool {
        let title = TitleMatch(kind: .movie, externalIDs: ["tmdb": String(tmdbID)], plexGUID: nil)
        let servers = servers ?? TitleCopies.servers(in: .shared)
        guard !servers.isEmpty else { return false }
        // Not a task group: it would wait for every server before giving the first one's answer.
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        let asks = servers.map { server in
            Task { answer.yield(((try? await server.ownedItems(matching: [title], limit: 1)) ?? []).isEmpty == false) }
        }
        defer { asks.forEach { $0.cancel() } }
        return await WatchTogetherSession.within(limit) {
            var waiting = servers.count
            for await found in answers {
                if found { return true }
                waiting -= 1
                if waiting == 0 { break }
            }
            return false
        } ?? false
    }

    // MARK: - Quality

    private struct QualityCacheKey: Hashable {
        let base: URL
        let kind: SeerrTitle.Kind
    }

    private static var qualityCache: [QualityCacheKey: (fetched: Date, options: [SeerrQualityOption])] = [:]

    static func invalidateQualityCache() {
        qualityCache.removeAll()
    }

    /// The quality profiles a movie or show can be requested in, Seerr's default first. Kept for
    /// five minutes per server: profiles change rarely and each read asks every Radarr or Sonarr server.
    static func qualityOptions(_ kind: SeerrTitle.Kind) async -> [SeerrQualityOption] {
        guard let client = SeerrClient.configured else { return [] }
        let key = QualityCacheKey(base: client.base, kind: kind)
        if let cached = qualityCache[key], Date().timeIntervalSince(cached.fetched) < 300 { return cached.options }
        do {
            let revision = SeerrSettings.revision
            let options = try await client.qualityOptions(kind)
            guard revision == SeerrSettings.revision, !Task.isCancelled else { return [] }
            qualityCache[key] = (Date(), options)
            return options
        } catch is CancellationError {
            return []
        } catch {
            log.error("Seerr quality profiles failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}

extension SeerrTitle: Identifiable {
    var id: String { "\(kind.rawValue):\(tmdbID)" }

    /// "Movie · 2021" / "TV Show · 2024", for a search row.
    var subtitle: String {
        let kindName = kind == .movie ? String(localized: "Movie") : String(localized: "TV Show")
        guard let year = releaseDate?.prefix(4), year.count == 4 else { return kindName }
        return "\(kindName) · \(year)"
    }
}

extension SeerrTitle {
    /// The title as a metadata-only item, the same shape Discover's TMDB titles have, so the
    /// detail page can open it.
    @MainActor var mediaItem: MediaItem {
        TMDBMediaMapper.item(TMDBListItem(
            id: tmdbID, title: title, overview: overview,
            posterPath: posterPath, backdropPath: backdropPath,
            releaseDate: releaseDate, voteAverage: nil,
            mediaType: kind == .movie ? .movie : .tv))
    }
}

extension SeerrAvailability {
    /// The SF Symbol each app draws beside the state.
    var symbolName: String {
        switch self {
        case .requestable: "plus.circle"
        case .requested, .processing: "clock"
        case .partiallyAvailable, .available: "checkmark.circle"
        case .blocklisted: "nosign"
        }
    }
}
