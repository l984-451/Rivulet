// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MediaKind.swift
//  Rivulet
//
//  Type discriminator for any media item across the agnostic layer.
//

import Foundation

nonisolated enum MediaKind: String, Sendable, Hashable, Codable {
    case movie
    case show
    case season
    case episode
    case collection
    case playlist
    case person
    case unknown

    var titleKindLabel: String {
        switch self {
        case .movie: return String(localized: "Movie")
        case .show, .season, .episode: return String(localized: "TV Show")
        case .collection: return String(localized: "Collection")
        case .playlist: return String(localized: "Playlist")
        case .person: return String(localized: "Person")
        case .unknown: return ""
        }
    }
}
