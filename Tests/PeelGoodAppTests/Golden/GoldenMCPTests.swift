import Foundation
import XCTest
@testable import PeelGoodApp

final class GoldenMCPSessionTests: GoldenTestCase {
    override var grantsLocalFiles: Bool { true }
    override var grantsSettings: Bool { true }

    func testSessionLifecycle() async throws {
        var mcp = GoldenMCP(h)
        let initialize = await mcp.initialize(golden: "mcp-initialize")
        XCTAssertEqual(initialize?.status, 200)
        XCTAssertEqual(initialize?.header("Content-Type"), "text/event-stream")
        XCTAssertNotNil(mcp.sessionID)
        XCTAssertNotNil(UUID(uuidString: mcp.sessionID ?? ""))
        let result = (initialize?.json as? [String: Any])?["result"] as? [String: Any]
        XCTAssertEqual(result?["protocolVersion"] as? String, GoldenMCP.protocolVersion)
        XCTAssertEqual((result?["serverInfo"] as? [String: Any])?["name"] as? String, "peel-good")
        XCTAssertEqual(result?["instructions"] as? String, MCPTools.instructions)

        let initialized = await mcp.notify("notifications/initialized", golden: "mcp-notifications-initialized")
        XCTAssertEqual(initialized?.status, 202)

        let ping = await mcp.rpc("ping", golden: "mcp-ping")
        XCTAssertEqual(ping?.status, 200)

        let list = await mcp.rpc("tools/list", golden: "mcp-tools-list")
        let tools = ((list?.json as? [String: Any])?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        XCTAssertEqual(tools?.compactMap { $0["name"] as? String }, MCPTools.tools.map(\.name))

        let unknownMethod = await mcp.rpc("nothing/here", golden: "mcp-unknown-method")
        XCTAssertNotNil(((unknownMethod?.json as? [String: Any])?["error"]))

        let stream = await h.golden("mcp-get-stream-open", mcp.request("GET", nil), mode: .headersOnly)
        XCTAssertEqual(stream.status, 200)
        XCTAssertEqual(stream.header("Content-Type"), "text/event-stream")

        let second = await h.golden("mcp-get-stream-second-refused", mcp.request("GET", nil), mode: .headersOnly)
        XCTAssertGreaterThanOrEqual(second.status, 400)

        let session = mcp.sessionID
        let deleted = await h.golden("mcp-delete-session", mcp.request("DELETE", nil))
        XCTAssertEqual(deleted.status, 200)

        let after = await h.golden("mcp-request-after-delete", mcp.request("POST", GoldenMCP.json(["jsonrpc": "2.0", "id": 9, "method": "ping"]), session: session), mode: .firstEvent)
        XCTAssertEqual(after.status, 404)
    }

    func testSessionErrors() async throws {
        let ping = GoldenMCP.json(["jsonrpc": "2.0", "id": 1, "method": "ping"])
        let mcp = GoldenMCP(h)
        var r = await h.golden("mcp-unknown-session-id", mcp.request("POST", ping, session: "00000000-0000-0000-0000-000000000000"), mode: .firstEvent)
        XCTAssertEqual(r.status, 404)
        r = await h.golden("mcp-missing-session-id", mcp.request("POST", ping), mode: .firstEvent)
        XCTAssertEqual(r.status, 400)
        r = await h.golden("mcp-delete-unknown-session", mcp.request("DELETE", nil, session: "00000000-0000-0000-0000-000000000000"))
        XCTAssertEqual(r.status, 404)
        r = await h.golden("mcp-get-without-session", mcp.request("GET", nil), mode: .headersOnly)
        XCTAssertEqual(r.status, 400)
        let init1 = GoldenMCP.json(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                    "params": ["protocolVersion": GoldenMCP.protocolVersion, "capabilities": [String: Any](), "clientInfo": ["name": "golden", "version": "1"]] as [String: Any]])
        r = await h.golden("mcp-initialize-missing-accept", RawRequest(method: "POST", path: "/mcp", headers: h.auth([("Content-Type", "application/json")]), body: Data(init1.utf8)), mode: .firstEvent)
        XCTAssertGreaterThanOrEqual(r.status, 400)
        r = await h.golden("mcp-initialize-wrong-content-type", RawRequest(method: "POST", path: "/mcp", headers: h.auth([("Content-Type", "text/plain"), ("Accept", "application/json, text/event-stream")]), body: Data(init1.utf8)), mode: .firstEvent)
        XCTAssertGreaterThanOrEqual(r.status, 400)
        r = await h.golden("mcp-initialize-bad-json", RawRequest(method: "POST", path: "/mcp", headers: h.auth([("Content-Type", "application/json"), ("Accept", "application/json, text/event-stream")]), body: Data("{not json".utf8)), mode: .firstEvent)
        XCTAssertGreaterThanOrEqual(r.status, 400)
        r = await h.golden("mcp-initialize-bad-protocol-version", RawRequest(method: "POST", path: "/mcp", headers: h.auth([("Content-Type", "application/json"), ("Accept", "application/json, text/event-stream"), ("MCP-Protocol-Version", "1999-01-01")]), body: Data(init1.utf8)), mode: .firstEvent)
        XCTAssertGreaterThanOrEqual(r.status, 200)
    }

