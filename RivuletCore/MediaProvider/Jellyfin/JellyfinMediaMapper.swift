// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  JellyfinMediaMapper.swift
//  Rivulet
//
//  Jellyfin DTOs -> agnostic Media types. The Jellyfin twin of
//  PlexMediaMapper: same field conventions, so a Jellyfin MediaItem renders
//  through the same cells, carousel and detail page with no view changes.
//

import Foundation

/// What a "homevideos" view holds: photos only (photo browser) or any video (folders).
enum HomeVideosContent { case photosOnly, videos }

enum JellyfinMediaMapper {

    // MARK: - Library

    /// Library views Rivulet can render. Music videos browse by folder like any video
    /// library. Book, playlist, box set and trailer
    /// views have no surface, so they are dropped rather than shown empty.
    /// `homeExcludes` is the user's `LatestItemsExcludes`: libraries kept off Home.
    static func library(_ view: JFItem, providerID: String, homeVideos: HomeVideosContent = .videos,
                        homeExcludes: Set<String> = []) -> MediaLibrary? {
        guard let id = view.id else { return nil }
        let kind: MediaLibrary.LibraryKind
        switch view.collectionType {
        case "movies": kind = .movies
        case "tvshows": kind = .shows
        case "music": kind = .music
        case "photos": kind = .photos
        // "Home Videos and Photos": the photo browser's only when it holds
        // photos, so a video-only one keeps the video page and its Home row.
        case "homevideos": kind = homeVideos == .photosOnly ? .photos : .mixed
        case "livetv": kind = .liveTV
        case nil, "mixed", "folders", "unknown", "musicvideos": kind = .mixed
        default: return nil
        }
        var library = MediaLibrary(id: id, providerID: providerID, title: view.name ?? "", kind: kind)
        library.browsesByFolder = kind == .mixed
        library.isPinnedToHome = !homeExcludes.contains(id)
        return library
    }

    // MARK: - Kind

    static func kind(_ type: String?) -> MediaKind {
        switch type {
        case "Movie", "MusicVideo": return .movie
        case "Series": return .show
        case "Season": return .season
        case "Episode": return .episode
        case "BoxSet": return .collection
        case "Playlist": return .playlist
        case "Person": return .person
        default: return .unknown
        }
    }

    // MARK: - User state

    static func userState(_ dto: JFItem) -> MediaUserState {
        let data = dto.userData
        return MediaUserState(
            isPlayed: data?.played ?? false,
            viewOffset: JellyfinTicks.seconds(data?.playbackPositionTicks) ?? 0,
            isFavorite: data?.isFavorite ?? false,
            lastViewedAt: data?.lastPlayedDate.flatMap { parseDate($0) }
        )
    }

