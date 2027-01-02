// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  JellyfinModels.swift
//  Rivulet
//
//  The subset of Jellyfin's DTOs Rivulet reads, field names from the 12.1
//  OpenAPI spec (Swift-cased by JellyfinJSON). Enum-typed fields decode as
//  String so a value a newer server adds can't fail the whole response.
//  Nothing above JellyfinProvider sees these types.
//

import Foundation

nonisolated struct JFPublicSystemInfo: Decodable, Sendable {
    let id: String?
    let serverName: String?
    let version: String?
    let productName: String?
}

nonisolated struct JFAuthenticationResult: Decodable, Sendable {
    let accessToken: String?
    let serverId: String?
    let user: JFUser?
}

nonisolated struct JFUser: Decodable, Sendable {
    let id: String?
    let name: String?
}

/// `Users/Me`, read for the deletion and recording rights in its policy and what the user keeps off Home.
nonisolated struct JFUserWithPolicy: Decodable, Sendable {
    let policy: Policy?
    let configuration: Configuration?
    nonisolated struct Configuration: Decodable, Sendable {
        let latestItemsExcludes: [String]?
        let hidePlayedInLatest: Bool?
    }
    nonisolated struct Policy: Decodable, Sendable {
        let isAdministrator: Bool?
        let enableContentDeletion: Bool?
        let enableContentDownloading: Bool?
        let enableLiveTvManagement: Bool?
        let enableSubtitleManagement: Bool?
    }
}

/// `Libraries/AvailableOptions`: the subtitle providers (OpenSubtitles) the server has installed.
nonisolated struct JFLibraryAvailableOptions: Decodable, Sendable {
    let subtitleFetchers: [Fetcher]?
    nonisolated struct Fetcher: Decodable, Sendable { let name: String? }
}

/// `Items/{id}/RemoteSearch/Subtitles/{language}`.
nonisolated struct JFRemoteSubtitle: Decodable, Sendable {
    let id: String?
    let name: String?
    let providerName: String?
    let format: String?
    let threeLetterISOLanguageName: String?
    let forced: Bool?
    let hearingImpaired: Bool?
}

/// `/MediaSegments/{id}`: `type` is Intro, Outro, Recap, Commercial, Preview or Unknown.
nonisolated struct JFMediaSegment: Decodable, Sendable {
    let type: String?
    let startTicks: Int64?
    let endTicks: Int64?
}

nonisolated struct JFMediaSegments: Decodable, Sendable {
    let items: [JFMediaSegment]?
}

/// `Items/Filters`: the values a library listing can be narrowed by. Only the years are read.
nonisolated struct JFFilters: Decodable, Sendable {
    let years: [Int]?
}

nonisolated struct JFQueryResult: Decodable, Sendable {
    let items: [JFItem]?
    let totalRecordCount: Int?
}

nonisolated struct JFItem: Decodable, Sendable {
    let id: String?
    let name: String?
    let sortName: String?
    let mediaSourceCount: Int?    // needs Fields=MediaSourceCount on list calls
    let type: String?               // BaseItemKind: Movie, Series, Season, Episode, ...
    let collectionType: String?     // on library views: movies, tvshows, music, ...
    let overview: String?
    let productionYear: Int?
    let premiereDate: String?
    let officialRating: String?
    let communityRating: Double?    // 0-10, source not named (TMDB or IMDb)
    let criticRating: Double?       // 0-100, Rotten Tomatoes
    let runTimeTicks: Int64?
    let normalizationGain: Double?  // audio: dB to -18 LUFS, once the library's LUFS scan has run
    let dateCreated: String?
    let dateLastContentAdded: String?   // series/seasons: when the newest episode arrived

    let seriesId: String?
    let seriesName: String?
    let seasonId: String?
    let parentId: String?
    let indexNumber: Int?
    let parentIndexNumber: Int?
    let recursiveItemCount: Int?
    let childCount: Int?

    // Music (Audio, MusicAlbum)
    let album: String?
    let albumId: String?
    let albumArtist: String?
    let albumArtists: [JFNameId]?
    let artistItems: [JFNameId]?
    let albumPrimaryImageTag: String?
    let container: String?
    let mediaStreams: [JFMediaStream]?  // needs Fields=MediaStreams on list calls

    let userData: JFUserData?
    let playlistItemId: String? // Playlists/{id}/Items rows
    let mediaType: String? // Video or Audio, on a Playlist

    let imageTags: [String: String]?
    let backdropImageTags: [String]?
    let parentBackdropItemId: String?
    let parentBackdropImageTags: [String]?
    let parentLogoItemId: String?
    let parentLogoImageTag: String?
    let parentPrimaryImageItemId: String?
    let parentPrimaryImageTag: String?
    let seriesPrimaryImageTag: String?

    // Detail-only (GET /Items/{id} returns every field)
    let taglines: [String]?
    let genres: [String]?
    let studios: [JFNameId]?
    let people: [JFPerson]?
    let chapters: [JFChapter]?
    let productionLocations: [String]?
    let providerIds: [String: String]?
    let mediaSources: [JFMediaSource]?
    let localTrailerCount: Int?
    let partCount: Int?
    let specialFeatureCount: Int?
    let extraType: String?          // on a trailer or special feature: Trailer, Featurette, BehindTheScenes, ...
    /// Internet trailers (YouTube links from TMDB); detail calls return them.
    let remoteTrailers: [JFRemoteTrailer]?

    // Photos: EXIF and GPS on lists; Path, Width and Height only when asked for.
    let cameraMake: String?
    let cameraModel: String?
    let exposureTime: Double?       // seconds
    let focalLength: Double?
    let isoSpeedRating: Int?
    let aperture: Double?           // APEX
    let latitude: Double?
    let longitude: Double?
    let width: Int?
    let height: Int?
    let path: String?
}

