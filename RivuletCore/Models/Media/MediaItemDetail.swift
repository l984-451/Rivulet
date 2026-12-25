// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MediaItemDetail.swift
//  Rivulet
//
//  Superset returned from provider.fullDetail(for:). The detail surface gates
//  its below-fold on detail arrival. Embeds the list-level MediaItem so
//  detail consumers don't need both types passed in.
//

import Foundation

struct MediaItemDetail: Sendable {
    var item: MediaItem
    /// Files the title is split into (Jellyfin and Emby `PartCount`, pt1/pt2).
    var partCount = 1

    let tagline: String?
    let genres: [String]
    let studios: [String]
    let cast: [MediaPerson]
    let directors: [MediaPerson]
    let writers: [MediaPerson]
    let chapters: [MediaChapter]
    let mediaSources: [MediaSource]
    /// Plex: a server file URL. Jellyfin and Emby: the first YouTube link in `RemoteTrailers`.
    let trailerURL: URL?
    let contentRating: String?
    var regionOfOrigin: String? = nil   // e.g. "United Kingdom" (Plex Country), if present
    /// Review scores in display order (`MediaRating.ordered`). The ratings
    /// worker's Metacritic / Letterboxd scores are merged in after load.
    var ratings: [MediaRating] = []
    /// Critic excerpts. Plex only: Jellyfin and Emby carry just a `CriticRating` score.
    var reviews: [CriticReview] = []

    // Wave 1 additions for the detail view
    let nextEpisode: MediaItem?      // shows only — Plex `OnDeck`, Jellyfin `/Shows/NextUp`
    let collections: [String]        // collection names this item is tagged with

    /// Trailers + extras (behind-the-scenes, featurettes, …). Provider-agnostic.
    /// Defaulted so existing constructors that don't supply it still compile.
    /// `playbackKey` is the provider's handle for playing the extra later.
    var extras: [Extra] = []

    /// Content advisory (Common Sense Media on Plex). Holds the local partial
    /// (age rating) first; replaced by the full Discover data when it arrives.
    /// Defaulted so existing constructors compile unchanged.
    var contentAdvisory: ContentAdvisory? = nil

    /// External ids keyed lowercase: "tmdb", "imdb", "tvdb".
    var externalIDs: [String: String] = [:]

    /// Plex's guid for the item: "plex://…" on a modern agent, the same on every server.
    var plexGUID: String? = nil

    /// The library the item sits in ("TV Shows 4K"), when the server says.
    var library: String? = nil

    /// Set while the server holds the title's versions back until asked (AIOStreams): the ref whose
    /// detail lists them. `VersionPicker.loadVersions` asks.
    var versionLoader: MediaItemRef? = nil

    /// The YouTube trailer the Trailers & Extras row offers, only when the title has no trailer of its own.
    var youTubeTrailerID: String? {
        guard !extras.contains(where: \.isTrailer) else { return nil }
        return trailerURL.flatMap(YouTubeTrailer.videoID(from:))
    }

    struct Extra: Sendable, Identifiable, Hashable {
        let id: String
        let title: String
        let thumbnailURL: URL?
        let duration: TimeInterval?   // seconds
        let playbackKey: String?      // provider-specific (Plex extra key / ratingKey)
        let providerID: String        // the server the extra plays from
        var subtype: ExtraSubtype = .unknown

        var isTrailer: Bool { subtype.isTrailer }
    }
}
