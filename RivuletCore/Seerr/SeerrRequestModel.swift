// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// A title's request state for the SwiftUI apps (iOS, Mac): what Seerr says about it, its seasons,
// the quality profiles to choose from, and the request itself. The views only draw it.

import Combine
import Foundation
import os

@MainActor
final class SeerrRequestModel: ObservableObject {
    let kind: SeerrTitle.Kind
    let tmdbID: Int

    /// What the button says: Request while anything can still be asked for, else the state.
    @Published private(set) var state: SeerrAvailability = .requestable
    /// A show's seasons, specials left out; empty for a movie.
    @Published private(set) var seasons: [SeerrSeason] = []
    /// The profiles to choose from; one or none means there is nothing to choose.
    @Published private(set) var qualities: [SeerrQualityOption] = []
    @Published private(set) var isLoaded = false
    @Published private(set) var loadFailed = false
    @Published private(set) var isRequesting = false
    @Published var pendingApproval = false
    /// The last failure, for an alert.
    @Published var error: String?

    /// The show's own overall availability (e.g. `.partiallyAvailable`), kept separate from
    /// `state` (`pillState`, which stays `.requestable` while any season is still unrequested).
    private var showAvailability: SeerrAvailability = .requestable
    private var lastLoadError: String?
    private var loadedRevision: Int?
    private let clientProvider: @MainActor () -> SeerrClient?
    private let qualityProvider: @MainActor (SeerrTitle.Kind) async -> [SeerrQualityOption]

    /// A model for a title not in the library, or nil when Seerr is off or the title is anything else.
    convenience init?(item: MediaItem) {
        guard SeerrCatalog.isAvailable, let target = SeerrCatalog.target(item) else { return nil }
        self.init(kind: target.kind, tmdbID: target.tmdbID)
    }

    init(kind: SeerrTitle.Kind,
         tmdbID: Int,
         clientProvider: @escaping @MainActor () -> SeerrClient? = { SeerrClient.configured },
         qualityProvider: @escaping @MainActor (SeerrTitle.Kind) async -> [SeerrQualityOption] = { await SeerrCatalog.qualityOptions($0) }) {
        self.kind = kind
        self.tmdbID = tmdbID
        self.clientProvider = clientProvider
        self.qualityProvider = qualityProvider
    }

    var requestableSeasons: [Int] { SeerrSeasons.requestableNumbers(seasons) }

    /// Whether the button does anything: a movie that can be requested, a show with a season left,
    /// or a failed load that the user can tap to retry.
    var canRequest: Bool {
        if loadFailed { return true }
        return kind == .movie ? state.canRequest : !requestableSeasons.isEmpty
    }

    /// The quality to offer a choice of; nil when there is only one way to request.
    var qualityChoices: [SeerrQualityOption]? { qualities.count > 1 ? qualities : nil }

    func load() async {
        guard let client = clientProvider() else { return }
        loadedRevision = SeerrSettings.revision
        loadFailed = false
        lastLoadError = nil
        async let options = qualityProvider(kind)
        do {
            if kind == .movie {
                state = try await client.movieAvailability(tmdbID)
            } else {
                let show = try await client.show(tmdbID)
                showAvailability = show.availability
                seasons = show.seasons
                state = show.pillState
            }
        } catch is CancellationError {
            return
        } catch {
            loadFailed = true
            lastLoadError = error.localizedDescription
            SeerrCatalog.log.error("Seerr status failed: \(error.localizedDescription, privacy: .public)")
        }
        guard !Task.isCancelled else { return }
        qualities = await options
        isLoaded = true
    }

    /// Requests the movie, or `seasons` of the show (all that can be asked for when nil), in
    /// `quality` (Seerr's default when nil).
    func request(seasons numbers: [Int]? = nil, quality: SeerrQualityOption? = nil) async {
        guard isLoaded, !isRequesting, canRequest, loadedRevision == SeerrSettings.revision,
              let client = clientProvider() else { return }
        if loadFailed {
            isRequesting = true
            await load()
            isRequesting = false
            if loadFailed { self.error = lastLoadError }
            return
        }
        let quality = quality ?? (qualities.count == 1 ? qualities.first : nil)
        guard qualities.isEmpty || quality != nil else { return }
        isRequesting = true
        defer { isRequesting = false }
        do {
            if kind == .movie {
                pendingApproval = try await client.requestMovie(tmdbID, quality: quality) == .pending
                state = .requested
                SeerrCatalog.notifyRequested(kind: kind, tmdbID: tmdbID, availability: state)
            } else {
                let asked = numbers ?? requestableSeasons
                guard !asked.isEmpty, Set(asked).isSubset(of: requestableSeasons) else { return }
                pendingApproval = try await client.requestShow(tmdbID, seasons: asked, quality: quality) == .pending
                state = SeerrSeasons.availability(after: asked, of: seasons, was: showAvailability)
                seasons = seasons.map { season in
                    asked.contains(season.number)
                        ? SeerrSeason(number: season.number, name: season.name,
                                      episodeCount: season.episodeCount, availability: .requested)
                        : season
                }
                SeerrCatalog.notifyRequested(kind: kind, tmdbID: tmdbID, availability: state)
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A season's menu label: its name, with its state when it can't be requested.
    static func label(for season: SeerrSeason) -> String {
        let name = season.name.isEmpty ? String(localized: "Season \(season.number)") : season.name
        guard !season.availability.canRequest, let state = season.availability.badge else { return name }
        return "\(name) · \(state)"
    }
}
