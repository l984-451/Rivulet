// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation
import Network

/// Loopback HTTP relay in front of a server whose certificate only
/// `PlexCertificateDelegate` accepts. AVPlayer has no trust hook, so the `hls`
/// route plays through this when system trust refuses the origin (#337), and when
/// AVPlayer refuses Plex's Dolby Vision copy (`hidingDolbyVision`).
nonisolated final class HLSTrustRelay: @unchecked Sendable {
    /// `scheme://host:port`, no trailing slash.
    private let origin: String
    let hidesDolbyVision: Bool
    /// A random first path segment every relayed URL carries. The listener is on loopback,
    /// but any app on the device can reach it; a request without this segment is refused,
    /// so only the player handed the URL can use the relay. Relative URIs resolve under it.
    let pathSecret = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let listener: NWListener
    private let session = URLSession(
        configuration: .ephemeral, delegate: PlexCertificateDelegate(), delegateQueue: nil)
    private let queue = DispatchQueue(label: "com.rivulet.hls-trust-relay")

    private static let headerEnd = Data("\r\n\r\n".utf8)
    /// Request headers that describe the loopback hop, not the origin request.
    private static let hopHeaders: Set<String> = ["host", "connection", "accept-encoding", "keep-alive"]
    private static let trustFailures: Set<Int> = [
        NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
    ]

    init?(origin url: URL, hidesDolbyVision: Bool = false) {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host
        components.port = url.port
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard url.host != nil, let origin = components.string,
              let listener = try? NWListener(using: parameters) else { return nil }
        self.origin = origin
        self.hidesDolbyVision = hidesDolbyVision
        self.listener = listener
    }

    deinit {
        listener.cancel()
        session.invalidateAndCancel()
    }

    /// A listening relay for `url`'s origin, or nil if the listener cannot start.
    static func start(for url: URL, hidesDolbyVision: Bool = false) async -> HLSTrustRelay? {
        guard let relay = HLSTrustRelay(origin: url, hidesDolbyVision: hidesDolbyVision) else { return nil }
        let listener = relay.listener
        listener.newConnectionHandler = { [weak relay] connection in relay?.accept(connection) }
        let ready = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume(returning: true)
                case .failed, .cancelled: continuation.resume(returning: false)
                default: return
                }
                // One answer only: a later state must not resume again.
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: relay.queue)
        }
        return ready ? relay : nil
    }

    /// An init segment without its Dolby Vision record, so its HDR10, SDR or HLG base plays
    /// (RIVULET-4K). Any other response comes back as it is.
    static func hidingDolbyVision(_ data: Data) -> Data {
        guard data.count < 65_536, data.dropFirst(4).starts(with: Data("ftyp".utf8)) else { return data }
        var data = data
        for type in ["dvcC", "dvvC"] {
            guard let box = data.range(of: Data(type.utf8)) else { continue }
            data.replaceSubrange(box, with: Data("free".utf8))
            if let brand = data.prefix(64).range(of: Data("dby1".utf8)) { data.replaceSubrange(brand, with: Data("iso6".utf8)) }
        }
        return data
    }

    /// Whether one system-trust handshake with `url`'s origin is refused.
    /// Anything else (unreachable, timeout, an HTTP error) answers false.
    static func systemTrustRefuses(_ url: URL) async -> Bool {
        guard url.scheme == "https",
              let probe = URL(string: "/identity", relativeTo: url)?.absoluteURL else { return false }
        // A fresh session, so no connection another session already trusted is reused.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await session.data(for: URLRequest(url: probe, timeoutInterval: 5))
            return false
        } catch {
            let nsError = error as NSError
            return nsError.domain == NSURLErrorDomain && trustFailures.contains(nsError.code)
        }
    }

    /// `url` re-pointed at the relay, or nil when it is not on this relay's origin.
    func localURL(for url: URL) -> URL? {
        guard let port = listener.port?.rawValue, url.absoluteString.hasPrefix(origin + "/") else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/\(pathSecret)" + url.absoluteString.dropFirst(origin.count))
    }

    /// The origin request for one relayed HTTP request head (no trailing blank line).
    func originRequest(head: String) -> URLRequest? {
        var lines = head.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        let prefix = "/\(pathSecret)/"
        guard parts.count == 3, parts[1].hasPrefix(prefix),
              let url = URL(string: origin + parts[1].dropFirst(prefix.count - 1)) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = String(parts[0])
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            if Self.hopHeaders.contains(name.lowercased()) { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        readHead(from: connection, buffered: Data())
    }

    private func readHead(from connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let buffer = buffered + data
            guard let end = buffer.range(of: Self.headerEnd) else {
                if isComplete || buffer.count > 65_536 { return connection.cancel() }
                return self.readHead(from: connection, buffered: buffer)
            }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            guard let request = self.originRequest(head: head) else { return connection.cancel() }
            self.forward(request, to: connection)
        }
    }

    private func forward(_ request: URLRequest, to connection: NWConnection) {
        var request = request
        // Unpacked by URLSession otherwise, which makes the origin's Content-Length wrong.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        task.delegate = RelayedResponse(connection: connection, hidesDolbyVision: hidesDolbyVision)
        task.resume()
    }
}

/// Passes one response on as it arrives: AVPlayer gives up on a segment after 10 s without a
/// byte, and a 4K segment can take that long to come whole. Closes the connection after it.
nonisolated private final class RelayedResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let connection: NWConnection
    private let hidesDolbyVision: Bool
    /// Bytes not sent yet: the head, and with `hidesDolbyVision` up to a whole init segment.
    private var head: Data?
    private var body = Data()

    init(connection: NWConnection, hidesDolbyVision: Bool) {
        self.connection = connection
        self.hidesDolbyVision = hidesDolbyVision
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        var head = "HTTP/1.1 \(http.statusCode) Relayed\r\n"
        for name in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "Cache-Control"] {
            if let value = http.value(forHTTPHeaderField: name) { head += "\(name): \(value)\r\n" }
        }
        self.head = Data((head + "Connection: close\r\n\r\n").utf8)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body += data
        if hidesDolbyVision, head != nil, body.count < 65_536,
           body.count < 8 || body.dropFirst(4).starts(with: Data("ftyp".utf8)) { return }
        flush(dataTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error == nil {
            flush(task)
        } else if task.response == nil {
            connection.send(content: Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                            completion: .contentProcessed { _ in })
        } else {
            // A cut response must not read as a whole one.
            return connection.forceCancel()
        }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
    }

    /// Sends what is held. A player that has gone away ends the origin's request too.
    private func flush(_ task: URLSessionTask) {
        let data = (head ?? Data()) + (hidesDolbyVision && head != nil ? HLSTrustRelay.hidingDolbyVision(body) : body)
        head = nil
        body = Data()
        guard !data.isEmpty else { return }
        connection.send(content: data, completion: .contentProcessed { if $0 != nil { task.cancel() } })
    }
}
