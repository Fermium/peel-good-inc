import Foundation
import XCTest
@testable import PeelGoodApp

final class GoldenRateLimitTests: GoldenTestCase {
    func testRequestBucket() async throws {
        for i in 0..<UploadLimits.requestsPerMinute {
            let r = await h.send(h.get("/v1/health"))
            XCTAssertEqual(r?.status, 200, "request \(i + 1)")
        }
        let r = await h.golden("ratelimit-requests-429", h.get("/v1/health"))
        XCTAssertEqual(r.status, 429)
        XCTAssertTrue((50...60).contains(Int(r.header("Retry-After") ?? "") ?? 0), r.header("Retry-After") ?? "none")
        let other = await h.golden("ratelimit-requests-429-other-route", h.get("/v1/printers"))
        XCTAssertEqual(other.status, 429)
        let docs = await h.golden("ratelimit-docs-not-counted", h.get("/openapi.json", authorised: false))
        XCTAssertEqual(docs.status, 200)
        let unauthorised = await h.golden("ratelimit-unauthorised-not-counted", h.get("/v1/health", authorised: false))
        XCTAssertEqual(unauthorised.status, 401)
    }

    func testPrintBucket() async throws {
        for i in 0..<UploadLimits.printsPerMinute {
            let r = await h.send(h.post("/v1/preview", body: GoldenHarness.pdf, type: "application/pdf"))
            XCTAssertEqual(r?.status, 200, "preview \(i + 1)")
        }
        let r = await h.golden("ratelimit-prints-429", h.post("/v1/print", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 429)
        XCTAssertTrue((50...60).contains(Int(r.header("Retry-After") ?? "") ?? 0), r.header("Retry-After") ?? "none")
        let read = await h.golden("ratelimit-prints-bucket-leaves-reads", h.get("/v1/printers"))
        XCTAssertEqual(read.status, 200)
        XCTAssertEqual(h.mock.printed.count, 0)
    }
}
