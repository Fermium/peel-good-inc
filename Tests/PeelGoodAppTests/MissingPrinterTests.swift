import FermiumAPI
import LabelKit
import PeelGoodCore
import PeelGoodRemote
import Synchronization
import XCTest
@testable import PeelGoodApp

/// Issue #31: labels wait or fail when their printer is missing, however they arrive. They never go to another one.
@MainActor
final class MissingPrinterTests: XCTestCase {
    private static let label = PrinterInfo(name: "Acme_4in", makeAndModel: "Acme 4in", isDefault: true, state: .idle, presets: [.fourBySix])
    /// Says it takes 4x6, as a Zebra does whatever labels are in it.
    private static let other = PrinterInfo(name: "Other_4in", makeAndModel: "Other 4in", state: .idle, presets: [.fourBySix])
    private static let missing = PrinterUnavailable.chosen("Acme 4in")

    /// What the store finds each time it looks; the last list stays.
    private final class Lists: Sendable {
        let lists: Mutex<[[PrinterInfo]]>
        init(_ lists: [[PrinterInfo]]) { self.lists = Mutex(lists) }
        func next() -> [PrinterInfo] { lists.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
    }

    private func store(_ lists: [PrinterInfo]..., settings: AppSettings = .memory()) -> Store {
        settings.printerName = Self.label.name
        let found = Lists(lists)
        return Store(settings: settings, list: { _, _ in found.next() })
    }

    private func service(_ store: Store) -> AppLabelService {
        let service = AppLabelService(store: store, sender: { _, _, _, _, _ in XCTFail("nothing may print"); return "" })
        service.rules = RuleEngine(fileURL: nil)
        return service
    }

    private func code(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? APIError).map { "\($0.status) \($0.code)" } ?? "\(error)" }
    }

    func testEveryTriggerFailsWithTheSameMessage() async throws {
        let file = try JobFlowTests.twoPagePDF()
        for trigger in RuleTrigger.allCases {
            do {
                _ = try await JobFlow.plan([file], trigger: trigger, store: store([Self.other]), engine: RuleEngine(fileURL: nil))
                XCTFail("\(trigger) went to another printer")
            } catch {
                XCTAssertEqual(error as? PrinterUnavailable, Self.missing, "\(trigger)")
            }
        }
    }

    func testARuleForAMissingPrinterFails() async throws {
        var rule = Rule(name: "Orders", conditions: [RuleCondition(field: .kind, op: .is, values: [FileKind.pdf.rawValue])])
        rule.outcome.printer = Self.other.name
        let engine = RuleEngine(fileURL: nil)
        engine.add(rule)
        do {
            _ = try await JobFlow.plan([JobFlowTests.twoPagePDF()], trigger: .watchedFolder, store: store([Self.label]), engine: engine)
            XCTFail("went to the default printer")
        } catch {
            XCTAssertEqual(error as? PrinterUnavailable, .rule("Orders", printer: "Other 4in"))
        }
    }

    /// The app's list can be a refresh behind, so it looks again before giving up.
    func testAPrinterThatIsBackPrints() async throws {
        let plan = try await JobFlow.plan([JobFlowTests.twoPagePDF()], trigger: .watchedFolder,
                                          store: store([Self.other], [Self.label, Self.other]), engine: RuleEngine(fileURL: nil))
        XCTAssertEqual(plan?.printer.name, Self.label.name)
    }

    /// The API and MCP share these calls. The replies keep their documented shape and codes.
    func testTheAPIAnswersPrinterNotFound() async throws {
        let file = try JobFlowTests.twoPagePDF(), service = service(store([Self.other]))
        let print = await code { _ = try await service.print(files: [file], request: APIPrintRequest(), source: APIJob.Source.upload) }
        XCTAssertEqual(print, "404 printer_not_found")
        let preview = await code { _ = try await service.preview(files: [file], request: APIPrintRequest()) }
        XCTAssertEqual(preview, "404 printer_not_found")
        XCTAssertTrue(service.jobs().isEmpty)
        let named = try await service.plan([file], APIPrintRequest(printer: Self.other.name))
        XCTAssertEqual(named.printer.name, Self.other.name, "a printer the request names is used")
    }

    func testReprintStaysOnItsPrinter() async throws {
        let settings = AppSettings.memory()
        settings.lastPrint = .init(file: try JobFlowTests.twoPagePDF(), printer: Self.label.name, size: .fourBySix)
        let store = store([Self.other], settings: settings)
        XCTAssertThrowsError(try JobFlow.reprintPlan(store: store)) { XCTAssertEqual($0 as? PrinterUnavailable, .last("Acme 4in")) }
        let service = service(store)
        let reply = await code { _ = try await service.reprintLast(copies: nil) }
        XCTAssertEqual(reply, "404 printer_not_found")
    }

    /// Remote labels wait and go out when the printer is back, even if it leaves after the plan was made.
    func testRemoteLabelsWait() async throws {
        let delivery = Delivery(id: "a", name: "a.pdf", file: try JobFlowTests.twoPagePDF(), copies: nil, forced: true)
        for store in [store([Self.other]), store([Self.label], [Self.other])] {
            let result = await RemoteController.deliver(delivery, origin: "https://s3.example.com/", store: store, engine: RuleEngine(fileURL: nil),
                                                        sender: { _, _, _, _, _ in XCTFail("nothing may print"); return "" })
            guard case .notReady(let reason) = result else { XCTFail("\(result)"); continue }
            XCTAssertTrue(reason.hasPrefix("Peel Good can't print to Acme 4in"), reason)
        }
    }

    func testRemovingTheChosenPrinterPicksTheDefaultAgain() {
        let store = store([Self.other])
        XCTAssertNil(store.printer)
        store.unchoose("Something_else")
        XCTAssertNil(store.printer)
        store.unchoose(Self.label.name)
        XCTAssertEqual(store.printer?.name, Self.other.name)
    }
}
