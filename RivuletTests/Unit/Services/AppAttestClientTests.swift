// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import DeviceCheck
import Synchronization
import XCTest
@testable import Rivulet

/// A key the system can no longer sign with is replaced, and the requests that hit it still go out signed.
final class AppAttestClientTests: XCTestCase {
    private static let keychainAccount = "app-attest-key-id"
    private static let keychainService = "com.gstudios.rivulet.attest"

    override func setUp() {
        super.setUp()
        KeychainHelper.set("dead", forKey: Self.keychainAccount, service: Self.keychainService)
    }

    override func tearDown() {
        KeychainHelper.delete(Self.keychainAccount, service: Self.keychainService)
        super.tearDown()
    }

    /// Macs on 27.2.1: error 0 from every assertion, for days, on a key that used to work.
    @MainActor
    func test_unknownSystemFailure_replacesKeyAndSignsTheSameRequests() async {
        let service = FakeAttestService(dead: ["dead"], code: .unknownSystemFailure)
        let client = makeClient(service)

        // A page asks for everything at once, so every request holds the dead key.
        let keys = await withTaskGroup(of: String?.self) { group in
            for path in 0..<8 {
                group.addTask { await client.attest(Self.request(path)).value(forHTTPHeaderField: "X-Rivulet-Key-Id") }
            }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }

        XCTAssertEqual(keys, Array(repeating: "new-1", count: 8))
        XCTAssertEqual(service.generated, 1)
        XCTAssertEqual(KeychainHelper.get(Self.keychainAccount, service: Self.keychainService), "new-1")
    }

    /// When new keys fail the same way, the client stops enrolling: each one costs a trip to Apple.
    func test_unknownSystemFailure_replacesKeyOncePerLaunch() async {
        let service = FakeAttestService(dead: ["dead", "new-1"], code: .unknownSystemFailure)
        let client = makeClient(service)

        for path in 0..<3 {
            let signed = await client.attest(Self.request(path))
            XCTAssertFalse(AppAttestClient.isSigned(signed))
        }
        XCTAssertEqual(service.generated, 1)
    }

    @MainActor
    func test_serverUnavailable_keepsKey() async {
        let service = FakeAttestService(dead: ["dead"], code: .serverUnavailable)
        let signed = await makeClient(service).attest(Self.request(0))

        XCTAssertFalse(AppAttestClient.isSigned(signed))
        XCTAssertEqual(service.generated, 0)
        XCTAssertEqual(KeychainHelper.get(Self.keychainAccount, service: Self.keychainService), "dead")
    }

    private static func request(_ path: Int) -> URLRequest {
        URLRequest(url: URL(string: "https://worker.test/tmdb/list/\(path)")!)
    }

    private func makeClient(_ service: FakeAttestService) -> AppAttestClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EnrollmentProtocol.self]
        return AppAttestClient(baseURL: URL(string: "https://worker.test")!, session: URLSession(configuration: config),
                               service: service)
    }
}

/// Signs with any key but the `dead` ones, which fail with `code`.
private final class FakeAttestService: DCAppAttestService, @unchecked Sendable {
    private let dead: Set<String>
    private let code: DCError.Code
    private let count = Mutex(0)
    var generated: Int { count.withLock { $0 } }

    init(dead: Set<String>, code: DCError.Code) {
        self.dead = dead
        self.code = code
        super.init()
    }

    override var isSupported: Bool { true }

    override func generateKey(completionHandler: @escaping (String?, (any Error)?) -> Void) {
        completionHandler("new-\(count.withLock { $0 += 1; return $0 })", nil)
    }

    override func attestKey(_ keyId: String, clientDataHash: Data, completionHandler: @escaping (Data?, (any Error)?) -> Void) {
        completionHandler(Data("attestation".utf8), nil)
    }

    override func generateAssertion(_ keyId: String, clientDataHash: Data, completionHandler: @escaping (Data?, (any Error)?) -> Void) {
        if dead.contains(keyId) { completionHandler(nil, DCError(code)) } else { completionHandler(Data("assertion".utf8), nil) }
    }
}

/// The Worker's enrollment routes: a challenge, and a yes.
private final class EnrollmentProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"challenge":"c"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