/// One entry of `RemoteTrailers`: a link, usually YouTube, and its name.
nonisolated struct JFRemoteTrailer: Decodable, Sendable {
    let url: String?
    let name: String?
}

nonisolated struct JFUserData: Decodable, Sendable {
    let playbackPositionTicks: Int64?
    let played: Bool?
    let isFavorite: Bool?
    let lastPlayedDate: String?
    let unplayedItemCount: Int?
    let playCount: Int?
    let rating: Double?             // 0-10, set through UserData; absent when unrated
}

/// `/Audio/{id}/Lyrics`. `start` (ticks) is absent on untimed lyrics.
nonisolated struct JFLyrics: Decodable, Sendable {
    let lyrics: [Line]?
    nonisolated struct Line: Decodable, Sendable {
        let text: String?
        let start: Int64?
    }
}

nonisolated struct JFNameId: Decodable, Sendable {
    let name: String?
    let id: String?
}

nonisolated struct JFPerson: Decodable, Sendable {
    let id: String?
    let name: String?
    let role: String?
    let type: String?               // PersonKind: Actor, Director, Writer, GuestStar, ...
    let primaryImageTag: String?
}

nonisolated struct JFChapter: Decodable, Sendable {
    let startPositionTicks: Int64?
    let name: String?
    let imageTag: String?
}

nonisolated struct JFPlaybackInfoResponse: Decodable, Sendable {
    let mediaSources: [JFMediaSource]?
    let playSessionId: String?
    let errorCode: String?
}

nonisolated struct JFMediaSource: Decodable, Sendable {
    let id: String?
    let name: String?
    let type: String?               // Default, Grouping, Placeholder (nothing to play)
    /// Only AIOStreams sends this, on each version of a title.
    let aiostreams: JFAIOStreamsVersion?
    /// Set when the server knows the file is 3D (HalfSideBySide, FullTopAndBottom, MVC, ...).
    let video3DFormat: String?
    let container: String?
    let size: Int64?
    let bitrate: Int?
    let runTimeTicks: Int64?
    let supportsDirectPlay: Bool?
    /// Relative path (carries ApiKey and PlaySessionId) of the server's HLS
    /// transcode, present when the server can transcode this source.
    let transcodingUrl: String?
    let mediaStreams: [JFMediaStream]?
    let defaultAudioStreamIndex: Int?
    let defaultSubtitleStreamIndex: Int?
}

nonisolated struct JFAIOStreamsVersion: Decodable, Sendable {
    let id: String?
}

