import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LabelKit

// Issue #39: tape labels drawn on the whole tape, printed with Direct on a PT-P750W. The pages below stand in for
// the reported stickers: a landscape page as long as the label and as wide as the tape, drawn in millimetres.

@Suite struct TapeFitTests {
    let tape18 = Brother.Model.ptP750W.tape(widthMM: 18)!
    let tape9 = Brother.Model.ptP750W.tape(widthMM: 9)!

    /// A `length` × `width` mm page with black boxes at (x, y, w, h) mm, y from the top as in an SVG.
    func page(_ length: CGFloat, _ width: CGFloat, _ boxes: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> SourcePage {
        SourcePage(size: CGSize(width: length * mm, height: width * mm)) { ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            for (x, y, w, h) in boxes { ctx.fill(CGRect(x: x * mm, y: (width - y - h) * mm, width: w * mm, height: h * mm)) }
        }
    }

    func options(_ tape: Brother.Tape, length: Double) -> LabelOptions {
        var o = LabelOptions()
        o.size = .tape(tape, lengthMM: length, dpi: 180)
        o.dpi = 180
        o.fit = .direct
        o.crop = .none
        o.ink = .crisp
        return o
    }

    /// Ink the composer saw on the page, cut off by the label it made.
    func inkClip(_ label: ComposedLabel) -> Clip {
        Clip(drawn: label.crop.ink.applying(label.placement.transform), on: label.size.points)
    }

    func blackDots(_ b: GrayBitmap) -> Int { b.pixels.filter { $0 == 0 }.count }

    @Test func inkAtTheEndsMakesTheTapeLonger() throws {
        // The "cut on dashed lines" note starts 1 mm from the end; the printer leaves 2 mm blank at each end, so
        // the tape grows by 1 mm at each end.
        let label = try LabelComposer.compose(page(83.8, 18, [(1, 1.2, 2, 1.4), (40, 8, 2, 2), (80.8, 8, 2, 2)]), options(tape18, length: 83.8))
        #expect(label.size.tapeMM?.length == 85.8, "\(label.size)")
        #expect(label.scale == 1)
        #expect(inkClip(label).isEmpty, "\(inkClip(label))")
        #expect(label.bitmap.height == Int((85.8 / 25.4 * 180).rounded()) - 28)
        #expect(label.bitmap.width == 112)
        #expect(label.warnings.contains { $0.hasPrefix("Tape made 85.8 mm long") }, "\(label.warnings)")
        #expect(!label.warnings.contains { $0.contains("cut off") })
        // Three boxes of about 14 x 14 dots (the first 10 dots across).
        #expect(blackDots(label.bitmap) > 14 * 10 + 2 * 14 * 13, "\(blackDots(label.bitmap))")
    }

    @Test func inkOutsideTheBandMovesIntoIt() throws {
        // 18 mm tape prints 15.8 mm of it, from 1.1 mm in: a line 0.3 mm from the edge would be lost.
        let label = try LabelComposer.compose(page(82.4, 18, [(10, 0.3, 60, 0.4), (10, 9, 60, 2)]), options(tape18, length: 82.4))
        #expect(label.scale == 1)
        #expect(label.size.tapeMM?.length == 82.4)
        #expect(inkClip(label).isEmpty, "\(inkClip(label))")
        #expect(label.warnings.contains { $0.hasPrefix("Moved 0.8 mm across the tape") }, "\(label.warnings)")
    }

    @Test func inkWiderThanTheBandShrinksJustEnough() throws {
        let label = try LabelComposer.compose(page(82.4, 18, [(10, 0, 60, 18)]), options(tape18, length: 82.4))
        #expect(abs(label.scale - 112.0 / (18 / 25.4 * 180)) < 0.01, "\(label.scale)")
        #expect(inkClip(label).isEmpty, "\(inkClip(label))")
        #expect(label.warnings.contains { $0.hasPrefix("Shrunk to 87% so it fits the 15.8 mm that 18 mm tape prints on") }, "\(label.warnings)")
    }

    @Test func aDesignInsideTheBandPrintsAsDrawn() throws {
        // The iPad 10.9-inch stickers: 3 mm clear at the ends, ink inside the band.
        let label = try LabelComposer.compose(page(82.4, 18, [(3, 2.5, 76.4, 0.25), (3, 15, 76.4, 0.5), (40, 3, 0.25, 12)]), options(tape18, length: 82.4))
        #expect(label.size == options(tape18, length: 82.4).size)
        #expect(label.scale == 1)
        #expect(label.warnings.isEmpty, "\(label.warnings)")
        #expect(label.bitmap.height == Int((82.4 / 25.4 * 180).rounded()) - 28)
    }

    @Test func nineMillimetreTapeKeepsInkUpToTheBandEdges() throws {
        // 9 mm tape prints 50 dots (7.06 mm) from 0.97 mm in. Text and a divider run to 0.05 mm of the band's edges.
        let label = try LabelComposer.compose(page(85.8, 9, [(3, 1.02, 30, 0.6), (3, 7.38, 30, 0.6), (40, 1.02, 0.25, 6.96)]), options(tape9, length: 85.8))
        #expect(label.bitmap.width == 50)
        #expect(label.scale == 1)
        #expect(label.warnings.isEmpty, "\(label.warnings)")
        #expect(inkClip(label).isEmpty)
        // Both long edges of the band print.
        let b = label.bitmap
        #expect((0..<b.height).contains { b[0, $0] == 0 } && (0..<b.height).contains { b[49, $0] == 0 })
    }

    @Test func eachLabelCanBeAsLongAsItsPage() throws {
        var o = options(tape18, length: 50)
        o.tapeLengthFromPage = true
        let back = try LabelComposer.compose(page(102.5, 18, [(3, 5, 90, 8)]), o)
        let front = try LabelComposer.compose(page(85.8, 18, [(3, 5, 70, 8)]), o)
        #expect(back.size.tapeMM?.length == 102.5 && front.size.tapeMM?.length == 85.8)
        #expect(back.bitmap.height == Int((102.5 / 25.4 * 180).rounded()) - 28)
        // One PDF, a page each at its own length, comes back dot for dot: what the tape job is made from.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tape-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try LabelWriter.writePDF([front, back], size: o.size, to: url)
        let printed = try LabelRaster.bitmaps(pdf: url, dpi: 180)
        #expect(printed.map(\.height) == [front.bitmap.height, back.bitmap.height])
        #expect(zip(printed[1].pixels, back.bitmap.pixels).filter { $0 != $1 }.isEmpty)
        // Half cut between them, a cut at the end: the strip Brother_D5G936714 prints for front and back together.
        let job = [UInt8](Brother.job(printed, tape: tape18, cut: .half))
        #expect(job.count > 0)
    }

    @Test func aTwoDotQRThatScansIsOnlyACaution() throws {
        // 0.28 mm squares (2 dots at 180 dpi) scan on the PT-P750W: no "too small to scan" warning.
        let qr = codeImage("CIQRCodeGenerator", "https://nextlevelat.eu")
        let module = 2 * 25.4 / 180
        let side = CGFloat(qr.width) * module
        let page = SourcePage(size: CGSize(width: 102.5 * mm, height: 18 * mm)) { ctx in
            ctx.interpolationQuality = .none
            ctx.draw(qr, in: CGRect(x: 80 * mm, y: (9 - side / 2) * mm, width: side * mm, height: side * mm))
        }
        let label = try LabelComposer.compose(page, options(tape18, length: 102.5))
        let report = try #require(label.codeReports.first)
        #expect(abs(report.moduleDots - 2) < 0.1)
        #expect(label.missingCodes.isEmpty)
        #expect(report.severity == .caution)
        #expect(!label.reportableWarnings.contains { $0.contains("too small") }, "\(label.reportableWarnings)")
    }

    @Test func tooSmallCodesSuggestWhatTheTapeCanDo() {
        let placed = CGSize(width: 15.8 * mm, height: 50 * mm)
        #expect(CodeFit.bigger(need: 1.1, placed: placed, dpi: 180, what: "squares", tape: (18, 54), direct: false)
            == "Use 24 mm tape and a label at least 59 mm long")
        #expect(CodeFit.bigger(need: 1.5, placed: placed, dpi: 180, what: "squares", tape: (18, 54), direct: false)
            == "No tape is wide enough to print it that big: draw it bigger")
        #expect(CodeFit.bigger(need: 1.5, placed: placed, dpi: 180, what: "squares", tape: (18, 54), direct: true)
            == "Draw it at least 50% bigger, or raise the scale by as much")
        #expect(CodeFit.bigger(need: 1.5, placed: CGSize(width: 288, height: 432), dpi: 203, what: "squares", tape: nil, direct: false)
            == "Use a label of at least 6 × 9 in")
    }
}

