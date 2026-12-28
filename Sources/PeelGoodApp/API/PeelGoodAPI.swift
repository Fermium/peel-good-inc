import FermiumAPI
import Foundation
import LabelKit
import PeelGoodCore
import PeelGoodShared

enum UploadLimits {
    static let maxFileBytes = 25 * 1024 * 1024
    static let maxFiles = 10
    static let maxLabels = 50
    static let maxBodyBytes = 64 * 1024 * 1024
    static let requestsPerMinute = 120
    static let printsPerMinute = 30
}

enum PeelGoodAPI {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static let tokenPath = AppIdentity.supportFolderDisplay + "/token"

    static let limits = FermiumAPI.APILimits(maxBodyBytes: UploadLimits.maxBodyBytes, requestsPerMinute: UploadLimits.requestsPerMinute,
                                             buckets: ["prints": UploadLimits.printsPerMinute],
                                             refusesOversizeBeforeReading: false)

    static func param(name: String, location: Parameter.Location, required: Bool, schema: Schema, example: String) -> Parameter {
        Parameter(name: name, location: location, required: required, schema: schema, example: example, description: schema.summary)
    }

    static func sample(verb: Verb, path: String, operationID: String, tag: String, summary: String, detail: String,
                       parameters: [Parameter] = [], body: [Content] = [], bodyRequired: Bool = false,
                       responses: [Response], authenticated: Bool = true, rateBucket: String? = nil) -> Endpoint {
        var e = Endpoint(verb: verb, path: path, operationID: operationID, tag: tag, summary: summary, detail: detail,
                         parameters: parameters, body: body, bodyRequired: bodyRequired, responses: responses,
                         authenticated: authenticated, rateBucket: rateBucket)
        let url = "{base}" + e.examplePath
        let auth = authenticated ? " \(authHeader)" : ""
        switch operationID {
        case "print":
            e.snippets = [
                Snippet(title: "Upload", command: "curl -s\(auth) -F file=@label.pdf -F size=4x6 \(url)"),
                Snippet(title: "Raw body", command: "curl -s\(auth) -H 'Content-Type: application/pdf' --data-binary @label.pdf '\(url)?size=4x6&filename=label.pdf'"),
            ]
        case "preview":
            e.snippets = [
                Snippet(title: "PNG", command: "curl -s\(auth) -F file=@label.pdf -o preview.png '\(url)?format=png&index=0'"),
                Snippet(title: "JSON", command: "curl -s\(auth) -F file=@label.pdf \(url)"),
            ]
        default:
            e.snippets = [Snippet(command: "curl -s\(auth) \(url)")]
        }
        return e
    }

    static let shellTokenPath = tokenPath.replacingOccurrences(of: " ", with: "\\ ")
    static let authHeader = "-H \"Authorization: Bearer $(cat \(shellTokenPath))\""

    static let labelInfoFields: [Field] = [
        Field("index", .integer(), required: true),
        Field("ink", .string("The ink used. Auto picks one per label.", values: Limits.inks.filter { $0 != InkMode.auto.rawValue }), required: true),
        Field("scalePercent", .number("Source to label scale."), required: true),
        Field("rotated", .boolean(), required: true),
        Field("fit", .string("The placement used.", values: Limits.fits)),
        Field("clippedMM", .ref("Clip")),
        Field("trimmed", .boolean("White margins were cut off. Never in fit-page or direct.")),
        Field("placement", .string("Mode, trim, scale and rotation in words, for example \"direct, whole page, no trim, 100.0%, turned clockwise, clipped 3.0 mm left/right, 3.0 mm top/bottom\".")),
        Field("codes", .array(.ref("Code")), required: true),
        Field("warnings", .array(.string()), required: true),
    ]

    static let printOrderHelp = "When the files are a file set: the file and page of each label, in the order they print."

