import FermiumAPI
import LabelKit
@testable import PeelGoodApp
import PeelGoodCore
import XCTest

/// add_brother_printer and its HTTP and CLI twins: the Add Brother Printer sheet's profile and serial matching.
@MainActor
final class AddBrotherTests: XCTestCase {
    let tape24 = Brother.Model.ptP750W.tape(widthMM: 24)!

    func makeConfig() -> (AppConfigurator, Store) {
        let settings = AppSettings.memory()
        let store = Store(settings: settings, list: { s, _ in s.printers(cups: []) })
        return (AppConfigurator(store: store, rules: RuleEngine(fileURL: nil), folders: .inMemory()), store)
    }

    func testUSBThenNetworkIsOnePrinter() async throws {
        let (config, store) = makeConfig()
        let attached = [Brother.Attached(id: "000D5G936714", model: .ptP750W, editorLite: false)]
        let describe: AppConfigurator.BrotherDescriber = { link in
            switch link {
            case .usb(let id): Brother.Profile(serial: "D5G936714", model: "PT-P750W", usbSerial: id, tape: self.tape24, tapeText: "24 mm black on white")
            case .network(let host): Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: host, tape: self.tape24)
            }
        }
        let first = try await config.addBrother("usb", describe: describe, attached: { attached })
        XCTAssertEqual(first["name"] as? String, "Brother_D5G936714")
        XCTAssertEqual(first["usb"] as? String, "000D5G936714")
        let second = try await config.addBrother(" 192.168.1.126 ", describe: describe, attached: { attached })
        XCTAssertEqual(second["host"] as? String, "192.168.1.126")
        XCTAssertEqual(second["usb"] as? String, "000D5G936714")
        XCTAssertEqual(second["tested"] as? Bool, true)
        XCTAssertEqual(store.settings.brotherPrinters.count, 1)
        XCTAssertEqual(try config.removeBrother("D5G936714"), "Removed Brother PT-P750W (Brother_D5G936714). The printer isn't changed.")
        XCTAssertTrue(store.settings.brotherPrinters.isEmpty)
    }

    func testUSBTargetsAreChecked() throws {
        let p750 = Brother.Attached(id: "A", model: .ptP750W, editorLite: false)
        XCTAssertEqual(try AppConfigurator.brotherLink("USB", attached: [p750]), .usb(id: "A"))
        XCTAssertEqual(try AppConfigurator.brotherLink("ptouch-p750w.lan", attached: []), .network("ptouch-p750w.lan"))
        func code(_ target: String, _ attached: [Brother.Attached]) -> String? {
            do { _ = try AppConfigurator.brotherLink(target, attached: attached); return nil } catch let e as APIError { return e.code } catch { return "other" }
        }
        XCTAssertEqual(code("usb", []), "printer_not_found")
        XCTAssertEqual(code("usb", [Brother.Attached(id: "editor-lite", model: .ptP750W, editorLite: true)]), "editor_lite")
        XCTAssertEqual(code("usb", [p750, Brother.Attached(id: "B", model: .ptE550W, editorLite: false)]), "several_printers")
        XCTAssertEqual(code("usb/C", [p750]), "printer_not_found")
        XCTAssertEqual(code("  ", [p750]), "invalid_target")
    }

    func testAPrinterThatDoesntAnswerIsNotAdded() async {
        let (config, store) = makeConfig()
        do {
            _ = try await config.addBrother("192.0.2.1", describe: { _ in throw Brother.Failed("192.0.2.1 didn't answer") }, attached: { [] })
            XCTFail("added a printer that didn't answer")
        } catch let e as APIError {
            XCTAssertEqual(e.code, "printer_not_reachable")
            XCTAssertEqual(e.message, "192.0.2.1 didn't answer.")
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertTrue(store.settings.brotherPrinters.isEmpty)
        XCTAssertThrowsError(try config.removeBrother("Brother_nobody"))
    }
}