nonisolated struct JFMediaStream: Decodable, Sendable {
    let index: Int?
    let type: String?               // Video, Audio, Subtitle, EmbeddedImage, ...
    let codec: String?
    let profile: String?
    let level: Double?
    let language: String?
    let title: String?
    let displayTitle: String?
    let isDefault: Bool?
    let isForced: Bool?
    let isHearingImpaired: Bool?
    let isExternal: Bool?
    let isTextSubtitleStream: Bool?
    let path: String?
    let isInterlaced: Bool?
    let width: Int?
    let height: Int?
    let bitRate: Int?
    let channels: Int?
    let channelLayout: String?
    let sampleRate: Int?
    let realFrameRate: Double?
    let averageFrameRate: Double?
    let aspectRatio: String?        // display aspect: "16:9", "2.40:1", or ffprobe's own ("80:29")
    let isAnamorphic: Bool?
    let videoRangeType: String?     // SDR, HDR10, HLG, HDR10Plus, DOVI, DOVIWithHDR10, ...
    let colorTransfer: String?      // smpte2084 (PQ), arib-std-b67 (HLG), bt709, ...
    let dvProfile: Int?
    let audioSpatialFormat: String? // None, DolbyAtmos, DTSX
}

// MARK: - Request bodies

nonisolated struct JFAuthenticateByName: Encodable, Sendable {
    let username: String
    let pw: String
}

/// POST /QuickConnect/Initiate and GET /QuickConnect/Connect.
nonisolated struct JFQuickConnect: Decodable, Sendable {
    let authenticated: Bool?
    let secret: String?
    let code: String?
}

nonisolated struct JFQuickConnectAuthenticate: Encodable, Sendable {
    let secret: String
}

/// POST /Items/{id}/PlaybackInfo. Rivulet direct-plays everything through
/// AetherEngine, so the profile accepts every container and codec: an empty
/// Container/VideoCodec/AudioCodec matches all (ContainerHelper.ContainsContainer).
nonisolated struct JFPlaybackInfoRequest: Encodable, Sendable {
    let userId: String
    let mediaSourceId: String?
    let maxStreamingBitrate: Int
    let startTimeTicks: Int64?
    let audioStreamIndex: Int?
    let subtitleStreamIndex: Int?
    let enableDirectPlay: Bool
    let enableDirectStream: Bool
    let enableTranscoding: Bool
    let deviceProfile: Profile

    nonisolated struct Profile: Encodable, Sendable {
        let maxStreamingBitrate: Int
        let directPlayProfiles: [DirectPlay]
        let transcodingProfiles: [Transcoding]
        let subtitleProfiles: [Subtitle]
    }
    nonisolated struct Transcoding: Encodable, Sendable {
        let container: String
        let type: String
        let videoCodec: String
        let audioCodec: String
        let `protocol`: String
        let context: String
        let maxAudioChannels: String
        let breakOnNonKeyFrames: Bool
    }
    nonisolated struct DirectPlay: Encodable, Sendable {
        let type: String
        var container: String?
        var videoCodec: String?
        var audioCodec: String?
    }
    nonisolated struct Subtitle: Encodable, Sendable {
        let format: String
        let method: String
    }

    /// Without these, a selected subtitle (the server picks a default from the
    /// user's language settings) resolves to burn-in, which rules out direct
    /// play (StreamBuilder.GetSubtitleProfile). On a 12.1 server that blocked
    /// 3 of 9 movies. Embed covers subtitles inside the container, External the
    /// sidecar files, matched on Jellyfin's codec names (PGSSUB, DVDSUB, ...).
    /// A format Rivulet cannot draw is still declared: a subtitle that does not
    /// render beats a title that does not play.
    static let subtitleProfiles: [Subtitle] =
        ["subrip", "ass", "ssa", "webvtt", "mov_text", "pgssub", "dvdsub", "dvbsub"]
            .map { Subtitle(format: $0, method: "Embed") }
        + ["srt", "ass", "vtt", "pgssub", "dvdsub"]
            .map { Subtitle(format: $0, method: "External") }

    /// Direct play first; the server falls back to an HLS transcode (h264/hevc
    /// in ts with aac/ac3/eac3) when it cannot. `allowDirectPlay: false` forces
    /// the transcode, and `startTimeTicks` starts it at that offset.
    /// `maxStreamingBitrate` (bps) caps the stream; a file above it transcodes.
    /// A forced transcode declares no subtitle profiles, so the server burns the
    /// chosen subtitle in: the HLS route draws no captions of its own. `forAirPlay` keeps to what any TV plays.
    static func playback(
        userId: String, mediaSourceId: String?, allowDirectPlay: Bool = true, startTimeTicks: Int64? = nil,
        maxStreamingBitrate: Int? = nil, audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil,
        forAirPlay: Bool = false
    ) -> Self {
        // Uncapped is 400 Mbps: above any UHD remux, so the server never
        // declines direct play on bitrate alone.
        let bitrate = maxStreamingBitrate ?? 400_000_000
        return Self(
            userId: userId,
            mediaSourceId: mediaSourceId,
            maxStreamingBitrate: bitrate,
            startTimeTicks: startTimeTicks,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            enableDirectPlay: allowDirectPlay,
            enableDirectStream: allowDirectPlay,
            enableTranscoding: true,
            deviceProfile: Profile(
                maxStreamingBitrate: bitrate,
                directPlayProfiles: [DirectPlay(type: "Video"), DirectPlay(type: "Audio")],
                transcodingProfiles: [Transcoding(
                    container: "ts", type: "Video", videoCodec: forAirPlay ? "h264" : "h264,hevc",
                    audioCodec: forAirPlay ? "aac" : "aac,ac3,eac3",
                    protocol: "hls", context: "Streaming", maxAudioChannels: forAirPlay ? "2" : "6", breakOnNonKeyFrames: true
                )],
                subtitleProfiles: allowDirectPlay ? subtitleProfiles : []
            )
        )
    }
}

