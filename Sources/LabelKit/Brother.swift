import Foundation

/// Brother P-touch tape printers, spoken to in their own raster commands (Brother's "Software Developer's Manual,
/// Raster Command Reference PT-E550W/P750W/P710BT", version 1.02): no driver, no CUPS queue. The job goes over
/// USB (`BrotherTransport.swift`) or TCP 9100; status comes from `ESC i S` on USB and from SNMP on the network,
/// since the printers don't answer status requests on port 9100.
///
/// Byte for byte the jobs match what the `ptouch` Python library sends (checked in `BrotherGoldenTests`), which
/// prints on the PT-P750W in production elsewhere.
public enum Brother {
    public struct Failed: Error, CustomStringConvertible, LocalizedError {
        public let description: String
        public init(_ description: String) { self.description = description }
        public var errorDescription: String? { description }
    }

    public static let vendorID = 0x04f9

    // MARK: Models

    /// One printer model. Each row cites the sources it was taken from; a model nobody has printed on with Peel
    /// Good is `tested: false`, and the app says so. Only models whose tables and commands at least two
    /// independent sources agree on are listed (docs/research/brother-pt-p750w/MODELS.md).
    public struct Model: Sendable, Equatable {
        /// "PT-P750W".
        public var name: String
        /// Product ID in printer mode.
        public var usbProduct: Int
        /// Product ID with Editor Lite on: the printer shows up as a USB drive and can't print.
        public var editorLiteProduct: Int?
        /// Status byte 4.
        public var statusCode: UInt8
        public var halfCut: Bool
        /// Takes `ESC i A` (cut every n labels).
        public var pageNumberCuts: Bool
        /// Pins across the head and dots per inch both ways.
        public var headPins = 128
        public var dpi: Double = 180
        public var tapes: [Tape] = Tape.tze
        /// Wi-Fi or Ethernet, so it can be added by address.
        public var network = true
        /// Someone printed on one with Peel Good.
        public var tested = false

        /// Blank tape at each end of a label (`ESC i d`): 2 mm, in this model's dots.
        public var marginDots: Int { Int((Brother.feedInches * dpi).rounded()) }

        // PT-E550W, P750W and P710BT: Brother's Raster Command Reference PT-E550W/P750W/P710BT 1.02.
        public static let ptP750W = Model(name: "PT-P750W", usbProduct: 0x2062, editorLiteProduct: 0x2065, statusCode: 0x68,
                                          halfCut: true, pageNumberCuts: true, tested: true)
        /// Also ptouch (PTE550W), labelprinterkit (E550W) and ptouch-print, ptouch-rs (product ID).
        public static let ptE550W = Model(name: "PT-E550W", usbProduct: 0x2060, statusCode: 0x66, halfCut: true, pageNumberCuts: true)
        /// No half cut and no `ESC i A` (manual 3 and 4). Status code 76h as read by PTouchKit on a P710BT, which
        /// with brother_pt prints on one; USB only here (its other link is Bluetooth).
        public static let ptP710BT = Model(name: "PT-P710BT", usbProduct: 0x20AF, statusCode: 0x76, halfCut: false, pageNumberCuts: false,
                                           network: false)

        // PT-P900 series: Brother's Raster Command Reference PT-P900/P900W/P950NW/P910BT 1.02, 560 pins at 360 dpi,
        // tape up to 36 mm. Also ptouch (PTP900Series), whose tables match the manual's.
        public static let ptP900 = Model(name: "PT-P900", usbProduct: 0x2083, statusCode: 0x71, halfCut: true, pageNumberCuts: true,
                                         headPins: 560, dpi: 360, tapes: Tape.tze36, network: false)
        /// The manual gives its status code as "o" (69h), which disagree; the model is found by its name instead.
        public static let ptP900W = Model(name: "PT-P900W", usbProduct: 0x2085, statusCode: 0x6F, halfCut: true, pageNumberCuts: true,
                                          headPins: 560, dpi: 360, tapes: Tape.tze36)
        public static let ptP950NW = Model(name: "PT-P950NW", usbProduct: 0x2086, statusCode: 0x70, halfCut: true, pageNumberCuts: true,
                                           headPins: 560, dpi: 360, tapes: Tape.tze36)
        public static let ptP910BT = Model(name: "PT-P910BT", usbProduct: 0x20C7, statusCode: 0x78, halfCut: true, pageNumberCuts: true,
                                           headPins: 560, dpi: 360, tapes: Tape.tze36, network: false)