    static let components: [(String, Schema)] = [
        ("Health", .object([
            Field("status", .string("Always ok.", values: ["ok"]), required: true),
            Field("version", .string("App version."), required: true),
            Field("http", .boolean("HTTP API is on."), required: true),
            Field("mcp", .boolean("MCP server is on."), required: true),
            Field("port", .integer("Port the server listens on."), required: true),
        ])),
        ("Printer", .object([
            Field("name", .string("CUPS queue name. Use it to address the printer."), required: true),
            Field("displayName", .string("Name shown in the app."), required: true),
            Field("model", .string("Make and model."), required: true),
            Field("isDefault", .boolean("The default printer."), required: true),
            Field("isLabelPrinter", .boolean("A 4 in thermal printer (prints 1-bit labels)."), required: true),
            Field("state", .string(values: ["idle", "printing", "stopped", "unknown"]), required: true),
            Field("size", .string("Current label size, width x height in inches."), required: true),
            Field("fit", .string(values: Limits.fits), required: true),
            Field("ink", .string(values: Limits.inks), required: true),
            Field("scale", .number("Direct placement's scale, in percent.")),
            Field("darkness", .integer("Zebra only, when set: added to the printer's own darkness for Peel Good's labels (^MD).",
                                       min: Limits.darkness.lowerBound, max: Limits.darkness.upperBound)),
            Field("printSpeed", .integer("Zebra only, when set: print speed for Peel Good's labels, in/s (^PR).",
                                         min: Limits.printSpeed.lowerBound, max: Limits.printSpeed.upperBound)),
        ])),
        ("BrotherTarget", .object([
            Field("target", .string("usb, usb/ID, or an address or host name."), required: true),
        ])),
        ("BrotherPrinter", .object([
            Field("name", .string("Name to address the printer by."), required: true),
            Field("displayName", .string(), required: true),
            Field("model", .string("PT-P750W and so on."), required: true),
            Field("serial", .string(), required: true),
            Field("usb", .string("USB serial number, once seen on USB.")),
            Field("host", .string("Address or host name, once added on the network.")),
            Field("prefers", .string("Connection tried first.", values: ["usb", "network"]), required: true),
            Field("tape", .string("Loaded tape, as last reported.")),
            Field("tested", .boolean("Someone has printed on this model with Peel Good."), required: true),
        ])),
        ("FileSet", .object([
            Field("name", .string("What the set is addressed by."), required: true),
            Field("isEnabled", .boolean("Default true.")),
            Field("files", .string("Regular expression for a file name, ignoring case. Group 1 is what the files of one set share, group 2 says which file it is."), required: true),
            Field("order", .array(.string(), "Group 2 values, in the order they print."), required: true),
            Field("keys", .array(.string(), "Regular expressions for page text, each with a group. Pages where the same key finds the same value print together. Earlier keys win. Spaces and case in the value don't count."), required: true),
            Field("wait", .number("Seconds a watched folder holds a file for the others, 1 to 60. Default 3.")),
        ], "Files that print as one job, page by page in groups. Groups follow the first file's pages. Every page prints once; what matches nothing prints last, with a warning.")),
        ("Message", .object([
            Field("message", .string(), required: true),
        ])),
        ("Clip", .object([
            Field("left", .number("mm"), required: true),
            Field("right", .number("mm"), required: true),
            Field("top", .number("mm"), required: true),
            Field("bottom", .number("mm"), required: true),
        ], "How far the page runs off each edge of the label, in mm, as the label prints. Absent when nothing is clipped.")),
        ("Size", .object([
            Field("size", .string("Width x height in inches. Pass this as size."), required: true),
            Field("display", .string("Size as shown in the app."), required: true),
            Field("widthInches", .number(), required: true),
            Field("heightInches", .number(), required: true),
            Field("source", .string("Reported by the printer, or a standard roll size.", values: ["printer", "catalog"]), required: true),
            Field("supported", .boolean("The printer can print this size."), required: true),
            Field("reason", .string("Why the size isn't supported.")),
            Field("current", .boolean("The size set for this printer."), required: true),
        ])),
        ("PrintUpload", .object([
            Field("file", .array(.string(format: "binary")), required: true),
            Field("printer", .string()),
            Field("size", .string()),
            Field("fit", .string(Limits.fitDescription, values: Limits.fits)),
            Field("scale", .number(Limits.scaleDescription)),
            Field("rotate", .string("auto turns the page when the placement needs it; none keeps it as drawn.", values: RotationMode.allCases.map(\.rawValue))),
            Field("ink", .string(values: Limits.inks)),
            Field("snap", .boolean(Limits.snapDescription)),
            Field("copies", .integer(min: Limits.copies.lowerBound, max: Limits.copies.upperBound)),
        ], "Up to \(UploadLimits.maxFiles) files, each sent as a part named file, up to \(UploadLimits.maxFileBytes / 1_048_576) MB each and \(UploadLimits.maxLabels) pages in all. Every page of every file prints.")),
        ("Code", .object([
            Field("symbology", .string("QR, Code128, DataMatrix, and so on."), required: true),
            Field("payload", .string(), required: true),
            Field("scannable", .boolean("Still decodes from the finished label."), required: true),
            Field("severity", .string(values: ["ok", "caution", "error"])),
            Field("message", .string()),
        ])),
        ("Job", .object([
            Field("id", .string(format: "uuid"), required: true),
            Field("created", .string(format: "date-time"), required: true),
            Field("source", .string("Files sent with the request.", values: ["upload"]), required: true),
            Field("status", .string("waiting: still counting down, or waiting for Print in the preview, when the reply was sent. List jobs to see how it ended.",
                                    values: ["printed", "cancelled", "failed", "waiting"]), required: true),
            Field("files", .array(.string()), required: true),
            Field("printer", .string(), required: true),
            Field("size", .string(), required: true),
            Field("copies", .integer(), required: true),
            Field("labels", .integer("Labels per copy: one per page."), required: true),
            Field("codesFound", .integer("Barcodes and QR codes found on the source."), required: true),
            Field("codesVerified", .integer("Codes that still scan on the label."), required: true),
            Field("codesMissing", .array(.string(), "Payloads of codes that won't scan."), required: true),
            Field("warnings", .array(.string()), required: true),
            Field("printerJobID", .string("Job id from the print system.")),
            Field("error", .string()),
            Field("rule", .string("The rule that matched, or Everything else.")),
            Field("action", .string("countdown: prints after the countdown unless cancelled. review: waits for Print in the preview.",
                                    values: ["countdown", "review"])),
            Field("labelDetails", .array(.ref("LabelInfo"), "Per label, once composed.")),
            Field("printOrder", .array(.string(), printOrderHelp)),
        ])),
        ("LabelInfo", .object(labelInfoFields)),
        ("LabelPreview", .object(labelInfoFields + [
            Field("width", .integer("Pixels at printer resolution."), required: true),
            Field("height", .integer(), required: true),
            Field("png", .string("PNG image, base64.", format: "byte"), required: true),
        ])),
        ("Preview", .object([
            Field("printer", .string(), required: true),
            Field("size", .string(), required: true),
            Field("rule", .string("The rule that matched, or Everything else.")),
            Field("copies", .integer(), required: true),
            Field("action", .string("What printing would do.", values: ["countdown", "review"]), required: true),
            Field("labels", .integer(), required: true),
            Field("codesFound", .integer(), required: true),
            Field("codesVerified", .integer(), required: true),
            Field("codesMissing", .array(.string()), required: true),
            Field("warnings", .array(.string()), required: true),
            Field("printOrder", .array(.string(), printOrderHelp)),
            Field("images", .array(.ref("LabelPreview")), required: true),
        ])),
        ("Error", .object([
            Field("error", .object([
                Field("code", .string("Stable code, for example printer_not_found."), required: true),
                Field("message", .string(), required: true),
            ]), required: true),
        ])),
    ]

