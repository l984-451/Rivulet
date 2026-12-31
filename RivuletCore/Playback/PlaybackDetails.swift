// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// How a Dolby Vision source reaches the screen, for the Details pane.
enum DolbyVisionPlayback: String, Equatable {
    case dualLayer = "Dual Layer (FEL)"
    case convertedTo81 = "Profile 8.1 (converted)"
    case convertedTo81Unconfirmed = "Profile 8.1 (converted), TV not confirmed"
    case dolbyVision = "Dolby Vision"
    case dolbyVisionUnconfirmed = "Dolby Vision, TV not confirmed"
    case hdr10BaseLayer = "HDR10 Base Layer"
    case sdr = "SDR"

    /// Display text; rawValue stays the stable English.
    var title: String {
        switch self {
        case .dualLayer: String(localized: "Dual Layer (FEL)")
        case .convertedTo81: String(localized: "Profile 8.1 (converted)")
        case .convertedTo81Unconfirmed: String(localized: "Profile 8.1 (converted), TV not confirmed")
        case .dolbyVision: "Dolby Vision"
        case .dolbyVisionUnconfirmed: String(localized: "Dolby Vision, TV not confirmed")
        case .hdr10BaseLayer: String(localized: "HDR10 Base Layer")
        case .sdr: "SDR"
        }
    }

    /// A Profile 7 source shown as Dolby Vision without the 8.1 rewrite is on
    /// the engine's dual-layer route, which only FEL takes.
    /// videoFormat read SDR on the dual-layer route in #362; an unconverted P7 on the software route is it.
    /// The engine reads SDR until it proves the panel is in HDR, which a TV already in HDR may never
    /// prove (#438), so Dolby Vision sent to a Dolby Vision TV is "not confirmed", never SDR.
    init?(sourceProfile: Int?, convertedTo81: Bool, onSoftwareRoute: Bool = false,
          presentsDolbyVision: Bool, presentsHDR: Bool, panelSupportsDolbyVision: Bool = false) {
        guard let sourceProfile else { return nil }
        if sourceProfile == 7, !convertedTo81, onSoftwareRoute {
            self = .dualLayer
        } else if presentsDolbyVision {
            self = convertedTo81 ? .convertedTo81 : sourceProfile == 7 ? .dualLayer : .dolbyVision
        } else if panelSupportsDolbyVision {
            self = convertedTo81 ? .convertedTo81Unconfirmed : .dolbyVisionUnconfirmed
        } else {
            self = presentsHDR ? .hdr10BaseLayer : .sdr
        }
    }
}

/// A Profile 7 source's enhancement layer, for the Details pane.
enum DolbyVisionLayerType: String, Equatable {
    case full = "Full (FEL)"
    case minimal = "Minimal (MEL)"

    /// Display text; rawValue stays the stable English.
    var title: String {
        switch self {
        case .full: String(localized: "Full (FEL)")
        case .minimal: String(localized: "Minimal (MEL)")
        }
    }
}

/// Per-category delivery mode (Direct Play / Direct Stream / Transcode)
/// shown at the top of each section, so users can confirm playback status
/// without opening the Plex server dashboard.
struct StreamingModeInfo {
    enum Mode: String {
        case directPlay = "Direct Play"
        case directStream = "Direct Stream"
        case transcode = "Transcode"

        /// Display text; rawValue stays the stable English.
        var title: String {
            switch self {
            case .directPlay: String(localized: "Direct Play")
            case .directStream: String(localized: "Direct Stream")
            case .transcode: String(localized: "Transcode")
            }
        }
    }
    let video: Mode
    let audio: Mode
    let subtitles: Mode
}

/// The player's Details pane as plain rows, built for all three apps and every
/// server. Hosts supply what the engine read (`Host`); nothing here names the engine.
enum PlaybackDetails {

    struct Row: Equatable {
        var label: String?
        var value: String
    }

    struct Section: Equatable {
        var title: String
        var rows: [Row]
    }

    /// The picture's HDR kind as the engine read it from the file, before the TV is considered.
    enum HDRFormat: Equatable {
        case hdr10, hdr10Plus, hlg

        var title: String {
            switch self {
            case .hdr10: "HDR10"
            case .hdr10Plus: "HDR10+"
            case .hlg: "HLG"
            }
        }
    }

