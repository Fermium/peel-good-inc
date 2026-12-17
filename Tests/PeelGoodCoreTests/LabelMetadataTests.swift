import Foundation
import LabelKit
@testable import PeelGoodCore
import XCTest

/// Peel Good label metadata (docs/label-print-metadata.md): read from the sample files in Fixtures/LabelMetadata
/// (scripts/make-label-metadata-fixtures.py writes them), and applied as the spec says. Nothing prints.
final class LabelMetadataTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/LabelMetadata")
    func fixture(_ name: String) -> URL { Self.fixtures.appendingPathComponent(name) }
    func read(_ name: String) -> LabelMetadataReading { LabelMetadataReader.read(fixture(name)) }

    static let full = LabelMetadata(version: "1.0", media: .tape, width: 18, length: 82.4, band: 15.8, ends: 3, dpi: 180,
                                    heads: ["pt-128-180", "pt-560-360"], cut: .half, ink: .crisp, cutoff: 50, fit: .direct,
                                    orientation: .along, colours: "black-on-white",
                                    codes: [.init(format: "QRCode", text: "https://nextlevelat.eu")], source: "Millet labels; demo000u; rev 3")

    /// A PT-P750W reached directly, with `tape` mm tape loaded.
    func brother(_ tape: Double = 18) -> PrinterInfo {
        Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "192.0.2.1", tape: Brother.Model.ptP750W.tape(widthMM: tape)!).printer()
    }

    let zebra = PrinterInfo(name: "Zebra", makeAndModel: "Zebra ZD421", presets: [.fourBySix], customMin: LabelSize(width: 0.5, height: 0.25),
                            customMax: LabelSize(width: 4.1, height: 39), dpi: 203)

    // MARK: Reading

    func testReadsTheWholeRecordFromEachFileType() {
        for (name, carrier) in [("tape-18mm.svg", "SVG metadata"), ("tape-18mm.pdf", "PDF XMP"), ("tape-18mm-180dpi.png", "PNG iTXt LabelPrint"),
                                ("xmp-seq.pdf", "PDF XMP")] {
            let r = read(name)
            XCTAssertEqual(r.record, Self.full, name)
            XCTAssertEqual(r.carrier, carrier, name)
            XCTAssertEqual(r.notes, [], name)
            XCTAssertEqual(r.unknownFields, [], name)
        }
        XCTAssertEqual(read("tape-18mm-180dpi.png").imageDPI, 180)
        XCTAssertEqual(read("tape-18mm-360dpi.png").imageDPI, 360)
    }

    func testMinimalRecords() {
        let minimal = LabelMetadata(version: "1.0", media: .tape, width: 12)
        XCTAssertEqual(read("minimal-12mm.svg").record, minimal)
        XCTAssertEqual(read("minimal-12mm.pdf").record, minimal)
        XCTAssertEqual(read("minimal-12mm.pdf").carrier, "PDF info /LabelPrint")
        XCTAssertEqual(read("minimal-12mm.png").record, minimal, "a compressed iTXt chunk")
    }

    func testFilesWithoutARecord() {
        for name in ["no-metadata.svg", "no-metadata.pdf", "no-metadata.png"] {
            let r = read(name)
            XCTAssertNil(r.record, name)
            XCTAssertFalse(r.found, name)
            XCTAssertEqual(r.notes, [], name)
        }
        XCTAssertNil(try FileSettings.read([fixture("no-metadata.pdf")]), "nothing to apply")
    }

    func testPartialRecord() {
        let r = read("partial.svg")
        XCTAssertEqual(r.record, LabelMetadata(version: "1.1", cut: .full, ink: .photo), "1.1 reads as 1.x")
        let settings = try! XCTUnwrap(FileSettings.read([fixture("partial.svg")]))
        let o = settings.overrides(on: brother()).overrides
        XCTAssertNil(o.size, "no width, no size")
        XCTAssertEqual(o.cut, .full)
        XCTAssertEqual(o.ink, "photo")
        XCTAssertNil(o.fit)
    }

    func testBadValuesAreIgnoredOneByOne() {
        let r = read("bad-values.svg")
        XCTAssertEqual(r.record, LabelMetadata(version: "1.0", media: .tape, ink: .crisp, orientation: .along), "CRISP reads as crisp")
        XCTAssertEqual(r.notes.count, 3)
        XCTAssertTrue(r.notes[0].contains("width \"18mm\""), r.notes[0])
        XCTAssertTrue(r.notes[1].contains("cut \"sideways\""), r.notes[1])
        XCTAssertTrue(r.notes[2].contains("cutoff \"150\""), r.notes[2])
        XCTAssertEqual(r.unknownFields, ["sparkle"])
    }

    func testUnusableRecordsAreIgnoredWithANote() {
        for name in ["malformed.png", "not-an-object.pdf"] {
            let r = read(name)
            XCTAssertNil(r.record, name)
            XCTAssertTrue(r.found, name)
            XCTAssertEqual(r.notes, ["The LabelPrint record isn't a JSON object; ignored"], name)
        }
        XCTAssertEqual(read("no-version.svg").notes, ["The print settings have no version; ignored them"])
        for name in ["version-2.svg", "version-2.pdf", "version-2.png"] {
            let r = read(name)
            XCTAssertNil(r.record, name)
            XCTAssertEqual(r.notes, ["The print settings are version 2.0, and Peel Good reads only version 1; ignored them"], name)
        }
        // The record comes before the break, so it's read.
        XCTAssertEqual(read("broken-xml.svg").record, LabelMetadata(version: "1.0", media: .tape, width: 12))
        // Files with only unusable records give notes and nothing to apply.
        let settings = try! XCTUnwrap(FileSettings.read([fixture("version-2.pdf")]))
        XCTAssertFalse(settings.usable)
        XCTAssertEqual(settings.overrides(on: brother()).overrides, OptionOverrides())
        XCTAssertEqual(settings.readNotes, ["version-2.pdf: The print settings are version 2.0, and Peel Good reads only version 1; ignored them"])
    }

    func testPDFVariants() {
        let lp = read("info-only-lp-key.pdf")
        XCTAssertEqual(lp.record, LabelMetadata(version: "1.0", media: .tape, width: 9, cut: .chain), "the draft's lp key still reads")
        XCTAssertEqual(lp.unknownFields, [])
        let differ = read("xmp-and-info-differ.pdf")
        XCTAssertEqual(differ.record?.cut, .full, "XMP wins")
        XCTAssertEqual(differ.notes, ["The PDF's /LabelPrint key differs from its XMP; used the XMP"])
    }

    func testJSONForm() {
        func json(_ s: String) -> LabelMetadataReading { LabelMetadataReader.readJSON(Data(s.utf8)) }
        XCTAssertEqual(json(#"{"version":"1.0","media":"tape","width":18}"#).record, LabelMetadata(media: .tape, width: 18))
        XCTAssertEqual(json(#"{"version":1,"width":"18"}"#).record, LabelMetadata(version: "1.0", width: 18), "lenient about types")
        XCTAssertEqual(json(#"{"version":"1.0","lp":"2.0"}"#).record?.version, "1.0", "version wins over lp")
        let bad = json(#"{"version":"1.0","width":true,"codes":"QRCode:a%20b DataMatrix","heads":["a b","c"],"ink":null}"#)
        XCTAssertNil(bad.record?.width)
        XCTAssertEqual(bad.record?.codes, [.init(format: "QRCode", text: "a b")])
        XCTAssertEqual(bad.record?.heads, ["a", "b", "c"])
        XCTAssertEqual(bad.notes.count, 3, "\(bad.notes)")
        XCTAssertEqual(json("not json").notes, ["The LabelPrint record isn't a JSON object; ignored"])
        XCTAssertEqual(json(#"{"version":"one"}"#).notes, ["The print settings' version \"one\" can't be read; ignored them"])
    }

    func testXMPAttributesAndSequences() {
        let attributes = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:lp="\(LabelMetadata.namespace)" lp:version="1.0" lp:media="tape" lp:width="12">
        <lp:heads><rdf:Bag><rdf:li>pt-128-180</rdf:li><rdf:li>pt-560-360</rdf:li></rdf:Bag></lp:heads>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let r = LabelMetadataReader.readPDF(xmp: Data(attributes.utf8), info: nil)
        XCTAssertEqual(r.record, LabelMetadata(media: .tape, width: 12, heads: ["pt-128-180", "pt-560-360"]))
        // Another namespace that happens to use the lp prefix isn't ours.
        let other = attributes.replacingOccurrences(of: LabelMetadata.namespace, with: "https://example.com/lp")
        XCTAssertNil(LabelMetadataReader.readPDF(xmp: Data(other.utf8), info: nil).record)
        // A trailing slash is another namespace too.
        let slash = attributes.replacingOccurrences(of: LabelMetadata.namespace, with: LabelMetadata.namespace + "/")
        XCTAssertFalse(LabelMetadataReader.readPDF(xmp: Data(slash.utf8), info: nil).found)
    }

    func testNeverCrashesOnJunk() {
        let junk: [Data] = [Data(), Data([0x89, 0x50, 0x4E, 0x47]), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xFF, 0xFF, 0xFF, 0xFF]),
                            Data("<svg><metadata><lp:label".utf8), Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7919) })]
        for d in junk {
            _ = LabelMetadataReader.readPNG(d)
            _ = LabelMetadataReader.readSVG(d)
            _ = LabelMetadataReader.readJSON(d)
            _ = LabelMetadataReader.readPDF(xmp: d, info: String(decoding: d, as: UTF8.self))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).pdf")
        try? Data("%PDF-1.7 this is not a PDF".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertFalse(LabelMetadataReader.read(url).found)
        XCTAssertFalse(LabelMetadataReader.read(URL(fileURLWithPath: "/nonexistent/label.svg")).found)
    }

    // MARK: Applying

    func testTapeRecordBecomesOptions() throws {
        let settings = try XCTUnwrap(FileSettings.read([fixture("tape-18mm.pdf")]))
        let printer = brother(18)
        let (o, notes) = settings.overrides(on: printer)
        XCTAssertEqual(notes, [])
        XCTAssertEqual(o, OptionOverrides(size: "18mm", fit: "direct", ink: "crisp", cutoff: 0.5, crop: "none", rotation: "cw",
                                          scalePercent: 100, cut: .half))
        var rule = LabelOptions()
        rule.cut = .full
        rule.ink = .photo
        let options = try o.apply(to: rule, on: printer)
        XCTAssertEqual(options.size.tapeMM?.width, 18)
        XCTAssertTrue(options.tapeLengthFromPage)
        XCTAssertEqual(options.fit, .direct)
        XCTAssertEqual(options.rotation, .cw)
        XCTAssertEqual(options.cut, .half, "the file beats the rule")
        XCTAssertEqual(options.ink, .crisp, "the file beats the rule")
        XCTAssertEqual(settings.keys(o, given: OptionOverrides()), ["size", "fit", "scale", "crop", "rotate", "cut", "ink", "cutoff"])
    }

    func testOptionsGivenBeatTheFile() throws {
        let settings = try XCTUnwrap(FileSettings.read([fixture("tape-18mm.svg")]))
        let printer = brother(9)
        let file = settings.overrides(on: printer).overrides
        let typed = OptionOverrides(size: "9mm", ink: "photo", cut: .chain)
        let merged = typed.over(file)
        XCTAssertEqual(merged.size, "9mm")
        XCTAssertEqual(merged.ink, "photo")
        XCTAssertEqual(merged.cut, .chain)
        XCTAssertEqual(merged.fit, "direct", "what wasn't typed still comes from the file")
        let options = try merged.apply(to: LabelOptions(), on: printer)
        XCTAssertEqual(options.size.tapeMM?.width, 9, "prints on the loaded tape because -s said so")
        XCTAssertEqual(settings.keys(file, given: typed), ["fit", "scale", "crop", "rotate", "cutoff"])
    }

    func testWrongTapeIsRefusedNotMovedToAnotherPrinter() throws {
        let settings = try XCTUnwrap(FileSettings.read([fixture("tape-18mm.pdf")]))
        let twelve = brother(12)
        let size = try XCTUnwrap(settings.overrides(on: twelve).overrides.size)
        let error = try XCTUnwrap(settings.tapeNotLoaded(on: twelve, size: size))
        XCTAssertEqual(error.code, "tape_not_loaded")
        XCTAssertTrue(error.message.hasSuffix("Load 18 mm tape"), error.message)
        XCTAssertTrue(error.message.contains("(12 mm is)"), error.message)
        XCTAssertNil(settings.tapeNotLoaded(on: brother(18), size: size))
        XCTAssertNil(settings.tapeNotLoaded(on: zebra, size: size), "only tape printers load tape")
    }

    func testOtherPrinters() throws {
        let tape = try XCTUnwrap(FileSettings.read([fixture("tape-18mm.svg")]))
        XCTAssertEqual(tape.overrides(on: zebra).overrides.size, "18x82.4mm", "with a length, a label of that size")
        let minimal = try XCTUnwrap(FileSettings.read([fixture("minimal-12mm.svg")]))
        let (o, notes) = minimal.overrides(on: zebra)
        XCTAssertNil(o.size)
        XCTAssertEqual(notes, ["minimal-12mm.svg is for 12 mm tape and Zebra ZD421 doesn't print on tape, so the size is the printer's"])
        XCTAssertEqual(o.fit, "direct")

        let dieCut = try XCTUnwrap(FileSettings.read([fixture("die-cut.svg")])).overrides(on: zebra).overrides
        XCTAssertEqual(dieCut.size, "62x29mm")
        XCTAssertEqual(dieCut.cut, .noCut)
        XCTAssertEqual(dieCut.rotation, "none", "across: as it is")
        XCTAssertNil(dieCut.fit)

        XCTAssertEqual(try XCTUnwrap(FileSettings.read([fixture("no-cut.svg")])).overrides(on: brother()).overrides.cut, .noCut)
    }

    func testCutoffOutsidePeelGoodsRangeIsClamped() throws {
        let s = try XCTUnwrap(FileSettings.read([fixture("x.png")], reader: { _ in
            LabelMetadataReading(record: LabelMetadata(cutoff: 95), carrier: "PNG iTXt LabelPrint")
        }))
        let (o, notes) = s.overrides(on: brother())
        XCTAssertEqual(o.cutoff, Limits.cutoff.upperBound)
        XCTAssertEqual(notes.count, 1)
    }

    func testSeveralFiles() throws {
        let one = try XCTUnwrap(FileSettings.read([fixture("no-metadata.pdf"), fixture("tape-18mm.svg"), fixture("xmp-seq.pdf")]))
        XCTAssertEqual(one.file.lastPathComponent, "tape-18mm.svg", "the first file with a record")
        XCTAssertEqual(one.readings.count, 2)
        XCTAssertThrowsError(try FileSettings.read([fixture("tape-18mm.svg"), fixture("minimal-12mm.svg")])) { error in
            let e = error as? OptionError
            XCTAssertEqual(e?.code, "mixed_media")
            XCTAssertEqual(e?.message, "tape-18mm.svg is for 18 mm tape and minimal-12mm.svg is for 12 mm tape. Print them separately")
        }
    }

    // MARK: Checks

    func testBandAndResolution() throws {
        let printer = brother(18)
        let svg = try XCTUnwrap(FileSettings.read([fixture("tape-18mm.svg")]))
        var options = try svg.overrides(on: printer).overrides.apply(to: LabelOptions(), on: printer)
        options.dpi = 180
        XCTAssertEqual(try svg.check(options, on: printer), [], "15.8 mm fits the PT-P750W's 15.8 mm band")

        let wide = try XCTUnwrap(FileSettings.read([fixture("x.svg")], reader: { _ in
            LabelMetadataReading(record: LabelMetadata(media: .tape, width: 18, band: 17, dpi: 360), carrier: "SVG metadata")
        }))
        let opts = options
        let warnings = try wide.check(opts, on: printer)
        XCTAssertEqual(warnings.count, 2, "\(warnings)")
        XCTAssertTrue(warnings[0].contains("1.2 mm across won't print"), warnings[0])
        XCTAssertTrue(warnings[1].contains("barcode modules may not be whole dots"), warnings[1])

        // A PNG is its dots: at another resolution it can't print at physical size.
        let png360 = try XCTUnwrap(FileSettings.read([fixture("tape-18mm-360dpi.png")]))
        XCTAssertThrowsError(try png360.check(opts, on: printer)) { XCTAssertEqual(($0 as? OptionError)?.code, "resolution_mismatch") }
        let png180 = try XCTUnwrap(FileSettings.read([fixture("tape-18mm-180dpi.png")]))
        XCTAssertEqual(try png180.check(opts, on: printer), [])
    }

    func testCodesTheFileNamesMustScan() throws {
        let printer = brother(18)
        for (name, missing) in [("tape-18mm.svg", [String]()), ("tape-18mm.pdf", []), ("missing-code.svg", ["QRCode https://example.com/not-drawn"])] {
            let settings = try XCTUnwrap(FileSettings.read([fixture(name)]))
            var options = try settings.overrides(on: printer).overrides.apply(to: LabelOptions(), on: printer)
            options.dpi = 180
            let labels = try DocumentLoader.load(fixture(name)).map { try LabelComposer.compose($0, options) }
            XCTAssertEqual(settings.unreadCodes(labels).missing, missing, name)
        }
        let unknown = try XCTUnwrap(FileSettings.read([fixture("x.svg")], reader: { _ in
            LabelMetadataReading(record: LabelMetadata(codes: [.init(format: "MaxiCode", text: "x")]), carrier: "SVG metadata")
        }))
        XCTAssertEqual(unknown.unreadCodes([]).skipped, ["MaxiCode"])
        XCTAssertEqual(unknown.unreadCodes([]).missing, [])
    }

    /// Millet's 9 mm tape exports (#44): the 2-dot QR fills the 7.056 mm band, its quiet zone the unprinted tape edges.
    /// Copied as Millet (Fermium/regulatory f2669529, tape-files) wrote them; the PNGs are the band alone.
    func composeMillet9(_ name: String, snapCodes: Bool = true) throws -> (FileSettings, [ComposedLabel]) {
        let printer = brother(9)
        let settings = try XCTUnwrap(FileSettings.read([fixture(name)]))
        var options = try settings.overrides(on: printer).overrides.apply(to: LabelOptions(), on: printer)
        options.dpi = 180
        options.snapCodes = snapCodes
        return (settings, try DocumentLoader.load(fixture(name)).map { try LabelComposer.compose($0, options) })
    }

    func testBandOnlyPNGCodesScanOnTheTapeEdges() throws {
        for name in ["millet-9mm-180dpi.png", "millet-9mm-multi-180dpi.png"] {
            let (settings, labels) = try composeMillet9(name)
            XCTAssertEqual(settings.unreadCodes(labels).missing, [], name)
            XCTAssertEqual(labels[0].bitmap.width, 50, "the band: 50 dots")
            // Reading through a quiet zone changes nothing that prints: the dots are the PNG's, as drawn with no
            // code handling at all, and every black pixel of the PNG is there.
            let (_, plain) = try composeMillet9(name, snapCodes: false)
            XCTAssertEqual(labels[0].bitmap.pixels, plain[0].bitmap.pixels, name)
            let png = try XCTUnwrap(DocumentLoader.load(fixture(name)).first)
            let source = GrayBitmap.render(width: Int(png.size.width * 2.5), height: Int(png.size.height * 2.5)) { ctx in
                ctx.scaleBy(x: 2.5, y: 2.5)
                png.draw(in: ctx)
            }
            func black(_ b: GrayBitmap) -> Int { b.pixels.filter { $0 < 128 }.count }
            XCTAssertEqual(black(labels[0].bitmap), black(source), name)
        }
    }

    func testSVGAndPDFOfOneDrawingAgree() throws {
        let (_, svg) = try composeMillet9("millet-9mm.svg")
        let (pdfSettings, pdf) = try composeMillet9("millet-9mm.pdf")
        for label in svg + pdf {
            XCTAssertFalse(label.warnings.contains { $0.contains("cut off") }, "\(label.warnings)")
        }
        XCTAssertEqual(pdfSettings.unreadCodes(svg).missing, [])
        XCTAssertEqual(pdfSettings.unreadCodes(pdf).missing, [])
        XCTAssertEqual(svg[0].warnings, pdf[0].warnings)
        XCTAssertEqual(svg[0].placement.offset.x, pdf[0].placement.offset.x, accuracy: 0.05, "the same dots, not a dot apart")
        XCTAssertEqual(svg[0].placement.offset.y, pdf[0].placement.offset.y, accuracy: 0.05)
        let a = svg[0].bitmap, b = pdf[0].bitmap
        XCTAssertEqual(a.width, b.width)
        XCTAssertEqual(a.height, b.height)
        // The code prints dot for dot the same. (Text may not: CoreSVG and the PDF renderer cover a glyph's edge
        // pixels a little differently, and the strip has text right below the code.) The code area is the symbol
        // and a quiet zone of 4 two-dot modules, rounded out to 9 dots.
        let area = try XCTUnwrap(pdf[0].codeAreas.first).insetBy(dx: 9, dy: 9)
        XCTAssertEqual(area.width, 50, accuracy: 0.5)
        var differ = 0, total = 0
        for y in max(0, Int(area.minY))..<min(a.height, Int(area.maxY)) {
            for x in max(0, Int(area.minX))..<min(a.width, Int(area.maxX)) {
                total += 1
                if (a[x, y] < 128) != (b[x, y] < 128) { differ += 1 }
            }
        }
        XCTAssertEqual(total, 2500)
        XCTAssertEqual(differ, 0)
    }

    func testHistoryKeepsTheRecord() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = try History.save(fixture("tape-18mm.pdf"), source: fixture("tape-18mm.pdf"), in: dir)
        History.saveSettings(Self.full, beside: saved)
        let json = saved.deletingPathExtension().appendingPathExtension("json")
        XCTAssertTrue(json.lastPathComponent.hasSuffix("tape-18mm.label.json"))
        XCTAssertEqual(LabelMetadataReader.readJSON(try Data(contentsOf: json)).record, Self.full)
        XCTAssertEqual(History.entries(in: dir).count, 1, "the record isn't a print of its own")
    }
}
