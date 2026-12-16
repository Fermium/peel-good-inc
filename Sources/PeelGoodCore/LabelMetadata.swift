import Foundation
import LabelKit

/// Peel Good label metadata, version 1: how a label file says it should print (docs/label-print-metadata.md).
/// Label editors such as Millet's write it into PDF, SVG and PNG files; `LabelMetadataReader` reads it.
public struct LabelMetadata: Equatable, Sendable, Encodable {
    public static let namespace = "https://fermium.ltd.uk/ns/peelgood/label/1"
    /// The PDF information dictionary key and the PNG `iTXt` keyword holding the JSON form.
    public static let keyword = "LabelPrint"
    /// The major version this reader takes.
    public static let major = 1

    public enum Media: String, CaseIterable, Sendable, Encodable {
        case tape, continuous
        case dieCut = "die-cut"
    }

    public enum Cut: String, CaseIterable, Sendable, Encodable {
        case half, full, chain, none

        public var brother: Brother.Cut {
            switch self {
            case .half: .half
            case .full: .full
            case .chain: .chain
            case .none: .noCut
            }
        }
    }

    public enum Ink: String, CaseIterable, Sendable, Encodable {
        case crisp, auto, photo, halftone
        public var mode: InkMode { InkMode(rawValue: rawValue) ?? .auto }
    }

    public enum Fit: String, CaseIterable, Sendable, Encodable { case direct }
    public enum Orientation: String, CaseIterable, Sendable, Encodable { case along, across }

    public struct Code: Equatable, Sendable, Encodable {
        public var format: String
        public var text: String
        public init(format: String, text: String) {
            self.format = format
            self.text = text
        }
    }

    public var version: String
    public var media: Media?
    /// Millimetres.
    public var width: Double?
    public var length: Double?
    public var band: Double?
    public var ends: Double?
    public var dpi: Double?
    public var heads: [String]?
    public var cut: Cut?
    public var ink: Ink?
    /// Percent, 0 to 100.
    public var cutoff: Double?
    public var fit: Fit?
    public var orientation: Orientation?
    public var colours: String?
    public var codes: [Code]?
    public var source: String?

    public init(version: String = "1.0", media: Media? = nil, width: Double? = nil, length: Double? = nil, band: Double? = nil,
                ends: Double? = nil, dpi: Double? = nil, heads: [String]? = nil, cut: Cut? = nil, ink: Ink? = nil,
                cutoff: Double? = nil, fit: Fit? = nil, orientation: Orientation? = nil, colours: String? = nil,
                codes: [Code]? = nil, source: String? = nil) {
        self.version = version
        self.media = media
        self.width = width
        self.length = length
        self.band = band
        self.ends = ends
        self.dpi = dpi
        self.heads = heads
        self.cut = cut
        self.ink = ink
        self.cutoff = cutoff
        self.fit = fit
        self.orientation = orientation
        self.colours = colours
        self.codes = codes
        self.source = source
    }

    /// Every field the format defines, in the spec's order.
    public static let fields = ["version", "media", "width", "length", "band", "ends", "dpi", "heads", "cut", "ink", "cutoff",
                                "fit", "orientation", "colours", "codes", "source"]

    /// "18 mm tape, 82.4 mm long, half cut, ink crisp": the record in a line.
    public var summary: String {
        var parts: [String] = []
        if let media {
            let w = width.map { "\(LabelSize.format($0)) mm " } ?? ""
            switch media {
            case .tape: parts.append("\(w)tape")
            case .continuous: parts.append("\(w)continuous roll")
            case .dieCut: parts.append(width.flatMap { w in length.map { "\(LabelSize.format(w)) × \(LabelSize.format($0)) mm die-cut labels" } } ?? "die-cut labels")
            }
        } else if let width {
            parts.append("\(LabelSize.format(width)) mm wide")
        }
        if let length, media != .dieCut { parts.append("\(LabelSize.format(length)) mm long") }
        if let cut { parts.append(cut == .none ? "no cut" : "\(cut.rawValue) cut") }
        if let ink { parts.append("ink \(ink.rawValue)") }
        if let cutoff { parts.append("cutoff \(LabelSize.format(cutoff))%") }
        if let fit { parts.append("fit \(fit.rawValue)") }
        if let orientation { parts.append(orientation == .along ? "along the tape" : "across the tape") }
        if let dpi { parts.append("\(LabelSize.format(dpi)) dpi") }
        if let codes, !codes.isEmpty { parts.append("\(codes.count) code\(codes.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "version \(version), no print settings" : parts.joined(separator: ", ")
    }
}

/// What reading a file found: the record, where it was, and what was ignored.
public struct LabelMetadataReading: Sendable, Encodable {
    /// The record, when the file has a usable one.
    public var record: LabelMetadata?
    /// Where the record came from: "SVG metadata", "PDF XMP", "PDF info /LabelPrint", "PNG iTXt LabelPrint".
    public var carrier: String?
    /// What was ignored, and why: bad values, an unknown version, a record that can't be read. One line each.
    public var notes: [String] = []
    /// Fields this reader doesn't know, ignored as the spec says (a later 1.x may add them).
    public var unknownFields: [String] = []
    /// A PNG's resolution from its `pHYs` chunk.
    public var imageDPI: Double?

    public init(record: LabelMetadata? = nil, carrier: String? = nil, notes: [String] = [], unknownFields: [String] = [], imageDPI: Double? = nil) {
        self.record = record
        self.carrier = carrier
        self.notes = notes
        self.unknownFields = unknownFields
        self.imageDPI = imageDPI
    }

    /// True when the file holds something in the format, usable or not.
    public var found: Bool { carrier != nil }
}
