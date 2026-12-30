// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Network
import XCTest
@testable import Rivulet

final class HLSTrustRelayTests: XCTestCase {
    private let origin = URL(string: "https://192.168.50.5:32400/video/:/transcode/universal/start.m3u8?session=a")!

    func testLocalURLKeepsPathAndQueryForItsOwnOriginOnly() async throws {
        let started = await HLSTrustRelay.start(for: origin)
        let relay = try XCTUnwrap(started)
        let local = try XCTUnwrap(relay.localURL(for: origin))
        XCTAssertEqual(local.scheme, "http")
        XCTAssertEqual(local.host, "127.0.0.1")
        XCTAssertEqual(local.path, "/\(relay.pathSecret)/video/:/transcode/universal/start.m3u8")
        XCTAssertEqual(local.query, "session=a")
        XCTAssertNil(relay.localURL(for: URL(string: "https://192.168.50.6:32400/a.m3u8")!))
        XCTAssertNil(relay.localURL(for: URL(string: "https://192.168.50.5:324000/a.m3u8")!))
    }

    func testOriginRequestMapsTargetAndDropsHopHeaders() throws {
        let relay = try XCTUnwrap(HLSTrustRelay(origin: origin))
        let head = "GET /\(relay.pathSecret)/session/1/base/00001.ts?x=1 HTTP/1.1\r\nHost: 127.0.0.1:5000\r\n"
            + "X-Plex-Token: t\r\nRange: bytes=0-99\r\nConnection: keep-alive\r\nAccept-Encoding: gzip"
        let request = try XCTUnwrap(relay.originRequest(head: head))
        XCTAssertEqual(request.url?.absoluteString, "https://192.168.50.5:32400/session/1/base/00001.ts?x=1")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "t")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-99")
        XCTAssertNil(request.value(forHTTPHeaderField: "Host"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Accept-Encoding"))
        XCTAssertNil(relay.originRequest(head: "GET http://evil.example/ HTTP/1.1"))
        XCTAssertNil(relay.originRequest(head: "garbage"))
        // A request without the relay's secret segment is refused.
        XCTAssertNil(relay.originRequest(head: "GET /session/1/base/00001.ts HTTP/1.1"))
        XCTAssertNotEqual(relay.pathSecret, try XCTUnwrap(HLSTrustRelay(origin: origin)).pathSecret)
    }

    func testHidingDolbyVisionTouchesOnlyAnInitSegment() {
        // size, type, version 1.0, profile 8 level 6, RPU and base present, base-layer type 6.
        let record = Data([1, 0, 0x10, 0x35, 0x60]) + Data(repeating: 0, count: 19)
        func file(_ type: String, _ brand: String, _ box: String) -> Data {
            Data([0, 0, 0, 24]) + Data("\(type)iso5\(brand)....hvc1".utf8) + Data([0, 0, 0, 32]) + Data(box.utf8) + record
        }
        XCTAssertEqual(HLSTrustRelay.hidingDolbyVision(file("ftyp", "dby1", "dvvC")), file("ftyp", "iso6", "free"))
        XCTAssertEqual(HLSTrustRelay.hidingDolbyVision(file("ftyp", "dby1", "dvcC")), file("ftyp", "iso6", "free"))
        let segment = file("moof", "dby1", "dvvC")
        XCTAssertEqual(HLSTrustRelay.hidingDolbyVision(segment), segment)
        XCTAssertEqual(HLSTrustRelay.hidingDolbyVision(Data()), Data())
    }

    /// AVPlayer drops a segment that sends nothing for 10 s, so the relay must not wait for all of it.
    func testBytesReachThePlayerBeforeTheOriginIsDone() async throws {
        let half = 200_000
        let listener = try NWListener(using: .tcp)
        let release = AsyncStream.makeStream(of: Void.self)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { _, _, _, _ in
                let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: \(half * 2)\r\n\r\n"
                connection.send(content: Data(head.utf8) + Data(repeating: 1, count: half), completion: .idempotent)
                Task {
                    for await _ in release.stream { break }
                    connection.send(content: Data(repeating: 2, count: half), completion: .idempotent)
                }
            }
        }
        let ready = expectation(description: "origin listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(try XCTUnwrap(listener.port).rawValue)/a.ts"))
        for hides in [false, true] {
            let started = await HLSTrustRelay.start(for: url, hidesDolbyVision: hides)
            let relay = try XCTUnwrap(started)
            var request = URLRequest(url: try XCTUnwrap(relay.localURL(for: url)))
            request.timeoutInterval = 5
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            XCTAssertEqual(response.expectedContentLength, Int64(half * 2))
            var count = 0
            for try await byte in bytes {
                if count == 0 { XCTAssertEqual(byte, 1); release.continuation.yield() }
                count += 1
            }
            XCTAssertEqual(count, half * 2)
        }
    }
}