    enum Example {
        static func json<T: Encodable>(_ value: T) -> JSONValue {
            JSONValue(parsing: String(decoding: (try? APIJSON.encoder.encode(value)) ?? Data("null".utf8), as: UTF8.self)) ?? .null
        }

        static let printerValue = APIPrinter(name: "MUNBYN_ITPP941AP", displayName: "MUNBYN ITPP941AP", model: "MUNBYN ITPP941AP-AirPrint",
                                        isDefault: true, isLabelPrinter: true, state: "idle", size: "4x6", fit: "fill", ink: "auto")
        static let sizeValue = APISize(size: "4x6", display: "4 \u{00D7} 6 in", widthInches: 4, heightInches: 6, source: "printer",
                                  supported: true, reason: nil, current: true)
        static let jobValue = APIJob(id: "6F1C2A8E-3B7D-4E51-9C0A-2D4E5F6A7B8C", created: Date(timeIntervalSince1970: 1_793_300_000),
                                     source: "upload", status: .printed, files: ["order-1234-label.pdf"], printer: "MUNBYN_ITPP941AP",
                                     size: "4x6", copies: 1, labels: 2, codesFound: 2, codesVerified: 2, codesMissing: [], warnings: [],
                                     savedPDF: nil,
                                     printerJobID: "MUNBYN_ITPP941AP-42", error: nil, rule: "Everything else", action: "countdown",
                                     labelDetails: [info(0), info(1)])
        static func info(_ i: Int) -> APILabelInfo {
            APILabelInfo(index: i, ink: "crisp", scalePercent: 100, rotated: false, fit: "fill", trimmed: true,
                         placement: "fill, trimmed (trimmed to content), 100.0%, not turned", codes: [code], warnings: [])
        }
        static let code = APICode(symbology: "QR", payload: "1Z999AA10123456784", scannable: true, severity: "ok", message: nil)
        static let previewValue = APIPreview(printer: "MUNBYN_ITPP941AP", size: "4x6", rule: "Everything else", copies: 1, action: "countdown",
                                             labels: 1, codesFound: 1, codesVerified: 1, codesMissing: [], warnings: [],
                                             images: [APILabelPreview(info(0), width: 812, height: 1218, png: Data("PNG\u{2026}".utf8))])
        static let healthValue = APIHealth(status: "ok", version: "0.1", http: true, mcp: true, port: APISettings.defaultPort)
        static let errorValue = APIErrorBody(error: .init(code: "printer_not_found", message: "Printer Zebra not found."))

