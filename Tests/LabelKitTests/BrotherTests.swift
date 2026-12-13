import Foundation
import Testing
@testable import LabelKit

private func bytes(hex: String) -> [UInt8] {
    var out: [UInt8] = [], i = hex.startIndex
    while i < hex.endIndex {
        let j = hex.index(i, offsetBy: 2)
        out.append(UInt8(hex[i..<j], radix: 16)!)
        i = j
    }
    return out
}

/// The oracle's pattern (Oracle/brother_golden.py), in Peel Good's orientation: x across the tape, y along it.
/// ptouch's column is our row; its row r (first byte first) is our column printPins - 1 - r.
private func pattern(lines: Int, pins: Int) -> GrayBitmap {
    var b = GrayBitmap(width: pins, height: lines, pixels: [UInt8](repeating: 255, count: pins * lines))
    for y in 0..<lines {
        for x in 0..<pins {
            let c = y, r = pins - 1 - x
            let black: Bool
            if c >= lines * 2 / 3 { black = false } else if r < 5 && c < 10 { black = true } else { black = (c * 7 + r * 3) % 11 < 4 || c == r }
            if black { b[x, y] = 0 }
        }
    }
    return b
}

@Suite struct BrotherGoldenTests {
    @Test(arguments: BrotherGolden.cases.map(\.name))
    func matchesPtouchByteForByte(_ name: String) throws {
        let c = try #require(BrotherGolden.cases.first { $0.name == name })
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: Double(c.tapeMM)))
        let cut = try #require(Brother.Cut(parsing: c.cut))
        let job = [UInt8](Brother.job([pattern(lines: c.lines, pins: tape.printPins)], tape: tape, cut: cut, copies: c.copies))
        let expected = bytes(hex: c.hex)
        #expect(job.count == expected.count)
        if let i = job.indices.first(where: { $0 < expected.count && job[$0] != expected[$0] }) {
            Issue.record("first difference at byte \(i): \(String(format: "%02x", job[i])) instead of \(String(format: "%02x", expected[i]))")
        }
    }
}

@Suite struct BrotherTests {
    /// Read from this repo's PT-P750W over USB with `ESC i S`: 24 mm laminated tape, black on white, no errors.
    static let p750wStatus = bytes(hex: "80204230683004000000180100000040000000000000000001080000000000000000")

    @Test func readsTheStatusBlock() throws {
        let s = try #require(Brother.Status(Self.p750wStatus))
        #expect(Brother.Model.status(code: s.model) == .ptP750W)
        #expect(s.problems.isEmpty)
        #expect(s.kind == .reply)
        #expect(s.tapeDescription == "24 mm black on white")
        #expect(Brother.Model.ptP750W.tape(statusWidth: s.mediaWidth)?.printPins == 128)
    }

    @Test func namesWhatStopsIt() throws {
        var raw = Self.p750wStatus
        raw[9] = 0x10
        #expect(Brother.Status(raw)?.problems == ["its cover is open"])
        raw[9] = 0; raw[10] = 0; raw[11] = 0
        #expect(Brother.Status(raw)?.problems == ["there's no tape in it"])
        #expect(Brother.Status(Array(raw.prefix(20))) == nil)
    }

    @Test func findsBlocksBackToBack() {
        let two = [0x00, 0x00] + Self.p750wStatus + Self.p750wStatus
        #expect(Brother.Status.all(in: two).count == 2)
    }

