// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlayerProtocol.swift
//  Rivulet
//
//  Shared playback contract used by RivuletPlayer and its view model integration.
//

import Foundation
import Combine

// MARK: - Playback State

enum UniversalPlaybackState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case playing
    case paused
    case buffering
    case ended
    case failed(PlayerError)

    var isActive: Bool {
        switch self {
        case .playing, .paused, .buffering:
            return true
        default:
            return false
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    /// Stable short label for the Sentry App Hang `playback_state` tag
    /// (RIVULET-41). No associated values so it stays low-cardinality.
    var appHangLabel: String {
        switch self {
        case .idle: return "idle"
        case .loading: return "loading"
        case .ready: return "ready"
        case .playing: return "playing"
        case .paused: return "paused"
        case .buffering: return "buffering"
        case .ended: return "ended"
        case .failed: return "failed"
        }
    }
}

// MARK: - Player Error

enum PlayerError: Error, Equatable, Sendable {
    case invalidURL
    case loadFailed(String)
    case networkError(String)
    case codecUnsupported(String)
    case unknown(String)
    /// A failure AetherEngine classified for us (`PlaybackErrorInfo`).
    ///
    /// `kind` is `PlaybackErrorKind.rawValue`, stable upstream API and open-ended, so it stays a
    /// String and reaches Sentry intact. `message` is often localized; never pattern-match it.
    case engineFailure(kind: String, message: String)
    /// The Plex server ended the session (dashboard Stop, paused too long); carries its reason.
    case serverTerminated(String)
    /// The server will not play it (Plex Pass needed, file gone, no stream to offer); carries the sentence to show.
    case serverRefused(String)
    /// Nothing answered at the server's address. No payload on these two: one would renumber
    /// the NSError codes existing reports are grouped by.
    case serverUnreachable
    /// The server answered the transcode with an error each time; often passes, so it can be retried.
    case serverCouldNotPrepare

    /// Technical description for logging and Sentry - includes internal details
    var technicalDescription: String {
        switch self {
        case .invalidURL:
            return "Invalid media URL"
        case .loadFailed(let message):
            return "Failed to load media: \(message)"
        case .networkError(let message):
            return "Network error: \(message)"
        case .codecUnsupported(let codec):
            return "Unsupported codec: \(codec)"
        case .unknown(let message):
            return "Playback error: \(message)"
        case .engineFailure(let kind, let message):
            return "Playback error [\(kind)]: \(message)"
        case .serverTerminated(let reason):
            return "Server ended the session: \(reason)"
        case .serverRefused(let message):
            return "Server refused: \(message)"
        case .serverUnreachable:
            return "Server unreachable"
        case .serverCouldNotPrepare:
            return "Server answered the transcode with an error"
        }
    }

    /// User-friendly description shown in the UI
    var userFacingDescription: String {
        switch self {
        case .invalidURL:
            return String(localized: "This video couldn't be played. The link may be invalid.")
        case .loadFailed(let message):
            if message.contains("HLS transcode session failed") {
                return String(localized: "Your server is taking too long to prepare the video. Please try again.")
            } else if message.contains("transcode") {
                return PlayerError.serverCouldNotPrepare.userFacingDescription
            } else if message.contains("CoreMediaErrorDomain") || message.contains("-16172") {
                return String(localized: "The stream from your server couldn't be played. The server may still be preparing the video.")
            } else if message.contains("loading failed") {
                return String(localized: "The stream couldn't be loaded. Check that your server is running and reachable.")
            }
            return String(localized: "This video couldn't be loaded. Please check your connection and try again.")
        case .serverCouldNotPrepare:
            return String(localized: "Your server couldn't prepare this video for playback. It may be busy with other streams.")
        case .networkError, .serverUnreachable:
            return String(localized: "Couldn't connect to the server. Please check your network connection.")
        case .codecUnsupported:
            return String(localized: "This video format isn't supported on this device.")
        case .unknown(let message):
            if message.contains("CoreMediaErrorDomain") || message.contains("-16172") {
                return String(localized: "The stream from your server couldn't be played. The server may still be preparing the video.")
            }
            return String(localized: "Something went wrong during playback. Please try again.")
        case .engineFailure(let kind, _):
            // Only the kinds that change what the user should DO get their own
            // sentence. Everything else reads the same as any other playback
            // failure, because to the viewer it is one.
            switch kind {
            case EngineFailureKind.sourceRateLimited:
                return String(localized: "Your server is refusing new streams right now. Wait a moment and try again.")
            case EngineFailureKind.sourceRefused:
                return String(localized: "Your server refused this video. It may have moved, or your access to it may have changed.")
            case EngineFailureKind.dolbyVisionRequiresHardware:
                return String(localized: "This Dolby Vision file has no fallback layer this Apple TV can decode.")
            default:
                return String(localized: "This video couldn't be played. Please try again.")
            }
        case .serverTerminated(let reason):
            return reason
        case .serverRefused(let message):
            return message
        }
    }

    /// AetherEngine's own classification of this failure, when it has one.
    /// Nil for every error the host authored, which is what keeps it honest as
    /// a Sentry tag: present means the engine said so.
    var engineKind: String? {
        if case .engineFailure(let kind, _) = self { return kind }
        return nil
    }

    /// Whether the user should be offered a retry option
    var isRetryable: Bool {
        switch self {
        case .loadFailed, .networkError, .unknown, .serverUnreachable, .serverCouldNotPrepare:
            return true
        case .invalidURL, .codecUnsupported, .serverTerminated, .serverRefused:
            return false
        case .engineFailure(let kind, _):
            // A hardware decode limit is the one class retrying cannot move.
            // Rate limiting is retryable on purpose: the engine's own note on
            // that kind is that the same request is expected to work later.
            return kind != EngineFailureKind.dolbyVisionRequiresHardware
        }
    }

    /// For Error protocol conformance - uses technical description
    var localizedDescription: String {
        technicalDescription
    }
}

// MARK: - Engine failure kinds

/// The `PlaybackErrorKind` raw values Rivulet actually branches on.
///
/// AetherEngine publishes ~20 of these and adds more on minor releases. Naming
/// the full set here would be a mirror that goes stale silently; naming only
/// the ones we react to keeps the staleness visible, because an unlisted kind
/// simply takes a default arm rather than disappearing.
///
/// These strings are AetherEngine's API surface. Do not "tidy" the spelling.
enum EngineFailureKind {
    /// Origin answered 429/503/509. The source is not gone and the same
    /// request is expected to work later, so this must not be treated as a
    /// dead source.
    static let sourceRateLimited = "sourceRateLimited"
    /// Origin answered an HTTP status instead of media (401/403/404/5xx).
    /// `underlyingCode` carries that status. Before AetherEngine 6.29.0 this
    /// and a genuinely corrupt file both arrived as `sourceOpenFailed` with
    /// FFmpeg's "Invalid data found when processing input", which is the whole
    /// reason RIVULET-19 could not be split.
    static let sourceRefused = "sourceRefused"
    /// The source could not be opened, probed or routed. Post-6.29.0 this is
    /// the genuinely-unreadable half of what RIVULET-19 used to be.
    static let sourceOpenFailed = "sourceOpenFailed"
    /// Dolby Vision with no base layer the software path can decode.
    static let dolbyVisionRequiresHardware = "dolbyVisionRequiresHardware"
    /// The origin's TLS certificate was refused (self-signed or private CA).
    static let sourceCertificateRejected = "sourceCertificateRejected"
    /// A live probe that burned its whole reconnect budget without opening.
    static let liveSourceUnavailable = "liveSourceUnavailable"
    /// `AVPlayerItem` reached `.failed`; domain/code classify it, not the text.
    static let nativeItemFailed = "nativeItemFailed"
    /// The audio bridge produced no encoded audio, so the first segment cut
    /// failed. Upstream's note: a host with a fallback ladder should DEMOTE on
    /// this one rather than end the ladder, which is what our HLS fallback
    /// already does.
    static let audioBridgeProducedNoOutput = "audioBridgeProducedNoOutput"
    /// The software decode pipeline failed.
    static let softwarePipelineFailed = "softwarePipelineFailed"
}

// MARK: - Player Protocol

/// Shared playback interface for the app's video pipeline.
@MainActor
protocol PlayerProtocol: AnyObject {
    // MARK: - Playback State
    var isPlaying: Bool { get }
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var bufferedTime: TimeInterval { get }
    var playbackRate: Float { get set }

    // MARK: - State Publishers
    var playbackStatePublisher: AnyPublisher<UniversalPlaybackState, Never> { get }
    var timePublisher: AnyPublisher<TimeInterval, Never> { get }
    var errorPublisher: AnyPublisher<PlayerError, Never> { get }

    // MARK: - Playback Controls
    func load(url: URL, headers: [String: String]?, startTime: TimeInterval?) async throws
    func play()
    func pause()
    func stop()
    func seek(to time: TimeInterval) async
    func seekRelative(by seconds: TimeInterval) async

    // MARK: - Track Management
    var audioTracks: [MediaTrack] { get }
    var subtitleTracks: [MediaTrack] { get }
    var currentAudioTrackId: Int? { get }
    var currentSubtitleTrackId: Int? { get }
    func selectAudioTrack(id: Int)
    func selectSubtitleTrack(id: Int?)
    func disableSubtitles()

    // MARK: - Lifecycle
    func prepareForReuse()
}

// MARK: - Default Implementations

extension PlayerProtocol {
    func seekRelative(by seconds: TimeInterval) async {
        let newTime = max(0, min(currentTime + seconds, duration))
        await seek(to: newTime)
    }

    func disableSubtitles() {
        selectSubtitleTrack(id: nil)
    }

    func load(url: URL, startTime: TimeInterval?) async throws {
        try await load(url: url, headers: nil, startTime: startTime)
    }
}
