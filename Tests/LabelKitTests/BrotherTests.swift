import CoreGraphics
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
    /// ptouch's jobs, and PTouchKit's for the PT-P710BT (ptouch sends it ESC i A, which its manual says it lacks).
    static let all = BrotherGolden.cases + BrotherGolden.ptouchKitCases + BrotherGolden.labelprinterkitCases

    @Test(arguments: Self.all.map(\.name))
    func matchesTheOracleByteForByte(_ name: String) throws {
        let c = try #require(Self.all.first { $0.name == name })
        let model = try #require(Brother.Model.named(c.model))
        let tape = try #require(model.tape(widthMM: Double(c.tapeMM)))
        let cut = try #require(Brother.Cut(parsing: c.cut))
        let job = [UInt8](Brother.job([pattern(lines: c.lines, pins: tape.printPins)], tape: tape, model: model, cut: cut, copies: c.copies))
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
        let two: [UInt8] = [0x00, 0x00] + Self.p750wStatus + Self.p750wStatus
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
        // No cut: no auto cut, no half cut, no cut every n labels; the strip still feeds out past the cutter.
        #expect(settings(.noCut) == (0x00, 0x08, false))
    }

    @Test func leavesTheStripUncutInEveryDialect() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 12))
        let page = GrayBitmap(width: 70, height: 3, pixels: [UInt8](repeating: 255, count: 210))
        for model in [Brother.Model.ptP750W, .ptP710BT, .ptE500] {
            let job = [UInt8](Brother.job([page, page], tape: tape, model: model, cut: .noCut))
            func commands(_ c: UInt8) -> [Int] { job.indices.filter { $0 + 3 < job.count && job[$0] == 0x1B && job[$0 + 1] == 0x69 && job[$0 + 2] == c } }
            #expect(commands(0x4D).count == 2, "\(model.name): a mode per label")
            #expect(commands(0x4D).allSatisfy { job[$0 + 3] == 0x00 }, "\(model.name): auto cut off")
            #expect(commands(0x4B).allSatisfy { job[$0 + 3] & 0x04 == 0 }, "\(model.name): half cut off")
            #expect(commands(0x41).isEmpty, "\(model.name): no cut every n labels")
            // The ESC i z print information is sent once per page, not twice on the first as when cutting.
            #expect(commands(0x7A).count == 2, "\(model.name)")
        }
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
        let pin: [Int] = line.enumerated().flatMap { (b: (offset: Int, element: UInt8)) -> [Int] in
            (0..<8).filter { (bit: Int) -> Bool in b.element & (UInt8(0x80) >> UInt8(bit)) != 0 }.map { b.offset * 8 + $0 }
        }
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
        #expect(Brother.Cut(parsing: "none") == .noCut)
        #expect(Brother.Cut(rawValue: "none") == .noCut)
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

