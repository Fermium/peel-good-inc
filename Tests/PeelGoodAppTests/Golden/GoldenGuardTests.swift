import Foundation
import XCTest
@testable import PeelGoodApp

final class GoldenGuardTests: GoldenTestCase {
    func testTokenRefusals() async throws {
        var r = await h.golden("guard-v1-missing-token", h.get("/v1/health", authorised: false))
        XCTAssertEqual(r.status, 401)
        XCTAssertEqual(r.header("WWW-Authenticate"), "Bearer realm=\"Peel Good Inc.\"")
        r = await h.golden("guard-v1-wrong-token", RawRequest(method: "GET", path: "/v1/health", headers: [("Authorization", "Bearer not-the-token")]))
        XCTAssertEqual(r.status, 401)
        r = await h.golden("guard-v1-wrong-scheme", RawRequest(method: "GET", path: "/v1/health", headers: [("Authorization", "Basic \(h.token)")]))
        XCTAssertEqual(r.status, 401)
        r = await h.golden("guard-v1-lowercase-bearer", RawRequest(method: "GET", path: "/v1/health", headers: [("Authorization", "bearer \(h.token)")]))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("guard-mcp-missing-token", RawRequest(method: "POST", path: "/mcp", headers: [("Content-Type", "application/json"), ("Accept", "application/json, text/event-stream")],
                                                                    body: Data(GoldenMCP.json(["jsonrpc": "2.0", "id": 1, "method": "ping"]).utf8)))
        XCTAssertEqual(r.status, 401)
        r = await h.golden("guard-mcp-wrong-token", RawRequest(method: "POST", path: "/mcp", headers: [("Authorization", "Bearer nope"), ("Content-Type", "application/json")],
                                                                  body: Data("{}".utf8)))
        XCTAssertEqual(r.status, 401)
    }

    func testHostRefusals() async throws {
        var request = h.get("/v1/health")
        request.host = "evil.example:\(h.port)"
        var r = await h.golden("guard-bad-host-name", request)
        XCTAssertEqual(r.status, 403)
        request.host = "127.0.0.1:1"
        r = await h.golden("guard-bad-host-port", request)
        XCTAssertEqual(r.status, 403)
        request.host = "127.0.0.1"
        r = await h.golden("guard-bad-host-no-port", request)
        XCTAssertEqual(r.status, 403)
        request.host = "localhost:\(h.port)"
        r = await h.golden("guard-host-localhost-allowed", request)
        XCTAssertEqual(r.status, 200)
        request = h.get("/", authorised: false)
        request.host = "evil.example"
        r = await h.golden("guard-bad-host-docs", request)
        XCTAssertEqual(r.status, 403)
        var mcp = RawRequest(method: "POST", path: "/mcp", headers: h.auth([("Content-Type", "application/json")]), body: Data("{}".utf8))
        mcp.host = "evil.example:\(h.port)"
        r = await h.golden("guard-bad-host-mcp", mcp)
        XCTAssertEqual(r.status, 403)
    }

