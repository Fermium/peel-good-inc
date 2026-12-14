import Foundation
import LabelKit
import PeelGoodCore
import XCTest

/// Brother tape printers among the app's printers: remembered once, offered, sized and cut as the rules say.
final class BrotherCoreTests: XCTestCase {
    let tape24 = Brother.Model.ptP750W.tape(widthMM: 24)!

    func testRemembersOnePrinterFromUSBAndNetwork() {
        let settings = AppSettings.memory()
        settings.remember(Brother.Profile(serial: "D5G936714", model: "PT-P750W", usbSerial: "000D5G936714", tape: tape24))
        let merged = settings.remember(Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "192.168.1.126"))
        XCTAssertEqual(settings.brotherPrinters.count, 1)
        XCTAssertEqual(merged.host, "192.168.1.126")
        XCTAssertEqual(merged.usbSerial, "000D5G936714")
        XCTAssertEqual(merged.tape, tape24)
        // A new DHCP address moves it; the name its settings and rules use stays.
        settings.remember(Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "192.168.1.140"))
        XCTAssertEqual(settings.brotherPrinters.first?.host, "192.168.1.140")
        XCTAssertEqual(settings.brotherPrinters.first?.printerName, "Brother_D5G936714")
        settings.forgetBrother(named: "Brother_D5G936714")
        XCTAssertTrue(settings.brotherPrinters.isEmpty)
    }

    func testATapePrinterIsOfferedAndUsesItsTape() throws {
        let settings = AppSettings.memory()
        settings.remember(Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "192.0.2.1", tape: tape24))
        let printers = settings.printers(cups: [])
        let resolver = PrinterResolver(printers: printers, settings: settings)
        let brother = try XCTUnwrap(resolver.eligible.first)
        XCTAssertEqual(brother.name, "Brother_D5G936714")
        XCTAssertEqual(resolver.defaultChoice?.source, .labelPrinter)
        let options = settings.options(for: brother)
        XCTAssertEqual(options.options.size.description, "24x50mm")
        XCTAssertEqual(options.options.dpi, 180)
        XCTAssertEqual(options.options.cut, .half)
        settings.setCut(.chain, for: brother.name)
        settings.setSize(LabelSize(parsing: "24x75mm")!, for: brother.name)
        XCTAssertEqual(settings.options(for: brother).options.cut, .chain)
        XCTAssertEqual(settings.options(for: brother).options.size.description, "24x75mm")
        XCTAssertNotNil(resolver.find("brother://192.0.2.1"))
    }

    func testARuleSetsTheCutAndNeverMovesASizeToAnotherPrinter() throws {
        var outcome = RuleOutcome()
        outcome.cut = .full
        outcome.size = "12x40mm"
        let data = try JSONEncoder().encode(outcome)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"cut\":\"full\""))
        let decoded = try JSONDecoder().decode(RuleOutcome.self, from: data)
        XCTAssertEqual(decoded.cut, .full)
        // 24 mm tape is loaded: the rule's 12 mm size is refused on this printer.
        let printer = Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "192.0.2.1", tape: tape24).printer()
        XCTAssertNil(printer.resolve(try XCTUnwrap(decoded.labelSize)))
    }
}
