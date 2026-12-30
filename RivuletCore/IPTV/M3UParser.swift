// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  M3UParser.swift
//  Rivulet
//
//  Parses M3U/M3U8 playlist files for IPTV channel data
//

import Foundation

/// Actor for parsing M3U playlist files
actor M3UParser {

    // MARK: - Parsed Channel

    /// Represents a channel parsed from an M3U playlist
    struct ParsedChannel: Sendable {
        let tvgId: String?
        let tvgName: String?
        let tvgLogo: String?
        let groupTitle: String?
        let channelNumber: ChannelNumber?
        let name: String
        let streamURL: URL
        let httpHeaders: [String: String]
        /// The source's own stable channel id, when it has one (Xtream's stream id).
        let key: String?
        /// Position of the group in the source's category list, when it publishes one (Xtream).
        let groupRank: Int?

        init(
            tvgId: String?,
            tvgName: String?,
            tvgLogo: String?,
            groupTitle: String?,
            channelNumber: ChannelNumber?,
            name: String,
            streamURL: URL,
            httpHeaders: [String: String] = [:],
            key: String? = nil,
            groupRank: Int? = nil
        ) {
            self.key = key
            self.groupRank = groupRank
            self.tvgId = tvgId
            self.tvgName = tvgName
            self.tvgLogo = tvgLogo
            self.groupTitle = groupTitle
            self.channelNumber = channelNumber
            self.name = name
            self.streamURL = streamURL
            self.httpHeaders = httpHeaders
        }

        /// Whether this appears to be an HD channel (based on name)
        var isHD: Bool {
            let lowercaseName = name.lowercased()
            return lowercaseName.contains(" hd") ||
                   lowercaseName.hasSuffix("hd") ||
                   lowercaseName.contains("1080") ||
                   lowercaseName.contains("720")
        }
    }

    // MARK: - Public Methods

    /// Parse an M3U playlist from a URL
    /// - Parameter url: URL to the M3U playlist
    /// - Returns: Array of parsed channels
    func parse(from url: URL) async throws -> [ParsedChannel] {
        // Fetch the URL exactly as supplied — http stays http (no https rewrite).
        let report = LoadingActivity.begin(.channels)
        defer { report.finish() }
        let (data, _) = try await fetchData(from: url, progress: report)
        report.processing()
        return try parse(data: data)
    }

    // MARK: - Private Networking

    /// Fetch data from a URL with optional custom timeout
    private func fetchData(from url: URL, timeout: TimeInterval? = nil,
                           progress: LoadingReport? = nil) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        // Some panels refuse a request with no recognisable client.
        request.setValue(LiveTVClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        if let timeout = timeout {
            request.timeoutInterval = timeout
        }

        let (data, response) = try await BoundedDownload.data(for: request, limit: BoundedDownload.playlistLimit,
                                                              progress: progress)

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw M3UParseError.httpError(httpResponse.statusCode)
        }

        return (data, response)
    }

    /// Parse M3U playlist from raw data
    /// - Parameter data: Raw M3U playlist data
    /// - Returns: Array of parsed channels
    func parse(data: Data) throws -> [ParsedChannel] {
        guard let content = String(data: data, encoding: .utf8) else {
            throw M3UParseError.invalidEncoding
        }

        return try parse(content: content)
    }

    /// The guide the last parsed playlist names in its `#EXTM3U` line, if any.
    private(set) var headerGuideURL: URL?

    /// `x-tvg-url`, `url-tvg` or `tvg-url` from an `#EXTM3U` line. Some list
    /// several guides separated by commas; the first is used.
    nonisolated static func guideURL(inHeader header: String) -> URL? {
        for name in ["x-tvg-url", "url-tvg", "tvg-url"] {
            guard let value = extractAttribute(from: header, name: name) else { continue }
            let first = value.split(separator: ",").first.map(String.init) ?? value
            if let url = URL(string: first.trimmingCharacters(in: .whitespaces)),
               let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                return url
            }
        }
        return nil
    }

    /// Parse M3U playlist from string content
    /// - Parameter content: M3U playlist as string
    /// - Returns: Array of parsed channels
    func parse(content: String) throws -> [ParsedChannel] {
        // A UTF-8 BOM is not whitespace and would fail the header check.
        let lines = content.drop(while: { $0 == "\u{FEFF}" }).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard lines.first?.uppercased().hasPrefix("#EXTM3U") == true else {
            throw M3UParseError.invalidFormat("Missing #EXTM3U header")
        }
        headerGuideURL = lines.first.flatMap(Self.guideURL(inHeader:))

        var channels: [ParsedChannel] = []
        var currentExtInf: String?

        for line in lines.dropFirst() {
            if line.uppercased().hasPrefix("#EXTINF:") {
                currentExtInf = line
            } else if line.hasPrefix("#") {
                // Skip other directives
                continue
            } else if let extInf = currentExtInf {
                if let parsedStream = LiveTVClientIdentity.parseStreamURL(line) {
                    // This is a stream URL following an EXTINF
                    if let channel = parseChannel(
                        extInf: extInf,
                        streamURL: parsedStream.url,
                        httpHeaders: parsedStream.headers
                    ) {
                        channels.append(channel)
                    }
                }
                currentExtInf = nil
            }
        }

        return channels
    }

    // MARK: - Private Methods

    /// Parse a single channel from EXTINF line and stream URL
    private func parseChannel(
        extInf: String,
        streamURL: URL,
        httpHeaders: [String: String] = [:]
    ) -> ParsedChannel? {
        // Parse the EXTINF line
        // Format: #EXTINF:-1 tvg-id="..." tvg-name="..." tvg-logo="..." group-title="..." tvg-chno="123",Channel Name
        // The first comma outside a quoted attribute value separates attributes
        // from the display name; both sides may contain commas of their own.

        guard let commaIndex = Self.nameSeparatorIndex(in: extInf) ?? extInf.lastIndex(of: ",") else {
            return nil
        }

        let attributesPart = String(extInf[extInf.startIndex..<commaIndex])
        let name = String(extInf[extInf.index(after: commaIndex)...]).trimmingCharacters(in: .whitespaces)

        guard !name.isEmpty else {
            return nil
        }

        // Parse attributes
        let tvgId = Self.extractAttribute(from: attributesPart, name: "tvg-id")
        let tvgName = Self.extractAttribute(from: attributesPart, name: "tvg-name")
        let tvgLogo = Self.extractAttribute(from: attributesPart, name: "tvg-logo")
        let groupTitle = Self.extractAttribute(from: attributesPart, name: "group-title")
        let channelNumberStr = Self.extractAttribute(from: attributesPart, name: "tvg-chno")
            ?? Self.extractAttribute(from: attributesPart, name: "channel-number")
        let channelNumber = channelNumberStr.flatMap(ChannelNumber.init)

        return ParsedChannel(
            tvgId: tvgId,
            tvgName: tvgName,
            tvgLogo: tvgLogo,
            groupTitle: groupTitle,
            channelNumber: channelNumber,
            name: name,
            streamURL: streamURL,
            httpHeaders: httpHeaders
        )
    }

    /// Index of the first comma not inside a quoted attribute value. A quote
    /// opens a value only right after `=`, so an apostrophe in an unquoted
    /// value cannot swallow the line. Nil when a quote is never closed.
    private static func nameSeparatorIndex(in extInf: String) -> String.Index? {
        var quote: Character?
        var previous: Character?
        for index in extInf.indices {
            let character = extInf[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "," {
                return index
            } else if character == "\"" || character == "'", previous == "=" {
                quote = character
            }
            previous = character
        }
        return nil
    }

    /// Compiled once per attribute name; the parser runs off the main actor, so the cache is locked.
    private nonisolated static let regexCache = NSLock()
    private nonisolated(unsafe) static var cachedRegexes: [String: [NSRegularExpression]] = [:]

    private nonisolated static func attributeRegexes(for name: String) -> [NSRegularExpression] {
        regexCache.lock()
        defer { regexCache.unlock() }
        if let cached = cachedRegexes[name] { return cached }
        let compiled = [
            "\(name)=\"([^\"]*)\"",
            "\(name)='([^']*)'",
            "\(name)=([^\\s,]+)"
        ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
        cachedRegexes[name] = compiled
        return compiled
    }

    /// Extract an attribute value from the EXTINF attributes string
    /// - Parameters:
    ///   - string: The attributes portion of EXTINF line
    ///   - name: Attribute name to extract
    /// - Returns: The attribute value, or nil if not found
    private nonisolated static func extractAttribute(from string: String, name: String) -> String? {
        // Looks for tvg-id="value", tvg-id='value', then tvg-id=value (until space or comma).
        for regex in attributeRegexes(for: name) {
            if let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
               let range = Range(match.range(at: 1), in: string) {
                let value = String(string[range])
                return value.isEmpty ? nil : value
            }
        }

        return nil
    }
}

// MARK: - Errors

enum M3UParseError: LocalizedError {
    case invalidEncoding
    case invalidFormat(String)
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return String(localized: "Could not decode M3U content as UTF-8")
        case .invalidFormat(let message):
            return String(localized: "Invalid M3U format: \(message)")
        case .httpError(let code):
            return String(localized: "HTTP error \(code)")
        }
    }
}
