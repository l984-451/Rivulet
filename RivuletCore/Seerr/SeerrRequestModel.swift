// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// A title's request state for every app: what Seerr says about it in HD and 4K, its seasons,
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
    var seasons: [SeerrSeason] { title.seasons }
    /// What the signed-in user can request in; empty leaves it to Seerr.
    @Published private(set) var qualities: [SeerrQualityOption] = []
    @Published private(set) var isLoaded = false
    @Published private(set) var loadFailed = false
    @Published private(set) var isRequesting = false
    @Published var pendingApproval = false
    /// The last failure, for an alert.
    @Published var error: String?

    /// The title in HD and 4K. A movie is one without seasons.
    private var title = SeerrShow(status: SeerrStatus(.requestable), seasons: [])
    private var lastLoadError: String?
    private var loadedRevision: Int?
    private let clientProvider: @MainActor () -> SeerrClient?
    private let qualityProvider: @MainActor (SeerrTitle.Kind) async -> [SeerrQualityOption]
    private let isMovieOwned: @MainActor (Int) async -> Bool

    /// A model for a title not in the library, or nil when Seerr is off or the title is anything else.
    convenience init?(item: MediaItem) {
        guard SeerrCatalog.isAvailable, let target = SeerrCatalog.target(item) else { return nil }
        self.init(kind: target.kind, tmdbID: target.tmdbID)
    }

    init(kind: SeerrTitle.Kind,
         tmdbID: Int,
         clientProvider: @escaping @MainActor () -> SeerrClient? = { SeerrClient.configured },
         qualityProvider: @escaping @MainActor (SeerrTitle.Kind) async -> [SeerrQualityOption] = { await SeerrCatalog.qualityOptions($0) },
         isMovieOwned: @escaping @MainActor (Int) async -> Bool = { await SeerrCatalog.isMovieOwned($0) }) {
        self.kind = kind
        self.tmdbID = tmdbID
        self.clientProvider = clientProvider
        self.qualityProvider = qualityProvider
        self.isMovieOwned = isMovieOwned
    }

    // MARK: - What can be asked for

    /// HD (false) and 4K (true), as far as the user can request in them.
    private var classes: Set<Bool> { qualities.isEmpty ? [false] : Set(qualities.map(\.is4K)) }

    private func isOpen(_ seasons: [Int]?, is4K: Bool) -> Bool {
        kind == .movie ? title.status[is4K: is4K].canRequest : !title.open(seasons, is4K: is4K).isEmpty
    }

    var requestableSeasons: [Int] { seasons.filter { $0.status.canRequest(in: classes) }.map(\.number) }

    /// Whether the button does anything: a movie that can be requested, a show with a season left,
    /// or a failed load that the user can tap to retry.
    var canRequest: Bool { loadFailed || classes.contains { isOpen(nil, is4K: $0) } }

    /// The qualities still open for `seasons` (all of them when nil), or for the movie.
    func options(for seasons: [Int]? = nil) -> [SeerrQualityOption] {
        qualities.filter { isOpen(seasons, is4K: $0.is4K) }
    }

    /// The qualities to offer a choice of; nil when there is only one way to request.
    func choices(for seasons: [Int]? = nil) -> [SeerrQualityOption]? {
        let options = options(for: seasons)
        return options.count > 1 ? options : nil
    }

    /// The button's text. HD already on its way leaves only a 4K request, and the button says so.
    var buttonTitle: String {
        if let badge = state.badge { return badge }
        let only4K = classes.count == 2 && !isOpen(nil, is4K: false) && isOpen(nil, is4K: true)
        return only4K ? String(localized: "Request in 4K") : String(localized: "Request")
    }

    func availability(of season: SeerrSeason) -> SeerrAvailability { season.status.shown(for: classes) }

    /// A season's menu label: its name, with its state when it can't be requested.
    func label(for season: SeerrSeason) -> String {
        let name = season.name.isEmpty ? String(localized: "Season \(season.number)") : season.name
        guard let state = availability(of: season).badge else { return name }
        return "\(name) · \(state)"
    }

    // MARK: - Loading and requesting

    func load() async {
        guard let client = clientProvider() else { return }
        loadedRevision = SeerrSettings.revision
        loadFailed = false
        lastLoadError = nil
        async let options = qualityProvider(kind)
        // A show in the library can still miss seasons, so only a movie is settled by being there.
        async let owned = kind == .movie ? isMovieOwned(tmdbID) : false
        do {
            title = kind == .movie
                ? SeerrShow(status: try await client.movieStatus(tmdbID), seasons: [])
                : try await client.show(tmdbID)
            // Seerr knows only the libraries it scans. 4K stays Seerr's to say.
            if await owned, title.status.standard == .requestable { title.status.standard = .available }
            state = title.shown(for: classes)
        } catch is CancellationError {
            return
        } catch {
            loadFailed = true
            lastLoadError = error.localizedDescription
            SeerrCatalog.log.error("Seerr status failed: \(error.localizedDescription, privacy: .public)")
        }
        guard !Task.isCancelled else { return }
        qualities = await options
        state = title.shown(for: classes)
        isLoaded = true
    }

    /// Requests the movie, or `seasons` of the show (all that can be asked for when nil), in
    /// `quality` (the only one left, or Seerr's default, when nil).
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
        let options = options(for: numbers)
        let quality = quality ?? (options.count == 1 ? options.first : nil)
        guard qualities.isEmpty || quality != nil else { return }
        let is4K = quality?.is4K ?? false
        guard isOpen(numbers, is4K: is4K) else { return }
        let asked = title.open(numbers, is4K: is4K)
        isRequesting = true
        defer { isRequesting = false }
        do {
            let status = kind == .movie
                ? try await client.requestMovie(tmdbID, quality: quality)
                : try await client.requestShow(tmdbID, seasons: asked, quality: quality)
            // Another server or profile took over while Seerr answered: nothing here is about it.
            guard loadedRevision == SeerrSettings.revision else { return }
            pendingApproval = status == .pending
            title = title.requested(asked, is4K: is4K)
            state = title.shown(for: classes)
            SeerrCatalog.notifyRequested(kind: kind, tmdbID: tmdbID,
                                         availability: kind == .movie ? title.status.combined : state)
        } catch is CancellationError {
            return
        } catch {
            guard loadedRevision == SeerrSettings.revision else { return }
            self.error = error.localizedDescription
        }
    }
}