        static let brotherTarget: JSONValue = ["target": "usb"]
        static let brother: JSONValue = ["name": "Brother_D5G936714", "displayName": "Brother PT-P750W", "model": "PT-P750W",
                                         "serial": "D5G936714", "usb": "000D5G936714", "host": "192.168.1.60", "prefers": "usb",
                                         "tape": "24 mm black on white", "tested": true]
        static let removed: JSONValue = ["message": "Removed Brother PT-P750W (Brother_D5G936714). The printer isn't changed."]
        static let fileSet: JSONValue = ["name": "Orders", "isEnabled": true, "files": "^(batch-[0-9]+)-(note|label)\\.pdf$", "order": ["note", "label"],
                                         "keys": ["Order #([0-9]+)"], "wait": 3]
        static let deletedSet: JSONValue = ["message": "Deleted Orders"]
        static let printer = json(printerValue)
        static let size = json(sizeValue)
        static let health = json(healthValue)
        static let job = json(jobValue)
        static let preview = json(previewValue)
        static let error = json(errorValue)
    }

    static func json(_ schema: Schema, _ example: JSONValue?) -> Content {
        Content(mediaType: "application/json", schema: schema, example: example)
    }

    static func ok(_ description: String, _ schema: Schema, _ example: JSONValue) -> Response {
        Response(status: 200, description: description, content: [json(schema, example)])
    }

    static func error(_ status: Int, _ description: String) -> Response {
        Response(status: status, description: description, content: [json(.ref("Error"), Example.error)])
    }

    static let printBody: [Content] = [
        Content(mediaType: "multipart/form-data", schema: .ref("PrintUpload"), example: nil),
        Content(mediaType: "application/pdf", schema: .string("The file itself. Options go in the query.", format: "binary"), example: nil),
        Content(mediaType: "image/*", schema: .string("PNG, JPEG, SVG, TIFF, GIF or HEIC. Options go in the query.", format: "binary"), example: nil),
    ]

    static let optionParameters: [Parameter] = [
        param(name: "printer", location: .query, required: false, schema: .string("Queue name or display name. Defaults to the default printer set in Peel Good Inc."), example: "MUNBYN_ITPP941AP"),
        param(name: "size", location: .query, required: false, schema: .string("Label size like 4x6, 2.25x1.25 or 100x150mm. Defaults to the printer's size."), example: "4x6"),
        param(name: "fit", location: .query, required: false, schema: .string(Limits.fitDescription, values: Limits.fits), example: "fit-page"),
        param(name: "scale", location: .query, required: false, schema: .number(Limits.scaleDescription), example: "100"),
        param(name: "rotate", location: .query, required: false, schema: .string("auto turns the page when the placement needs it; none keeps it as drawn.", values: RotationMode.allCases.map(\.rawValue)), example: "auto"),
        param(name: "ink", location: .query, required: false, schema: .string(values: Limits.inks), example: "auto"),
        param(name: "snap", location: .query, required: false, schema: .boolean(Limits.snapDescription), example: "true"),
        param(name: "copies", location: .query, required: false, schema: .integer(min: Limits.copies.lowerBound, max: Limits.copies.upperBound), example: "1"),
        param(name: "filename", location: .query, required: false, schema: .string("Name for a raw body, shown in jobs."), example: "label.pdf"),
    ]