/// Davide's first test print lost the end of "40 mm": the test file's text ran past its own 50 mm page. These
/// check the other suspects, so ink up to a page's edge reaches the tape: the composed length, the feed at each
/// end, and the centring on the printable pins.
@Suite struct TapeEdgeTests {
    /// A 50 × 18 mm landscape page with a 1 mm black bar along each edge.
    func edgePage() throws -> SourcePage {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tape-edge-\(UUID().uuidString).pdf")
        let mm = 72 / 25.4
        var box = CGRect(x: 0, y: 0, width: 50 * mm, height: 18 * mm)
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 0, alpha: 1)
        pdf.fill(CGRect(x: 0, y: 0, width: 1 * mm, height: box.height))
        pdf.fill(CGRect(x: box.width - 1 * mm, y: 0, width: 1 * mm, height: box.height))
        pdf.fill(CGRect(x: 0, y: 0, width: box.width, height: 1 * mm))
        pdf.fill(CGRect(x: 0, y: box.height - 1 * mm, width: box.width, height: 1 * mm))
        pdf.endPDFPage()
        pdf.closePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        return try #require(try DocumentLoader.load(url).first)
    }

    /// Raster lines of the first page, unpacked: 16 bytes each.
    func lines(_ job: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = [], i = 202
        while i < job.count {
            switch job[i] {
            case 0x1B: i += [0x61: 4, 0x7A: 13, 0x4D: 4, 0x41: 4, 0x4B: 4, 0x64: 5][job[i + 2]] ?? 2
            case 0x4D: i += 2
            case 0x5A: out.append([UInt8](repeating: 0, count: 16)); i += 1
            case 0x47:
                let n = Int(job[i + 1]) | Int(job[i + 2]) << 8
                var line: [UInt8] = [], j = i + 3
                while j < i + 3 + n {
                    let h = Int8(bitPattern: job[j])
                    if h >= 0 { line += job[(j + 1)...(j + 1 + Int(h))]; j += Int(h) + 2 } else { line += Array(repeating: job[j + 1], count: 1 - Int(h)); j += 2 }
                }
                out.append(line)
                i += 3 + n
            default: return out
            }
        }
        return out
    }

    @Test func inkAtThePageEdgesReachesTheTape() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 24))
        var o = LabelOptions()
        o.size = .tape(tape, lengthMM: 50, dpi: 180)
        o.dpi = 180
        o.fit = .fitPage
        let label = try LabelComposer.compose(try edgePage(), o)
        #expect(label.clip.isEmpty, "clipped \(label.clip)")
        let rows = lines([UInt8](Brother.job([label.bitmap], tape: tape)))
        // 50 mm of tape: the lines plus 14 dots of feed at each end.
        #expect(rows.count + 2 * Brother.Model.ptP750W.marginDots == Int((50 / 25.4 * 180).rounded()))
        func inked(_ r: [UInt8]) -> Bool { r.contains { $0 != 0 } }
        let first = try #require(rows.firstIndex(where: inked)), last = try #require(rows.lastIndex(where: inked))
        // Fit page shrinks the page a little to the printable 18 mm, so the bars sit near the ends, not cut off.
        #expect(first <= 20 && last >= rows.count - 21, "ink runs from line \(first) to \(last) of \(rows.count)")
        // Across the tape the bars sit on the printable pins, centred: the length limits the scale, so a little
        // room is left on each side, the same on both.
        let pins: [Int] = rows.flatMap { (r: [UInt8]) -> [Int] in (0..<128).filter { (pin: Int) -> Bool in r[pin / 8] & (UInt8(0x80) >> UInt8(pin % 8)) != 0 } }
        let low = try #require(pins.min()), high = try #require(pins.max())
        #expect(abs(low - (127 - high)) <= 1, "pins \(low) to \(high)")
        #expect(low <= 12, "pins \(low) to \(high)")
    }

    /// Davide's test label printed without the gray ramp the preview showed: the tape pattern had none. Now it
    /// carries one drawn as dots, so it prints as a ramp in Crisp, the test label's ink.
    @Test func theTapeTestLabelPrintsAGrayRamp() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 24))
        var o = LabelOptions()
        o.size = .tape(tape, lengthMM: 50, dpi: 180)
        o.dpi = 180
        TestLabel.pattern.adjust(&o)
        #expect(o.ink == .crisp)
        let label = try LabelComposer.compose(TestLabel.pattern.page(size: o.size, title: "Brother PT-P750W, 24 × 50 mm tape"), o)
        // As the tape reads: along it left to right, its top edge up.
        let tapeView = label.bitmap.rotatedCounterClockwise()
        let dotsPerMM = 180 / 25.4, height = Double(tapeView.height) / dotsPerMM
        // The ramp is 4.2 to 7.2 mm above the bottom edge; read the middle millimetre.
        let rows = Int(((height - 6.2) * dotsPerMM).rounded())...Int(((height - 5.2) * dotsPerMM).rounded())
        let length = Double(tapeView.width) / dotsPerMM, cellMM = (length - 5) / 10
        let coverage: [Double] = (0..<10).map { i in
            let from = Int(((2.5 + cellMM * (Double(i) + 0.2)) * dotsPerMM).rounded())
            let to = Int(((2.5 + cellMM * (Double(i) + 0.8)) * dotsPerMM).rounded())
            var black = 0, all = 0
            for y in rows { for x in from..<to { all += 1; if tapeView[x, y] < 128 { black += 1 } } }
            return Double(black) / Double(all)
        }
        #expect(coverage.first! < 0.1 && coverage.last! > 0.9, "coverage \(coverage)")
        #expect(zip(coverage, coverage.dropFirst()).allSatisfy { $0 <= $1 + 0.02 }, "coverage \(coverage)")
        #expect(coverage.filter { (0.1...0.9).contains($0) }.count >= 6, "coverage \(coverage)")
    }

    @Test func theTapeTestLabelKeepsItsBorder() throws {
        let tape = try #require(Brother.Model.ptP750W.tape(widthMM: 24))
        var o = LabelOptions()
        o.size = .tape(tape, lengthMM: 50, dpi: 180)
        o.dpi = 180
        TestLabel.pattern.adjust(&o)
        let label = try LabelComposer.compose(TestLabel.pattern.page(size: o.size, title: "Brother PT-P750W, 24 × 50 mm tape"), o)
        #expect(label.clip.isEmpty)
        let rows = lines([UInt8](Brother.job([label.bitmap], tape: tape)))
        func inked(_ r: [UInt8]) -> Bool { r.contains { $0 != 0 } }
        // The border 1 mm in: about 7 dots from each end and each side.
        let first = try #require(rows.firstIndex(where: inked)), last = try #require(rows.lastIndex(where: inked))
        #expect((5...9).contains(first) && (5...9).contains(rows.count - 1 - last), "border at lines \(first) and \(last) of \(rows.count)")
        let pins: [Int] = rows.flatMap { (r: [UInt8]) -> [Int] in (0..<128).filter { (pin: Int) -> Bool in r[pin / 8] & (UInt8(0x80) >> UInt8(pin % 8)) != 0 } }
        #expect((5...9).contains(pins.min() ?? 0) && (118...122).contains(pins.max() ?? 0), "border at pins \(pins.min() ?? -1) and \(pins.max() ?? -1)")
    }
}