    /// What the host knows beyond the server's metadata. The `dv`, `hdr`, `bitDepth` and
    /// `colorMatrix` fields are the engine's reading of the file: a row the server's own
    /// numbers fill keeps them, and they fill the rows Jellyfin and Emby leave empty.
    struct Host {
        var dolbyVision: DolbyVisionPlayback?
        var enhancementLayer: DolbyVisionLayerType?
        var profile7Mode: DolbyVisionProfile7Mode?
        var enhanceDialogue: String?
        var upscale: String?
        var picture: String?
        var dvProfile: Int?
        var dvBLCompatID: Int?
        var hdr: HDRFormat?
        var bitDepth: Int?
        var colorMatrix: String?
    }

    /// Headers the pane also orders its columns by.
    static let fileTitle = String(localized: "FILE")
    static let engineTitle = String(localized: "ENGINE")

    // MARK: Media

    static func mediaSections(metadata: PlexMetadata, modes: StreamingModeInfo, host: Host = Host()) -> [Section] {
        let media = metadata.Media?.first
        let streams = media?.Part?.first?.Stream ?? []
        var sections: [Section] = []

        var video = [Row(label: String(localized: "Mode"), value: modes.video.title)]
        if let stream = streams.first(where: { $0.isVideo }) {
            if let title = stream.displayTitle ?? stream.extendedDisplayTitle {
                video.append(Row(label: String(localized: "Format"), value: title))
            } else if let codec = stream.codec {
                // Jellyfin and Emby send no display title.
                video.append(Row(label: String(localized: "Format"), value: [codec.uppercased(), stream.profile].compactMap { $0 }.joined(separator: " ")))
            }
            let dvProfile = [stream.DOVIProfile, host.dvProfile].compactMap { $0 }.first { $0 > 0 }
            if stream.isDolbyVision || dvProfile != nil {
                var profile = String(localized: "Profile \(dvProfile ?? 0)")
                if let compat = stream.DOVIBLCompatID ?? host.dvBLCompatID { profile += " (CompatID \(compat))" }
                video.append(Row(label: "Dolby Vision", value: profile))
                if let enhancementLayer = host.enhancementLayer {
                    video.append(Row(label: String(localized: "Enhancement Layer"), value: enhancementLayer.title))
                }
                if let dolbyVision = host.dolbyVision { video.append(Row(label: String(localized: "Playing As"), value: dolbyVision.title)) }
                if let profile7Mode = host.profile7Mode { video.append(Row(label: String(localized: "Profile 7 Mode"), value: profile7Mode.title)) }
            } else if stream.isHDR || host.hdr != nil {
                video.append(Row(label: "HDR", value: host.hdr?.title ?? "HDR10"))
            }
            let color = [(stream.bitDepth ?? host.bitDepth).map { "\($0)-bit" }, stream.colorSpace ?? host.colorMatrix].compactMap { $0 }
            if !color.isEmpty { video.append(Row(label: String(localized: "Color"), value: color.joined(separator: " · "))) }
        } else if let media {
            if let codec = media.videoCodec { video.append(Row(label: String(localized: "Codec"), value: codec.uppercased())) }
            if let resolution = media.videoResolution { video.append(Row(label: String(localized: "Resolution"), value: resolution)) }
        }
        if let media {
            if let width = media.width, let height = media.height {
                video.append(Row(label: String(localized: "Dimensions"), value: "\(width) × \(height)"))
            }
            if let picture = host.picture { video.append(Row(label: String(localized: "Picture"), value: picture)) }
            if let frameRate = media.videoFrameRate ?? streams.first(where: { $0.isVideo })?.frameRate.map(frameRateLabel) {
                video.append(Row(label: String(localized: "Frame Rate"), value: frameRate))
            }
            if let upscale = host.upscale { video.append(Row(label: String(localized: "Upscaling"), value: upscale)) }
            // Plex reports kbps; the formatter takes bits/sec.
            if let bitrate = media.bitrate {
                video.append(Row(label: String(localized: "Bitrate"), value: PlayerInfoFormat.bitrate(bitrate * 1000)))
            }
        }
        sections.append(Section(title: String(localized: "VIDEO"), rows: video))

        let audio = streams.filter { $0.isAudio }
        if !audio.isEmpty {
            var rows = [Row(label: String(localized: "Mode"), value: modes.audio.title)]
            if let enhanceDialogue = host.enhanceDialogue { rows.append(Row(label: String(localized: "Enhance Dialogue"), value: enhanceDialogue)) }
            for (index, stream) in audio.enumerated() { rows.append(audioRow(stream, index: index)) }
            sections.append(Section(title: String(localized: "AUDIO"), rows: rows))
        }

        if let part = media?.Part?.first {
            var rows: [Row] = []
            if let path = part.file { rows.append(Row(label: String(localized: "Name"), value: (path as NSString).lastPathComponent)) }
            if let container = part.container ?? media?.container { rows.append(Row(label: String(localized: "Container"), value: container.uppercased())) }
            if let size = part.size { rows.append(Row(label: String(localized: "Size"), value: PlayerInfoFormat.fileSize(Int64(size)))) }
            if let duration = metadata.duration ?? part.duration {
                rows.append(Row(label: String(localized: "Duration"), value: PlayerInfoFormat.duration(duration)))
            }
            if !rows.isEmpty { sections.append(Section(title: fileTitle, rows: rows)) }
        }
        return sections
    }