    static let uploadErrors = [error(400, "Bad options, no file, or a path instead of a file."), error(404, "No such printer."),
                                       error(413, "Too many files or pages, or a file is too large."), error(415, "Not a PDF, SVG or image."),
                                       error(422, "Unreadable file or unsupported size."), error(429, "Too many requests. Wait for Retry-After seconds.")]

    static let common = [error(401, "Missing or wrong token."), error(403, "Request from a browser or another host.")]

    static let endpoints: [Endpoint] = [
        sample(verb: .get, path: "/v1/health", operationID: "health", tag: "Status", summary: "Check the server",
                 detail: "Returns ok while Peel Good Inc. is running.",
                 responses: [ok("Server is running.", .ref("Health"), Example.health)] + common),
        sample(verb: .get, path: "/v1/printers", operationID: "listPrinters", tag: "Printers", summary: "List printers",
                 detail: "Printers that can take a 4x6 label or smaller, label printers first.",
                 responses: [ok("Printers.", .array(.ref("Printer")), .array([Example.printer]))] + common),
        sample(verb: .get, path: "/v1/printers/{name}/sizes", operationID: "listSizes", tag: "Printers", summary: "List label sizes",
                 detail: "The printer's presets plus standard roll sizes, each marked supported or not.",
                 parameters: [param(name: "name", location: .path, required: true,
                                        schema: .string("Queue name or display name."), example: "MUNBYN_ITPP941AP")],
                 responses: [ok("Sizes.", .array(.ref("Size")), .array([Example.size])), error(404, "No such printer.")] + common),
        sample(verb: .post, path: "/v1/printers/brother", operationID: "addBrotherPrinter", tag: "Printers", summary: "Add a Brother printer",
                 detail: "Adds a Brother P-touch tape printer, as Settings > Printers > Add Brother Printer does. target is usb for the one on USB (usb/ID for one of several), or its address or host name. Peel Good asks the printer its model, serial and tape; a printer added over USB and again by address is one printer with both connections. Nothing prints.",
                 body: [json(.ref("BrotherTarget"), Example.brotherTarget)], bodyRequired: true,
                 responses: [ok("The printer as Peel Good remembers it.", .ref("BrotherPrinter"), Example.brother),
                             error(400, "No target, or several Brothers on USB."), error(404, "No Brother printer on USB."),
                             error(422, "The printer didn't answer, or Editor Lite is on.")] + common),
        sample(verb: .delete, path: "/v1/printers/brother/{name}", operationID: "removeBrotherPrinter", tag: "Printers", summary: "Remove a Brother printer",
                 detail: "Forgets a Brother printer added to Peel Good, with its settings here. The printer isn't changed.",
                 parameters: [param(name: "name", location: .path, required: true,
                                    schema: .string("Name, display name or serial number."), example: "Brother_D5G936714")],
                 responses: [ok("Removed.", .ref("Message"), Example.removed), error(404, "No such Brother printer.")] + common),
        sample(verb: .get, path: "/v1/file-sets", operationID: "listFileSets", tag: "File sets", summary: "List file sets",
                 detail: "File sets in the order they're tried. The files of one set print as one job, page by page in groups, whether they're dropped, sent or found in a watched folder together.",
                 responses: [ok("File sets.", .array(.ref("FileSet")), .array([Example.fileSet]))] + common),
        sample(verb: .post, path: "/v1/file-sets", operationID: "saveFileSet", tag: "File sets", summary: "Add or change a file set",
                 detail: "Adds a file set, or changes the one with the same name; fields left out keep their value. Each file still follows its own rule. The rules need the same printer, size, copies and cut, or the files print one after another. Preview the files to see the order.",
                 body: [json(.ref("FileSet"), Example.fileSet)], bodyRequired: true,
                 responses: [ok("The file set as saved.", .ref("FileSet"), Example.fileSet), error(400, "The set can't work. The message says why.")] + common),
        sample(verb: .delete, path: "/v1/file-sets/{name}", operationID: "deleteFileSet", tag: "File sets", summary: "Delete a file set",
                 detail: "Deletes a file set by name. Files and rules aren't touched.",
                 parameters: [param(name: "name", location: .path, required: true, schema: .string("The set's name."), example: "Orders")],
                 responses: [ok("Deleted.", .ref("Message"), Example.deletedSet), error(404, "No such file set.")] + common),
        sample(verb: .post, path: "/v1/print", operationID: "print", tag: "Printing", summary: "Print a file",
                 detail: "Prints files sent with the request, as multipart form data or as the raw body. Every page of every file prints. It goes through the rules (How it arrives: From another app) and the popover like a dropped file: the countdown can be cancelled, and when Before printing is Show preview, or a rule shows the preview or asks, it waits for Print. The reply comes when the job ends, or after 120 seconds with status waiting. Files on this Mac, the clipboard and reprinting aren't available over HTTP.",
                 parameters: optionParameters,
                 body: printBody, bodyRequired: true,
                 responses: [ok("The job ended: printed or cancelled.", .ref("Job"), Example.job),
                             Response(status: 202, description: "Still waiting after 120 seconds. List jobs later to see how it ended.",
                                      content: [json(.ref("Job"), Example.job)])] + uploadErrors
                     + [error(500, "The print system refused the job.")] + common, rateBucket: "prints"),
        sample(verb: .post, path: "/v1/preview", operationID: "preview", tag: "Printing", summary: "Preview labels",
                 detail: "Same input as print. Returns each label as it would print, with the codes found and whether they still scan. Nothing prints.",
                 parameters: [
                     param(name: "format", location: .query, required: false,
                               schema: .string("json returns every label as base64; png returns one image.", values: ["json", "png"]), example: "png"),
                     param(name: "index", location: .query, required: false,
                               schema: .integer("Label to return as PNG, from 0.", min: 0), example: "0"),
                 ] + optionParameters,
                 body: printBody, bodyRequired: true,
                 responses: [Response(status: 200, description: "Preview.", content: [
                     json(.ref("Preview"), Example.preview),
                     Content(mediaType: "image/png", schema: .string(format: "binary"), example: nil),
                 ])] + uploadErrors + common, rateBucket: "prints"),
        sample(verb: .get, path: "/v1/jobs", operationID: "listJobs", tag: "Printing", summary: "List recent jobs",
                 detail: "Jobs printed from HTTP uploads since Peel Good Inc. opened, newest first.",
                 responses: [ok("Jobs.", .array(.ref("Job")), .array([Example.job]))] + common),
        sample(verb: .get, path: "/openapi.json", operationID: "openAPI", tag: "Docs", summary: "Get this document",
                 detail: "The OpenAPI 3.1 description of this API. No token needed.",
                 responses: [Response(status: 200, description: "OpenAPI document.",
                                      content: [Content(mediaType: "application/json", schema: .object([]), example: nil)])],
                 authenticated: false),
    ]