    func testEveryToolIsCalled() async throws {
        var mcp = GoldenMCP(h)
        _ = await mcp.initialize()
        _ = await mcp.notify("notifications/initialized")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("golden-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = GoldenHarness.pdf.base64EncodedString()
        var called: [String] = []

        func call(_ tool: String, _ args: [String: Any] = [:], as name: String? = nil) async -> ToolReply {
            called.append(tool)
            return await mcp.call(tool, args, golden: "mcp-call-" + (name ?? tool))
        }

        var r = await call("list_printers")
        XCTAssertFalse(r.isError)
        r = await call("list_sizes", ["printer": "Mock_Label_Printer"])
        XCTAssertFalse(r.isError)
        r = await call("list_sizes", ["printer": "Nope"], as: "list_sizes-error")
        XCTAssertTrue(r.isError)
        r = await call("preview_label", ["content_base64": pdf, "filename": "label.pdf"])
        XCTAssertFalse(r.isError)
        XCTAssertEqual(r.content.last?["type"] as? String, "image")
        r = await call("print_label", ["content_base64": pdf, "filename": "label.pdf", "copies": 2])
        XCTAssertFalse(r.isError)
        let pair = try ["note", "label"].map { part -> String in
            let url = dir.appendingPathComponent("batch-1-\(part).pdf")
            try GoldenHarness.pdf.write(to: url)
            return url.path
        }
        let several = await mcp.call("preview_label", ["paths": pair])
        XCTAssertFalse(several.isError, several.text)
        XCTAssertEqual(several.content.filter { $0["type"] as? String == "image" }.count, 2, "one job for both files")
        r = await call("print_label", [:], as: "print_label-error")
        XCTAssertTrue(r.isError)
        r = await call("print_clipboard")
        XCTAssertFalse(r.isError)
        r = await call("reprint_last", ["copies": 1])
        XCTAssertFalse(r.isError)
        r = await call("list_jobs")
        XCTAssertFalse(r.isError)
        XCTAssertEqual((r.object as? [Any])?.count, 3)
        r = await mcp.call("get_settings")
        called.append("get_settings")
        XCTAssertFalse(r.isError)
        h.checkMaskedSettings("mcp-call-get_settings", r)
        r = await call("update_settings", ["playSounds": false])
        XCTAssertFalse(r.isError)
        r = await call("update_settings", ["mcpEnabled": true], as: "update_settings-protected")
        XCTAssertTrue(r.isError)
        r = await call("set_printer_settings", ["printer": "Mock_Label_Printer", "size": "4x4"])
        r = await call("set_watched_folders", ["folders": [dir.path]])
        XCTAssertFalse(r.isError)
        r = await call("list_rules")
        XCTAssertFalse(r.isError)
        r = await call("add_rule", ["rule": ["name": "Golden", "conditions": [["field": "source", "op": "is", "values": ["golden.example"]]], "outcome": ["size": "4x6"]]])
        XCTAssertFalse(r.isError)
        let id = (r.object as? [String: Any])?["id"] as? String ?? ""
        XCTAssertNotNil(UUID(uuidString: id))
        r = await call("update_rule", ["id": id, "rule": ["isEnabled": false]])
        XCTAssertFalse(r.isError)
        r = await call("reorder_rules", ["ids": [id]])
        XCTAssertFalse(r.isError)
        r = await call("delete_rule", ["id": id])
        XCTAssertFalse(r.isError)
        r = await call("delete_rule", ["id": id], as: "delete_rule-error")
        XCTAssertTrue(r.isError)
        r = await call("add_brother_printer", ["target": " "], as: "add_brother_printer-error")
        XCTAssertTrue(r.isError)
        r = await call("remove_brother_printer", ["printer": "Brother_nobody"], as: "remove_brother_printer-error")
        XCTAssertTrue(r.isError)
        let fileSet: [String: Any] = ["name": "Orders", "files": "^(batch-[0-9]+)-(note|label)\\.pdf$", "order": ["note", "label"], "keys": ["Order ([0-9]+)"]]
        r = await call("save_file_set", ["fileSet": fileSet])
        XCTAssertFalse(r.isError, r.text)
        r = await call("save_file_set", ["fileSet": ["name": "orders", "keys": ["Order"]]], as: "save_file_set-error")
        XCTAssertTrue(r.isError)
        r = await mcp.call("save_file_set", ["fileSet": ["name": "Orders", "isEnabled": false]])
        XCTAssertFalse(r.isError)
        XCTAssertEqual(h.configurator.rules.fileSets.map(\.isEnabled), [false], "changed, not added")
        XCTAssertEqual(h.configurator.rules.fileSets[0].order, ["note", "label"], "the rest stays")
        r = await call("list_file_sets")
        XCTAssertFalse(r.isError)
        r = await call("delete_file_set", ["name": "Orders"])
        XCTAssertFalse(r.isError)
        r = await call("delete_file_set", ["name": "Orders"], as: "delete_file_set-error")
        XCTAssertTrue(r.isError)
        r = await call("nothing_here", [:], as: "unknown-tool")
        XCTAssertTrue(r.isError)
        XCTAssertEqual(Set(called), Set(MCPTools.tools.map(\.name)).union(["nothing_here"]))
    }
}

final class GoldenMCPPermissionTests: GoldenTestCase {
    func testRefusalsWithPermissionsOff() async throws {
        var mcp = GoldenMCP(h)
        _ = await mcp.initialize()
        _ = await mcp.notify("notifications/initialized")
        var r = await mcp.call("print_clipboard", golden: "mcp-refused-local-files")
        XCTAssertTrue(r.isError)
        XCTAssertTrue(r.text.contains("permission_required"))
        r = await mcp.call("print_label", ["path": "/tmp/a.pdf"], golden: "mcp-refused-path")
        XCTAssertTrue(r.isError)
        r = await mcp.call("preview_label", ["paths": ["/tmp/a.pdf"]], golden: "mcp-refused-paths")
        XCTAssertTrue(r.isError)
        r = await mcp.call("update_settings", ["playSounds": false], golden: "mcp-refused-settings")
        XCTAssertTrue(r.isError)
        r = await mcp.call("add_rule", ["rule": ["name": "x"]], golden: "mcp-refused-add-rule")
        XCTAssertTrue(r.isError)
        r = await mcp.call("list_jobs", golden: "mcp-list-jobs-without-local-files")
        XCTAssertFalse(r.isError)
        XCTAssertEqual(h.mock.printed.count, 0)
    }
}
