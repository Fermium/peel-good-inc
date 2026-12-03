import CCups
import Foundation
import LabelKit
import PeelGoodCore
import XCTest
@testable import PeelGoodApp

/// Issue #31, with the real libcups: a saved queue with an ipp:// address, and the same printer on Bonjour under
/// the same name. `peelgood` runs against a scheduler of our own. Nothing prints, and nothing goes out on the network.
final class SavedQueueTests: XCTestCase {
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent("peelgood-saved-\(UUID().uuidString)")

    override func tearDown() { try? FileManager.default.removeItem(at: support) }

    private func peelgood(_ arguments: [String], port: UInt16, settings: String = "none") throws -> (code: Int32, out: String, err: String) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("peelgood")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw XCTSkip("peelgood isn't built at \(binary.path)") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = binary
        p.arguments = arguments
        p.environment = ProcessInfo.processInfo.environment.merging([
            "CUPS_SERVER": "127.0.0.1:\(port)", "PEELGOOD_DEFAULTS_DOMAIN": settings, "NO_COLOR": "1", "PEELGOOD_PRINTER": "",
            "PEELGOOD_SUPPORT_DIR": support.path,
        ]) { $1 }
        (p.standardOutput, p.standardError) = (out, err)
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }

    private func list(port: UInt16) throws -> [[String: Any]] {
        let r = try peelgood(["printers", "--json"], port: port)
        XCTAssertEqual(r.code, 0, r.err)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [[String: Any]])
    }

    func testASavedQueueStaysSavedNextToItsBonjourTwin() throws {
        let id = String(UUID().uuidString.prefix(8)), name = "Acme_\(id)"
        for address in ["ipp://192.0.2.10/ipp/print", "dnssd://Acme%20\(id)._ipp._tcp.local./"] {
            let scheduler = try FakeScheduler(queue: name, address: address)
            defer { scheduler.stop() }
            func check(_ when: String) throws {
                let rows = try list(port: scheduler.port).filter { $0["name"] as? String == name }
                XCTAssertEqual(rows.count, 1, "\(address) \(when)")
                XCTAssertEqual(rows.first?["state"] as? String, "idle", "\(address) \(when)")
                XCTAssertEqual(rows.first?["isLabelPrinter"] as? Bool, true, "\(address) \(when)")
                XCTAssertEqual((rows.first?["presets"] as? [String])?.sorted(), ["4x4", "4x6"], "\(address) \(when)")
            }
            try check("alone")
            try withExtendedLifetime(XCTUnwrap(BonjourPrinter(name: "Acme \(id)"))) { try check("with its twin") }
            XCTAssertTrue(Set(scheduler.operations).isSubset(of: FakeScheduler.allowed), "only reads, no temporary queue: \(scheduler.operations)")
        }
    }

    /// The app reads its printers again after each print, and when its menu or Settings opens. The twin can be there
    /// by then, though it wasn't at launch.
    @MainActor func testTheRunningAppKeepsItsPrinterWhenTheTwinAppears() async throws {
        let id = String(UUID().uuidString.prefix(8)), name = "Acme_\(id)"
        let scheduler = try FakeScheduler(queue: name, address: "ipp://192.0.2.10/ipp/print")
        defer { scheduler.stop() }
        let server = "127.0.0.1:\(scheduler.port)"
        let settings = AppSettings.memory()
        settings.printerName = name
        // libcups keeps its server per thread, so this is set and put back around each read.
        let store = Store(settings: settings, list: { _, _ in
            cupsSetServer(server)
            defer { cupsSetServer(nil) }
            return Printers.all().filter { $0.name == name }
        })
        let file = try JobFlowTests.twoPagePDF()
        func check(_ when: String) async throws {
            let plan = try await JobFlow.plan([file], trigger: .watchedFolder, store: store, engine: RuleEngine(fileURL: nil))
            XCTAssertEqual(plan?.printer.name, name, when)
            XCTAssertEqual(plan?.printer.isLabelPrinter, true, "\(when): anything else prints without Peel Good's dots")
            XCTAssertEqual(plan?.options.size.cupsMedia, "na_index-4x6_4x6in", when)
        }
        try await check("at launch")
        try await withTwin("Acme \(id)") {
            for _ in 0..<3 {
                await store.reload()
                try await check("after reading the printers again")
            }
        }
        await store.reload()
        try await check("after the twin left")
    }

    @MainActor private func withTwin(_ name: String, _ body: () async throws -> Void) async throws {
        let twin = try XCTUnwrap(BonjourPrinter(name: name))
        try await body()
        withExtendedLifetime(twin) {}
    }

    /// #29: a printer that was never added is listed without sizes, and nobody asks CUPS to add it.
    func testAPrinterOnlySeenOnTheNetworkIsListedWithoutSizes() throws {
        let id = String(UUID().uuidString.prefix(8))
        let scheduler = try FakeScheduler(queue: "Saved_\(id)", address: "ipp://192.0.2.10/ipp/print")
        defer { scheduler.stop() }
        try withExtendedLifetime(XCTUnwrap(BonjourPrinter(name: "Seen \(id)"))) {
            guard let row = try list(port: scheduler.port).first(where: { $0["name"] as? String == "Seen_\(id)" }) else {
                throw XCTSkip("Bonjour doesn't work here")
            }
            XCTAssertEqual(row["presets"] as? [String], [])
            XCTAssertEqual(row["isLabelPrinter"] as? Bool, false)
        }
        XCTAssertTrue(Set(scheduler.operations).isSubset(of: FakeScheduler.allowed), "\(scheduler.operations)")
    }

    /// The command never prints on another printer than the one a rule or the app chose.
    func testTheCommandFailsWhenItsPrinterIsMissing() throws {
        let scheduler = try FakeScheduler(queue: "Here", address: "ipp://192.0.2.10/ipp/print")
        defer { scheduler.stop() }
        let domain = "test.peelgood.saved.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        AppSettings.userDefaults(defaults, source: domain).printerName = "Gone_Printer"

        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let file = support.appendingPathComponent("label.svg")
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="288" height="432"><rect x="20" y="20" width="200" height="300"/></svg>"#
            .write(to: file, atomically: true, encoding: .utf8)
        func run(_ arguments: String...) throws -> (code: Int32, out: String, err: String) {
            try peelgood(arguments, port: scheduler.port, settings: domain)
        }
        func useRule(printer: String?, size: String? = nil) throws {
            var rule = Rule(name: "Labels", conditions: [RuleCondition(field: .name, op: .contains, values: ["label"])])
            rule.outcome.printer = printer
            rule.outcome.size = size
            try RuleBook(rules: [rule]).save(to: support.appendingPathComponent("rules.json"))
        }
        let out = support.appendingPathComponent("out").path

        for command in [["print", file.path, "--dry-run"], ["preview", file.path], ["test-label", "--dry-run"]] {
            let r = try peelgood(command + ["-o", out], port: scheduler.port, settings: domain)
            XCTAssertEqual(r.code, 3, "\(command): \(r.out)")
            XCTAssertTrue(r.err.contains("Peel Good can't print to Gone Printer"), r.err)
        }
        let printers = try run("printers")
        XCTAssertTrue(printers.out.contains("Peel Good can't print to Gone Printer"), printers.out)
        XCTAssertFalse(printers.out.contains("●"), "no printer stands in for it")

        XCTAssertEqual(try run("print", file.path, "--dry-run", "-o", out, "-p", "Here").code, 0, "naming a printer works")
        try useRule(printer: "Here")
        XCTAssertEqual(try run("print", file.path, "--dry-run", "-o", out).code, 0, "a rule's printer doesn't need the default one")
        try useRule(printer: "Gone_Too")
        var r = try run("print", file.path, "--dry-run", "-o", out)
        XCTAssertEqual(r.code, 3, r.out)
        XCTAssertTrue(r.err.contains("Peel Good can't print to Gone Too, the printer for “Labels”"), r.err)
        try useRule(printer: "Here", size: "8x10")
        r = try run("print", file.path, "--dry-run", "-o", out)
        XCTAssertEqual(r.code, 3, r.out)
        XCTAssertTrue(r.err.contains("can't take 8 × 10 in labels, the size for “Labels”"), r.err)
        XCTAssertEqual(try run("print", file.path, "--dry-run", "-o", out, "--size", "4x6").code, 0, "--size wins over the rule's")
        XCTAssertTrue(Set(scheduler.operations).isSubset(of: FakeScheduler.allowed), "\(scheduler.operations)")
    }
}
