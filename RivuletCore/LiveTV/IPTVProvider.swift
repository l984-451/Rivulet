// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  IPTVProvider.swift
//  Rivulet
//
//  LiveTVProvider implementation for IPTV sources (Dispatcharr and generic M3U)
//

import Foundation
import Sentry

/// LiveTVProvider implementation for IPTV sources
actor IPTVProvider: LiveTVProvider {

    // MARK: - Properties

    let sourceType: LiveTVSourceType
    let sourceId: String
    let displayName: String

    /// Base URL for Dispatcharr sources (nil for generic M3U)
    nonisolated let baseURL: URL?

    /// M3U playlist URL
    nonisolated let m3uURL: URL?

    /// EPG/XMLTV URL (optional)
    nonisolated let epgURL: URL?

    /// API token for Dispatcharr authentication (nil if not required)
    nonisolated let apiToken: String?

    /// Dispatcharr channel profile scoping this source, or nil for all channels.
    /// The token does not imply a profile: Dispatcharr only filters the playlist
    /// when the profile appears as a path segment. See `DispatcharrService`.
    nonisolated let channelProfile: String?

    let dispatcharrService: DispatcharrService?
    let xtreamService: XtreamService?
    let tvheadendService: TvheadendService?
    /// Whether the Tvheadend login may record, checked when the source was added;
    /// nil when unknown.
    nonisolated let tvheadendCanRecord: Bool?

    /// A guide named in the playlist's own header, used when none was entered.
    private var playlistGuideURL: URL?

    // Cached data
    private(set) var cachedChannels: [UnifiedChannel] = []
    /// Each channel's tvg-id, tvg-name and name, for guide matching.
    private var guideCandidates: [String: [String]] = [:]
    private var cachedEPG: [String: [UnifiedProgram]] = [:]
    /// The channels the cached guide was parsed for; it only holds theirs.
    private var cachedEPGChannelIds: Set<String> = []

    /// Channel logos parsed from XMLTV `<channel><icon>`, keyed by unified
    /// channel id. Surfaced via `channelLogosFromEPG()` so the data store can
    /// fill in artwork the M3U playlist didn't provide.
    private var cachedChannelLogos: [String: URL] = [:]
    private(set) var lastChannelFetch: Date?
    private var lastEPGFetch: Date?

    // Cache duration
    private let channelCacheDuration: TimeInterval = 300  // 5 minutes
    // Feeds publish about daily; each refetch downloads and parses the whole file.
    private let epgCacheDuration: TimeInterval = 6 * 3600

    // Dispatcharr DVR lookups (IPTVProvider+DVR.swift). The API knows
    // channels by integer id and guide entries by the EPG source's tvg_id,
    // neither of which the playlist carries.
    var dvrChannelIndex: DispatcharrChannelIndex?
    var dvrEPGData: [Int: DispatcharrEPGData] = [:]
    /// Tvheadend series links by event id, from the last guide fetch.
    var tvheadendSeriesLinks: [Int: String] = [:]
    /// The span the cached Tvheadend guide was fetched for.
    private var tvheadendGuideRange: ClosedRange<Date>?

    // MARK: - Initialization

    /// Initialize for Dispatcharr source
    init(dispatcharrURL: URL, sourceId: String, displayName: String, apiToken: String? = nil,
         channelProfile: String? = nil) {
        self.sourceType = .dispatcharr
        self.sourceId = sourceId
        self.displayName = displayName
        self.apiToken = apiToken

        // Split off /output/m3u or /output/epg in case the stored URL still
        // carries one. This handles URLs saved before the cleanup was added, and
        // it now also recovers a channel profile that a user pasted as part of
        // the endpoint rather than typing into the profile field.
        let split = DispatcharrService.splitEndpointPath(from: dispatcharrURL.absoluteString)
        let cleanedURL = URL(string: split.baseURL) ?? dispatcharrURL

        // An explicitly configured profile wins over one recovered from the URL,
        // so editing the field is always the last word.
        let profile = DispatcharrService.normalizedProfile(channelProfile) ?? split.channelProfile

        self.baseURL = cleanedURL
        self.channelProfile = profile
        self.dispatcharrService = DispatcharrService(baseURL: cleanedURL, apiToken: apiToken,
                                                     channelProfile: profile)
        self.xtreamService = nil
        self.tvheadendService = nil
        self.tvheadendCanRecord = nil
        self.m3uURL = DispatcharrService.outputURL(base: cleanedURL, kind: "m3u",
                                                   channelProfile: profile)
        self.epgURL = DispatcharrService.outputURL(base: cleanedURL, kind: "epg",
                                                   channelProfile: profile)
    }

    /// Initialize for generic M3U source
    init(m3uURL: URL, epgURL: URL?, sourceId: String, displayName: String) {
        self.sourceType = .genericM3U
        self.sourceId = sourceId
        self.displayName = displayName
        self.apiToken = nil
        self.channelProfile = nil
        self.baseURL = nil
        self.dispatcharrService = nil
        self.xtreamService = nil
        self.tvheadendService = nil
        self.tvheadendCanRecord = nil
        self.m3uURL = m3uURL
        self.epgURL = epgURL
    }

    /// Xtream Codes source: channels from the panel's API, guide from its xmltv.php.
    init(xtream account: XtreamAccount, sourceId: String, displayName: String) {
        let service = XtreamService(account: account)
        self.sourceType = .xtream
        self.sourceId = sourceId
        self.displayName = displayName
        self.apiToken = nil
        self.channelProfile = nil
        self.baseURL = account.server
        self.dispatcharrService = nil
        self.xtreamService = service
        self.tvheadendService = nil
        self.tvheadendCanRecord = nil
        self.m3uURL = nil
        self.epgURL = service.guideURL
    }

    nonisolated var xtreamAccount: XtreamAccount? { xtreamService?.account }

    /// Tvheadend: channels and guide from its JSON API, streams from the server.
    init(tvheadend account: TvheadendAccount, sourceId: String, displayName: String, canRecord: Bool? = nil,
         session: URLSession? = nil) {
        self.sourceType = .tvheadend
        self.sourceId = sourceId
        self.displayName = displayName
        self.apiToken = nil
        self.channelProfile = nil
        self.baseURL = account.server
        self.dispatcharrService = nil
        self.xtreamService = nil
        self.tvheadendService = TvheadendService(account: account, session: session)
        self.tvheadendCanRecord = canRecord
        self.m3uURL = nil
        self.epgURL = nil
    }

    nonisolated var tvheadendAccount: TvheadendAccount? { tvheadendService?.account }

    // MARK: - LiveTVProvider Protocol

    var isConnected: Bool {
        get async {
            if let xtreamService {
                return (try? await xtreamService.verify()) != nil
            }
            if let tvheadendService {
                return (try? await tvheadendService.verify()) != nil
            }
            // Check if we can reach the M3U URL
            guard let url = m3uURL else { return false }
            do {
                var request = URLRequest(url: url)
                request.httpMethod = "HEAD"
                let (_, response) = try await URLSession.shared.data(for: request)
                if let httpResponse = response as? HTTPURLResponse {
                    return (200...299).contains(httpResponse.statusCode)
                }
                return false
            } catch {
                return false
            }
        }
    }

    func fetchChannels() async throws -> [UnifiedChannel] {
        // Return cached if still valid
        if let lastFetch = lastChannelFetch,
           Date().timeIntervalSince(lastFetch) < channelCacheDuration,
           !cachedChannels.isEmpty {
            return cachedChannels
        }

        return try await refreshChannels()
    }

    func refreshChannels() async throws -> [UnifiedChannel] {
        guard let url = m3uURL ?? xtreamService?.account.server ?? tvheadendService?.account.server else {
            throw LiveTVProviderError.sourceNotConfigured
        }

        let parser = M3UParser()
        let parsedChannels: [M3UParser.ParsedChannel]

        do {
            if let dispatcharr = dispatcharrService {
                parsedChannels = try await dispatcharr.fetchChannels()
            } else if let xtreamService {
                let info = try await xtreamService.verify()
                parsedChannels = try await xtreamService.fetchChannels(
                    format: XtreamService.streamFormat(allowed: info.allowedFormats))
            } else if let tvheadendService {
                parsedChannels = try await tvheadendService.fetchChannels().map { channel in
                    M3UParser.ParsedChannel(tvgId: channel.uuid, tvgName: nil, tvgLogo: channel.iconURL?.absoluteString,
                                            groupTitle: channel.group, channelNumber: channel.number, name: channel.name,
                                            streamURL: tvheadendService.streamURL(channelUUID: channel.uuid),
                                            key: "tvh\(channel.uuid)")
                }
            } else {
                parsedChannels = try await parser.parse(from: url)
                playlistGuideURL = await parser.headerGuideURL
            }
        } catch {
            // Only capture unexpected errors to Sentry. HTTP errors mean a dead
            // user-configured URL; transport errors are the provider being down.
            let isHTTPError = error is XtreamError || error is TvheadendError
            if !isHTTPError && Self.shouldCaptureEPGError(error) {
                let capturedSourceType = self.sourceType
                let capturedDisplayName = self.displayName
                SentryBridge.capture(error: error) { scope in
                    scope.setTag(value: "iptv", key: "component")
                    scope.setTag(value: String(describing: capturedSourceType), key: "source_type")
                    scope.setExtra(value: capturedDisplayName, key: "source_name")
                    // Xtream/IPTV M3U URLs routinely carry username+password in
                    // the query string.
                    scope.setExtra(value: SensitiveDataRedactor.safeURLString(url), key: "m3u_url")
                }
            }
            throw error
        }

        var occurrences: [String: Int] = [:]
        var candidates: [String: [String]] = [:]
        let channels = parsedChannels.map { parsed in
            let occurrence = occurrences[parsed.channelKey, default: 0]
            occurrences[parsed.channelKey] = occurrence + 1
            let channel = parsed.toUnifiedChannel(sourceType: sourceType, sourceId: sourceId, occurrence: occurrence)
            candidates[channel.id] = [parsed.tvgId, parsed.tvgName, parsed.name].compactMap { $0 }
            return channel
        }

        // Update cache
        cachedChannels = channels
        guideCandidates = candidates
        lastChannelFetch = Date()

        return channels
    }

    func fetchEPG(
        for channels: [UnifiedChannel],
        startDate: Date,
        endDate: Date
    ) async throws -> [String: [UnifiedProgram]] {
        if let tvheadendService {
            return try await tvheadendEPG(tvheadendService, for: channels, startDate: startDate, endDate: endDate, now: Date())
        }
        guard let epgURL = epgURL ?? playlistGuideURL else {
            throw LiveTVProviderError.epgNotAvailable
        }

        // Return cached if still valid
        if let lastFetch = lastEPGFetch,
           Date().timeIntervalSince(lastFetch) < epgCacheDuration,
           !cachedEPG.isEmpty,
           channels.allSatisfy({ cachedEPGChannelIds.contains($0.id) }) {
            return filterEPG(cachedEPG, channels: channels, startDate: startDate, endDate: endDate)
        }

        let candidates = Dictionary(channels.map { channel in
            (channel.id, guideCandidates[channel.id] ?? [channel.tvgId, channel.name].compactMap { $0 })
        }, uniquingKeysWith: { first, _ in first })
        let filter = XMLTVParser.GuideFilter(candidates: candidates, notBefore: min(startDate, Date()).addingTimeInterval(-3600))
        let xmltvParser = XMLTVParser()
        let parseResult: XMLTVParser.ParseResult

        do {
            if let dispatcharr = dispatcharrService {
                parseResult = try await dispatcharr.fetchParsedEPG(filter: filter)
            } else {
                parseResult = try await xmltvParser.parse(from: epgURL, filter: filter)
            }
        } catch {
            // Only capture unexpected EPG errors. The EPG URL is user-supplied
            // third-party content, so upstream HTTP failures, DNS/timeout/TLS
            // errors, and task cancellations are not Rivulet bugs — log them
            // locally and surface via the UI, but don't file Sentry events.
            if Self.shouldCaptureEPGError(error) {
                let capturedDisplayName = self.displayName
                SentryBridge.capture(error: error) { scope in
                    scope.setTag(value: "iptv", key: "component")
                    scope.setTag(value: "epg_fetch", key: "operation")
                    scope.setExtra(value: capturedDisplayName, key: "source_name")
                    scope.setExtra(value: SensitiveDataRedactor.safeURLString(epgURL), key: "epg_url")
                }
            }
            throw error
        }

        var unifiedEPG: [String: [UnifiedProgram]] = [:]
        // XMLTV `<channel><icon>` logos, for channels whose playlist had no `tvg-logo`.
        var channelLogos: [String: URL] = [:]
        for (unifiedChannelId, xmltvChannelId) in parseResult.guideIds(for: candidates) {
            if let programs = parseResult.programs[xmltvChannelId] {
                unifiedEPG[unifiedChannelId] = programs.map { $0.toUnifiedProgram(unifiedChannelId: unifiedChannelId) }
            }
            if let icon = parseResult.channels[xmltvChannelId]?.iconURL.flatMap({ URL(string: $0) }) {
                channelLogos[unifiedChannelId] = icon
            }
        }

        // Update cache
        cachedEPG = unifiedEPG
        cachedEPGChannelIds = Set(channels.map(\.id))
        cachedChannelLogos = channelLogos
        lastEPGFetch = Date()

        return filterEPG(unifiedEPG, channels: channels, startDate: startDate, endDate: endDate)
    }

    /// Channel logos discovered in the XMLTV data (keyed by unified channel id).
    func channelLogosFromEPG() async -> [String: URL] { cachedChannelLogos }

    func getCurrentProgram(for channel: UnifiedChannel) async -> UnifiedProgram? {
        guard let programs = cachedEPG[channel.id] else {
            return nil
        }

        let now = Date()
        return programs.first { program in
            program.startTime <= now && program.endTime > now
        }
    }

    nonisolated func buildStreamURL(for channel: UnifiedChannel) -> URL? {
        // For IPTV, the stream URL is already in the channel
        return channel.streamURL
    }

    /// A signed-in Tvheadend stream needs a ticket, and tickets expire after five
    /// minutes, so each play fetches one.
    func resolveStreamURL(for channel: UnifiedChannel) async throws -> URL? {
        guard let tvheadendService, tvheadendService.account.isSignedIn, let uuid = channel.tvgId else {
            return channel.streamURL
        }
        return try await tvheadendService.ticketedStreamURL(channelUUID: uuid)
    }

    /// `fetchEPG` with the clock passed in, for tests.
    func fetchEPG(for channels: [UnifiedChannel], startDate: Date, endDate: Date,
                  now: Date) async throws -> [String: [UnifiedProgram]] {
        guard let tvheadendService else { return try await fetchEPG(for: channels, startDate: startDate, endDate: endDate) }
        return try await tvheadendEPG(tvheadendService, for: channels, startDate: startDate, endDate: endDate, now: now)
    }

    /// What a Tvheadend guide fetch asks for: the request, from an hour back, and
    /// at least a day ahead so short requests share one fetch.
    nonisolated static func tvheadendGuideWindow(start: Date, end: Date, now: Date) -> (from: Date, to: Date) {
        (min(start, now).addingTimeInterval(-3600), max(end, now.addingTimeInterval(24 * 3600)))
    }

    /// The guide from Tvheadend's event list, matched to channels by uuid. Each
    /// programme carries its event id, which recording needs.
    private func tvheadendEPG(_ service: TvheadendService, for channels: [UnifiedChannel],
                              startDate: Date, endDate: Date, now: Date) async throws -> [String: [UnifiedProgram]] {
        if let lastFetch = lastEPGFetch, now.timeIntervalSince(lastFetch) < epgCacheDuration, !cachedEPG.isEmpty,
           let range = tvheadendGuideRange, range.contains(startDate), range.contains(endDate),
           channels.allSatisfy({ cachedEPGChannelIds.contains($0.id) }) {
            return filterEPG(cachedEPG, channels: channels, startDate: startDate, endDate: endDate)
        }
        let window = Self.tvheadendGuideWindow(start: startDate, end: endDate, now: now)
        let channelIds = Dictionary(channels.compactMap { channel in channel.tvgId.map { ($0, channel.id) } },
                                    uniquingKeysWith: { first, _ in first })
        var guide: [String: [UnifiedProgram]] = [:]
        var seriesLinks: [Int: String] = [:]
        for event in try await service.fetchEvents(from: window.from, to: window.to) {
            guard let channelId = channelIds[event.channelUUID] else { continue }
            seriesLinks[event.eventId] = event.seriesLink
            guide[channelId, default: []].append(UnifiedProgram(
                id: "\(channelId):\(Int(event.start.timeIntervalSince1970))", channelId: channelId,
                title: event.title, subtitle: event.subtitle, description: event.description,
                startTime: event.start, endTime: event.stop, iconURL: event.imageURL, landscapeURL: event.imageURL,
                episodeNumber: event.episode, isNew: event.isNew, sourceGuid: String(event.eventId), year: event.year))
        }
        for key in guide.keys { guide[key]?.sort { $0.startTime < $1.startTime } }
        cachedEPG = guide
        tvheadendSeriesLinks = seriesLinks
        tvheadendGuideRange = window.from...window.to
        cachedEPGChannelIds = Set(channels.map(\.id))
        lastEPGFetch = now
        return filterEPG(guide, channels: channels, startDate: startDate, endDate: endDate)
    }

    // MARK: - Private Methods

    private func filterEPG(
        _ epg: [String: [UnifiedProgram]],
        channels: [UnifiedChannel],
        startDate: Date,
        endDate: Date
    ) -> [String: [UnifiedProgram]] {
        let channelIds = Set(channels.map { $0.id })

        var filtered: [String: [UnifiedProgram]] = [:]

        for (channelId, programs) in epg {
            guard channelIds.contains(channelId) else { continue }

            let filteredPrograms = programs.filter { program in
                program.endTime > startDate && program.startTime < endDate
            }

            if !filteredPrograms.isEmpty {
                filtered[channelId] = filteredPrograms
            }
        }

        return filtered
    }

    // MARK: - Cache Management

    func discardGuideCache() { lastEPGFetch = nil }

    func clearCache() {
        cachedChannels = []
        cachedEPG = [:]
        lastChannelFetch = nil
        lastEPGFetch = nil
    }

    // MARK: - Error Classification

    /// Returns `true` only when an EPG fetch error looks like a Rivulet bug
    /// rather than a third-party / configuration failure. User-supplied EPG
    /// URLs can return any HTTP status, time out, or fail DNS without it
    /// being our fault, so those get surfaced via the UI but not filed to
    /// Sentry. Parse failures on otherwise-valid responses still get captured.
    nonisolated static func shouldCaptureEPGError(_ error: Error) -> Bool {
        // Dispatcharr answering 401/403/404/5xx: a revoked or replaced API key
        // or a wrong URL on the user's own server. Nothing the app can retry.
        if error is DispatcharrError { return false }

        // Upstream HTTP failure (4xx/5xx from the EPG server)
        if error is XMLTVParseError {
            if case XMLTVParseError.httpError = error {
                return false
            }
        }

        // The server answered with an empty or non-XML body.
        if case XMLTVParseError.notXML = error { return false }

        // A guide or playlist over the size cap, or a playlist URL that serves a page or an HTTP error.
        if case XMLTVParseError.tooLarge = error { return false }
        if error is BoundedDownload.TooLarge { return false }
        if case M3UParseError.invalidFormat = error { return false }
        if case M3UParseError.httpError = error { return false }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCancelled,
                 NSURLErrorBadURL,
                 NSURLErrorTimedOut,
                 NSURLErrorCannotFindHost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorDNSLookupFailed,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorBadServerResponse,
                 NSURLErrorCannotDecodeRawData,
                 NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return false
            default:
                break
            }
        }

        return true
    }
}

