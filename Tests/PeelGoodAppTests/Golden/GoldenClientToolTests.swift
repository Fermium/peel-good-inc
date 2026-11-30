import Foundation
import XCTest
@testable import PeelGoodApp

final class GoldenClientToolTests: GoldenTestCase {
    override var grantsSettings: Bool { true }

    private func session() async -> GoldenMCP {
        var mcp = GoldenMCP(h)
        _ = await mcp.initialize()
        _ = await mcp.notify("notifications/initialized")
        return mcp
    }

    func testAddRule() async throws {
        var mcp = await session()
        let rule: [String: Any] = ["name": "Amazon", "conditions": [["field": "source", "op": "is", "values": ["amazon.com"]]],
                                   "outcome": ["size": "4x6", "tag": ["name": "Done", "color": "red"]]]
        let r = await mcp.call("add_rule", ["rule": rule], golden: "client-add_rule")
        XCTAssertFalse(r.isError, r.text)
        XCTAssertEqual(r.content.count, 1)
        XCTAssertEqual(r.content.first?["type"] as? String, "text")
        let added = try XCTUnwrap(r.object as? [String: Any])
        XCTAssertEqual(added["name"] as? String, "Amazon")
        XCTAssertNotNil(UUID(uuidString: added["id"] as? String ?? ""))
        XCTAssertEqual(added["isEnabled"] as? Bool, true)
        let conditions = try XCTUnwrap(added["conditions"] as? [[String: Any]])
        XCTAssertEqual(conditions.count, 1)
        XCTAssertEqual(conditions.first?["field"] as? String, "source")
        XCTAssertEqual(conditions.first?["values"] as? [String], ["amazon.com"])
        XCTAssertEqual(h.configurator.rules.rules.count, 1)
        XCTAssertEqual(h.configurator.rules.rules[0].outcome.tag.custom?.color, .red)

        let bad = await mcp.call("add_rule", ["rule": ["name": "Bad", "conditions": [["field": "kind", "op": "contains", "values": ["pdf"]]]]], golden: "client-add_rule-error")
        XCTAssertTrue(bad.isError)
        XCTAssertEqual(h.configurator.rules.rules.count, 1)
    }

    func testListRules() async throws {
        var mcp = await session()
        var r = await mcp.call("list_rules", golden: "client-list_rules-empty")
        XCTAssertFalse(r.isError)
        var listed = try XCTUnwrap(r.object as? [String: Any])
        XCTAssertEqual((listed["rules"] as? [Any])?.count, 0)
        let fallback = try XCTUnwrap(listed["everythingElse"] as? [String: Any])
        XCTAssertEqual(fallback["description"] as? String, "Default printer and its settings.")
        XCTAssertNil(fallback["outcome"])

        _ = await mcp.call("add_rule", ["rule": ["name": "First", "conditions": [["field": "source", "op": "is", "values": ["a.example"]]]]])
        _ = await mcp.call("add_rule", ["rule": ["name": "Second", "conditions": [["field": "source", "op": "is", "values": ["b.example"]]]]])
        r = await mcp.call("list_rules", golden: "client-list_rules-two")
        listed = try XCTUnwrap(r.object as? [String: Any])
        let rules = try XCTUnwrap(listed["rules"] as? [[String: Any]])
        XCTAssertEqual(rules.compactMap { $0["name"] as? String }, ["First", "Second"])
        XCTAssertTrue(rules.allSatisfy { $0["id"] is String && $0["conditions"] is [Any] && $0["outcome"] is [String: Any] })
    }

