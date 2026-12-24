import XCTest
@testable import NevraCore

final class ScreenMirrorTests: XCTestCase {
    func testPinGenerationAndConstantTimeComparison() {
        for _ in 0..<25 {
            let pin = ScreenMirrorUtilities.generatePin()
            XCTAssertEqual(pin.count, 4)
            XCTAssertNotNil(Int(pin))
            XCTAssertTrue(ScreenMirrorUtilities.constantTimeEqual(pin, pin))
            XCTAssertFalse(ScreenMirrorUtilities.constantTimeEqual(pin, "0000"))
        }
        XCTAssertFalse(ScreenMirrorUtilities.constantTimeEqual("1234", "12345"))
    }

    func testRequestLineParsingExtractsPathAndPin() {
        let req = "GET /stream?pin=4829&t=12345 HTTP/1.1\r\nHost: 192.168.1.5:47820\r\n\r\n"
        let parsed = ScreenMirrorUtilities.parseRequestLine(req)
        XCTAssertEqual(parsed?.path, "/stream")
        XCTAssertEqual(parsed?.query["pin"], "4829")
        XCTAssertEqual(parsed?.query["t"], "12345")

        let rootReq = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
        let rootParsed = ScreenMirrorUtilities.parseRequestLine(rootReq)
        XCTAssertEqual(rootParsed?.path, "/")
        XCTAssertTrue(rootParsed?.query.isEmpty ?? false)

        XCTAssertNil(ScreenMirrorUtilities.parseRequestLine("POST /stream HTTP/1.1"))
    }

    func testQRCodeGeneratorProducesCrispImage() {
        let img = ScreenMirrorUtilities.makeQRCodeImage(for: "http://192.168.1.25:47820/?pin=4829", size: 220)
        XCTAssertNotNil(img)
        XCTAssertGreaterThan(img?.size.width ?? 0, 100)
        XCTAssertGreaterThan(img?.size.height ?? 0, 100)
    }

    func testViewerHTMLRespectsPinFlag() {
        let locked = ScreenMirrorUtilities.viewerHTML(pinRequired: true, initialPin: nil)
        XCTAssertTrue(locked.contains("const pinRequired = true"))
        XCTAssertTrue(locked.contains("/stream?pin="))

        let open = ScreenMirrorUtilities.viewerHTML(pinRequired: false, initialPin: "1234")
        XCTAssertTrue(open.contains("const pinRequired = false"))
    }
}
