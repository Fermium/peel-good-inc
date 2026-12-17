import Foundation
import LabelKit

/// A job's print settings from its files' label metadata, and how they become options.
///
/// Precedence, strongest first: options given on the command line or in a request, the file's metadata, the
/// app's rules, the printer's saved settings. The file never picks a printer: on a printer that can't take what
/// it asks for, the job is refused or the setting is left out, never sent elsewhere.
public struct FileSettings: Sendable {
    /// The file whose record applies: the first one with a record.
    public var file: URL
    public var record: LabelMetadata
    /// What reading each file found, in order. Files without a record are left out.
    public var readings: [(file: URL, reading: LabelMetadataReading)]

    /// The job's settings from its files, or nil when none has a usable record.
    /// - Throws: `OptionError` when two files ask for different media or tape widths.
    public static func read(_ files: [URL], reader: (URL) -> LabelMetadataReading = LabelMetadataReader.read) throws -> FileSettings? {
        var readings: [(URL, LabelMetadataReading)] = []
        for url in files {
            let r = reader(url)
            if r.found || !r.notes.isEmpty { readings.append((url, r)) }
        }
        guard let first = readings.first(where: { $0.1.record != nil }), let record = first.1.record else {
            return readings.isEmpty ? nil : FileSettings(file: readings[0].0, record: LabelMetadata(), readings: readings, usable: false)
        }
        for (url, r) in readings {
            guard let other = r.record, url != first.0 else { continue }
            if other.media != record.media || other.width != record.width {
                throw OptionError(code: "mixed_media",
                                  message: "\(first.0.lastPathComponent) is for \(record.mediaText) and \(url.lastPathComponent) is for \(other.mediaText). Print them separately",
                                  isUnsupported: true)
            }
        }
        return FileSettings(file: first.0, record: record, readings: readings, usable: true)
    }

    /// False when files had metadata but none of it could be used: only `notes` matter then.
    public var usable: Bool

    init(file: URL, record: LabelMetadata, readings: [(URL, LabelMetadataReading)], usable: Bool) {
        self.file = file
        self.record = record
        self.readings = readings.map { (file: $0.0, reading: $0.1) }
        self.usable = usable
    }

    /// Every note from reading the files, with the file's name: what was ignored and why.
    public var readNotes: [String] {
        readings.flatMap { f, r in r.notes.map { "\(f.lastPathComponent): \($0)" } }
    }

    /// Unknown fields, ignored as the spec says, with the file's name. For logs and --verbose.
    public var unknownNotes: [String] {
        readings.compactMap { f, r in
            r.unknownFields.isEmpty ? nil : "\(f.lastPathComponent): ignored fields this Peel Good doesn't know: \(r.unknownFields.joined(separator: ", "))"
        }
    }

    // MARK: Options

    /// The record as options, for `printer`, with notes on what doesn't apply there.
    public func overrides(on printer: PrinterInfo?) -> (overrides: OptionOverrides, notes: [String]) {
        guard usable else { return (OptionOverrides(), []) }
        let r = record
        var o = OptionOverrides()
        var notes: [String] = []
        let name = file.lastPathComponent
        let tape = printer?.isTapePrinter == true

        switch r.media {
        case .tape?, .continuous?:
            guard let width = r.width else {
                notes.append("\(name) says \(r.media!.rawValue) but not its width, so the size is the printer's")
                break
            }
            if tape {
                o.size = "\(LabelSize.format(width))mm"
            } else if let length = r.length {
                o.size = "\(LabelSize.format(width))x\(LabelSize.format(length))mm"
            } else if printer != nil {
                notes.append("\(name) is for \(LabelSize.format(width)) mm \(r.media!.rawValue) and \(printer!.displayName) doesn't print on tape, so the size is the printer's")
            }
            o.fit = FitMode.direct.rawValue
            o.scalePercent = 100
            o.crop = CropMode.none.rawValue
        case .dieCut?:
            if let width = r.width, let length = r.length {
                o.size = "\(LabelSize.format(width))x\(LabelSize.format(length))mm"
            } else {
                notes.append("\(name) is for die-cut labels but doesn't give their width and length, so the size is the printer's")
            }
            o.cut = .noCut
        case nil:
            break
        }
        switch r.orientation {
        case .along?: o.rotation = RotationMode.cw.rawValue
        case .across?: o.rotation = RotationMode.none.rawValue
        case nil: break
        }
        if r.fit == .direct {
            o.fit = FitMode.direct.rawValue
            o.scalePercent = 100
        }
        if let cut = r.cut, r.media != .dieCut { o.cut = cut.brother }
        if let ink = r.ink { o.ink = ink.mode.rawValue }
        if let cutoff = r.cutoff {
            let v = cutoff / 100
            let clamped = min(max(v, Limits.cutoff.lowerBound), Limits.cutoff.upperBound)
            if clamped != v {
                notes.append("\(name) asks for cutoff \(LabelSize.format(cutoff))%, and Peel Good goes from \(Int(Limits.cutoff.lowerBound * 100)) to \(Int(Limits.cutoff.upperBound * 100)), so it uses \(Int(clamped * 100))%")
            }
            o.cutoff = clamped
        }
        return (o, notes)
    }

