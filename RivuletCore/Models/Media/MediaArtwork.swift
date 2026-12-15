// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MediaArtwork.swift
//  Rivulet
//
//  Resolved artwork URLs for a media item. The provider builds these at
//  construction time so views never construct backend-specific URLs.
//  Each is optional because not every backend has every kind.
//

import Foundation

nonisolated struct MediaArtwork: Hashable, Sendable, Codable {
    let poster: URL?
    let backdrop: URL?
    let thumbnail: URL?
    let logo: URL?
    let square: URL?

    init(poster: URL?, backdrop: URL?, thumbnail: URL?, logo: URL?, square: URL? = nil) {
        self.poster = poster
        self.backdrop = backdrop
        self.thumbnail = thumbnail
        self.logo = logo
        self.square = square
    }
}