@Suite struct QueuedBrotherTests {
    let direct = Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "ptouch-p750w786.local",
                                 tape: Brother.Model.ptP750W.tape(widthMM: 18)).printer()
    let airPrint = PrinterInfo(name: "Brother_PT_P750W", makeAndModel: "Brother PT-P750W-AirPrint", presets: [])

    @Test func theMacQueueOfADirectBrotherPointsToIt() throws {
        #expect(airPrint.queuedBrother == .ptP750W)
        #expect(direct.queuedBrother == nil)
        let note = try #require(airPrint.queuedBrotherNote(among: [airPrint, direct]))
        #expect(note.contains("can't half cut") && note.hasSuffix("Print on Brother_D5G936714 instead."), "\(note)")
        #expect(airPrint.queuedBrotherNote(among: [airPrint])?.contains("add-brother") == true)
        #expect(PrinterInfo(name: "Zebra", makeAndModel: "Zebra GX420t", presets: []).queuedBrotherNote(among: []) == nil)
    }

    @Test func aDryRunCanShowTapeThatIsntLoaded() throws {
        let nine = try #require(direct.withTape(for: LabelSize(parsing: "9x93.7mm")!))
        #expect(nine.tape.widthMM == 9)
        #expect(nine.printer.resolve(LabelSize(parsing: "9x93.7mm")!)?.description == "9x93.7mm")
        #expect(nine.printer.name == direct.name && nine.printer.brotherLinks == direct.brotherLinks)
        #expect(direct.withTape(for: LabelSize(parsing: "18x85.8mm")!) == nil, "the loaded tape takes it")
        #expect(direct.withTape(for: LabelSize(parsing: "50x85.8mm")!) == nil, "no such tape")
    }
}