    @Test func cutsAsAsked() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 12))
        let page = GrayBitmap(width: 70, height: 3, pixels: [UInt8](repeating: 255, count: 210))
        func settings(_ cut: Brother.Cut) -> (mode: UInt8, advanced: UInt8, pageCut: Bool) {
            let job = [UInt8](Brother.job([page], tape: tape, cut: cut))
            let m = job.indices.first { job[$0] == 0x1B && job[$0 + 1] == 0x69 && job[$0 + 2] == 0x4D }!
            let k = job.indices.first { job[$0] == 0x1B && job[$0 + 1] == 0x69 && job[$0 + 2] == 0x4B }!
            let a = job.indices.contains { job[$0] == 0x1B && job[$0 + 1] == 0x69 && job[$0 + 2] == 0x41 }
            return (job[m + 3], job[k + 3], a)
        }
        #expect(settings(.full) == (0x40, 0x08, true))
        #expect(settings(.half) == (0x00, 0x0C, false))
        #expect(settings(.chain) == (0x40, 0x00, true))
    }

    @Test func endsEveryLabelAndTheJob() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 24))
        let page = GrayBitmap(width: 128, height: 2, pixels: [UInt8](repeating: 255, count: 256))
        let job = [UInt8](Brother.job([page, page], tape: tape, copies: 2))
        // Two blank lines, then the page's end: print for the first three, print and feed for the last.
        #expect((0..<(job.count - 2)).filter { job[$0] == 0x5A && job[$0 + 1] == 0x5A && job[$0 + 2] == 0x0C }.count == 3)
        #expect(job.last == 0x1A)
        #expect(job.prefix(200).allSatisfy { $0 == 0 })
        #expect(Array(job[200..<202]) == [0x1B, 0x40])
    }

    @Test func centresANarrowBitmap() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 24))
        // One black column in the middle of a 64 dot wide bitmap lands in the middle of the head.
        var page = GrayBitmap(width: 64, height: 1, pixels: [UInt8](repeating: 255, count: 64))
        page[31, 0] = 0
        let job = [UInt8](Brother.job([page], tape: tape))
        let g = try #require(job.lastIndex(of: 0x47))
        let packed = Array(job[(g + 3)..<(g + 3 + Int(job[g + 1]))])
        var line: [UInt8] = []
        var i = 0
        while i < packed.count {
            let h = Int8(bitPattern: packed[i])
            if h >= 0 { line += packed[(i + 1)...(i + 1 + Int(h))]; i += Int(h) + 2 } else { line += Array(repeating: packed[i + 1], count: 1 - Int(h)); i += 2 }
        }
        #expect(line.count == 16)
        let pin = line.enumerated().flatMap { b in (0..<8).filter { b.element & (0x80 >> $0) != 0 }.map { b.offset * 8 + $0 } }
        #expect(pin == [64])
    }

    @Test func packBitsRoundTrips() {
        let samples: [[UInt8]] = [[], [7], [0, 0, 0], [1, 2, 3], Array(repeating: 9, count: 300), (0..<300).map { UInt8($0 % 7) }]
        for s in samples {
            let packed = Brother.packBits(s)
            var out: [UInt8] = [], i = 0
            while i < packed.count {
                let h = Int8(bitPattern: packed[i])
                if h >= 0 { out += packed[(i + 1)...(i + 1 + Int(h))]; i += Int(h) + 2 } else { out += Array(repeating: packed[i + 1], count: 1 - Int(h)); i += 2 }
            }
            #expect(out == s)
        }
    }

    @Test func parsesCuts() {
        #expect(Brother.Cut(parsing: "Half") == .half)
        #expect(Brother.Cut(parsing: "full-cut") == .full)
        #expect(Brother.Cut(parsing: "chain") == .chain)
        #expect(Brother.Cut(parsing: "sideways") == nil)
    }
}

@Suite struct TapeSizeTests {
    let tape24 = Brother.Model.ptP750W.tape(widthMM: 24)!
    let tape12 = Brother.Model.ptP750W.tape(widthMM: 12)!

    func printer(_ tape: Brother.Tape?) -> PrinterInfo {
        var p = Brother.Profile(serial: "D5G936714", model: "PT-P750W", usbSerial: "000D5G936714", tape: tape).printer()
        p.brotherUSBAttached = true
        return p
    }

    @Test func composesOnThePrintableDots() {
        let size = LabelSize.tape(tape24, lengthMM: 50, dpi: 180)
        #expect(Int((size.width * 180).rounded()) == 128)
        // 50 mm of tape, less 14 dots of feed at each end.
        #expect(Int((size.height * 180).rounded()) == Int((50 / 25.4 * 180).rounded()) - 28)
        #expect(size.description == "24x50mm")
        #expect(size.primary == "24 × 50 mm tape")
        #expect(size.tapeMM?.width == 24)
    }

    @Test func takesSizesNamedByTheTape() throws {
        let p = printer(tape24)
        #expect(p.isTapePrinter && p.isLabelPrinter)
        #expect(p.resolve(LabelSize(parsing: "24x50mm")!)?.description == "24x50mm")
        #expect(p.resolve(LabelSize(parsing: "50x24mm")!)?.description == "24x50mm")
        // Saved sizes round-trip through their description.
        let saved = try #require(p.resolve(LabelSize(parsing: "24x75mm")!))
        #expect(p.resolve(LabelSize(parsing: saved.description)!) == saved)
        // Another tape width, 4x6 and lengths out of range are refused.
        #expect(p.resolve(LabelSize(parsing: "12x50mm")!) == nil)
        #expect(p.resolve(.fourBySix) == nil)
        #expect(p.resolve(LabelSize(parsing: "24x10mm")!) == nil)
        #expect(p.resolve(LabelSize(parsing: "24x1200mm")!) == nil)
    }