    static var description: APIDescription {
        APIDescription(
            title: "Peel Good Inc.",
            docsTitle: "Peel Good Inc. API",
            version: appVersion,
            summary: "Print shipping labels from other apps on this Mac. The server only listens on 127.0.0.1. Send the token from \(tokenPath) as a bearer token. Requests with an Origin header are refused. Only files sent with a request can print.",
            tokenPath: tokenPath,
            bearerDescription: "Contents of \(tokenPath).",
            endpoints: endpoints,
            components: components
        )
    }

    static func intro(port: Int) -> String {
        let base = "http://127.0.0.1:\(port)"
        return """
        <p>Version \(escaped(appVersion)). Listens on <code>\(base)</code> only.</p>
        <p>Every request except this page and <a href="/openapi.json">openapi.json</a> needs the token in
        <code>\(tokenPath)</code>:</p>
        <pre>curl -s \(escaped(authHeader)) \(base)/v1/health</pre>
        <p>Only files sent with a request print: up to \(UploadLimits.maxFiles) files of \(UploadLimits.maxFileBytes / 1_048_576) MB,
        \(UploadLimits.maxLabels) pages in all, and \(UploadLimits.printsPerMinute) prints or previews a minute.
        Files on this Mac, the clipboard and reprinting aren't available over HTTP.</p>
        <p>Requests with an <code>Origin</code> header are refused, so web pages can't call the API.
        MCP clients connect to <code>\(base)/mcp</code> with the same token.</p>
        """
    }

    static func exampleJSON(_ e: Endpoint) -> String? {
        (e.body.first { $0.mediaType == "application/json" }?.example
            ?? e.responses.first { $0.status == 200 }?.content.first { $0.mediaType == "application/json" }?.example)?.serialized()
    }

    static func responseExample(_ e: Endpoint) -> String? {
        e.responses.first { $0.status == 200 }?.content.first { $0.mediaType == "application/json" }?.example?.serialized()
    }

    static func requestExample(_ e: Endpoint) -> String? {
        e.body.first { $0.mediaType == "application/json" }?.example?.serialized()
    }

    static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
