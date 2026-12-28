import AppKit
import LabelKit
import PeelGoodCore
import FermiumAPI
import PeelGoodRemote
import XCTest
@testable import PeelGoodApp

@MainActor
final class JobFlowTests: XCTestCase {
    final class Presenter: JobPresenter {
        var jobs: [PrintJob] = []
        func present(_ job: PrintJob) {
            jobs.append(job)
            job.start()
        }
    }

    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(String, Int)] = []
        func add(_ file: URL, _ copies: Int) { lock.withLock { items.append((file.lastPathComponent, copies)) } }
        var all: [(String, Int)] { lock.withLock { items } }
    }

    var store: Store!
    var service: AppLabelService!
    var presenter: Presenter!
    var sent: Sent!
    var printer: PrinterInfo!
    var file: URL!
    let keys = ["newFilesAction", "countdown", "alwaysReview", "playSounds", "last.file", "last.printer", "last.size", "apiHTTPEnabled", "apiMCPEnabled", "historyDays"]

    override func setUp() async throws {
        store = Store()
        guard let p = store.printer else { throw XCTSkip("needs a printer queue (nothing is sent to it)") }
        printer = p
        UserDefaults.standard.set(0.2, forKey: "countdown")
        UserDefaults.standard.set(false, forKey: "alwaysReview")
        UserDefaults.standard.set(false, forKey: "playSounds")
        UserDefaults.standard.set(0, forKey: "historyDays")
        let sent = Sent()
        self.sent = sent
        service = AppLabelService(store: store, sender: { file, _, _, copies, _ in
            sent.add(file, copies)
            return "test-1"
        })
        service.rules = RuleEngine(fileURL: nil)
        presenter = Presenter()
        service.presenter = presenter
        file = try Self.twoPagePDF()
    }

    override func tearDown() async throws {
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        if let printer { ["ink", "size", "fit", "placement", "scale", "nudgeX", "nudgeY"].forEach { UserDefaults.standard.removeObject(forKey: "\($0).\(printer.name)") } }
        for job in service?.jobs() ?? [] { if let path = job.savedPDF { try? FileManager.default.removeItem(atPath: path) } }
    }

    func testCountdownPrintsEveryPageThroughThePresenter() async throws {
        let job = try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload)
        XCTAssertEqual(presenter.jobs.count, 1)
        XCTAssertFalse(presenter.jobs[0].reviewFirst)
        XCTAssertEqual(job.status, .printed)
        XCTAssertEqual(job.action, "countdown")
        XCTAssertEqual(job.rule, "Everything else")
        XCTAssertEqual(job.labels, 2, "every page prints")
        XCTAssertEqual(job.labelDetails?.count, 2)
        XCTAssertTrue(job.labelDetails!.allSatisfy { ["crisp", "photo"].contains($0.ink) && $0.scalePercent > 0 })
        XCTAssertEqual(sent.all.count, 1)
        XCTAssertEqual(job.printerJobID, "test-1")
    }

    static let labelMetadata = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("PeelGoodCoreTests/Fixtures/LabelMetadata")

    /// A file's own print settings: they apply, the request's size wins, the chip can turn them off, and a code the
    /// file names must scan. The fake sender stands in for the printer.
    func testFileSettingsApplyAndTheirCodesMustScan() async throws {
        let good = Self.labelMetadata.appendingPathComponent("tape-18mm.svg")
        let job = try await service.print(files: [good], request: APIPrintRequest(size: "4x6"), source: APIJob.Source.upload)
        XCTAssertEqual(job.status, .printed)
        XCTAssertEqual(job.labelDetails?.first?.fit, "direct", "from the file")
        XCTAssertEqual(job.size, try XCTUnwrap(LabelSize(parsing: "4x6")).description, "the request's size wins over the file's")
        let shown = try XCTUnwrap(presenter.jobs.last)
        XCTAssertEqual(shown.fileSettings?.record.media, .tape)
        XCTAssertNotNil(shown.optionsWithoutFile)
        XCTAssertEqual(sent.all.count, 1)

        let missing = Self.labelMetadata.appendingPathComponent("missing-code.svg")
        do {
            _ = try await service.print(files: [missing], request: APIPrintRequest(size: "4x6"), source: APIJob.Source.upload)
            XCTFail("a code the file names doesn't scan")
        } catch let e as APIError {
            XCTAssertEqual(e.message, "missing-code.svg says it has codes that don't scan: QRCode https://example.com/not-drawn")
        }
        XCTAssertEqual(sent.all.count, 1, "nothing sent")
    }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static func setFile(_ part: String) -> URL {
        root.appendingPathComponent("Tests/PeelGoodCoreTests/Fixtures/FileSets/orders-2026-01-01-12-00-00-\(part).pdf")
    }
    static func exampleSet() throws -> FileSet {
        try JSONDecoder().decode(FileSet.self, from: Data(contentsOf: root.appendingPathComponent("examples/file-sets/channelshipper.json")))
    }

    /// The files of a file set given together print as one job in groups, each file by its own rule (#47).
    func testAFileSetPrintsInGroups() async throws {
        func rule(_ part: String, _ fit: FitMode, _ action: RuleAction = .print) -> Rule {
            var r = Rule(name: part, conditions: [RuleCondition(field: .name, op: .endsWith, values: ["-\(part)"])])
            r.outcome.fit = fit
            r.outcome.action = action
            return r
        }
        service.rules.rules = [rule("label", .fill), rule("cn", .fitPage), rule("despatch-note", .direct)]
        let files = [Self.setFile("cn"), Self.setFile("label"), Self.setFile("despatch-note")]
        let request = APIPrintRequest(size: "4x6"), overrides = OptionOverrides(size: "4x6")
        let plain = try await service.preview(files: files, request: request)
        XCTAssertNil(plain.printOrder, "no file set, no grouping")
        XCTAssertEqual(plain.warnings.filter { $0.contains("print") }, [])

        service.rules.fileSets = [try Self.exampleSet()]
        let job = try await service.print(files: files, request: request, source: APIJob.Source.upload)
        XCTAssertEqual(job.status, .printed)
        let details = try XCTUnwrap(job.labelDetails)
        XCTAssertEqual(details.map(\.fit), ["direct", "fill", "fit-page", "direct", "fill"], "note, label, customs form, note, label")
        XCTAssertEqual(details.map { $0.codes.first { $0.symbology == "Code128" }?.payload }, [nil, "LX000000011GB", "LX000000011GB", nil, "PG000000022GB"])
        XCTAssertEqual(job.printOrder?.map { String($0.dropFirst("orders-2026-01-01-12-00-00-".count)) },
                       ["despatch-note.pdf page 1", "label.pdf page 2", "cn.pdf page 1", "despatch-note.pdf page 2", "label.pdf page 1"])
        XCTAssertTrue(sent.all[0].0.hasSuffix("orders-2026-01-01-12-00-00.label.pdf"), "\(sent.all)")
        XCTAssertEqual(sent.all.count, 1, "one job")
        XCTAssertEqual(job.rule, "despatch-note, label, cn")
        let preview = try await service.preview(files: files, request: request)
        XCTAssertEqual(preview.images.map(\.info), details)
        XCTAssertEqual(preview.printOrder, job.printOrder)

        // A rule that shows the preview holds the whole job, and a change there applies to every page.
        service.rules.rules = [rule("label", .fill), rule("cn", .fitPage, .review)]
        let made = try await JobFlow.plan(files, trigger: .drop, store: store, engine: service.rules, overrides: overrides)
        let plan = try XCTUnwrap(made)
        XCTAssertTrue(plan.review)
        let shown = JobFlow.makeJob(plan, store: store)
        shown.sender = { _, _, _, _, _ in "never" }
        shown.start()
        try await waitFor { shown.phase == .review }
        shown.update { $0.fit = .fitPage }
        try await waitFor { shown.phase == .review && shown.labels.allSatisfy { $0.fit == .fitPage } }
        shown.cancel()

        // Different copies can't share a job.
        service.rules.rules[0].outcome.copies = 2
        let apart = try await JobFlow.plan(files, trigger: .drop, store: store, engine: service.rules, overrides: overrides)
        XCTAssertNil(try XCTUnwrap(apart).fileSet)
        XCTAssertEqual(apart?.fileNotes, [FileSetPages.disagreement])
    }

    /// Watched folders hand a file set over once, when it's all there.
    func testWatchedFileSetsArriveTogether() async throws {
        var arriving: [URL] = [], handed: [[String]] = []
        let set = try Self.exampleSet()
        let collector = FileSetCollector(sets: { [set] }, arriving: { arriving })
        collector.wait = .milliseconds(60)
        collector.onFiles = { handed.append($0.map(\.lastPathComponent)) }
        let label = Self.setFile("label"), note = Self.setFile("despatch-note"), cn = Self.setFile("cn")
        collector.add(file)
        XCTAssertEqual(handed.count, 1, "other files don't wait")
        [cn, label, note].forEach(collector.add)
        XCTAssertEqual(handed.last, [cn, label, note].map(\.lastPathComponent), "all three: no wait")
        arriving = [note]
        collector.add(label)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(handed.count, 2, "waits for a file still being written")
        collector.add(note)
        arriving = []
        try await waitFor { handed.count == 3 }
        XCTAssertEqual(handed.last, [label, note].map(\.lastPathComponent), "no customs forms")
        collector.add(label)
        try await waitFor { handed.count == 4 }
        XCTAssertEqual(handed.last, [label.lastPathComponent], "alone")
    }

    func testFitPageIsReportedAndPreviewMatchesThePrint() async throws {
        let request = APIPrintRequest(fit: "fit-page")
        let preview = try await service.preview(files: [file], request: request)
        let job = try await service.print(files: [file], request: request, source: APIJob.Source.upload)
        XCTAssertEqual(job.status, .printed)
        let details = try XCTUnwrap(job.labelDetails)
        XCTAssertTrue(details.allSatisfy { $0.fit == "fit-page" && $0.trimmed == false && $0.scalePercent <= 100 }, "\(details)")
        XCTAssertTrue(details.allSatisfy { $0.placement?.hasPrefix("fit-page, whole page, no trim") == true })
        XCTAssertEqual(preview.images.map(\.info), details, "the preview reports exactly what printed")
        let fallback = try await service.preview(files: [file], request: APIPrintRequest())
        XCTAssertTrue(fallback.images.allSatisfy { $0.info.fit == "fill" }, "the default is unchanged")
    }

    func testDirectReportsScaleAndClipping() async throws {
        let request = APIPrintRequest(fit: "direct", scale: 150)
        let preview = try await service.preview(files: [file], request: request)
        let job = try await service.print(files: [file], request: request, source: APIJob.Source.upload)
        let details = try XCTUnwrap(job.labelDetails)
        XCTAssertTrue(details.allSatisfy { $0.fit == "direct" && $0.scalePercent == 150 && $0.trimmed == false }, "\(details)")
        XCTAssertTrue(details.allSatisfy { $0.clippedMM != nil && $0.placement?.contains("clipped") == true }, "150% of a 4x6 page runs off")
        XCTAssertEqual(preview.images.map(\.info), details)
    }

    func testAskFirstWaitsForPrint() async throws {
        UserDefaults.standard.set(true, forKey: "alwaysReview")
        let task = Task { try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload) }
        try await waitFor { self.presenter.jobs.first?.phase == .review }
        XCTAssertEqual(service.jobs().first?.status, .waiting)
        XCTAssertEqual(sent.all.count, 0, "nothing prints before Print")
        await presenter.jobs[0].send()
        let job = try await task.value
        XCTAssertEqual(job.status, .printed)
        XCTAssertEqual(job.action, "review")
        XCTAssertEqual(sent.all.count, 1)
    }

    func testJobsWaitingForAnAnswerAreTheOnesThatKeepThePopover() {
        func job(review: Bool) -> PrintJob { PrintJob(files: [file], printer: printer, options: LabelOptions(), reviewFirst: review, countdownSeconds: 1) }
        XCTAssertTrue(job(review: true).awaitsAnswer, "review, from composing on")
        XCTAssertFalse(job(review: false).awaitsAnswer, "a countdown goes on by itself")
    }

    func testARemoteFileGoesThroughTheRulesWithoutShowingAnything() async throws {
        UserDefaults.standard.set("ask", forKey: "newFilesAction")
        let sent = sent!
        let sender: PrintJob.Sender = { file, _, _, copies, _ in sent.add(file, copies); return "test-1" }
        let delivery = Delivery(id: "a", name: "a.pdf", file: file, copies: nil, forced: false)
        let engine = RuleEngine(fileURL: nil)

        var result = await RemoteController.deliver(delivery, origin: "https://s3.example.com/labels/", store: store, engine: engine, sender: sender)
        XCTAssertEqual(result, .waiting)
        XCTAssertEqual(sent.all.count, 0)
        XCTAssertEqual(FileFacts.whereFroms(file).first?.host, "s3.example.com", "the rules' Source website sees the source")

        var pressed = delivery
        pressed.forced = true
        pressed.copies = 3
        result = await RemoteController.deliver(pressed, origin: "https://s3.example.com/labels/", store: store, engine: engine, sender: sender)
        XCTAssertEqual(result, .sent(labels: 6), "2 pages, 3 copies")
        XCTAssertEqual(sent.all.first?.1, 3)
        XCTAssertTrue(presenter.jobs.isEmpty, "it shows nothing on screen")

        var rule = Rule(name: "Remote", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.remote.rawValue])])
        rule.outcome.action = .print
        let printing = RuleEngine(fileURL: nil)
        printing.add(rule)
        result = await RemoteController.deliver(delivery, origin: "https://s3.example.com/labels/", store: store, engine: printing, sender: sender)
        XCTAssertEqual(result, .sent(labels: 2))
        XCTAssertEqual(sent.all.count, 2)

        var fifty = rule
        fifty.outcome.copies = 50
        let many = RuleEngine(fileURL: nil)
        many.add(fifty)
        let limited = Delivery(id: "b", name: "b.pdf", file: file, copies: nil, forced: false, pages: 2, labelsLeft: 30)
        result = await RemoteController.deliver(limited, origin: "https://s3.example.com/labels/", store: store, engine: many, sender: sender)
        XCTAssertEqual(result, .overLimit)
        XCTAssertEqual(sent.all.count, 2, "nothing went out")
    }

    func testCancelInThePopover() async throws {
        UserDefaults.standard.set(true, forKey: "alwaysReview")
        let task = Task { try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload) }
        try await waitFor { self.presenter.jobs.first?.phase == .review }
        presenter.jobs[0].cancel()
        let job = try await task.value
        XCTAssertEqual(job.status, .cancelled)
        XCTAssertEqual(sent.all.count, 0)
    }

    func testTimeoutReturnsWaitingAndJobsShowTheEnd() async throws {
        UserDefaults.standard.set(true, forKey: "alwaysReview")
        service.waitLimit = .milliseconds(1500)
        let job = try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload)
        XCTAssertEqual(job.status, .waiting)
        await presenter.jobs[0].send()
        XCTAssertEqual(service.jobs().first { $0.id == job.id }?.status, .printed)
    }

    func testRuleAppliesAndRequestOverridesIt() async throws {
        var rule = Rule(name: "From apps", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.api.rawValue])])
        rule.outcome.ink = .photo
        rule.outcome.copies = 3
        service.rules.add(rule)

        var job = try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload)
        XCTAssertEqual(job.rule, "From apps")
        XCTAssertEqual(job.copies, 3)
        XCTAssertEqual(job.labelDetails?.map(\.ink), ["photo", "photo"])
        XCTAssertEqual(sent.all.last?.1, 3)

        job = try await service.print(files: [file], request: APIPrintRequest(ink: "crisp", copies: 1), source: APIJob.Source.upload)
        XCTAssertEqual(job.rule, "From apps")
        XCTAssertEqual(job.copies, 1)
        XCTAssertEqual(job.labelDetails?.map(\.ink), ["crisp", "crisp"])

        rule.outcome.action = .review
        service.rules.update(rule)
        let task = Task { try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload) }
        try await waitFor { self.presenter.jobs.last?.phase == .review }
        presenter.jobs.last!.cancel()
        let cancelled = try await task.value
        XCTAssertEqual(cancelled.status, .cancelled)
    }

    func testReprintNamesDontPileUp() async throws {
        let first = try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload)
        let again = try await service.reprintLast(copies: nil)
        XCTAssertNil(again.rule)
        let name = URL(fileURLWithPath: try XCTUnwrap(again.savedPDF)).lastPathComponent
        XCTAssertTrue(name.hasSuffix(" two-pages.label.pdf"), name)
        XCTAssertEqual(name.components(separatedBy: "Z ").count, 2, name)
        XCTAssertNotNil(first.savedPDF)
        XCTAssertTrue(again.labelDetails!.allSatisfy { $0.scalePercent == 100 && $0.trimmed == false }, "reprints are 1:1")

        store.setFit(.fitPage, for: try XCTUnwrap(printer))
        store.setNudge(CGPoint(x: 2, y: 0), for: try XCTUnwrap(printer))
        defer { ["nudgeX", "nudgeY"].forEach { UserDefaults.standard.removeObject(forKey: "\($0).\(printer!.name)") } }
        let asIs = try await service.reprintLast(copies: nil)
        XCTAssertTrue(asIs.labelDetails!.allSatisfy { $0.scalePercent == 100 && $0.fit == "fill" }, "\(asIs.labelDetails!)")

        XCTAssertEqual(History.baseName(URL(fileURLWithPath: "/h/2026-10-29T20-57-08Z 2026-10-29T20-56-58Z test-label.label.label.pdf")), "test-label")
        XCTAssertEqual(History.baseName(URL(fileURLWithPath: "/h/order 1459.pdf")), "order 1459")
        XCTAssertEqual(History.baseName(URL(fileURLWithPath: "/h/2026-10-29T20-57-08Z .label.pdf")), "label")
    }

    func testPreviewReplyHasRuleAndNoEmptyPNG() async throws {
        let api = APIController.shared
        api.attach(service, configurator: AppConfigurator(store: store, rules: service.rules, folders: .inMemory()))
        let data = try Data(contentsOf: file).base64EncodedString()
        let r = await callTool("preview_label", ["content_base64": .string(data), "filename": "a.pdf"])
        XCTAssertNotEqual(r.isError, true)
        let text = r.text
        XCTAssertFalse(text.contains("\"png\""), text)
        XCTAssertTrue(text.contains("\"rule\" : \"Everything else\""), text)
        XCTAssertTrue(text.contains("\"ink\""))
        XCTAssertEqual(r.imageCount, 2)
        let preview = try await service.preview(files: [file], request: APIPrintRequest())
        XCTAssertTrue(preview.images.allSatisfy { ($0.png?.count ?? 0) > 0 })
        XCTAssertTrue(sent.all.isEmpty, "preview never prints")
    }

    func testPreviewByPathOfALargePDF() async throws {
        let api = APIController.shared
        api.attach(service, configurator: AppConfigurator(store: store, rules: service.rules, folders: .inMemory()))
        let saved = api.mcpCanUseLocalFiles
        api.mcpCanUseLocalFiles = true
        defer { api.mcpCanUseLocalFiles = saved }
        let big = try Self.largePDF()
        defer { try? FileManager.default.removeItem(at: big) }
        let bytes = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: big.path)[.size] as? Int)
        XCTAssertGreaterThan(bytes, 4_000_000)
        let started = Date()
        let r = await callTool("preview_label", ["path": .string(big.path)])
        let text = r.text
        XCTAssertNotEqual(r.isError, true, text)
        XCTAssertEqual(r.imageCount, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 30, "a \(bytes / 1_000_000) MB PDF")
        XCTAssertTrue(sent.all.isEmpty, "preview never prints")
    }

    func testPreviewThatRunsOverReturnsAnError() async throws {
        service.previewLimit = 0
        let big = try Self.largePDF()
        defer { try? FileManager.default.removeItem(at: big) }
        do {
            _ = try await service.preview(files: [big], request: APIPrintRequest())
            XCTFail("should have run over")
        } catch let e as APIError {
            XCTAssertEqual(e.code, "preview_timeout")
        }
    }

    func testInkInSettingsIsWhatPrintUses() async throws {
        store.setInk(.photo, for: printer)
        XCTAssertEqual(service.printers().first { $0.name == printer.name }?.ink, "photo")
        let config = AppConfigurator(store: store, rules: service.rules, folders: .inMemory())
        let row = (config.settings()["printers"] as? [[String: Any]])?.first { $0["name"] as? String == printer.name }
        XCTAssertEqual(row?["ink"] as? String, "photo")
        XCTAssertEqual(store.options(for: printer).ink, .photo)
        let job = try await service.print(files: [file], request: APIPrintRequest(printer: printer.name), source: APIJob.Source.upload)
        XCTAssertEqual(job.labelDetails?.map(\.ink), ["photo", "photo"])
    }

    func testAPIUsesTheDecidedAction() async throws {
        service.rules.fallback.outcome.action = .review
        let job = try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload)
        XCTAssertEqual(job.action, "countdown")
        XCTAssertEqual(job.status, .printed)

        var rule = Rule(name: "Ask me", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.api.rawValue])])
        rule.outcome.action = .ask
        service.rules.add(rule)
        let plan = try await service.plan([file], APIPrintRequest())
        XCTAssertEqual(plan.action, .review, "Ask is the preview for files handed over")
        XCTAssertTrue(plan.review)
    }

    func testClipboardTrigger() async throws {
        let rule = Rule(name: "Clipboard", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.clipboard.rawValue])])
        service.rules.add(rule)
        let viaClipboard = try await service.plan([file], APIPrintRequest(), trigger: .clipboard)
        XCTAssertEqual(viaClipboard.rule, "Clipboard")
        let viaAPI = try await service.plan([file], APIPrintRequest())
        XCTAssertEqual(viaAPI.rule, "Everything else")
    }

    static func largePDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString).pdf")
        let w = 2400, h = 1600
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var seed: UInt32 = 6
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[i] = UInt8(truncatingIfNeeded: seed >> 24); pixels[i + 1] = UInt8(truncatingIfNeeded: seed >> 16)
            pixels[i + 2] = UInt8(truncatingIfNeeded: seed >> 8); pixels[i + 3] = 255
        }
        let image = try XCTUnwrap(pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        })
        var box = CGRect(x: 0, y: 0, width: 432, height: 288)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    static func twoPagePDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("two-pages.pdf")
        var box = CGRect(x: 0, y: 0, width: 288, height: 432)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 1...2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 20, y: 20, width: 248, height: 8))
            ctx.stroke(CGRect(x: 30, y: 60, width: 228, height: 300))
            let text = NSAttributedString(string: "Page \(page)", attributes: [.font: NSFont.boldSystemFont(ofSize: 36)])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            text.draw(at: CGPoint(x: 60, y: 200))
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
