import Foundation
import LabelKit
import PeelGoodCLI
import PeelGoodCore

// info: the print settings saved in files.

struct FileInfoRow: Encodable {
    var file: String
    /// The file holds something in the Peel Good label metadata format, usable or not.
    var found: Bool
    var carrier: String?
    var record: LabelMetadata?
    var notes: [String]
    var unknownFields: [String]
    var imageDPI: Double?
}

func showFileSettings(_ ctx: Context) throws -> ExitCode {
    let urls = ctx.inv.arguments.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    for url in urls where !FileManager.default.fileExists(atPath: url.path) {
        throw CLIError("no file at \(tilde(url.path))", code: .input)
    }
    let rows = urls.map { url in
        let r = LabelMetadataReader.read(url)
        return FileInfoRow(file: url.path, found: r.found, carrier: r.carrier, record: r.record, notes: r.notes,
                           unknownFields: r.unknownFields, imageDPI: r.imageDPI)
    }
    if ctx.json { ctx.emit(rows); return .ok }
    let s = ctx.out
    for row in rows {
        let name = (row.file as NSString).lastPathComponent
        guard row.found || !row.notes.isEmpty else {
            ctx.say("\(s.bold(name)) \(s.dim("no print settings"))")
            continue
        }
        ctx.say("\(s.bold(name)) \(s.dim(row.carrier ?? ""))")
        if let r = row.record {
            ctx.say("  \(s.ok) \(r.summary)")
            for (key, value) in fields(r) { ctx.say("    \(s.dim(key.padding(toLength: 12, withPad: " ", startingAt: 0)))\(value)") }
        }
        if let dpi = row.imageDPI { ctx.say("    \(s.dim("pHYs".padding(toLength: 12, withPad: " ", startingAt: 0)))\(LabelSize.format(dpi)) dpi") }
        for note in row.notes { ctx.say("  \(s.warn) \(s.yellow(note))") }
        if !row.unknownFields.isEmpty { ctx.say("  \(s.dim("ignored, not in version 1.0: " + row.unknownFields.joined(separator: ", ")))") }
    }
    return .ok
}

/// The record's fields as written, in the spec's order.
private func fields(_ r: LabelMetadata) -> [(String, String)] {
    func mm(_ v: Double?) -> String? { v.map { "\(LabelSize.format($0)) mm" } }
    let all: [(String, String?)] = [
        ("version", r.version), ("media", r.media?.rawValue), ("width", mm(r.width)), ("length", mm(r.length)),
        ("band", mm(r.band)), ("ends", mm(r.ends)), ("dpi", r.dpi.map { LabelSize.format($0) }),
        ("heads", r.heads?.joined(separator: " ")), ("cut", r.cut?.rawValue), ("ink", r.ink?.rawValue),
        ("cutoff", r.cutoff.map { "\(LabelSize.format($0))%" }), ("fit", r.fit?.rawValue), ("orientation", r.orientation?.rawValue),
        ("colours", r.colours), ("codes", r.codes.map { $0.map { "\($0.format) \($0.text)" }.joined(separator: "; ") }), ("source", r.source),
    ]
    return all.compactMap { k, v in v.map { (k, $0) } }
}
