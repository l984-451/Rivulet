// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  RivuletLink.swift
//  Rivulet
//
//  The one definition of a `rivulet://` deep link. Compiled into the app AND
//  the Top Shelf extension, so the builder and the parser cannot drift.
//

import Foundation

struct RivuletLink: Equatable, Sendable {
    enum Action: String, Sendable {
        case play      // start playback at the resume point, or at `offset` (ms)
        case detail    // open the item's detail
    }

    /// A title named by public ids instead of a server's item: `tmdb=603&type=movie`,
    /// `imdb=tt0903747&season=1&episode=2`. Any app can build one; the app finds the server that has it.
    struct Title: Equatable, Sendable {
        enum Kind: String, Sendable {
            case movie, show
        }

        var tmdb: Int?
        /// "tt" and digits.
        var imdb: String?
        /// Required with `tmdb` (TMDB numbers movies and shows separately); nil means either with
        /// `imdb`, whose ids never collide.
        var kind: Kind?
        /// A show's season, and an episode in it. Season 0 is specials.
        var season: Int?
        var episode: Int?

        /// Checked, so a link that can't name one title is no link at all.
        init?(tmdb: Int?, imdb: String?, kind: Kind?, season: Int?, episode: Int?) {
            let imdb = imdb?.lowercased()
            if let tmdb, tmdb <= 0 { return nil }
            if let imdb, !(imdb.hasPrefix("tt") && imdb.count > 2 && imdb.dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber })) {
                return nil
            }
            guard tmdb != nil || imdb != nil else { return nil }
            if let season, season < 0 { return nil }
            if let episode, episode < 1 || season == nil { return nil }
            // A season or episode belongs to a show, whatever `type` was left out.
            let kind = season != nil ? (kind == .movie ? nil : .show) : kind
            if season != nil, kind == nil { return nil }
            if tmdb != nil, kind == nil { return nil }
            self.tmdb = tmdb
            self.imdb = imdb
            self.kind = kind
            self.season = season
            self.episode = episode
        }
    }

    static let scheme = "rivulet"

    let action: Action
    /// The item on its server. Empty for a title link, which names no server's item.
    let ratingKey: String
    /// A title link's ids; nil for an item link.
    let title: Title?
    /// The server the item was cached from, or the one a title link must be found on.
    /// Informational for the selected Plex server's item links: they resolve against it.
    var server: String?
    /// Explicit playback start in seconds. Only play links carry an offset.
    let startOffset: TimeInterval?

    init(_ action: Action, ratingKey: String, server: String? = nil,
         startOffset: TimeInterval? = nil) {
        self.init(action, ratingKey: ratingKey, title: nil, server: server, startOffset: startOffset)
    }

    init(_ action: Action, title: Title, server: String? = nil, startOffset: TimeInterval? = nil) {
        self.init(action, ratingKey: "", title: title, server: server, startOffset: startOffset)
    }

    private init(_ action: Action, ratingKey: String, title: Title?, server: String?, startOffset: TimeInterval?) {
        self.action = action
        self.ratingKey = ratingKey
        self.title = title
        self.server = server
        if action == .play, let startOffset, startOffset.isFinite, startOffset >= 0 {
            self.startOffset = startOffset
        } else {
            self.startOffset = nil
        }
    }

    /// Parses `rivulet://<action>?ratingKey=<key>` and `rivulet://<action>/<key>`, else a title:
    /// `rivulet://<action>?tmdb=<id>&type=movie|show[&season=<n>[&episode=<n>]]` or `imdb=tt<digits>`.
    /// The path form exists for senders that drop the query string (the Apple TV
    /// Companion channel). A query ratingKey wins when both are present; a ratingKey wins over a title.
    init?(url: URL) {
        guard url.scheme == Self.scheme,
              let action = url.host.flatMap(Action.init(rawValue:)),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        let server = value("server")
        // Plex's convention: whole milliseconds. A malformed offset is dropped, not the link.
        let offset = value("offset").flatMap { Int64($0) }.map { TimeInterval($0) / 1000 }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        let fromPath = segments.count == 1 ? String(segments[0]).removingPercentEncoding : nil
        if let ratingKey = [value("ratingKey"), fromPath].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            self.init(action, ratingKey: ratingKey, server: server, startOffset: offset)
            return
        }
        // Numbers that are present but malformed reject the link rather than widen it to the show.
        func number(_ name: String) -> Int?? {
            guard let raw = value(name) else { return .some(nil) }
            return Int(raw).map { .some($0) } ?? .none
        }
        let kind = value("type").map(Title.Kind.init(rawValue:))
        guard let tmdb = number("tmdb"), let season = number("season"), let episode = number("episode"),
              kind != .some(nil),
              let title = Title(tmdb: tmdb, imdb: value("imdb"), kind: kind ?? nil, season: season, episode: episode)
        else { return nil }
        self.init(action, title: title, server: server, startOffset: offset)
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = action.rawValue
        var items: [URLQueryItem] = []
        if let title {
            if let tmdb = title.tmdb { items.append(URLQueryItem(name: "tmdb", value: String(tmdb))) }
            if let imdb = title.imdb { items.append(URLQueryItem(name: "imdb", value: imdb)) }
            if let kind = title.kind { items.append(URLQueryItem(name: "type", value: kind.rawValue)) }
            if let season = title.season { items.append(URLQueryItem(name: "season", value: String(season))) }
            if let episode = title.episode { items.append(URLQueryItem(name: "episode", value: String(episode))) }
        } else {
            items.append(URLQueryItem(name: "ratingKey", value: ratingKey))
        }
        if let server { items.append(URLQueryItem(name: "server", value: server)) }
        if let startOffset, let milliseconds = Int64(exactly: (startOffset * 1000).rounded()) {
            items.append(URLQueryItem(name: "offset", value: String(milliseconds)))
        }
        components.queryItems = items
        return components.url
    }
}
