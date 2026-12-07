import XCTest
@testable import Rivulet

final class IPTVErrorCaptureTests: XCTestCase {
    func test_dispatcharrServerRefusals_areNotCaptured() {
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(DispatcharrError.unauthorized))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(DispatcharrError.notFound))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(DispatcharrError.serverError(502)))
    }

    // A guide host the URL loader refuses (RIVULET-64/65: an HTTP/3 alt-svc port).
    func test_badURL_isNotCaptured() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(error))
    }

    func test_unexpectedError_isStillCaptured() {
        struct Boom: Error {}
        XCTAssertTrue(IPTVProvider.shouldCaptureEPGError(Boom()))
    }
}
