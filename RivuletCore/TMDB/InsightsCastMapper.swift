// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  InsightsCastMapper.swift
//  Rivulet
//
//  Maps TMDB credits / Plex roles into MediaPerson values for the
//  player's Insights cast panel (P1 of Insights feature).
//

import Foundation

enum InsightsCastMapper {

    private static let tmdbProfileBase = "https://image.tmdb.org/t/p/w342"

    static func mediaPeople(fromTMDB credits: [TMDBCredit], titleTmdbId: Int, titleIsMovie: Bool) -> [MediaPerson] {
        credits.compactMap { credit in
            guard let name = credit.name, !name.isEmpty else { return nil }
            return MediaPerson(
                id: credit.id.map { "tmdb-person-\($0)" } ?? "tmdb-person-\(name)",
                name: name,
                role: credit.character,
                imageURL: credit.profilePath.flatMap { URL(string: tmdbProfileBase + $0) },
                titleTmdbId: titleTmdbId,
                titleIsMovie: titleIsMovie
            )
        }
    }

    static func mediaPeople(fromPlexRoles roles: [PlexRole], serverURL: String, authToken: String,
                            titleTmdbId: Int?, titleIsMovie: Bool) -> [MediaPerson] {
        roles.compactMap { role in
            guard let name = role.tag, !name.isEmpty else { return nil }
            return MediaPerson(
                id: role.id,
                name: name,
                role: role.role,
                imageURL: personThumbURL(role.thumb, serverURL: serverURL, authToken: authToken),
                tagKey: role.tagKey,
                originActorId: role.originActorId,
                titleTmdbId: titleTmdbId,
                titleIsMovie: titleIsMovie
            )
        }
    }

    /// `people` with the Discover person key of the server's role of the same name, so a TMDB
    /// cast member's titles off the server (Known For) load as a server cast member's do.
    /// Names compare without case or accents. A name two people share, on the server or in
    /// `people`, or one the server lacks, gets no key.
    static func addingPlexKeys(to people: [MediaPerson], from roles: [PlexRole]) -> [MediaPerson] {
        var keys: [String: Set<String>] = [:]
        for role in roles {
            guard let name = role.tag, let key = role.tagKey, !key.isEmpty else { continue }
            keys[matchName(name), default: []].insert(key)
        }
        guard !keys.isEmpty else { return people }
        var namesakes: [String: Set<String>] = [:]
        for person in people { namesakes[matchName(person.name), default: []].insert(person.id) }
        return people.map { person in
            let name = matchName(person.name)
            guard person.tagKey == nil, namesakes[name]?.count == 1,
                  let found = keys[name], found.count == 1 else { return person }
            var person = person
            person.tagKey = found.first
            return person
        }
    }

    private static func matchName(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Plex people thumbs are either absolute (metadata CDN) or relative server
    /// paths; concatenating serverURL onto an absolute URL would break it.
    static func personThumbURL(_ thumb: String?, serverURL: String, authToken: String) -> URL? {
        guard let thumb, !thumb.isEmpty else { return nil }
        if thumb.hasPrefix("http://") || thumb.hasPrefix("https://") {
            return URL(string: thumb)
        }
        return URL(string: "\(serverURL)\(thumb)?X-Plex-Token=\(authToken)")
    }
}
