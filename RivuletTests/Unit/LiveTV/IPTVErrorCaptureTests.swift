import XCTest
@testable import Rivulet

final class IPTVErrorCaptureTests: XCTestCase {
    func test_dispatcharrServerRefusals_areNotCaptured() {
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(DispatcharrError.unauthorized))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(DispatcharrError.notFound))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(DispatcharrError.serverError(502)))
    }

    func test_emptyOrNonXMLGuide_isNotCaptured() async {
        for body in ["", "Service unavailable"] {
            do {
                _ = try await XMLTVParser().parse(data: Data(body.utf8))
                XCTFail("Expected a parse error for \"\(body)\"")
            } catch {
                XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(error), "\(error)")
            }
        }
    }

    // A guide host the URL loader refuses (RIVULET-64/65: an HTTP/3 alt-svc port).
    func test_badURL_isNotCaptured() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(error))
    }

    // A body that doesn't match its Content-Encoding (RIVULET-GV).
    func test_undecodableBody_isNotCaptured() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotDecodeRawData)
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(error))
    }

    func test_unexpectedError_isStillCaptured() {
        struct Boom: Error {}
        XCTAssertTrue(IPTVProvider.shouldCaptureEPGError(Boom()))
    }

    func test_userSourceFailures_areNotCaptured() {
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(XMLTVParseError.tooLarge))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(BoundedDownload.TooLarge()))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(M3UParseError.invalidFormat("Missing #EXTM3U header")))
        XCTAssertFalse(IPTVProvider.shouldCaptureEPGError(M3UParseError.httpError(404)))
        XCTAssertTrue(IPTVProvider.shouldCaptureEPGError(XMLTVParseError.parseFailed))
    }
}