    func testGetSettings() async throws {
        var mcp = await session()
        let r = await mcp.call("get_settings", golden: nil)
        XCTAssertFalse(r.isError)
        var settings = try XCTUnwrap(r.object as? [String: Any])
        XCTAssertEqual(Set(settings.keys), ["general", "files", "printers", "watchedFolders", "api"])
        XCTAssertEqual(Set((settings["general"] as? [String: Any])?.keys.map { $0 } ?? []),
                       ["defaultPrinter", "countdownSeconds", "alwaysPreview", "newFilesAction", "playSounds", "hiddenPrinters"])
        XCTAssertEqual(Set((settings["files"] as? [String: Any])?.keys.map { $0 } ?? []),
                       ["tagAfterPrint", "tagName", "tagColor", "afterPrint", "renameSuffix", "moveFolder", "keepHistoryDays"])
        XCTAssertTrue(settings["printers"] is [Any])
        XCTAssertEqual(settings["watchedFolders"] as? [String], [])
        let api = try XCTUnwrap(settings["api"] as? [String: Any])
        XCTAssertEqual(api["httpEnabled"] as? Bool, true)
        XCTAssertEqual(api["mcpEnabled"] as? Bool, true)
        XCTAssertEqual(api["port"] as? Int, h.port)
        XCTAssertEqual(api["mcpCanUseLocalFiles"] as? Bool, false)
        XCTAssertEqual(api["mcpCanChangeSettings"] as? Bool, true)
        XCTAssertEqual(api["mcpSettingsGrant"] as? String, "always")
        XCTAssertFalse(r.text.contains(h.token))

        var general = settings["general"] as? [String: Any] ?? [:]
        general["defaultPrinter"] = "<machine printer>"
        settings["general"] = general
        settings["printers"] = "<machine printers>"
        let masked = GoldenMCP.json(settings)
        let object = try JSONSerialization.jsonObject(with: Data(masked.utf8))
        let pretty = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        GoldenFile.check("client-get_settings", GoldenFile.normalise("tool: get_settings (printers and defaultPrinter masked, they come from this Mac)\n" + String(decoding: pretty, as: UTF8.self) + "\n", h.context))
    }

    func testSetWatchedFolders() async throws {
        var mcp = await session()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("golden-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var r = await mcp.call("set_watched_folders", ["folders": [dir.path]], golden: "client-set_watched_folders")
        XCTAssertFalse(r.isError, r.text)
        XCTAssertEqual(r.content.count, 1)
        XCTAssertTrue(r.text.contains(dir.lastPathComponent), r.text)
        XCTAssertEqual(h.configurator.folders.get().count, 1)
        XCTAssertEqual(h.configurator.folders.get().first?.lastPathComponent, dir.lastPathComponent)

        r = await mcp.call("set_watched_folders", ["folders": [String]()], golden: "client-set_watched_folders-empty")
        XCTAssertFalse(r.isError, r.text)
        XCTAssertEqual(h.configurator.folders.get().count, 0)

        r = await mcp.call("set_watched_folders", ["folders": ["/definitely/not/here"]], golden: "client-set_watched_folders-error")
        XCTAssertTrue(r.isError)
        XCTAssertEqual(h.configurator.folders.get().count, 0)
    }

    func testListJobs() async throws {
        var mcp = await session()
        var r = await mcp.call("list_jobs", golden: "client-list_jobs-empty")
        XCTAssertFalse(r.isError)
        XCTAssertEqual((r.object as? [Any])?.count, 0)

        let pdf = GoldenHarness.pdf.base64EncodedString()
        let printed = await mcp.call("print_label", ["content_base64": pdf, "filename": "one.pdf", "copies": 2])
        XCTAssertFalse(printed.isError, printed.text)
        r = await mcp.call("list_jobs", golden: "client-list_jobs-one")
        XCTAssertFalse(r.isError)
        let jobs = try XCTUnwrap(r.object as? [[String: Any]])
        XCTAssertEqual(jobs.count, 1)
        let job = jobs[0]
        XCTAssertEqual(job["status"] as? String, "printed")
        XCTAssertEqual(job["source"] as? String, "upload")
        XCTAssertEqual(job["files"] as? [String], ["one.pdf"])
        XCTAssertEqual(job["copies"] as? Int, 2)
        XCTAssertEqual(job["printer"] as? String, "Mock_Label_Printer")
        XCTAssertNotNil(UUID(uuidString: job["id"] as? String ?? ""))
        XCTAssertNotNil(job["created"] as? String)
        XCTAssertNil(job["savedPDF"])
        XCTAssertTrue(job["codesMissing"] is [Any] && job["warnings"] is [Any])
    }
}