extension XMLTVParser.ParseResult {
    /// The XMLTV channel id each playlist channel's guide comes from, keyed by unified
    /// channel id. Each channel's candidates (tvg-id, tvg-name, name) are tried as an
    /// exact id, then an id ignoring case, then a display name ignoring case,
    /// accents and punctuation.
    nonisolated func guideIds(for candidates: [String: [String]]) -> [String: String] {
        let ids = Set(channels.keys).union(programs.keys)
        let idsIgnoringCase = Dictionary(ids.map { ($0.lowercased(), $0) }, uniquingKeysWith: min)
        // The first display name wins a clash with a later one, then the lower id.
        let named = channels.values.flatMap { channel in
            (channel.displayNames.isEmpty ? [channel.displayName] : channel.displayNames).enumerated()
                .map { (name: Self.normalize($0.element), rank: $0.offset, id: channel.id) }
        }.filter { !$0.name.isEmpty }
        let idsByName = Dictionary(grouping: named, by: \.name).mapValues { entries in
            entries.min { ($0.rank, $0.id) < ($1.rank, $1.id) }!.id
        }
        return candidates.compactMapValues { names in
            let names = names.filter { !$0.isEmpty }
            return names.first(where: ids.contains)
                ?? names.lazy.compactMap { idsIgnoringCase[$0.lowercased()] }.first
                ?? names.lazy.compactMap { idsByName[Self.normalize($0)] }.first
        }
    }

    nonisolated static func normalize(_ value: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains))
        return String(scalars)
    }
}
