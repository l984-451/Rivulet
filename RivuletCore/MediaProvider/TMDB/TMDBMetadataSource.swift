// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  TMDBMetadataSource.swift
//  Rivulet
//
//  TMDB implementation of MetadataSource. Wraps the existing
//  TMDBDiscoverService and translates DTOs through TMDBMediaMapper.
//

import Foundation

protocol TMDBCatalogFetching: DiscoverFetching {
    func fetchDetail(tmdbId: Int, type: TMDBMediaType) async -> TMDBItemDetail?
    func fetchSection(_ section: TMDBDiscoverSection) async -> [TMDBListItem]
}

extension TMDBDiscoverService: TMDBCatalogFetching {}

final class TMDBMetadataSource: MetadataSource {
    private let service: any TMDBCatalogFetching

    init(service: any TMDBCatalogFetching = TMDBDiscoverService.shared) {
        self.service = service
    }

    func curatedSection(_ section: CuratedSection) async throws -> [MediaItem] {
        guard let plexSection = TMDBDiscoverSection(rawValue: section.rawValue) else {
            return []
        }
        let raw = await service.fetchSection(plexSection)
        return raw.map { TMDBMediaMapper.item($0) }
    }

    func itemDetail(_ ref: MediaItemRef) async throws -> MediaItemDetail {
        guard ref.providerID == TMDBMediaMapper.providerID,
              let (tmdbId, type) = TMDBMediaMapper.decodeItemID(ref.itemID) else {
            throw MediaProviderError.notFound
        }
        guard let detail = await service.fetchDetail(tmdbId: tmdbId, type: type) else {
            throw MediaProviderError.notFound
        }
        return TMDBMediaMapper.detail(detail)
    }

    func search(_ query: String) async throws -> [MediaItem] {
        // TMDBDiscoverService doesn't currently expose a /search endpoint.
        // Discover view doesn't search TMDB today; add when needed.
        return []
    }

    func recommendations(for ref: MediaItemRef) async throws -> [MediaItem] {
        // Both the proxy and direct TMDB transport support genre-based Discover.
        guard ref.providerID == TMDBMediaMapper.providerID,
              let (id, type) = TMDBMediaMapper.decodeItemID(ref.itemID),
              let detail = await service.fetchDetail(tmdbId: id, type: type) else { return [] }
        let genres = detail.genres.compactMap(\.id)
        guard !genres.isEmpty, !Task.isCancelled else { return [] }
        let titles = await service.discover(type: type, withGenres: genres, withKeywords: [])
        var seen: Set<Int> = [id]
        return titles.filter { $0.mediaType == type && seen.insert($0.id).inserted }
            .map { TMDBMediaMapper.item($0) }
    }
}