        public static let all: [Model] = [.ptP750W, .ptE550W, .ptP710BT, .ptP900, .ptP900W, .ptP950NW, .ptP910BT]

        public static func usb(product: Int) -> Model? { all.first { $0.usbProduct == product } }
        public static func editorLite(product: Int) -> Model? { all.first { $0.editorLiteProduct == product } }
        public static func status(code: UInt8) -> Model? { all.first { $0.statusCode == code } }
        /// The model named in `name` ("Brother PT-P900W"): the longest name that fits, so PT-P900W isn't PT-P900.
        public static func named(_ name: String) -> Model? {
            all.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame || name.localizedCaseInsensitiveContains($0.name) }
                .max { $0.name.count < $1.name.count }
        }

        public func tape(widthMM: Double) -> Tape? { tapes.first { abs($0.widthMM - widthMM) < 0.6 } }
        public func tape(statusWidth: UInt8) -> Tape? { tapes.first { $0.statusWidth == statusWidth } }

        /// The printer's own display name: "Brother PT-P750W".
        public var displayName: String { "Brother \(name)" }
    }

    // MARK: Tapes

    /// A tape width and where it sits under the head (manual 2.3.5).
    public struct Tape: Sendable, Hashable, Codable {
        /// Nominal width: 3.5, 6, 9, 12, 18, 24.
        public var widthMM: Double
        /// The width the status block and `ESC i z` use (3.5 mm is 4).
        public var statusWidth: UInt8
        /// Pins left blank before the printable ones, from the first byte of a raster line.
        public var leftPins: Int
        /// Printable pins.
        public var printPins: Int

        public static let tze: [Tape] = [
            Tape(widthMM: 3.5, statusWidth: 4, leftPins: 52, printPins: 24),
            Tape(widthMM: 6, statusWidth: 6, leftPins: 48, printPins: 32),
            Tape(widthMM: 9, statusWidth: 9, leftPins: 39, printPins: 50),
            Tape(widthMM: 12, statusWidth: 12, leftPins: 29, printPins: 70),
            Tape(widthMM: 18, statusWidth: 18, leftPins: 8, printPins: 112),
            Tape(widthMM: 24, statusWidth: 24, leftPins: 0, printPins: 128),
        ]

        /// The PT-P900 series' 560-pin head at 360 dpi (its manual, 2.3.5).
        public static let tze36: [Tape] = [
            Tape(widthMM: 3.5, statusWidth: 4, leftPins: 248, printPins: 48),
            Tape(widthMM: 6, statusWidth: 6, leftPins: 240, printPins: 64),
            Tape(widthMM: 9, statusWidth: 9, leftPins: 219, printPins: 106),
            Tape(widthMM: 12, statusWidth: 12, leftPins: 197, printPins: 150),
            Tape(widthMM: 18, statusWidth: 18, leftPins: 155, printPins: 234),
            Tape(widthMM: 24, statusWidth: 24, leftPins: 112, printPins: 320),
            Tape(widthMM: 36, statusWidth: 36, leftPins: 45, printPins: 454),
        ]

        /// "24 mm", "3.5 mm".
        public var name: String { "\(LabelSize.format(widthMM)) mm" }
    }

    // MARK: Lengths

    /// Blank tape fed before and after each label's dots (`ESC i d`): 14 dots at 180 dpi, about 2 mm, the least
    /// the 180 dpi models take (the PT-P900 series takes 1 mm; it gets 2 mm too, as ptouch sends).
    public static let feedInches = 14.0 / 180
    /// The tape the printer feeds out at least (manual 2.3.4), and the longest label it prints.
    public static let lengthMM: ClosedRange<Double> = 25...1000
    /// Lengths offered in menus; any other in `lengthMM` works too.
    public static let menuLengthsMM: [Double] = [25, 30, 40, 50, 60, 75, 100, 150]
    public static let defaultLengthMM = 50.0

    // MARK: Cutting

    /// What happens between labels and after the last one.
    public enum Cut: String, CaseIterable, Codable, Sendable {
        /// Each label is cut off.
        case full
        /// Labels stay on one strip, cut through the tape but not its backing; the strip is cut off at the end.
        case half
        /// Each label is cut off, but the last one stays in the printer until the next job, which saves the
        /// blank tape a job starts with.
        case chain

        public static let `default` = Cut.half

        public var title: String {
            switch self {
            case .full: "Cut each label"
            case .half: "Half cut between labels"
            case .chain: "Chain, cut with the next job"
            }
        }

        /// A value from a rule, the API or the command line, in any case.
        public init?(parsing text: String) {
            let t = text.trimmingCharacters(in: .whitespaces).lowercased()
            switch t {
            case "full", "cut", "auto", "autocut", "auto-cut", "full-cut": self = .full
            case "half", "half-cut", "halfcut": self = .half
            case "chain", "chain-print", "chained": self = .chain
            default: return nil
            }
        }
    }

    // MARK: Status

    /// The 32-byte status block (manual 4, `ESC i S`), the same on USB and over SNMP.
    public struct Status: Sendable, Equatable {
        public enum Kind: UInt8, Sendable {
            case reply = 0, printed = 1, error = 2, turnedOff = 4, notification = 5, phaseChange = 6
        }

        public var model: UInt8
        public var error1: UInt8
        public var error2: UInt8
        /// Tape width in mm (3.5 mm reads 4), 0 without tape.
        public var mediaWidth: UInt8
        /// 0x01 laminated, 0x03 non-laminated, 0x11 and 0x17 heat shrink tube, 0xFF incompatible, 0 none.
        public var mediaType: UInt8
        public var kind: Kind?
        /// 0 receiving, 1 printing.
        public var phase: UInt8
        public var tapeColor: UInt8
        public var textColor: UInt8

        public init?(_ bytes: [UInt8]) {
            guard bytes.count >= 32, bytes[0] == 0x80, bytes[1] == 0x20, bytes[2] == 0x42 else { return nil }
            model = bytes[4]
            error1 = bytes[8]
            error2 = bytes[9]
            mediaWidth = bytes[10]
            mediaType = bytes[11]
            kind = Kind(rawValue: bytes[18])
            phase = bytes[19]
            tapeColor = bytes[24]
            textColor = bytes[25]
        }

        /// Every status block in `bytes`, in order: replies can arrive back to back.
        public static func all(in bytes: [UInt8]) -> [Status] {
            var out: [Status] = [], i = 0
            while i + 32 <= bytes.count {
                if let s = Status(Array(bytes[i..<i + 32])) { out.append(s); i += 32 } else { i += 1 }
            }
            return out
        }

        public var isLaminated: Bool { mediaType == 0x01 }
        public var hasTape: Bool { mediaWidth != 0 && mediaType != 0 }
        public var isHeatShrink: Bool { mediaType == 0x11 || mediaType == 0x17 }

        /// What stops printing, worded for people. Empty when it's ready.
        public var problems: [String] {
            var p: [String] = []
            if error1 & 0x01 != 0 || (!hasTape && error2 & 0x01 == 0) { p.append("there's no tape in it") }
            if error1 & 0x04 != 0 { p.append("the cutter is jammed") }
            if error1 & 0x08 != 0 { p.append("its battery is low") }
            if error1 & 0x40 != 0 { p.append("it's on the wrong power adapter") }
            if error2 & 0x01 != 0 { p.append("the tape doesn't match the job") }
            if error2 & 0x10 != 0 { p.append("its cover is open") }
            if error2 & 0x20 != 0 { p.append("it's too hot, let it cool down") }
            if mediaType == 0xFF { p.append("it doesn't take this tape") }
            return p
        }

        /// "24 mm black on white", or "24 mm" when the colours are unknown.
        public var tapeDescription: String? {
            guard hasTape else { return nil }
            let width = mediaWidth == 4 ? "3.5" : String(mediaWidth)
            let kind = isHeatShrink ? " tube" : ""
            if let text = Self.colorName(textColor), let tape = Self.colorName(tapeColor) {
                return "\(width) mm\(kind) \(text) on \(tape)"
            }
            return "\(width) mm\(kind)"
        }

        /// The manual's tape and text colour IDs (tables 8 and 9), in plain words.
        static func colorName(_ id: UInt8) -> String? {
            switch id {
            case 0x01, 0x20, 0x70, 0x90: "white"
            case 0x03, 0x21: "clear"
            case 0x04, 0x31: "red"
            case 0x05, 0x30, 0x62: "blue"
            case 0x06, 0x60, 0x91: "yellow"
            case 0x07: "green"
            case 0x08: "black"
            case 0x0A, 0x23: "gold"
            case 0x22, 0x24: "silver"
            case 0x40: "orange"
            case 0x41: "fluorescent yellow"
            case 0x61: "pink"
            default: nil
            }
        }
    }

    // MARK: Jobs

    /// The whole job for `labels` (each a 1-bit bitmap whose width runs across the tape and whose rows are fed
    /// one after the other), every label `copies` times, cut as `cut` says.
    ///
    /// A bitmap narrower or wider than the tape's printable pins is centred on them. Column `x` lands on pin
    /// `leftPins + printPins - 1 - x`, which prints the bitmap unmirrored when the tape is read with its first
    /// printed end on the left and the bitmap's top row at that end.
    public static func job(_ labels: [GrayBitmap], tape: Tape, model: Model = .ptP750W, cut: Cut = .default, copies: Int = 1) -> Data {
        var out = Data(repeating: 0, count: 200)
        out += [0x1B, 0x40]
        let pages = (0..<max(1, copies)).flatMap { _ in labels }
        let cut: Cut = cut == .half && !model.halfCut ? .full : cut
        let bytesPerLine = model.headPins / 8
        for (i, page) in pages.enumerated() {
            let lines = page.height
            out += [0x1B, 0x69, 0x61, 0x01]
            out += [0x1B, 0x69, 0x7A, 0x86, 0x00, tape.statusWidth, 0x00]
            out += withUnsafeBytes(of: UInt32(lines).littleEndian) { Array($0) }
            out += [0x00, 0x00]
            let autoCut = cut != .half
            out += [0x1B, 0x69, 0x4D, autoCut ? 0x40 : 0x00]
            if autoCut && model.pageNumberCuts { out += [0x1B, 0x69, 0x41, 0x01] }
            var advanced: UInt8 = cut == .chain ? 0 : 0x08
            if cut == .half { advanced |= 0x04 }
            out += [0x1B, 0x69, 0x4B, advanced]
            out += [0x1B, 0x69, 0x64, UInt8(model.marginDots & 0xFF), UInt8(model.marginDots >> 8)]
            out += [0x4D, 0x02]
            let offset = (page.width - tape.printPins) / 2
            for y in 0..<lines {
                var line = [UInt8](repeating: 0, count: bytesPerLine)
                for j in 0..<tape.printPins {
                    let x = tape.printPins - 1 - j + offset
                    guard x >= 0, x < page.width, page[x, y] < 128 else { continue }
                    let pin = tape.leftPins + j
                    line[pin / 8] |= 0x80 >> UInt8(pin % 8)
                }
                if line.allSatisfy({ $0 == 0 }) {
                    out.append(0x5A)
                } else {
                    let packed = packBits(line)
                    out.append(0x47)
                    out += [UInt8(packed.count & 0xFF), UInt8(packed.count >> 8)]
                    out += packed
                }
            }
            out.append(i == pages.count - 1 ? 0x1A : 0x0C)
        }
        return out
    }

    /// TIFF PackBits, run for run as the `packbits` Python package (MIT) encodes, which the printer takes.
    static func packBits(_ data: [UInt8]) -> [UInt8] {
        guard data.count > 1 else { return data.isEmpty ? [] : [0x00] + data }
        var result: [UInt8] = [], raw: [UInt8] = []
        var pos = 0, repeats = 0, inRun = false
        func finishRaw() {
            guard !raw.isEmpty else { return }
            result.append(UInt8(raw.count - 1))
            result += raw
            raw.removeAll()
        }
        func finishRun() {
            result.append(UInt8(truncatingIfNeeded: 256 - (repeats - 1)))
            result.append(data[pos])
        }
        while pos < data.count - 1 {
            let byte = data[pos]
            if data[pos] == data[pos + 1] {
                if !inRun {
                    finishRaw()
                    inRun = true
                    repeats = 1
                } else {
                    if repeats == 127 {
                        finishRun()
                        repeats = 0
                    }
                    repeats += 1
                }
            } else if inRun {
                repeats += 1
                finishRun()
                inRun = false
                repeats = 0
            } else {
                if raw.count == 127 { finishRaw() }
                raw.append(byte)
            }
            pos += 1
        }
        if inRun {
            repeats += 1
            finishRun()
        } else {
            raw.append(data[pos])
            finishRaw()
        }
        return result
    }
}
