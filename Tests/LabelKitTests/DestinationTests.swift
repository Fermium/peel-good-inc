import CCups
import Foundation
import Testing
@testable import LabelKit

/// Printers as libcups hands them over, damaged ones included (issue #29). Nothing here asks CUPS:
/// no destination is both undamaged and added to this Mac.
struct DestinationTests {
    private func withDestination(_ name: [UInt8]? = Array("Office".utf8), options: [([UInt8]?, [UInt8]?)] = [], count: Int32? = nil,
                                 _ body: (UnsafeMutablePointer<cups_dest_t>) throws -> Void) rethrows {
        func copy(_ bytes: [UInt8]?) -> UnsafeMutablePointer<CChar>? {
            bytes.flatMap { ($0 + [0]).withUnsafeBufferPointer { strdup(UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self)) } }
        }
        let array = options.isEmpty ? nil : UnsafeMutablePointer<cups_option_t>.allocate(capacity: options.count)
        for (i, option) in options.enumerated() {
            array![i] = cups_option_t(name: copy(option.0), value: copy(option.1))
        }
        var dest = cups_dest_t(name: copy(name), instance: nil, is_default: 1, num_options: count ?? Int32(options.count), options: array)
        defer {
            for i in options.indices { free(array![i].name); free(array![i].value) }
            array?.deallocate()
            free(dest.name)
        }
        try body(&dest)
    }

    private func utf8(_ name: String, _ value: String) -> ([UInt8]?, [UInt8]?) { (Array(name.utf8), Array(value.utf8)) }

    @Test func nullOptionNameKeepsThePrinter() throws {
        try withDestination(options: [utf8("printer-make-and-model", "Acme 4"), (nil, Array("x".utf8)), utf8("printer-state", "3"),
                                      utf8("printer-uri-supported", "ipp://localhost/printers/Office")]) { dest in
            #expect(Printers.options(of: dest.pointee).damaged, "libcups mustn't search these options")
            let printer = try #require(Printers.info(for: dest))
            #expect(printer.name == "Office" && printer.isDefault)
            #expect(printer.makeAndModel == "Acme 4" && printer.state == .idle, "the good options still count")
            #expect(printer.presets.isEmpty)
        }
    }

    @Test func nullValueCountsAsMissing() throws {
        try withDestination(options: [(Array("printer-make-and-model".utf8), nil), (Array("printer-uri-supported".utf8), nil),
                                      utf8("printer-state", "5")]) { dest in
            #expect(!Printers.options(of: dest.pointee).damaged)
            let printer = try #require(Printers.info(for: dest))
            #expect(printer.makeAndModel == "" && printer.state == .stopped)
        }
    }

    @Test func noOptionsGivesDefaults() throws {
        try withDestination { dest in
            let printer = try #require(Printers.info(for: dest))
            #expect(printer.name == "Office" && printer.makeAndModel == "" && printer.state == .unknown)
            #expect(printer.presets.isEmpty && !printer.isLabelPrinter)
        }
    }

    @Test(arguments: [Int32(5), -1]) func countWithoutAnArrayGivesDefaults(count: Int32) throws {
        try withDestination(count: count) { dest in
            #expect(Printers.options(of: dest.pointee).damaged)
            let printer = try #require(Printers.info(for: dest))
            #expect(printer.state == .unknown)
        }
    }

    @Test func noNameIsSkipped() {
        withDestination(nil, options: [utf8("printer-state", "3")]) { dest in
            #expect(Printers.info(for: dest) == nil)
        }
    }

    @Test func invalidUTF8IsRepaired() throws {
        let windows1252 = Array("Acme".utf8) + [0x92] + Array("s 4".utf8)
        try withDestination(windows1252, options: [(Array("printer-make-and-model".utf8), windows1252), (Array("printer-location".utf8), windows1252),
                                                   ([0x92], [0x92]), utf8("printer-state", "3")]) { dest in
            let printer = try #require(Printers.info(for: dest))
            #expect(printer.name == "Acme\u{FFFD}s 4" && printer.makeAndModel == "Acme\u{FFFD}s 4")
            #expect(printer.state == .idle)
        }
    }

    /// The crash: for a printer only seen on the network, `cupsCopyDestInfo` adds a temporary queue to the
    /// Mac and an option to the destination, which moves the array. Listing printers must do neither.
    @Test func printerSeenOnTheNetworkIsListedWithoutAddingIt() throws {
        try withDestination(options: [utf8("device-uri", "ipp://Nobody._ipp._tcp.invalid./"), utf8("printer-info", "Nobody"),
                                      utf8("printer-make-and-model", "Acme 4")]) { dest in
            let before = dest.pointee.options
            let printer = try #require(Printers.info(for: dest))
            #expect(printer.makeAndModel == "Acme 4" && printer.state == .unknown && printer.presets.isEmpty)
            #expect(dest.pointee.options == before && dest.pointee.num_options == 3)
        }
    }

    /// Issue #31: libcups returns the Bonjour printer in place of a saved queue with the same name.
    @Test func aSavedQueueWinsOverItsBonjourTwin() throws {
        try withDestination(options: [utf8("device-uri", "ipp://Office._ipp._tcp.local./"), utf8("printer-make-and-model", "Acme 4")]) { twin in
            try withDestination(options: [utf8("device-uri", "ipp://192.0.2.10/ipp/print"), utf8("printer-state", "3"),
                                          utf8("printer-uri-supported", "ipp://localhost/printers/Office")]) { queue in
                queue.pointee.is_default = 0
                #expect(Printers.preferringSaved([twin], saved: [queue]) == [queue])
                #expect(queue.pointee.is_default == 1, "the system default stays the default")
                #expect(Printers.preferringSaved([queue], saved: [queue]) == [queue])
                #expect(Printers.preferringSaved([twin], saved: []) == [twin], "never added")
            }
            try withDestination(Array("Other".utf8), options: [utf8("printer-uri-supported", "ipp://localhost/printers/Other")]) { other in
                #expect(Printers.preferringSaved([twin], saved: [other]) == [twin])
            }
        }
    }
}
