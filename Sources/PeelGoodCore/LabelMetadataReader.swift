import CoreGraphics
import Foundation
import LabelKit

/// Reads Peel Good label metadata from PDF, SVG and PNG files. Never throws: whatever can't be used is left out
/// and named in `LabelMetadataReading.notes`, and the file prints as if it had no record.
public enum LabelMetadataReader {
    /// Files bigger than this aren't read for metadata (an SVG is parsed whole; a PNG is scanned chunk by chunk).
    static let maxBytes = 64 << 20

    public static func read(_ url: URL) -> LabelMetadataReading {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return LabelMetadataReading() }
        let head = (try? handle.read(upToCount: 1024)) ?? Data()
        try? handle.close()
        if head.starts(with: Array("%PDF".utf8)) || head.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
            return readPDF(url)
        }
        if head.starts(with: pngSignature) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return LabelMetadataReading() }
            return readPNG(data)
        }
        let ext = url.pathExtension.lowercased()
        if ext == "svg" || ext == "svgz" || String(decoding: head, as: UTF8.self).contains("<svg") {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxBytes,
                  let data = try? Data(contentsOf: url) else { return LabelMetadataReading() }
            return readSVG(data)
        }
        return LabelMetadataReading()
    }

    // MARK: SVG

    public static func readSVG(_ data: Data) -> LabelMetadataReading {
        let scan = XMLScan(data, mode: .svg)
        guard scan.foundLabel else {
            return LabelMetadataReading()
        }
        var reading = build(scan.fields, json: false)
        reading.carrier = "SVG metadata"
        if let error = scan.error { reading.notes.insert("The SVG's XML is broken (\(error)); read what came before it", at: 0) }
        return reading
    }

    // MARK: PDF

    public static func readPDF(_ url: URL) -> LabelMetadataReading {
        guard let doc = CGPDFDocument(url as CFURL), doc.isUnlocked, let catalog = doc.catalog else { return LabelMetadataReading() }
        var xmp: Data?
        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream {
            var format = CGPDFDataFormat.raw
            if let d = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw { xmp = d }
        }
        var info: String?
        var text: CGPDFStringRef?
        if let dict = doc.info, CGPDFDictionaryGetString(dict, LabelMetadata.keyword, &text), let text,
           let s = CGPDFStringCopyTextString(text) as String? {
            info = s
        }
        return readPDF(xmp: xmp, info: info)
    }

    /// The record from a PDF's XMP packet and its information dictionary's `/LabelPrint` string. XMP wins.
    public static func readPDF(xmp: Data?, info: String?) -> LabelMetadataReading {
        var fromXMP: LabelMetadataReading?
        if let xmp {
            let scan = XMLScan(xmp, mode: .xmp)
            if !scan.fields.isEmpty {
                var r = build(scan.fields, json: false)
                r.carrier = "PDF XMP"
                if let error = scan.error { r.notes.insert("The PDF's XMP is broken (\(error)); read what came before it", at: 0) }
                fromXMP = r
            }
        }
        let fromInfo: LabelMetadataReading? = info.map {
            var r = readJSON(Data($0.utf8))
            r.carrier = "PDF info /\(LabelMetadata.keyword)"
            return r
        }
        guard var chosen = fromXMP else { return fromInfo ?? LabelMetadataReading() }
        if let other = fromInfo?.record, other != chosen.record {
            chosen.notes.append("The PDF's /\(LabelMetadata.keyword) key differs from its XMP; used the XMP")
        }
        return chosen
    }

    // MARK: PNG

    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public static func readPNG(_ data: Data) -> LabelMetadataReading {
        let bytes = [UInt8](data.prefix(maxBytes))
        guard bytes.starts(with: pngSignature) else { return LabelMetadataReading() }
        var i = 8
        var text: Data?
        var broken: String?
        var dpi: Double?
        func u32(_ at: Int) -> Int { Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) }
        while i + 8 <= bytes.count {
            let length = u32(i)
            let type = String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self)
            let start = i + 8, end = start + length
            guard length >= 0, end + 4 <= bytes.count else { break }
            let chunk = bytes[start..<end]
            switch type {
            case "pHYs" where length == 9:
                let ppu = Double(u32(start)), unit = bytes[start + 8]
                if unit == 1, ppu > 0 { dpi = (ppu * 0.0254 * 10).rounded() / 10 }
            case "iTXt" where text == nil:
                switch iTXt(Array(chunk)) {
                case .some(.success(let t)): text = t
                case .some(.failure(let why)): broken = why.description
                case nil: break
                }
            case "tEXt" where text == nil:
                if let zero = chunk.firstIndex(of: 0), String(decoding: chunk[chunk.startIndex..<zero], as: UTF8.self) == LabelMetadata.keyword {
                    text = Data(chunk[(zero + 1)...])
                }
            case "IEND":
                i = bytes.count
                continue
            default: break
            }
            i = end + 4
        }
        var reading: LabelMetadataReading
        if let text {
            reading = readJSON(text)
            reading.carrier = "PNG iTXt \(LabelMetadata.keyword)"
        } else if let broken {
            reading = LabelMetadataReading(carrier: "PNG iTXt \(LabelMetadata.keyword)", notes: [broken])
        } else {
            reading = LabelMetadataReading()
        }
        reading.imageDPI = dpi
        return reading
    }

    /// The text of an `iTXt` chunk keyed `LabelPrint`; nil for other keywords.
    static func iTXt(_ chunk: [UInt8]) -> Result<Data, Failure>? {
        guard let k = chunk.firstIndex(of: 0), String(decoding: chunk[..<k], as: UTF8.self) == LabelMetadata.keyword else { return nil }
        guard chunk.count >= k + 3 else { return .failure(Failure("The PNG's \(LabelMetadata.keyword) chunk is cut short; ignored")) }
        let compressed = chunk[k + 1] == 1, method = chunk[k + 2]
        var j = k + 3
        // Language tag, then translated keyword, each ending in a zero.
        for _ in 0..<2 {
            guard let z = chunk[j...].firstIndex(of: 0) else { return .failure(Failure("The PNG's \(LabelMetadata.keyword) chunk is cut short; ignored")) }
            j = z + 1
        }
        let body = Data(chunk[j...])
        guard compressed else { return .success(body) }
        guard method == 0, let inflated = inflate(body) else {
            return .failure(Failure("The PNG's \(LabelMetadata.keyword) chunk can't be decompressed; ignored"))
        }
        return .success(inflated)
    }

    public struct Failure: Error, CustomStringConvertible {
        public var description: String
        init(_ d: String) { description = d }
    }

    /// zlib (RFC 1950) to bytes: Foundation's `.zlib` is raw deflate, so the 2-byte header goes first.
    static func inflate(_ data: Data) -> Data? {
        guard data.count > 6 else { return nil }
        return try? (data.dropFirst(2) as NSData).decompressed(using: .zlib) as Data
    }

    // MARK: JSON form

    public static func readJSON(_ data: Data) -> LabelMetadataReading {
        guard let object = try? JSONSerialization.jsonObject(with: data), let dict = object as? [String: Any] else {
            return LabelMetadataReading(notes: ["The \(LabelMetadata.keyword) record isn't a JSON object; ignored"])
        }
        var fields: [(String, Raw)] = []
        for (key, value) in dict.sorted(by: { $0.key < $1.key }) {
            fields.append((key, Raw(json: value)))
        }
        return build(fields, json: true)
    }

    // MARK: Fields

    /// A field's value as the file holds it.
    enum Raw: Equatable {
        case text(String)
        case number(Double)
        case list([String])
        case codes([LabelMetadata.Code])
        case other(String)

        init(json value: Any) {
            switch value {
            case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID(): self = .number(n.doubleValue)
            case let s as String: self = .text(s)
            case let a as [String]: self = .list(a)
            case let a as [Any]:
                let codes = a.compactMap { item -> LabelMetadata.Code? in
                    guard let d = item as? [String: Any], let f = d["format"] as? String, let t = d["text"] as? String else { return nil }
                    return LabelMetadata.Code(format: f, text: t)
                }
                self = codes.count == a.count ? .codes(codes) : .other("a list")
            case is NSNull: self = .other("null")
            case is [String: Any]: self = .other("an object")
            default: self = .other("\(value)")
            }
        }

        var shown: String {
            switch self {
            case .text(let s): "\"\(s)\""
            case .number(let n): LabelSize.format(n)
            case .list(let l): "\"\(l.joined(separator: " "))\""
            case .codes(let c): "\(c.count) codes"
            case .other(let o): o
            }
        }
    }

    /// The record from its fields, as written in a file. JSON may name the version `lp`, as drafts of the spec did.
    static func build(_ fields: [(String, Raw)], json: Bool) -> LabelMetadataReading {
        var reading = LabelMetadataReading()
        var raw: [String: Raw] = [:]
        for (k, v) in fields where raw[k] == nil { raw[k] = v }
        if json, raw["version"] == nil, let lp = raw["lp"] { raw["version"] = lp }
        let known = Set(LabelMetadata.fields)
        reading.unknownFields = fields.map(\.0).filter { !known.contains($0) && !(json && $0 == "lp") }.sorted()

        let version: String?
        switch raw["version"] {
        case .text(let s): version = s.trimmingCharacters(in: .whitespaces)
        case .number(let n): version = n == n.rounded() ? "\(Int(n)).0" : LabelSize.format(n)
        default: version = nil
        }
        guard let version, !version.isEmpty else {
            reading.notes.append("The print settings have no version; ignored them")
            return reading
        }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard let major = Int(parts[0]), parts.count <= 2, parts.count == 1 || Int(parts[1]) != nil else {
            reading.notes.append("The print settings' version \"\(version)\" can't be read; ignored them")
            return reading
        }
        guard major == LabelMetadata.major else {
            reading.notes.append("The print settings are version \(version), and Peel Good reads only version 1; ignored them")
            return reading
        }

        var record = LabelMetadata(version: version)
        func bad(_ name: String, _ value: Raw, _ want: String) {
            reading.notes.append("\(name) \(value.shown) isn't \(want); ignored it")
        }
        func text(_ name: String) -> String? {
            guard let v = raw[name] else { return nil }
            switch v {
            case .text(let s): return s
            case .number(let n): return LabelSize.format(n)
            default: bad(name, v, "text"); return nil
            }
        }
        func choice<T: RawRepresentable & CaseIterable>(_ name: String, _: T.Type) -> T? where T.RawValue == String {
            guard let v = raw[name] else { return nil }
            if case .text(let s) = v, let c = T(rawValue: s.trimmingCharacters(in: .whitespaces).lowercased()) { return c }
            let all = T.allCases.map(\.rawValue)
            bad(name, v, all.count == 1 ? all[0] : all.dropLast().joined(separator: ", ") + " or " + all.last!)
            return nil
        }
        func number(_ name: String, _ ok: (Double) -> Bool, _ want: String) -> Double? {
            guard let v = raw[name] else { return nil }
            var n: Double?
            switch v {
            case .number(let d): n = d
            case .text(let s): n = Double(s.trimmingCharacters(in: .whitespaces))
            default: n = nil
            }
            guard let n, n.isFinite, ok(n) else { bad(name, v, want); return nil }
            return n
        }
        func list(_ name: String) -> [String]? {
            guard let v = raw[name] else { return nil }
            switch v {
            case .text(let s): return s.split(whereSeparator: \.isWhitespace).map(String.init)
            case .list(let l): return l.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            default: bad(name, v, "a list of words"); return nil
            }
        }

        record.media = choice("media", LabelMetadata.Media.self)
        record.width = number("width", { $0 > 0 && $0 <= 1000 }, "a width in millimetres")
        record.length = number("length", { $0 > 0 && $0 <= 10000 }, "a length in millimetres")
        record.band = number("band", { $0 > 0 && $0 <= (record.width ?? .infinity) }, "a band in millimetres no wider than the tape")
        record.ends = number("ends", { $0 >= 0 && $0 <= 1000 }, "a length in millimetres")
        record.dpi = number("dpi", { $0 > 0 && $0 <= 10000 }, "a resolution in dots per inch")
        record.heads = list("heads")
        record.cut = choice("cut", LabelMetadata.Cut.self)
        record.ink = choice("ink", LabelMetadata.Ink.self)
        record.cutoff = number("cutoff", { (0...100).contains($0) }, "a percentage from 0 to 100")
        record.fit = choice("fit", LabelMetadata.Fit.self)
        record.orientation = choice("orientation", LabelMetadata.Orientation.self)
        record.colours = text("colours")
        record.source = text("source")
        if let v = raw["codes"] {
            switch v {
            case .codes(let c): record.codes = c
            case .text, .list:
                var codes: [LabelMetadata.Code] = []
                for word in list("codes") ?? [] {
                    guard let colon = word.firstIndex(of: ":"), colon != word.startIndex,
                          let decoded = String(word[word.index(after: colon)...]).removingPercentEncoding else {
                        reading.notes.append("code \"\(word)\" isn't format:text; ignored it")
                        continue
                    }
                    codes.append(LabelMetadata.Code(format: String(word[..<colon]), text: decoded))
                }
                record.codes = codes
            default: bad("codes", v, "a list of codes")
            }
        }
        reading.record = record
        return reading
    }
}