extension JFPlaybackInfoRequest {
    /// A backdrop clip: direct play on AVPlayer or nothing. No transcode, subtitles or resume.
    static func themeVideo(userId: String) -> Self {
        let bitrate = 20_000_000
        return Self(
            userId: userId, mediaSourceId: nil, maxStreamingBitrate: bitrate, startTimeTicks: 0,
            audioStreamIndex: nil, subtitleStreamIndex: -1,
            enableDirectPlay: true, enableDirectStream: true, enableTranscoding: false,
            deviceProfile: Profile(
                maxStreamingBitrate: bitrate,
                directPlayProfiles: [DirectPlay(type: "Video", container: "mp4,m4v,mov",
                                               videoCodec: "h264,hevc", audioCodec: "aac,ac3,eac3,alac,mp3")],
                transcodingProfiles: [],
                subtitleProfiles: []
            )
        )
    }

    /// Music through AVPlayer: these containers play direct, anything else
    /// (ogg, opus, wma) comes back as an AAC HLS transcode.
    static func audio(userId: String) -> Self {
        let bitrate = 400_000_000
        return Self(
            userId: userId, mediaSourceId: nil, maxStreamingBitrate: bitrate, startTimeTicks: nil,
            audioStreamIndex: nil, subtitleStreamIndex: nil,
            enableDirectPlay: true, enableDirectStream: true, enableTranscoding: true,
            deviceProfile: Profile(
                maxStreamingBitrate: bitrate,
                directPlayProfiles: [DirectPlay(type: "Audio", container: "mp3,aac,m4a,m4b,mp4,flac,alac,wav,aiff")],
                transcodingProfiles: [Transcoding(
                    container: "ts", type: "Audio", videoCodec: "", audioCodec: "aac", protocol: "hls",
                    context: "Streaming", maxAudioChannels: "2", breakOnNonKeyFrames: false
                )],
                subtitleProfiles: []
            )
        )
    }
}

/// Body for /Sessions/Playing, /Sessions/Playing/Progress and /Sessions/Playing/Stopped.
/// The server ignores fields a given endpoint doesn't define.
nonisolated struct JFPlaybackReport: Encodable, Sendable {
    let itemId: String
    let mediaSourceId: String?
    let playSessionId: String?
    let positionTicks: Int64
    let isPaused: Bool
    let canSeek: Bool
    let playMethod: String
}

nonisolated struct JFUserDataUpdate: Encodable, Sendable {
    let playbackPositionTicks: Int64
}

/// POST /UserItems/{id}/UserData with a 0-10 star rating.
nonisolated struct JFRatingUpdate: Encodable, Sendable {
    let rating: Double
}

nonisolated struct JFCreatePlaylist: Encodable, Sendable {
    let name: String
    let ids: [String]
    let userId: String
    let mediaType: String
}

nonisolated struct JFUpdatePlaylist: Encodable, Sendable {
    let name: String
}

nonisolated struct JFCreated: Decodable, Sendable {
    let id: String
}