    /// "23.976 fps", "25 fps": for a server that sends a number, not Plex's "24p".
    nonisolated static func frameRateLabel(_ fps: Double) -> String {
        "\(fps.formatted(.number.precision(.fractionLength(0...3)))) fps"
    }

    /// "English: TrueHD 7.1 Atmos · 4.5 Mbps": parsed fields only, never the track's title.
    static func audioRow(_ stream: PlexStream, index: Int) -> Row {
        let track = MediaTrack(from: stream)
        var parts = [stream.codec == nil ? nil : track.audioFormat, track.audioRole]
        if let bitrate = stream.bitrate, bitrate > 0 { parts.append(PlayerInfoFormat.bitrate(bitrate * 1000)) }
        let value = parts.compactMap { $0 }.joined(separator: " · ")
        return Row(label: stream.language ?? String(localized: "Track \(index + 1)"),
                   value: value.isEmpty ? String(localized: "Unknown") : value)
    }

    /// What the delivery rows say for an app that routes through the engine: the file plays as
    /// it is (audio the engine re-encodes is Direct Stream), a server transcode is Transcode,
    /// and its audio stays Direct Stream only where the codec is one a transcode copies.
    static func modes(transcoding: Bool, metadata: PlexMetadata) -> StreamingModeInfo {
        let codec = metadata.Media?.first?.Part?.first?.Stream?.first(where: { $0.isAudio })?.codec
            ?? metadata.Media?.first?.audioCodec
        guard transcoding else {
            return StreamingModeInfo(video: .directPlay,
                                     audio: AetherAudioDelivery.isReencoded(codec: codec) ? .directStream : .directPlay,
                                     subtitles: .directPlay)
        }
        let copied = codec.map { ["aac", "ac3", "eac3"].contains($0.lowercased()) } ?? false
        return StreamingModeInfo(video: .transcode, audio: copied ? .directStream : .transcode, subtitles: .directPlay)
    }

    /// Everything the iOS and Mac Details views list for a playing request, in column order.
    static func sections(for request: PlexPlaybackRequest, host: Host, stats: AetherAdvancedStats) -> [Section] {
        arranged(
            media: mediaSections(
                metadata: request.item,
                modes: modes(transcoding: request.plan.step != nil, metadata: request.item),
                host: host),
            stats: statsSections(stats))
    }

    // MARK: Order

    /// Live stats follow AUDIO; FILE and the engine internals come last.
    static func arranged(media: [Section], stats: [Section]) -> [Section] {
        let engine = stats.filter { $0.title == engineTitle }
        let file = media.filter { $0.title == fileTitle }
        return media.filter { !file.contains($0) } + stats.filter { !engine.contains($0) } + file + engine
    }

    // MARK: Live stats

    private typealias StatRow = (title: String, value: (AetherAdvancedStats) -> String?)