/// Finds the `lp` fields in an SVG's `<lp:label>` element or an XMP packet's `rdf:Description`s.
private final class XMLScan: NSObject, XMLParserDelegate {
    enum Mode { case svg, xmp }
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    let mode: Mode
    var fields: [(String, LabelMetadataReader.Raw)] = []
    var foundLabel = false
    var error: String?

    private var prefixes: [String: [String]] = [:]
    private var stack: [(name: String, uri: String?)] = []
    /// The lp property being read in XMP, its text and its list items.
    private var property: (name: String, depth: Int, text: String, items: [String]?)?
    private var item: String?

    init(_ data: Data, mode: Mode) {
        self.mode = mode
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        if !parser.parse(), let e = parser.parserError as NSError?, e.code != XMLParser.ErrorCode.delegateAbortedParseError.rawValue {
            error = "line \(parser.lineNumber)"
        }
    }

    private func lpAttributes(_ attributes: [String: String]) -> [(String, LabelMetadataReader.Raw)] {
        attributes.compactMap { key, value in
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, prefixes[String(parts[0])]?.last == LabelMetadata.namespace else { return nil }
            return (String(parts[1]), .text(value))
        }.sorted { $0.0 < $1.0 }
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = prefixes[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        defer { stack.append((name, namespaceURI)) }
        switch mode {
        case .svg:
            guard !foundLabel, name == "label", namespaceURI == LabelMetadata.namespace, stack.contains(where: { $0.name == "metadata" }) else { return }
            foundLabel = true
            fields = lpAttributes(attributes)
            parser.abortParsing()
        case .xmp:
            if property != nil {
                if name == "li", namespaceURI == Self.rdf { item = "" }
                if name == "Seq" || name == "Bag" || name == "Alt", namespaceURI == Self.rdf, property?.items == nil { property?.items = [] }
                return
            }
            if namespaceURI == LabelMetadata.namespace {
                property = (name, stack.count, "", nil)
            } else if name == "Description", namespaceURI == Self.rdf {
                fields += lpAttributes(attributes)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if item != nil { item! += string } else if property != nil { property!.text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
        guard mode == .xmp, let p = property else { return }
        if name == "li", namespaceURI == Self.rdf, let i = item {
            property?.items = (p.items ?? []) + [i.trimmingCharacters(in: .whitespacesAndNewlines)]
            item = nil
        } else if stack.count == p.depth {
            if let items = p.items {
                fields.append((p.name, .list(items)))
            } else {
                fields.append((p.name, .text(p.text.trimmingCharacters(in: .whitespacesAndNewlines))))
            }
            property = nil
        }
    }
}
