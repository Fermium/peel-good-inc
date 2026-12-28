import Foundation
import XCTest
@testable import PeelGoodApp

final class GoldenRoutesTests: GoldenTestCase {
    func testHealth() async throws {
        let r = await h.golden("v1-health-ok", h.get("/v1/health"))
        XCTAssertEqual(r.status, 200)
        await h.golden("v1-health-wrong-method", RawRequest(method: "POST", path: "/v1/health", headers: h.auth(), body: Data()))
    }

    func testPrinters() async throws {
        let r = await h.golden("v1-printers-ok", h.get("/v1/printers"))
        XCTAssertEqual(r.status, 200)
        await h.golden("v1-printers-wrong-method", RawRequest(method: "PUT", path: "/v1/printers", headers: h.auth(), body: Data()))
    }

    func testSizes() async throws {
        var r = await h.golden("v1-sizes-ok", h.get("/v1/printers/Mock_Label_Printer/sizes"))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("v1-sizes-by-display-name", h.get("/v1/printers/Mock%20Office%20Printer/sizes"))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("v1-sizes-printer-not-found", h.get("/v1/printers/Nope/sizes"))
        XCTAssertEqual(r.status, 404)
        await h.golden("v1-sizes-wrong-method", RawRequest(method: "DELETE", path: "/v1/printers/Mock_Label_Printer/sizes", headers: h.auth()))
    }

    func testFileSets() async throws {
        let set = #"{"name": "My orders", "files": "^(batch-[0-9]+)-(note|label)\\.pdf$", "order": ["note", "label"], "keys": ["Order ([0-9]+)"]}"#
        var r = await h.golden("v1-file-sets-save", h.post("/v1/file-sets", body: Data(set.utf8), type: "application/json"))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("v1-file-sets-save-invalid", h.post("/v1/file-sets", body: Data(#"{"name": "My orders", "order": ["note"]}"#.utf8), type: "application/json"))
        XCTAssertEqual(r.status, 400)
        r = await h.golden("v1-file-sets-list", h.get("/v1/file-sets"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual((r.json as? [[String: Any]])?.first?["order"] as? [String], ["note", "label"], "a refused change changes nothing")
        r = await h.golden("v1-file-sets-delete", RawRequest(method: "DELETE", path: "/v1/file-sets/My%20orders", headers: h.auth()))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("v1-file-sets-delete-unknown", RawRequest(method: "DELETE", path: "/v1/file-sets/My%20orders", headers: h.auth()))
        XCTAssertEqual(r.status, 404)
    }

    func testJobsAndPrint() async throws {
        var r = await h.golden("v1-jobs-empty", h.get("/v1/jobs"))
        XCTAssertEqual(r.status, 200)

        r = await h.golden("v1-print-raw-body", h.post("/v1/print?copies=2&filename=label.pdf&size=4x6", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("v1-print-multipart", h.multipart(fields: [("printer", "Mock_Office_Printer"), ("copies", "3"), ("snap", "false")],
                                                              files: [("a.pdf", "application/pdf", GoldenHarness.pdf), ("b.pdf", "application/pdf", GoldenHarness.pdf)]))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(h.mock.printed.count, 2)
        XCTAssertEqual(h.mock.printed[1].request.copies, 3)

        r = await h.golden("v1-print-no-file", h.post("/v1/print", body: Data(), type: "application/pdf"))
        XCTAssertEqual(r.status, 400)
        r = await h.golden("v1-print-json-refused", h.post("/v1/print", body: Data("{\"path\":\"/tmp/a.pdf\"}".utf8), type: "application/json"))
        XCTAssertEqual(r.status, 415)
        r = await h.golden("v1-print-path-refused", h.post("/v1/print?path=/tmp/a.pdf", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 400)
        r = await h.golden("v1-print-unknown-printer", h.post("/v1/print?printer=Nope", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("v1-print-bad-copies", h.post("/v1/print?copies=many", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 400)
        r = await h.golden("v1-print-unsupported-type", h.post("/v1/print?filename=notes.txt", body: Data("hello".utf8), type: "text/plain"))
        XCTAssertEqual(r.status, 415)
        r = await h.golden("v1-print-too-many-files", h.multipart(files: (0..<11).map { ("f\($0).pdf", "application/pdf", GoldenHarness.pdf) }))
        XCTAssertEqual(r.status, 413)
        r = await h.golden("v1-print-wrong-method", RawRequest(method: "GET", path: "/v1/print", headers: h.auth()))
        XCTAssertEqual(r.status, 405)

        r = await h.golden("v1-jobs-after-prints", h.get("/v1/jobs"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual((r.json as? [Any])?.count, 2)
        await h.golden("v1-jobs-wrong-method", RawRequest(method: "POST", path: "/v1/jobs", headers: h.auth(), body: Data()))
    }

    func testPreview() async throws {
        var r = await h.golden("v1-preview-json", h.post("/v1/preview?size=4x6", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("v1-preview-png", h.post("/v1/preview?format=png", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.header("Content-Type"), "image/png")
        XCTAssertEqual(r.header("X-Label-Count"), "1")
        r = await h.golden("v1-preview-png-accept-header", h.post("/v1/preview", body: GoldenHarness.pdf, type: "application/pdf", headers: [("Accept", "image/png")]))
        XCTAssertEqual(r.header("Content-Type"), "image/png")
        r = await h.golden("v1-preview-invalid-index", h.post("/v1/preview?format=png&index=5", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 400)
        r = await h.golden("v1-preview-no-file", h.post("/v1/preview", body: Data(), type: "application/pdf"))
        XCTAssertEqual(r.status, 400)
        r = await h.golden("v1-preview-unknown-printer", h.post("/v1/preview?printer=Nope", body: GoldenHarness.pdf, type: "application/pdf"))
        XCTAssertEqual(r.status, 404)
        XCTAssertEqual(h.mock.printed.count, 0)
    }

    func testRoutesThatDoNotExist() async throws {
        for (name, method, path) in [("v1-clipboard", "POST", "/v1/print/clipboard"), ("v1-reprint", "POST", "/v1/reprint"), ("v1-history", "GET", "/v1/history"), ("v1-root", "GET", "/v1")] {
            let r = await h.golden("route-missing-" + name, RawRequest(method: method, path: path, headers: h.auth(), body: method == "POST" ? Data() : nil))
            XCTAssertEqual(r.status, 404, name)
        }
    }
}