    private static let statSpecs: [(name: String, rows: [StatRow])] = [
        // One column: frame rate and dropped frames share a row to fit.
        (String(localized: "DECODE / STREAM"), [
            (String(localized: "Backend"), { $0.backend }),
            (String(localized: "Bitrate"), { $0.instantBitrateMbps.map(PlayerInfoFormat.mbps) }),
            (String(localized: "Avg Bitrate"), { $0.averageBitrateMbps.map(PlayerInfoFormat.mbps) }),
            (String(localized: "Frames"), { stats in
                let parts = [stats.observedFps.map(PlayerInfoFormat.fps), stats.droppedFrameCount.map { String(localized: "\($0) dropped") }]
                    .compactMap { $0 }
                return parts.isEmpty ? nil : parts.joined(separator: " · ")
            }),
            (String(localized: "Audio Bridge"), { $0.audioBridge }),
            (String(localized: "Audio Delivery"), { $0.audioDelivery }),
            (String(localized: "Audio Bitrate"), { $0.audioBridgeBitrateMbps.map(PlayerInfoFormat.mbps) }),
        ]),
        (String(localized: "BUFFER / NETWORK"), [
            (String(localized: "Buffer"), { $0.forwardBufferSeconds.map(PlayerInfoFormat.bufferSeconds) }),
            (String(localized: "Cached"), { $0.cachedBytes.map(PlayerInfoFormat.fileSize) }),
            (String(localized: "Throughput"), { $0.networkThroughputMbps.map(PlayerInfoFormat.mbps) }),
            (String(localized: "Transferred"), { $0.networkTransferredBytes.map(PlayerInfoFormat.fileSize) }),
            (String(localized: "A/V Sync"), { $0.avSyncGapMs.map(PlayerInfoFormat.milliseconds) }),
        ]),
        (engineTitle, [
            (String(localized: "Producer Restarts"), { $0.producerRestartCount.map { "\($0)" } }),
            (String(localized: "Muxed"), { $0.muxedBytesLifetime.map(PlayerInfoFormat.fileSize) }),
            (String(localized: "Server Sent"), { $0.serverBytesSentLifetime.map(PlayerInfoFormat.fileSize) }),
            (String(localized: "Server Requests"), { $0.serverRequestCount.map { "\($0)" } }),
            (String(localized: "Demuxer Fetched"), { $0.demuxerBytesFetched.map(PlayerInfoFormat.fileSize) }),
            (String(localized: "Audio Bridge Bytes"), { $0.audioBridgeLiveBytes.map { PlayerInfoFormat.fileSize(Int64($0)) } }),
            (String(localized: "Memory"), { $0.rssMb.map { "\($0) MB" } }),
        ]),
    ]

    /// The engine's live stats, keeping only the fields this session reports.
    static func statsSections(_ stats: AetherAdvancedStats) -> [Section] {
        statSpecs.compactMap { spec in
            let rows = spec.rows.compactMap { row in row.value(stats).map { Row(label: row.title, value: $0) } }
            return rows.isEmpty ? nil : Section(title: spec.name, rows: rows)
        }
    }
}

/// Number formatting for the Details pane.
enum PlayerInfoFormat {
    /// Whole seconds, clamped to never print negative.
    nonisolated static func bufferSeconds(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return "\(whole)s"
    }

    nonisolated static func bitrate(_ bitrate: Int) -> String {
        if bitrate >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bitrate) / 1_000_000.0)
        } else if bitrate >= 1000 {
            return String(format: "%.0f kbps", Double(bitrate) / 1000.0)
        } else {
            return "\(bitrate) bps"
        }
    }

    nonisolated static func fileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    nonisolated static func duration(_ milliseconds: Int) -> String {
        let totalSeconds = milliseconds / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }

    /// Megabits per second, one decimal, e.g. "12.3 Mbps".
    nonisolated static func mbps(_ value: Double) -> String {
        String(format: "%.1f Mbps", value)
    }

    /// Frames per second, whole number, e.g. "60 fps".
    nonisolated static func fps(_ value: Double) -> String {
        String(format: "%.0f fps", value)
    }

    /// Signed milliseconds, whole number, e.g. "+4 ms" / "-8 ms". A/V sync
    /// gap is a signed offset, so the sign carries meaning (lead vs. lag).
    nonisolated static func milliseconds(_ value: Double) -> String {
        String(format: "%+.0f ms", value)
    }
}