    @Test func offersLengthsOnTheLoadedTape() {
        let p = printer(tape12)
        #expect(p.defaultSize.description == "12x50mm")
        #expect(p.menuSizes.map(\.description).first == "12x25mm")
        #expect(SizeCatalog.entries(for: p).allSatisfy { $0.isSupported && $0.size.tapeMM?.width == 12 })
        // Without a known tape there's nothing to print on.
        #expect(printer(nil).menuSizes.isEmpty)
        #expect(printer(nil).resolve(LabelSize(parsing: "24x50mm")!) == nil)
    }

    @Test func statusDecidesTheTape() {
        let profile = Brother.Profile(serial: "D5G936714", model: "PT-P750W", tape: tape24, tapeText: "24 mm black on white")
        var raw = BrotherTests.p750wStatus
        raw[10] = 12
        let now = profile.printer(status: Brother.Status(raw))
        #expect(now.tape == tape12)
        #expect(now.state == .idle)
        // Not answering: the tape it last reported.
        #expect(profile.printer().tape == tape24)
        #expect(profile.printer().tapeText == "24 mm black on white")
    }

    @Test func matchesUSBAndNetworkSerials() {
        let p = Brother.Profile(serial: "D5G936714", model: "PT-P750W", usbSerial: "000D5G936714")
        #expect(p.isSame(serial: "D5G936714"))
        #expect(p.isSame(serial: "000D5G936714"))
        #expect(!p.isSame(serial: "D5G936715"))
        #expect(!p.isSame(serial: ""))
    }

    @Test func namesPrintersByAddress() {
        #expect(Printers.brotherLink("brother://192.168.1.60") == .network("192.168.1.60"))
        #expect(Printers.brotherLink("brother://usb/000D5G936714") == .usb(id: "000D5G936714"))
        #expect(Printers.brotherLink("zebra://192.168.1.60") == nil)
    }
}

@Suite struct SNMPTests {
    @Test func encodesAGetRequest() {
        // net-snmp's snmpget -v2c -c public for sysDescr.0 with request ID 0x1234.
        let expected: [UInt8] = [0x30, 0x27, 0x02, 0x01, 0x01, 0x04, 0x06] + Array("public".utf8)
            + [0xA0, 0x1A, 0x02, 0x02, 0x12, 0x34, 0x02, 0x01, 0x00, 0x02, 0x01, 0x00, 0x30, 0x0E, 0x30, 0x0C,
               0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x01, 0x00, 0x05, 0x00]
        #expect(SNMP.message(community: "public", requestID: 0x1234, oids: ["1.3.6.1.2.1.1.1.0"]) == expected)
    }

    @Test func encodesBigOIDArcs() {
        #expect(SNMP.encodeOID("1.3.6.1.4.1.2435.3.3.9.1.6.1.0") == [0x06, 0x0E, 0x2B, 0x06, 0x01, 0x04, 0x01, 0x93, 0x03, 0x03, 0x03, 0x09, 0x01, 0x06, 0x01, 0x00])
        #expect(SNMP.decodeOID([0x2B, 0x06, 0x01, 0x04, 0x01, 0x93, 0x03, 0x03][...]) == "1.3.6.1.4.1.2435.3")
    }

    @Test func readsAResponse() {
        let status = BrotherTests.p750wStatus
        let oid = SNMP.encodeOID(Brother.OID.status), counter = SNMP.encodeOID(Brother.OID.labelCounter)
        let vb1 = SNMP.tlv(0x30, oid + SNMP.tlv(0x04, status))
        let vb2 = SNMP.tlv(0x30, counter + SNMP.tlv(0x41, [0x01, 0x01]))
        let vb3 = SNMP.tlv(0x30, SNMP.encodeOID("1.3.6.1.2.1.1.1.0") + [0x81, 0x00])
        let pdu = SNMP.tlv(0xA2, SNMP.integer(77) + SNMP.integer(0) + SNMP.integer(0) + SNMP.tlv(0x30, vb1 + vb2 + vb3))
        let reply = SNMP.tlv(0x30, SNMP.integer(1) + SNMP.tlv(0x04, Array("public".utf8)) + pdu)
        let values = SNMP.parseResponse(reply, requestID: 77)
        #expect(values?[Brother.OID.status]?.bytes == status)
        #expect(values?[Brother.OID.labelCounter]?.number == 257)
        #expect(values?["1.3.6.1.2.1.1.1.0"] == .missing)
        #expect(SNMP.parseResponse(reply, requestID: 78) == nil)
        #expect(SNMP.integer(-1) == [0x02, 0x01, 0xFF])
        #expect(SNMP.integer(128) == [0x02, 0x02, 0x00, 0x80])
    }
}