    /// The settings names the file sets ("size", "cut"...), less those `given` on top.
    public func keys(_ o: OptionOverrides, given: OptionOverrides) -> [String] {
        var keys: [String] = []
        func add(_ name: String, _ mine: Any?, _ theirs: Any?) { if mine != nil && theirs == nil { keys.append(name) } }
        add("size", o.size, given.size)
        add("fit", o.fit, given.fit)
        add("scale", o.scalePercent, given.scalePercent)
        add("crop", o.crop, given.crop)
        add("rotate", o.rotation, given.rotation)
        add("cut", o.cut, given.cut)
        add("ink", o.ink, given.ink)
        add("cutoff", o.cutoff, given.cutoff)
        return keys
    }

    /// The tape the file needs, when `printer` is a tape printer with another tape loaded.
    public func tapeNotLoaded(on printer: PrinterInfo, size: String) -> OptionError? {
        guard printer.isTapePrinter, let width = OptionOverrides.tapeWidth(size),
              let wanted = LabelSize(parsing: "\(LabelSize.format(width))x\(LabelSize.format(Brother.defaultLengthMM))mm"),
              printer.resolve(wanted) == nil else { return nil }
        let loaded = printer.tape.map { " (\($0.name) is)" } ?? ""
        return OptionError(code: "tape_not_loaded",
                           message: "\(file.lastPathComponent) is for \(LabelSize.format(width)) mm tape, which isn't loaded in \(printer.displayName)\(loaded). Load \(LabelSize.format(width)) mm tape",
                           hint: "Or give a size with -s to print it on the tape that's in.", isUnsupported: true)
    }

    // MARK: Checks

    /// Warnings before printing: the band and the resolution. Throws when a PNG's resolution doesn't match the
    /// head and it would print at physical size.
    public func check(_ options: LabelOptions, on printer: PrinterInfo?) throws -> [String] {
        guard usable, let printer else { return [] }
        var warnings: [String] = []
        let name = file.lastPathComponent
        if let band = record.band, printer.isTapePrinter, let tape = options.size.tapeMM {
            let printable = options.size.width * 25.4
            if band > printable + 0.05 {
                warnings.append(String(format: "%@ uses a %@ mm band, and %@ prints %@ mm of %@ mm tape: %.1f mm across won't print",
                                       name, LabelSize.format(band), printer.displayName, LabelSize.format((printable * 10).rounded() / 10),
                                       LabelSize.format(tape.width), band - printable))
            }
        }
        let dpi = options.dpi
        let pngDPI = readings.first { $0.file == file }?.reading.imageDPI
        if let pngDPI, options.fit == .direct, abs(pngDPI - dpi) > 1 {
            throw OptionError(code: "resolution_mismatch",
                              message: "\(name) is \(LabelSize.format(pngDPI)) dpi and \(printer.displayName) prints at \(LabelSize.format(dpi)) dpi, so it can't print at physical size. Use the PDF or SVG, or a PNG made for \(LabelSize.format(dpi)) dpi",
                              isUnsupported: true)
        }
        if let want = record.dpi, abs(want - dpi) > 1, pngDPI == nil {
            warnings.append("\(name) is aligned to \(LabelSize.format(want)) dpi and \(printer.displayName) prints at \(LabelSize.format(dpi)) dpi, so barcode modules may not be whole dots")
        }
        return warnings
    }

    /// The codes the file names that don't scan on `labels`, as "QRCode https://…". Formats Peel Good can't read
    /// are left out and named in `skipped`.
    public func unreadCodes(_ labels: [ComposedLabel]) -> (missing: [String], skipped: [String]) {
        guard usable, let codes = record.codes, !codes.isEmpty else { return ([], []) }
        let found = Set(labels.flatMap { $0.scannableCodes.map(\.payload) })
        var missing: [String] = [], skipped: [String] = []
        for code in codes {
            guard Self.readableFormats.contains(Self.formatKey(code.format)) else { skipped.append(code.format); continue }
            if !found.contains(code.text) { missing.append("\(code.format) \(code.text)") }
        }
        return (missing, skipped)
    }

    /// Formats Vision reads, by `formatKey`.
    static let readableFormats: Set<String> = ["qr", "qrcode", "microqr", "datamatrix", "code128", "code39", "code93", "ean13", "ean8",
                                               "upce", "upca", "pdf417", "micropdf417", "aztec", "itf14", "itf", "i2of5", "codabar", "gs1databar"]

    static func formatKey(_ format: String) -> String {
        format.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

extension LabelMetadata {
    /// "18 mm tape", "die-cut labels".
    public var mediaText: String {
        let w = width.map { "\(LabelSize.format($0)) mm " } ?? ""
        switch media {
        case .tape?: return "\(w)tape"
        case .continuous?: return "a \(w)roll"
        case .dieCut?: return "\(w)die-cut labels"
        case nil: return width.map { "\(LabelSize.format($0)) mm media" } ?? "no media"
        }
    }
}