    /// Jellyfin writes 7 fractional digits ("2024-05-11T12:34:56.1234567Z").
    nonisolated static func parseDate(_ string: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string)
    }

    // MARK: - Artwork

    /// Image endpoints are anonymous, so no token goes in the URL (and none
    /// ends up in the image cache's keys). `tag` makes the URL change when the
    /// image does. No size parameters: Plex artwork is served full size too.
    static func imageURL(_ baseURL: URL, itemID: String?, type: String, tag: String?) -> URL? {
        guard let itemID, let tag else { return nil }
        var components = URLComponents(
            url: baseURL.appending(path: "Items/\(itemID)/Images/\(type)"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "tag", value: tag)]
        return components?.url
    }

    static func artwork(_ dto: JFItem, baseURL: URL) -> MediaArtwork {
        let primary = imageURL(baseURL, itemID: dto.id, type: "Primary", tag: dto.imageTags?["Primary"])
        // A playlist's card is its Primary collage, filled to 16:9.
        let backdrop = dto.type == "Playlist"
            ? primary?.appending(queryItems: [URLQueryItem(name: "fillWidth", value: "\(MediaPlaylist.cardSize.width)"),
                                              URLQueryItem(name: "fillHeight", value: "\(MediaPlaylist.cardSize.height)")])
            : imageURL(baseURL, itemID: dto.id, type: "Backdrop", tag: dto.backdropImageTags?.first)
                ?? imageURL(baseURL, itemID: dto.parentBackdropItemId, type: "Backdrop",
                            tag: dto.parentBackdropImageTags?.first)
        let logo = imageURL(baseURL, itemID: dto.id, type: "Logo", tag: dto.imageTags?["Logo"])
            ?? imageURL(baseURL, itemID: dto.parentLogoItemId, type: "Logo", tag: dto.parentLogoImageTag)
        return MediaArtwork(poster: primary, backdrop: backdrop, thumbnail: primary, logo: logo)
    }

    // MARK: - Item

    static func item(_ dto: JFItem, providerID: String, baseURL: URL) -> MediaItem {
        let mediaKind = kind(dto.type)
        func ref(_ id: String?) -> MediaItemRef? { id.map { MediaItemRef(providerID: providerID, itemID: $0) } }

        // Only episodes and seasons have a meaningful parent. A movie's
        // ParentId is its library folder, which must not become a parentRef.
        let parentRef: MediaItemRef? = switch mediaKind {
        case .episode: ref(dto.seasonId ?? dto.parentId)
        case .season: ref(dto.seriesId ?? dto.parentId)
        default: nil
        }
        let grandparentRef: MediaItemRef? = mediaKind == .episode ? ref(dto.seriesId) : nil

        let showLogo = imageURL(baseURL, itemID: dto.parentLogoItemId, type: "Logo", tag: dto.parentLogoImageTag)
        let parentArtwork: MediaArtwork? = {
            guard mediaKind == .episode || mediaKind == .season,
                  let poster = imageURL(baseURL, itemID: dto.parentPrimaryImageItemId, type: "Primary",
                                        tag: dto.parentPrimaryImageTag)
            else { return nil }
            // A season's parent is its show, so its logo rides here.
            return MediaArtwork(poster: poster, backdrop: nil, thumbnail: poster, logo: mediaKind == .season ? showLogo : nil)
        }()
        let grandparentArtwork: MediaArtwork? = {
            guard mediaKind == .episode else { return nil }
            let poster = imageURL(baseURL, itemID: dto.seriesId, type: "Primary", tag: dto.seriesPrimaryImageTag)
            let backdrop = imageURL(baseURL, itemID: dto.parentBackdropItemId, type: "Backdrop",
                                    tag: dto.parentBackdropImageTags?.first)
            guard poster != nil || backdrop != nil || showLogo != nil else { return nil }
            return MediaArtwork(poster: poster, backdrop: backdrop, thumbnail: poster, logo: showLogo)
        }()

        // Folder counts need Fields=RecursiveItemCount; UnplayedItemCount is
        // total minus played, computed per user by the server.
        let childProgress: ChildProgress? = {
            guard mediaKind == .show || mediaKind == .season, let total = dto.recursiveItemCount else { return nil }
            let unplayed = dto.userData?.unplayedItemCount ?? total
            return ChildProgress(played: max(0, total - unplayed), total: total)
        }()

        return MediaItem(
            ref: MediaItemRef(providerID: providerID, itemID: dto.id ?? ""),
            kind: mediaKind,
            title: dto.name ?? "",
            sortTitle: dto.sortName,
            overview: dto.overview,
            year: dto.productionYear,
            releaseDate: dto.premiereDate.map { String($0.prefix(10)) },
            contentRating: dto.officialRating,
            runtime: JellyfinTicks.seconds(dto.runTimeTicks),
            isMusic: ["MusicAlbum", "MusicArtist", "Audio"].contains(dto.type ?? ""),
            parentRef: parentRef,
            grandparentRef: grandparentRef,
            seriesTitle: mediaKind == .episode || mediaKind == .season ? dto.seriesName : nil,
            episodeNumber: mediaKind == .episode ? dto.indexNumber : nil,
            seasonNumber: mediaKind == .episode ? dto.parentIndexNumber
                : (mediaKind == .season ? dto.indexNumber : nil),
            childProgress: childProgress,
            userState: userState(dto),
            artwork: artwork(dto, baseURL: baseURL),
            parentArtwork: parentArtwork,
            grandparentArtwork: grandparentArtwork,
            versionCount: dto.mediaSourceCount,
            genres: (dto.genres ?? []).isEmpty ? nil : dto.genres,
            externalIDs: externalIDs(dto.providerIds).nilIfEmpty
        )
    }

    // MARK: - Tracks
    //
    // Jellyfin numbers a source's streams with its external files first
    // (sidecar subtitles, then sidecar audio) and the container's own streams
    // after them (FFProbeVideoInfo). The engine joins tracks to this metadata
    // on the container stream index, so an embedded track's `index` is
    // Jellyfin's Index minus the external streams numbered before it (servers
    // emulating Jellyfin can number them last, #831). The track `id` keeps
    // Jellyfin's Index: playback reports and stream selection speak it.

    static func videoTrack(_ s: JFMediaStream) -> VideoTrack? {
        guard s.type == "Video", let index = s.index else { return nil }
        let range: VideoTrack.VideoRange = switch s.videoRangeType {
        case "DOVIInvalid": baseLayerRange(s.colorTransfer)
        case let t? where t.hasPrefix("DOVI"): .dolbyVision(profile: s.dvProfile ?? 0)
        case "HDR10": .hdr10
        case "HDR10Plus": .hdr10Plus
        case "HLG": .hlg
        default: .sdr
        }
        return VideoTrack(
            id: "\(index)",
            codec: s.codec ?? "unknown",
            profile: s.profile,
            level: s.level.flatMap { Int(exactly: $0.rounded()) },
            width: s.width,
            height: s.height,
            frameRate: s.realFrameRate ?? s.averageFrameRate,
            bitrate: s.bitRate,
            videoRange: range,
            isDefault: s.isDefault ?? false,
            scanType: s.isInterlaced.map { $0 ? "interlaced" : "progressive" },
            hasHDR10Plus: s.videoRangeType?.hasSuffix("HDR10Plus") == true,
            // The server's AspectRatio snaps to a few named ratios, so the frame size decides
            // unless the pixels aren't square.
            aspectRatio: s.isAnamorphic == true
                ? VideoTrack.ratio(s.aspectRatio)
                : VideoTrack.aspectRatio(width: s.width, height: s.height)
        )
    }

    /// Out-of-spec Dolby Vision keeps its base layer's range on the server
    /// (`MediaStream.GetVideoColorRange`), so read it off the transfer function.
    static func baseLayerRange(_ colorTransfer: String?) -> VideoTrack.VideoRange {
        switch colorTransfer {
        case "smpte2084": .hdr10
        case "arib-std-b67": .hlg
        default: .sdr
        }
    }

    /// Sidecar audio files are dropped: they are not in the container, so
    /// the engine never sees them.
    static func audioTrack(_ s: JFMediaStream, defaultIndex: Int?, externalsBefore: Int) -> AudioTrack? {
        guard s.type == "Audio", let index = s.index, s.isExternal != true else { return nil }
        // AudioTrack.qualityLabel speaks Plex: DTS is "dca", Atmos is a word in
        // the profile. Translate here so the badge reads the same on both.
        let codec = s.codec == "dts" ? "dca" : (s.codec ?? "unknown")
        let atmos = s.audioSpatialFormat == "DolbyAtmos" ? "Atmos" : nil
        let profile = [s.profile, atmos].compactMap { $0 }.joined(separator: " ")
        return AudioTrack(
            id: "\(index)",
            index: index - externalsBefore,
            codec: codec,
            profile: profile.isEmpty ? nil : profile,
            channels: s.channels,
            channelLayout: s.channelLayout,
            language: s.language,
            title: s.title ?? s.displayTitle,
            extendedTitle: s.displayTitle,
            bitrate: s.bitRate,
            samplingRate: s.sampleRate,
            isDefault: s.isDefault ?? false,
            isForced: s.isForced ?? false,
            isSelected: index == defaultIndex
        )
    }

    /// External image subtitles (sidecar .sup/.sub) are dropped: the sidecar
    /// path only carries text formats. A sidecar keeps Jellyfin's Index: it is
    /// in the stream URL, and sidecars never join on index (`MediaTrack`).
    /// Jellyfin serves sidecars anonymously, but servers emulating its API want `ApiKey=` (#787).
    static func subtitleTrack(
        _ s: JFMediaStream, itemID: String, sourceID: String, defaultIndex: Int?, externalsBefore: Int, baseURL: URL,
        token: String
    ) -> SubtitleTrack? {
        guard s.type == "Subtitle", let index = s.index else { return nil }
        let external = s.isExternal ?? false
        if external && s.isTextSubtitleStream != true { return nil }
        let externalURL: URL? = external
            ? baseURL.appending(path: "Videos/\(itemID)/\(sourceID)/Subtitles/\(index)/Stream.\(sidecarFormat(s.codec))")
                .appending(queryItems: [URLQueryItem(name: "ApiKey", value: token)])
            : nil
        let label = external ? SidecarSubtitleLabel.make(
            language: s.language, title: s.title, path: s.path, fallbackNumber: index) : nil
        return SubtitleTrack(
            id: "\(index)",
            index: external ? index : index - externalsBefore,
            codec: s.codec ?? "unknown",
            language: s.language,
            title: label ?? s.title ?? s.displayTitle,
            extendedTitle: label ?? s.displayTitle,
            isDefault: s.isDefault ?? false,
            isForced: s.isForced ?? false,
            isHearingImpaired: s.isHearingImpaired ?? false,
            isEmbedded: !external,
            externalURL: externalURL,
            isSelected: index == defaultIndex
        )
    }

    /// The Stream.{format} endpoint converts on the fly. ASS keeps its styling
    /// for libass; everything else comes down as SRT.
    static func sidecarFormat(_ codec: String?) -> String {
        switch codec?.lowercased() {
        case "ass", "ssa": return "ass"
        case "vtt", "webvtt": return "vtt"
        default: return "srt"
        }
    }

    // MARK: - Media source

    /// A title's versions. AIOStreams lists them in the order its user set, which each one keeps.
    static func mediaSources(
        _ sources: [JFMediaSource], itemID: String, playSessionID: String?, baseURL: URL, token: String
    ) -> [MediaSource] {
        sources.enumerated().map { index, dto in
            var source = mediaSource(dto, itemID: itemID, playSessionID: playSessionID, baseURL: baseURL, token: token)
            if dto.aiostreams != nil { source.serverRank = index }
            return source
        }
    }

    /// The id AIOStreams lists a title's versions under when it doesn't search for them on open.
    static func versionLoaderID(_ sources: [JFMediaSource], itemID: String) -> String? {
        sources.first { $0.type == "Placeholder" && $0.name == "Load versions" && $0.id != itemID }?.id
    }

    /// `streamURL` is the static file stream: byte ranges, no server work.
    /// `ApiKey=` is not required by /Videos/{id}/stream today but is the one
    /// query-token form 12.x accepts, so the URL keeps working for players
    /// that cannot send headers (AVPlayer) if that endpoint is locked down.
    static func mediaSource(
        _ src: JFMediaSource, itemID: String, playSessionID: String?, baseURL: URL, token: String,
        transcodeURL: URL? = nil
    ) -> MediaSource {
        let sourceID = src.id ?? itemID
        let streams = src.mediaStreams ?? []
        let externals = streams.filter { $0.isExternal == true }.compactMap(\.index)
        func externalsBefore(_ s: JFMediaStream) -> Int {
            externals.filter { $0 < s.index ?? 0 }.count
        }
        var query = [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "mediaSourceId", value: sourceID)
        ]
        if let playSessionID { query.append(URLQueryItem(name: "playSessionId", value: playSessionID)) }
        query.append(URLQueryItem(name: "ApiKey", value: token))
        var components = URLComponents(
            url: baseURL.appending(path: "Videos/\(itemID)/stream"), resolvingAgainstBaseURL: false
        )
        components?.queryItems = query

        return MediaSource(
            id: sourceID,
            container: src.container,
            duration: JellyfinTicks.seconds(src.runTimeTicks) ?? 0,
            bitrate: src.bitrate,
            fileSize: src.size,
            fileName: src.name,
            versionName: src.name,
            videoResolution: nil,
            is3D: src.video3DFormat != nil,
            videoTracks: streams.compactMap { videoTrack($0) },
            audioTracks: streams.compactMap {
                audioTrack($0, defaultIndex: src.defaultAudioStreamIndex, externalsBefore: externalsBefore($0))
            },
            subtitleTracks: streams.compactMap {
                subtitleTrack($0, itemID: itemID, sourceID: sourceID, defaultIndex: src.defaultSubtitleStreamIndex,
                              externalsBefore: externalsBefore($0), baseURL: baseURL, token: token)
            },
            streamKind: transcodeURL == nil ? .directPlay : .hlsTranscode,
            streamURL: transcodeURL ?? components?.url
        )
    }

    // MARK: - Detail

    static func detail(
        _ dto: JFItem, nextEpisode: JFItem?, trailers: [JFItem] = [], specialFeatures: [JFItem] = [],
        providerID: String, baseURL: URL, token: String
    ) -> MediaItemDetail {
        let item = item(dto, providerID: providerID, baseURL: baseURL)
        let itemID = dto.id ?? ""
        let tmdbID = dto.providerIds?["Tmdb"].flatMap { Int($0) }
        let backdrop = item.artwork.backdrop

        func people(_ kinds: Set<String>) -> [MediaPerson] {
            (dto.people ?? []).filter { kinds.contains($0.type ?? "") }.compactMap { p in
                guard let id = p.id else { return nil }
                return MediaPerson(
                    id: id,
                    name: p.name ?? "",
                    role: p.role,
                    imageURL: imageURL(baseURL, itemID: id, type: "Primary", tag: p.primaryImageTag),
                    titleTmdbId: tmdbID,
                    titleIsMovie: dto.type == "Movie",
                    backdropURL: backdrop,
                    providerID: providerID
                )
            }
        }

        let rawChapters = dto.chapters ?? []
        let chapters = rawChapters.enumerated().map { i, c in
            MediaChapter(
                id: "\(i)",
                title: c.name,
                start: JellyfinTicks.seconds(c.startPositionTicks) ?? 0,
                end: i + 1 < rawChapters.count ? JellyfinTicks.seconds(rawChapters[i + 1].startPositionTicks) : nil,
                thumbnailURL: c.imageTag.flatMap {
                    imageURL(baseURL, itemID: itemID, type: "Chapter/\(i)", tag: $0)
                }
            )
        }

        return MediaItemDetail(
            item: item,
            tagline: dto.taglines?.first,
            genres: dto.genres ?? [],
            studios: (dto.studios ?? []).compactMap(\.name),
            cast: people(["Actor", "GuestStar"]),
            directors: people(["Director"]),
            writers: people(["Writer"]),
            chapters: chapters,
            // A placeholder has no file behind it.
            mediaSources: mediaSources((dto.mediaSources ?? []).filter { $0.type != "Placeholder" },
                                       itemID: itemID, playSessionID: nil, baseURL: baseURL, token: token),
            // The first internet trailer on YouTube; local trailer files ride `extras`.
            trailerURL: YouTubeTrailer.firstLink((dto.remoteTrailers ?? []).map(\.url)),
            contentRating: dto.officialRating,
            regionOfOrigin: dto.productionLocations?.first,
            ratings: MediaRating.ordered([
                MediaRating(dto.criticRating.map { $0 / 10 }, source: .rottenTomatoes),
                MediaRating(dto.communityRating, source: .unknown),
            ]),
            nextEpisode: nextEpisode.map { self.item($0, providerID: providerID, baseURL: baseURL) },
            collections: [],
            extras: trailers.compactMap { extra($0, providerID: providerID, baseURL: baseURL, isTrailer: true) }
                + specialFeatures.compactMap { extra($0, providerID: providerID, baseURL: baseURL, isTrailer: false) },
            externalIDs: externalIDs(dto.providerIds),
            versionLoader: versionLoaderID(dto.mediaSources ?? [], itemID: itemID).map {
                MediaItemRef(providerID: providerID, itemID: $0)
            }
        )
    }

    /// A local trailer or special feature. It is a library item, so its id plays it.
    static func extra(_ dto: JFItem, providerID: String, baseURL: URL, isTrailer: Bool) -> MediaItemDetail.Extra? {
        guard let id = dto.id else { return nil }
        // "BehindTheScenes" -> Plex's "behindTheScenes"
        let type = dto.extraType.map { $0.prefix(1).lowercased() + $0.dropFirst() }
        return MediaItemDetail.Extra(
            id: id,
            title: dto.name ?? "",
            thumbnailURL: imageURL(baseURL, itemID: id, type: "Primary", tag: dto.imageTags?["Primary"]),
            duration: JellyfinTicks.seconds(dto.runTimeTicks),
            playbackKey: id,
            providerID: providerID,
            subtype: isTrailer ? .trailer : ExtraSubtype.from(subtype: type, extraType: nil)
        )
    }

    /// Jellyfin's ProviderIds ("Tmdb", "Imdb", "Tvdb") keyed lowercase.
    static func externalIDs(_ ids: [String: String]?) -> [String: String] {
        var out: [String: String] = [:]
        for key in ["Tmdb", "Imdb", "Tvdb"] {
            if let value = ids?[key], !value.isEmpty { out[key.lowercased()] = value }
        }
        return out
    }
}
