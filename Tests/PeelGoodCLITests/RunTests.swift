import CoreGraphics
import Foundation
import XCTest

/// Runs the built `peelgood` binary. Only `preview` and `--dry-run`: nothing is ever printed.
/// The app's settings are never read (PEELGOOD_DEFAULTS_DOMAIN=none) and output goes to a temp folder.
final class RunTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("peelgood-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private var binary: URL {
        get throws {
            let dir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            let url = dir.appendingPathComponent("peelgood")
            guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("peelgood isn't built at \(url.path)") }
            return url
        }
    }

    private func run(_ args: [String]) throws -> (code: Int32, out: String, err: String) {
        XCTAssertFalse(args.contains("--print"), "tests never print")
        let p = Process()
        p.executableURL = try binary
        p.arguments = args
        p.currentDirectoryURL = tmp
        var env = ProcessInfo.processInfo.environment
        env["PEELGOOD_DEFAULTS_DOMAIN"] = "none"
        env["PEELGOOD_SUPPORT_DIR"] = tmp.appendingPathComponent("support").path
        env["NO_COLOR"] = "1"
        env.removeValue(forKey: "PEELGOOD_PRINTER")
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }

    private func sampleSVG() throws -> URL {
        let url = tmp.appendingPathComponent("sample.svg")
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="288" height="432" viewBox="0 0 288 432">
          <rect width="288" height="432" fill="white"/><rect x="20" y="20" width="248" height="392" fill="none" stroke="black" stroke-width="4"/>
          <text x="40" y="80" font-size="32">SHIP TO</text><rect x="40" y="300" width="200" height="60" fill="black"/>
        </svg>
        """
        try svg.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testPreviewJSON() throws {
        let svg = try sampleSVG()
        let r = try run(["preview", svg.path, "--json", "-o", tmp.appendingPathComponent("out").path, "--size", "4x6"])
        XCTAssertEqual(r.code, 0, r.err)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        XCTAssertEqual(json["command"] as? String, "preview")
        XCTAssertEqual(json["sent"] as? Bool, false)
        let file = try XCTUnwrap((json["files"] as? [[String: Any]])?.first)
        let pdf = try XCTUnwrap(file["pdf"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf))
        let png = try XCTUnwrap((file["pages"] as? [[String: Any]])?.first?["png"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: png))
        XCTAssertNil(file["lp"], "preview never builds a print command")
    }

    func testLegacyFormWritesToOut() throws {
        let svg = try sampleSVG()
        let r = try run([svg.path, "--size", "4x6", "--ink", "crisp"])
        XCTAssertEqual(r.code, 0, r.err)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("out/sample.label.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("out/sample-p1.png").path))
    }

    func testDryRunOnFixtures() throws {
        // Fixtures/ isn't checked in (make-fixtures writes it); use whichever are around.
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { dir.deleteLastPathComponent() }
        let candidates = [dir.appendingPathComponent("Fixtures"), dir.deletingLastPathComponent().appendingPathComponent("peelgood/Fixtures")]
        guard let fixtures = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw XCTSkip("no Fixtures folder") }
        var files = try FileManager.default.contentsOfDirectory(atPath: fixtures.path).sorted().map { fixtures.appendingPathComponent($0).path }
        let order = NSHomeDirectory() + "/Downloads/order-1460-label.pdf"
        if FileManager.default.fileExists(atPath: order) { files.append(order) }

        let r = try run(["print"] + files + ["--dry-run", "--json"])
        if r.code == 3 { throw XCTSkip("no label printer: \(r.err)") }
        XCTAssertEqual(r.code, 0, r.err)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        XCTAssertEqual(json["dryRun"] as? Bool, true)
        XCTAssertEqual(json["sent"] as? Bool, false)
        let reports = try XCTUnwrap(json["files"] as? [[String: Any]])
        XCTAssertEqual(reports.count, files.count)
        for report in reports { XCTAssertFalse((report["pages"] as? [Any] ?? []).isEmpty) }
        let lp = try XCTUnwrap(json["lp"] as? [String], "one print command for every file")
        XCTAssertEqual(lp.first, "lp")
        XCTAssertNil(json["job"], "dry run sent nothing")
    }

    /// Several files print as one job, as a drop does in the app: one PDF with every label, one lp, copies on the set.
    func testSeveralFilesAreOneJob() throws {
        let a = try sampleSVG()
        let b = tmp.appendingPathComponent("second.svg")
        try FileManager.default.copyItem(at: a, to: b)
        let r = try run(["print", a.path, b.path, "--dry-run", "--json", "--no-rules", "--copies", "2", "-o", tmp.appendingPathComponent("out").path])
        if r.code == 3 { throw XCTSkip("no label printer: \(r.err)") }
        XCTAssertEqual(r.code, 0, r.err)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        XCTAssertEqual((json["files"] as? [Any])?.count, 2)
        let pdf = try XCTUnwrap(json["pdf"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf))
        XCTAssertEqual(CGPDFDocument(URL(fileURLWithPath: pdf) as CFURL)?.numberOfPages, 2, "both files' labels in one PDF")
        let lp = try XCTUnwrap(json["lp"] as? [String])
        XCTAssertTrue(lp.contains(pdf))
        XCTAssertTrue(lp.joined(separator: " ").contains("-n 2"), "copies of the whole set")
        XCTAssertNil(json["history"], "dry runs aren't saved")
    }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The files of a file set print in groups, each by its own rule (#47). Two orders, one abroad.
    func testAFileSetPrintsInGroups() throws {
        let files = ["label", "cn", "despatch-note"].map { Self.root.appendingPathComponent("Tests/PeelGoodCoreTests/Fixtures/FileSets/orders-2026-01-01-12-00-00-\($0).pdf").path }
        let example = Self.root.appendingPathComponent("examples/file-sets/channelshipper.json")
        let expected = ["despatch-note.pdf page 1", "label.pdf page 2", "cn.pdf page 1", "despatch-note.pdf page 2", "label.pdf page 1"]
            .map { "orders-2026-01-01-12-00-00-\($0)" }
        let support = tmp.appendingPathComponent("support"), out = tmp.appendingPathComponent("out").path
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        func rules(labelCopies: Int) throws {
            func rule(_ n: Int, _ name: String, _ outcome: String) -> String {
                #"{"id": "0000000\#(n)-1111-1111-1111-111111111111", "name": "\#(name)", "isEnabled": true, "matchAll": true, "conditions": [{"id": "0000000\#(n)-2222-2222-2222-222222222222", "field": "name", "op": "endsWith", "values": ["-\#(name)"], "number": 1}], "outcome": {\#(outcome), "tag": "default"}}"#
            }
            let text = #"{"version": 2, "fallback": {"id": "00000000-0000-0000-0000-000000000000", "name": "Everything else", "isEnabled": true, "matchAll": true, "conditions": [], "outcome": {"copies": 1}}, "rules": ["#
                + [rule(1, "label", #""fit": "fill", "copies": \#(labelCopies)"#), rule(2, "despatch-note", #""fit": "direct", "copies": 1"#), rule(3, "cn", #""fit": "fit-page", "copies": 1"#)].joined(separator: ",")
                + #"], "fileSets": [\#(try String(contentsOf: example, encoding: .utf8))]}"#
            try text.write(to: support.appendingPathComponent("rules.json"), atomically: true, encoding: .utf8)
        }
        func json(_ args: [String]) throws -> [String: Any] {
            let r = try run(args + ["--json", "-o", out])
            if r.code == 3 { throw XCTSkip("no label printer: \(r.err)") }
            XCTAssertEqual(r.code, 0, r.err)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        }
        // Tried from its file, before the app has it.
        let tried = try run(["preview"] + files + ["--file-set", example.path, "-o", out])
        XCTAssertEqual(tried.code, 0, tried.err)
        XCTAssertTrue(tried.out.contains("“ChannelShipper orders” prints in this order:\n  1. \(expected[0])\n  2. \(expected[1])"), tried.out)

        try rules(labelCopies: 1)
        let listed = try run(["file-sets"])
        XCTAssertTrue(listed.out.hasPrefix("ChannelShipper orders\n"), listed.out)
        for args in [["preview"] + files, ["print"] + files + ["--dry-run"]] {
            let report = try json(args)
            XCTAssertEqual(report["printOrder"] as? [String], expected)
            let fits = (report["files"] as? [[String: Any]] ?? []).map { (($0["pages"] as? [[String: Any]])?.first?["fit"] as? String) ?? "" }
            // Rules need a printer to decide on; without one (CI) the pages keep the defaults, in the same order.
            XCTAssertEqual(fits, report["printer"] == nil ? ["fill", "fill", "fill"] : ["direct", "fill", "fit-page"], "each file by its own rule")
            let pdf = URL(fileURLWithPath: try XCTUnwrap(report["pdf"] as? String))
            XCTAssertEqual(pdf.lastPathComponent, "orders-2026-01-01-12-00-00.label.pdf")
            XCTAssertEqual(CGPDFDocument(pdf as CFURL)?.numberOfPages, 5)
        }
        let typed = try json(["preview"] + files + ["--fit", "fill"])
        XCTAssertEqual((typed["files"] as? [[String: Any]] ?? []).compactMap { (($0["pages"] as? [[String: Any]])?.first?["fit"] as? String) }, ["fill", "fill", "fill"], "options typed win")
        XCTAssertNil(try json(["preview"] + files + ["--no-rules"])["printOrder"])

        // One job has one number of copies: rules that differ keep the files as they were, and say so.
        try rules(labelCopies: 2)
        let apart = try json(["preview"] + files)
        guard apart["printer"] != nil else { return }
        XCTAssertNil(apart["printOrder"])
        XCTAssertTrue((apart["notes"] as? [String] ?? []).contains { $0.contains("so they print one after another") })
    }

    func testABadFileSetSaysWhy() throws {
        let bad = tmp.appendingPathComponent("bad.json")
        try #"{"name": "Bad", "files": "(a)", "order": ["a", "b"], "keys": ["(x)"]}"#.write(to: bad, atomically: true, encoding: .utf8)
        let r = try run(["add-file-set", bad.path])
        XCTAssertEqual(r.code, 4)
        XCTAssertTrue(r.err.contains("files needs two groups in ( )"), r.err)
        XCTAssertTrue(try run(["file-sets"]).out.hasPrefix("No file sets"))
    }

    /// `peelgood sizes` marks the size the app really prints at: 4x6 when nothing is saved.
    func testSizesMarksWhatTheAppPrints() throws {
        let r = try run(["sizes", "--json"])
        if r.code == 3 { throw XCTSkip("no label printer: \(r.err)") }
        XCTAssertEqual(r.code, 0, r.err)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        let rows = try XCTUnwrap(json["sizes"] as? [[String: Any]])
        let marked = rows.filter { $0["appDefault"] as? Bool == true }.compactMap { $0["size"] as? String }
        guard rows.contains(where: { $0["size"] as? String == "4x6" && $0["supported"] as? Bool == true }) else { throw XCTSkip("printer can't take 4x6") }
        XCTAssertFalse(marked.isEmpty, "with nothing saved the app prints 4x6")
        XCTAssertTrue(marked.allSatisfy { $0 == "4x6" }, "\(marked)")
    }

    func testTestLabelAndStepWedgeDryRun() throws {
        for command in ["test-label", "step-wedge"] {
            let r = try run([command, "--dry-run", "--json", "-o", tmp.path])
            if r.code == 3 { throw XCTSkip("no label printer") }
            XCTAssertEqual(r.code, 0, r.err)
            XCTAssertTrue(r.out.contains("\"dryRun\" : true"))
        }
    }

    func testExitCodesAndHints() throws {
        let missing = try run(["preview", tmp.appendingPathComponent("nope.pdf").path])
        XCTAssertEqual(missing.code, 4)
        XCTAssertTrue(missing.err.contains("no file at"))

        let typo = try run(["prnt", "x.pdf"])
        XCTAssertEqual(typo.code, 2)
        XCTAssertTrue(typo.err.contains("Did you mean `peelgood print`?"))

        let printer = try run(["print", try sampleSVG().path, "--printer", "No_Such_Printer_42", "--dry-run"])
        XCTAssertEqual(printer.code, 3)

        let help = try run(["help", "print"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.out.contains("EXAMPLES"))
        XCTAssertFalse(help.out.contains("\u{1B}["), "NO_COLOR is respected")
    }

    func testCompletionsAndManPage() throws {
        for shell in ["zsh", "bash"] {
            let r = try run(["completions", shell])
            XCTAssertEqual(r.code, 0)
            let file = tmp.appendingPathComponent("c.\(shell)")
            try r.out.write(to: file, atomically: true, encoding: .utf8)
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/bin/\(shell)")
            check.arguments = ["-n", file.path]
            try check.run()
            check.waitUntilExit()
            XCTAssertEqual(check.terminationStatus, 0, "\(shell) -n")
        }
        let man = try run(["man-page", "--release", "9.9"])
        XCTAssertTrue(man.out.contains(".TH PEELGOOD 1"))
        XCTAssertTrue(man.out.contains("Peel Good Inc. 9.9"))
    }

    func testHistoryReadsTheSupportFolder() throws {
        let history = tmp.appendingPathComponent("support/History")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try Data("%PDF-1.4\n".utf8).write(to: history.appendingPathComponent("2026-10-29T20-03-09Z order-1460-label.label.pdf"))
        let r = try run(["history", "--json"])
        XCTAssertEqual(r.code, 0, r.err)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [[String: Any]])
        XCTAssertEqual(rows.first?["name"] as? String, "order-1460-label")
        XCTAssertEqual(rows.first?["date"] as? String, "2026-10-29T20:03:09Z")
    }

    /// `peelgood print` applies the app's rules.json like a drop (trigger "From the command line");
    /// --no-rules turns them off. Dry runs never save to History.
    func testPrintAppliesTheAppsRules() throws {
        let svg = try sampleSVG()
        let support = tmp.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let rules = """
        {"version": 1, "fallback": {"id": "00000000-0000-0000-0000-000000000000", "name": "Everything else", "isEnabled": true, "matchAll": true, "conditions": [], "outcome": {"copies": 1}},
         "rules": [{"id": "11111111-1111-1111-1111-111111111111", "name": "Terminal labels", "isEnabled": true, "matchAll": true,
                    "conditions": [{"id": "22222222-2222-2222-2222-222222222222", "field": "trigger", "op": "is", "values": ["cli"], "number": 1}],
                    "outcome": {"ink": "photo", "copies": 2, "tag": "default"}}]}
        """
        try rules.write(to: support.appendingPathComponent("rules.json"), atomically: true, encoding: .utf8)

        let r = try run(["print", svg.path, "--dry-run", "--json"])
        if r.code == 3 { throw XCTSkip("no label printer: \(r.err)") }
        XCTAssertEqual(r.code, 0, r.err)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        XCTAssertEqual(json["rule"] as? String, "Terminal labels")
        XCTAssertEqual(json["copies"] as? Int, 2)
        XCTAssertEqual(json["ink"] as? String, "photo")
        XCTAssertNil((json["files"] as? [[String: Any]])?.first?["history"], "dry runs aren't saved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("History").path))

        let overridden = try run(["print", svg.path, "--dry-run", "--json", "--ink", "crisp", "-n", "1"])
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(overridden.out.utf8)) as? [String: Any])
        XCTAssertEqual(json["ink"] as? String, "crisp", "options you pass win over the rule")
        XCTAssertEqual(json["copies"] as? Int, 1)

        let off = try run(["print", svg.path, "--dry-run", "--json", "--no-rules"])
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(off.out.utf8)) as? [String: Any])
        XCTAssertNil(json["rule"])
        XCTAssertEqual(json["copies"] as? Int, 1)

        // preview applies the same rules, so it shows what print will do.
        let preview = try run(["preview", svg.path, "--json", "-o", tmp.appendingPathComponent("p").path])
        XCTAssertEqual(preview.code, 0, preview.err)
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preview.out.utf8)) as? [String: Any])
        XCTAssertEqual(json["rule"] as? String, "Terminal labels")
        XCTAssertEqual(json["ink"] as? String, "photo")
        XCTAssertEqual(json["copies"] as? Int, 2)
        let text = try run(["preview", svg.path, "-o", tmp.appendingPathComponent("p").path])
        XCTAssertTrue(text.out.contains("rule “Terminal labels”"), text.out)

        let previewOff = try run(["preview", svg.path, "--json", "--no-rules", "-o", tmp.appendingPathComponent("p").path])
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(previewOff.out.utf8)) as? [String: Any])
        XCTAssertNil(json["rule"])
    }

    static let labelMetadata = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("PeelGoodCoreTests/Fixtures/LabelMetadata")

    /// `info` shows the print settings a file carries, and what it ignored.
    func testInfoShowsTheFilesSettings() throws {
        let dir = Self.labelMetadata
        let files = ["tape-18mm.pdf", "tape-18mm.svg", "tape-18mm-180dpi.png", "no-metadata.pdf", "version-2.svg", "bad-values.svg"]
        let r = try run(["info", "--json"] + files.map { dir.appendingPathComponent($0).path })
        XCTAssertEqual(r.code, 0, r.err)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [[String: Any]])
        XCTAssertEqual(rows.count, files.count)
        for row in rows.prefix(3) {
            let record = try XCTUnwrap(row["record"] as? [String: Any])
            XCTAssertEqual(record["media"] as? String, "tape")
            XCTAssertEqual(record["width"] as? Double, 18)
            XCTAssertEqual(record["cut"] as? String, "half")
            XCTAssertEqual((record["codes"] as? [[String: String]])?.first?["text"], "https://nextlevelat.eu")
        }
        XCTAssertEqual(rows[2]["imageDPI"] as? Double, 180)
        XCTAssertEqual(rows[3]["found"] as? Bool, false)
        XCTAssertNil(rows[4]["record"])
        XCTAssertEqual((rows[4]["notes"] as? [String])?.count, 1)
        XCTAssertEqual(rows[5]["unknownFields"] as? [String], ["sparkle"])

        let text = try run(["info", dir.appendingPathComponent("tape-18mm.svg").path])
        XCTAssertTrue(text.out.contains("18 mm tape, 82.4 mm long, half cut, ink crisp"), text.out)
        XCTAssertEqual(try run(["info", dir.appendingPathComponent("nope.svg").path]).code, 4)
    }

    /// The file's settings show in preview, lose to what's typed, and go with --no-file-settings.
    func testPreviewShowsAndYieldsToTheFile() throws {
        let file = Self.labelMetadata.appendingPathComponent("tape-18mm.svg").path
        let out = tmp.appendingPathComponent("out").path
        let r = try run(["preview", file, "--json", "--no-rules", "--size", "4x6", "--ink", "photo", "-o", out])
        if r.code == 3 { throw XCTSkip("no printer takes 4x6: \(r.err)") }
        XCTAssertEqual(r.code, 0, r.err)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        XCTAssertEqual((json["fileSettings"] as? [String: Any])?["media"] as? String, "tape")
        XCTAssertEqual(json["fileSettingsFrom"] as? String, file)
        let fromFile = try XCTUnwrap(json["fromFile"] as? [String])
        XCTAssertFalse(fromFile.contains("size"), "--size wins")
        XCTAssertFalse(fromFile.contains("ink"), "--ink wins")
        XCTAssertTrue(fromFile.contains("fit"))
        XCTAssertEqual(json["ink"] as? String, "photo")
        let page = try XCTUnwrap(((json["files"] as? [[String: Any]])?.first?["pages"] as? [[String: Any]])?.first)
        XCTAssertEqual(page["fit"] as? String, "direct", "from the file")
        XCTAssertNotNil((json["files"] as? [[String: Any]])?.first?["fileSettings"])

        let off = try run(["preview", file, "--json", "--no-rules", "--size", "4x6", "--no-file-settings", "-o", out])
        XCTAssertEqual(off.code, 0, off.err)
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(off.out.utf8)) as? [String: Any])
        XCTAssertNil(json["fileSettings"])
        XCTAssertEqual(json["fromFile"] as? [String], [])
    }

    /// Metric sizes read "100 × 150 mm", not "100×150mm in".
    func testMetricSizeInTheHeader() throws {
        let svg = try sampleSVG()
        let r = try run(["preview", svg.path, "--size", "100x150mm", "-o", tmp.appendingPathComponent("out").path])
        XCTAssertEqual(r.code, 0, r.err)
        XCTAssertTrue(r.out.contains("100 × 150 mm"), r.out)
        XCTAssertFalse(r.out.contains("mm in"), r.out)
    }
}
