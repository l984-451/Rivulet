import XCTest
@testable import Rivulet

/// `checkFiles=1` waits on the disk, so a sleeping drive must not fail the whole read (#1008).
@MainActor
final class PlexFileCheckFallbackTests: XCTestCase {
    private final class StubManager: PlexNetworkManager, @unchecked Sendable {
        var failure: Error = URLError(.timedOut)
        var asked: [Bool] = []

        override func request<T: Decodable & Sendable>(
            _ url: URL, method: String, headers: [String: String], body: Data?, timeout: TimeInterval?
        ) async throws -> T {
            let checksFiles = url.query?.contains("checkFiles=1") == true
            asked.append(checksFiles)
            if checksFiles { throw failure }
            return try JSONDecoder().decode(T.self, from: Data(
                #"{"MediaContainer":{"Metadata":[{"ratingKey":"7","type":"episode","title":"Next"}]}}"#.utf8))
        }
    }

    private func read(_ manager: StubManager) async throws -> PlexMetadata {
        try await manager.getFullMetadata(serverURL: "http://127.0.0.1:9", authToken: "t", ratingKey: "7")
    }

    func test_aStalledFileCheckReadsAgainWithoutIt() async throws {
        for failure in [URLError(.timedOut), PlexAPIError.httpError(statusCode: 503, data: nil)] as [Error] {
            let manager = StubManager()
            manager.failure = failure
            let item = try await read(manager)
            XCTAssertEqual(item.ratingKey, "7")
            XCTAssertEqual(manager.asked, [true, false])
        }
    }

    func test_aRefusalIsNotAskedTwice() async {
        for failure in [URLError(.cancelled), PlexAPIError.httpError(statusCode: 404, data: nil)] as [Error] {
            let manager = StubManager()
            manager.failure = failure
            do {
                _ = try await read(manager)
                XCTFail("expected the refusal")
            } catch {}
            XCTAssertEqual(manager.asked, [true])
        }
    }
}