@Suite struct PreviewRotationTests {
    @Test func turnsCounterClockwise() {
        // 2 wide, 3 high: a, b / c, d / e, f.
        let b = GrayBitmap(width: 2, height: 3, pixels: [1, 2, 3, 4, 5, 6])
        let r = b.rotatedCounterClockwise()
        #expect(r.width == 3 && r.height == 2)
        // The right column becomes the top row, the top row the left column.
        #expect(r.pixels == [2, 4, 6, 1, 3, 5])
    }
}

@Suite struct BrotherModelTests {
    @Test func findsModelsByProductIDAndName() {
        #expect(Brother.Model.usb(product: 0x2060)?.name == "PT-E550W")
        #expect(Brother.Model.usb(product: 0x20AF)?.name == "PT-P710BT")
        #expect(Brother.Model.usb(product: 0x2085)?.name == "PT-P900W")
        #expect(Brother.Model.usb(product: 0x20C7)?.name == "PT-P910BT")
        #expect(Brother.Model.usb(product: 0x2061)?.dialect == .labelprinterkit)
        #expect(Brother.Model.editorLite(product: 0x2064)?.name == "PT-P700")
        #expect(Brother.Model.usb(product: 0x205E)?.halfCut == false)
        #expect(Brother.Model.usb(product: 0x205F)?.name == "PT-E500")
        // The longest name wins: PT-P900W isn't PT-P900.
        #expect(Brother.Model.named("Brother PT-P900W")?.name == "PT-P900W")
        #expect(Brother.Model.named("MFG:Brother;CMD:PJL;MDL:PT-P900;")?.name == "PT-P900")
        #expect(Brother.Model.named("Brother PT-P750W")?.tested == true)
        #expect(Brother.Model.all.filter(\.tested).map(\.name) == ["PT-P750W"])
    }

    @Test func theP900SeriesUsesItsOwnHead() throws {
        let model = Brother.Model.ptP900W
        #expect(model.marginDots == 28)
        let tape = try #require(model.tape(widthMM: 36))
        #expect(tape.printPins == 454)
        let size = LabelSize.tape(tape, lengthMM: 50, dpi: model.dpi)
        #expect(Int((size.width * model.dpi).rounded()) == 454)
        #expect(size.description == "36x50mm")
        // The same 2 mm of feed at each end as on the 180 dpi models.
        #expect(Int((size.height * model.dpi).rounded()) + 2 * model.marginDots == Int((50 / 25.4 * model.dpi).rounded()))
        // 70 bytes a raster line.
        let page = GrayBitmap(width: 454, height: 1, pixels: [UInt8](repeating: 0, count: 454))
        let job = [UInt8](Brother.job([page], tape: tape, model: model))
        let g = try #require(job.firstIndex(of: 0x47))
        var line: [UInt8] = [], i = g + 3
        while i < g + 3 + Int(job[g + 1]) {
            let h = Int8(bitPattern: job[i])
            if h >= 0 { line += job[(i + 1)...(i + 1 + Int(h))]; i += Int(h) + 2 } else { line += Array(repeating: job[i + 1], count: 1 - Int(h)); i += 2 }
        }
        #expect(line.count == 70)
    }

    @Test func theP710BTNeverHalfCuts() throws {
        let tape = try #require(Brother.Model.ptP710BT.tape(widthMM: 12))
        let page = GrayBitmap(width: 70, height: 2, pixels: [UInt8](repeating: 255, count: 140))
        let job = [UInt8](Brother.job([page], tape: tape, model: .ptP710BT, cut: .half))
        let k = try #require(job.indices.first { job[$0] == 0x1B && job[$0 + 1] == 0x69 && job[$0 + 2] == 0x4B })
        #expect(job[k + 3] & 0x04 == 0)
        #expect(!job.indices.contains { job[$0] == 0x1B && job[$0 + 1] == 0x69 && job[$0 + 2] == 0x41 })
    }
}

@Suite struct PrinterJobQueueTests {
    /// Two jobs for one printer on the network go one after the other, Zebra or Brother: they share the lock.
    @Test func jobsForOneAddressWaitTheirTurn() async throws {
        final class Log: @unchecked Sendable { var inside = 0, most = 0; let lock = NSLock() }
        let log = Log()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    _ = try? Zebra.holding(.network("192.0.2.9")) { _ in
                        log.lock.withLock { log.inside += 1; log.most = max(log.most, log.inside) }
                        Thread.sleep(forTimeInterval: 0.1)
                        log.lock.withLock { log.inside -= 1 }
                    }
                }
            }
        }
        #expect(log.most == 1)
        #expect(Zebra.networkJob("Printer.local") === Zebra.networkJob("printer.local"))
    }
}
