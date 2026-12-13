import Foundation
import Testing
@testable import LabelKit

/// Read-only checks on a real Brother on USB: run with PEELGOOD_HARDWARE=1. Nothing prints.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PEELGOOD_HARDWARE"] == "1"))
struct BrotherHardwareTests {
    @Test func answersStatusAgainAndAgain() throws {
        let found = try #require(Brother.usbPrinters().first { !$0.editorLite })
        for i in 0..<4 {
            let s = try Brother.status(.usb(id: found.id))
            print("status \(i): \(s.tapeDescription ?? "no tape"), problems \(s.problems)")
        }
    }
}

extension BrotherHardwareTests {
    @Test func answersInsideAPrintHold() throws {
        let printer = try Printers.brother(named: "brother://usb")
        let link = try Brother.route(printer.brotherLinks)
        let id = try #require(link.usbID)
        let port = Zebra.USBPort.named(id, vendor: Brother.vendorID)
        port.job.lock()
        defer { port.job.unlock() }
        let s = try port.whileOpen(within: 10) { try Brother.usbStatus(port, timeout: 3) }
        print("held status: \(s.tapeDescription ?? "none")")
    }
}