    func testOriginRefusals() async throws {
        var r = await h.golden("guard-v1-bad-origin", h.get("/v1/health", headers: [("Origin", "http://evil.example")]))
        XCTAssertEqual(r.status, 403)
        r = await h.golden("guard-v1-bad-origin-localhost", h.get("/v1/printers", headers: [("Origin", "http://localhost:\(h.port)")]))
        XCTAssertEqual(r.status, 403)
        r = await h.golden("guard-v1-bad-origin-before-token", h.get("/v1/health", authorised: false, headers: [("Origin", "http://evil.example")]))
        XCTAssertEqual(r.status, 403)
        var mcp = GoldenMCP(h)
        let body = GoldenMCP.json(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                   "params": ["protocolVersion": GoldenMCP.protocolVersion, "capabilities": [String: Any](), "clientInfo": ["name": "golden", "version": "1"]] as [String: Any]])
        r = await h.golden("guard-mcp-bad-origin", mcp.request("POST", body, headers: [("Origin", "http://evil.example")]), mode: .firstEvent)
        XCTAssertGreaterThanOrEqual(r.status, 400)
        r = await h.golden("guard-mcp-localhost-origin", mcp.request("POST", body, headers: [("Origin", "http://127.0.0.1:\(h.port)")]), mode: .firstEvent)
        XCTAssertEqual(r.status, 200)
        mcp.sessionID = r.header("Mcp-Session-Id")
        _ = await h.send(mcp.request("DELETE", nil))
    }

    func testBodyLimits() async throws {
        let huge = Data(repeating: 0x78, count: UploadLimits.maxBodyBytes + 1)
        var r = await h.golden("guard-v1-body-too-large", h.post("/v1/print", body: huge, type: "application/pdf"))
        XCTAssertEqual(r.status, 413)
        r = await h.golden("guard-mcp-body-too-large", h.post("/mcp", body: huge, type: "application/json", headers: [("Accept", "application/json, text/event-stream")]))
        XCTAssertEqual(r.status, 413)
        let big = Data(repeating: 0x78, count: UploadLimits.maxFileBytes + 1)
        r = await h.golden("guard-v1-file-too-large", h.post("/v1/print?filename=big.pdf", body: big, type: "application/pdf"))
        XCTAssertEqual(r.status, 413)
        XCTAssertEqual(h.mock.printed.count, 0)
    }

    func testUnknownRoutesAndMethods() async throws {
        var r = await h.golden("guard-unknown-route", h.get("/nothing-here"))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("guard-unknown-route-no-token", h.get("/nothing-here", authorised: false))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("guard-unknown-v1-route", h.get("/v1/nothing"))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("guard-unknown-v1-route-no-token", h.get("/v1/nothing", authorised: false))
        XCTAssertEqual(r.status, 401)
        r = await h.golden("guard-v1-trailing-slash", h.get("/v1/health/"))
        XCTAssertEqual(r.status, 200)
        r = await h.golden("guard-wrong-method-v1", RawRequest(method: "DELETE", path: "/v1/health", headers: h.auth()))
        XCTAssertEqual(r.status, 405)
        r = await h.golden("guard-wrong-method-docs", RawRequest(method: "POST", path: "/", headers: [], body: Data()))
        XCTAssertEqual(r.status, 405)
        r = await h.golden("guard-wrong-method-openapi", RawRequest(method: "PUT", path: "/openapi.json", headers: [], body: Data()))
        XCTAssertEqual(r.status, 405)
        r = await h.golden("guard-wrong-method-mcp", RawRequest(method: "PUT", path: "/mcp", headers: h.auth([("Accept", "application/json, text/event-stream")]), body: Data()))
        XCTAssertGreaterThanOrEqual(r.status, 400)
    }
}

final class GoldenSwitchTests: GoldenTestCase {
    func testHTTPOff() async throws {
        h.api.httpEnabled = false
        try await h.eventually("http off", h.get("/v1/health")) { $0.status == 404 }
        var r = await h.golden("switch-http-off-v1", h.get("/v1/health"))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("switch-http-off-docs", h.get("/", authorised: false))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("switch-http-off-openapi", h.get("/openapi.json", authorised: false))
        XCTAssertEqual(r.status, 404)
        var mcp = GoldenMCP(h)
        r = await mcp.initialize() ?? r
        XCTAssertEqual(r.status, 200)
    }

    func testMCPOff() async throws {
        h.api.mcpEnabled = false
        let probe = RawRequest(method: "POST", path: "/mcp", headers: h.auth([("Content-Type", "application/json")]), body: Data("{}".utf8))
        try await h.eventually("mcp off", probe) { $0.status == 404 }
        var r = await h.golden("switch-mcp-off", probe)
        XCTAssertEqual(r.status, 404)
        r = await h.golden("switch-mcp-off-v1-still-on", h.get("/v1/health"))
        XCTAssertEqual(r.status, 200)
    }
}
