import FermiumAPI
import Foundation
import LabelKit
import PeelGoodCore

enum MCPPermission: String, Sendable {
    case none
    case localFiles
    case settings

    var settingTitle: String {
        switch self {
        case .none: ""
        case .localFiles: "Let MCP print files from this Mac"
        case .settings: "Let MCP change settings"
        }
    }

    @MainActor var refusal: APIError {
        let how = self == .settings ? "Set \u{201C}\(settingTitle)\u{201D} to For 45 Minutes or Always"
                                    : "Turn on \u{201C}\(settingTitle)\u{201D}"
        var message = "\(how) in Peel Good Inc. Settings > API, then try again."
        if self == .settings, let ended = APIController.shared.mcpSettingsEnded {
            message = "\u{201C}\(settingTitle)\u{201D} was set to For 45 Minutes and turned itself off at "
                + "\(ended.formatted(date: .abbreviated, time: .shortened)). " + message + " Always keeps it on."
        }
        return APIError(status: 403, code: "permission_required", message: message)
    }

    @MainActor var isGranted: Bool {
        switch self {
        case .none: true
        case .localFiles: APIController.shared.mcpCanUseLocalFiles
        case .settings: APIController.shared.mcpCanChangeSettings
        }
    }
}

enum MCPTools {
    static let instructions = """
    Peel Good Inc. prints shipping labels on this Mac's label printer. Every page of every file becomes one label. \
    Use preview_label to check the result and whether barcodes still scan before printing. \
    Prints go through the app's rules and show on screen like a dropped file: a short countdown the user can cancel, \
    or a preview that waits for Print when the user asked for that. A print call returns when the job ends \
    (printed, cancelled or failed) or after 120 seconds with status waiting; list_jobs shows how it ended. \
    Send files as content_base64. Paths on this Mac, the clipboard and reprinting need the user to turn on \
    "Let MCP print files from this Mac"; changing settings and rules needs "Let MCP change settings". \
    Both are in Peel Good Inc. Settings > API. Tools that need a permission say so in their error.
    """

    static let options: [String: JSONValue] = [
        "printer": ["type": "string", "description": "Queue name or display name from list_printers. Defaults to the default printer set in Peel Good Inc."],
        "size": ["type": "string", "description": "Label size like 4x6, 2.25x1.25 or 100x150mm. Defaults to the printer's size."],
        "fit": ["type": "string", "enum": .array(Limits.fits.map { .string($0) }), "description": .string(Limits.fitDescription)],
        "scale": ["type": "number", "minimum": .number(Limits.scalePercent.lowerBound), "maximum": .number(Limits.scalePercent.upperBound),
                 "description": .string(Limits.scaleDescription)],
        "rotate": ["type": "string", "enum": .array(RotationMode.allCases.map { .string($0.rawValue) }),
                   "description": "auto (default) turns the page when the placement needs it; none keeps it as drawn; cw or ccw always turn it."],
        "ink": ["type": "string", "enum": .array(Limits.inks.map { .string($0) }), "description": .string(inkDescription)],
        "snap": ["type": "boolean", "description": .string(Limits.snapDescription)],
    ]

    static var inkDescription: String { InkMode.allCases.map { "\($0.rawValue): \($0.help)" }.joined(separator: "; ") + "." }

    static let fileInput: [String: JSONValue] = [
        "content_base64": ["type": "string", "description": "The file, base64. Up to 25 MB."],
        "filename": ["type": "string", "description": "Name for content_base64, with extension, for example label.pdf."],
        "path": ["type": "string", "description": "Absolute path to a PDF, SVG or image on this Mac. Needs \"Let MCP print files from this Mac\"."],
        "paths": ["type": "array", "items": ["type": "string"], "description": "Several absolute paths to print as one job, such as the files of a file set. Needs \"Let MCP print files from this Mac\"."],
    ]

    static let copies: [String: JSONValue] = ["copies": ["type": "integer", "minimum": .number(Double(Limits.copies.lowerBound)), "maximum": .number(Double(Limits.copies.upperBound))]]

    static func schema(_ props: [String: JSONValue]..., required: [String] = []) -> JSONValue {
        let merged = props.reduce(into: [String: JSONValue]()) { $0.merge($1) { a, _ in a } }
        var pairs: [(String, JSONValue)] = [("type", "object"), ("properties", .object(merged.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))]
        if !required.isEmpty { pairs.append(("required", .array(required.map { JSONValue.string($0) }))) }
        return .object(pairs)
    }

    static let settingsProps: [String: JSONValue] = [
        "defaultPrinter": ["type": "string", "description": "Queue name or display name."],
        "countdownSeconds": ["type": "number", "minimum": .number(Limits.countdownSeconds.lowerBound), "maximum": .number(Limits.countdownSeconds.upperBound), "description": "Wait before printing a dropped file. 0 prints right away."],
        "alwaysPreview": ["type": "boolean", "description": "Before printing: Show preview instead of counting down."],
        "newFilesAction": ["type": "string", "enum": .array(RuleAction.allCases.map { .string($0.rawValue) }),
                           "description": "Rules > New files: what files in watched folders do when no rule says. ask sends a notification, review shows the preview."],
        "playSounds": ["type": "boolean"],
        "hiddenPrinters": ["type": "array", "items": ["type": "string"], "description": "Queue names hidden from the app's lists."],
        "tagAfterPrint": ["type": "boolean", "description": "Add Finder tag to printed files."],
        "tagName": ["type": "string", "maxLength": .number(Double(Limits.tagNameLength))],
        "tagColor": ["type": "string", "enum": .array(FinderTag.Color.allCases.map { .string($0.name) })],
        "afterPrint": ["type": "string", "enum": .array(AfterPrintAction.allCases.map { .string($0.rawValue) }), "description": "What happens to the original file after printing."],
        "renameSuffix": ["type": "string", "description": "For afterPrint rename."],
        "moveFolder": ["type": ["string", "null"], "description": "Existing folder, for afterPrint move."],
        "keepHistoryDays": ["type": "integer", "minimum": .number(Double(Limits.historyDays.lowerBound)), "maximum": .number(Double(Limits.historyDays.upperBound)), "description": "Days to keep printed labels for reprinting. 0 keeps them forever."],
        "httpEnabled": ["type": "boolean", "description": "The local HTTP API."],
        "port": ["type": "integer", "minimum": 1024, "maximum": 65535, "description": "Changes a second after the reply; reconnect on the new port."],
    ]

    static let printerProps: [String: JSONValue] = [
        "printer": ["type": "string", "description": "Queue name or display name."],
        "size": ["type": "string", "description": "Label size, like 4x6."],
        "fit": ["type": "string", "enum": .array(Limits.fits.map { .string($0) }),
                "description": "The printer's default placement, used when neither the call nor the matching rule gives one. fit-page prints the whole page as designed (no trim, never scaled up); direct prints it at physical size, 1:1, times scale."],
        "scale": ["type": "number", "minimum": .number(Limits.scalePercent.lowerBound), "maximum": .number(Limits.scalePercent.upperBound),
                 "description": "The printer's default scale for direct placement, in percent (100 is physical size)."],
        "coverGrowth": ["type": "number", "minimum": .number(Limits.coverGrowth.lowerBound), "maximum": .number(Limits.coverGrowth.upperBound),
                       "description": .string(Limits.coverGrowthDescription)],
        "ink": ["type": "string", "enum": .array(Limits.inks.map { .string($0) })],
        "cutoff": ["type": "number", "minimum": .number(Limits.cutoff.lowerBound), "maximum": .number(Limits.cutoff.upperBound), "description": "Gray level below which a dot prints black."],
        "toneGamma": ["type": "number", "minimum": .number(Limits.toneGamma.lowerBound), "maximum": .number(Limits.toneGamma.upperBound), "description": "Dot gain for photo and halftone. 1 turns tone correction off."],
        "nudgeXmm": ["type": "number", "minimum": .number(Limits.nudgeMM.lowerBound), "maximum": .number(Limits.nudgeMM.upperBound), "description": "Alignment, + moves right."],
        "nudgeYmm": ["type": "number", "minimum": .number(Limits.nudgeMM.lowerBound), "maximum": .number(Limits.nudgeMM.upperBound), "description": "Alignment, + moves down."],
        "darkness": ["type": ["integer", "null"], "minimum": .number(Double(Limits.darkness.lowerBound)), "maximum": .number(Double(Limits.darkness.upperBound)), "description": .string(Limits.darknessDescription)],
        "printSpeed": ["type": ["integer", "null"], "minimum": .number(Double(Limits.printSpeed.lowerBound)), "maximum": .number(Double(Limits.printSpeed.upperBound)), "description": .string(Limits.printSpeedDescription)],
    ]

    static var ruleFormat: String {
        let fields = RuleCondition.Field.allCases.map { f -> String in
            let choices = f.choices.isEmpty ? "" : " values one of \(f.choices.map(\.0).joined(separator: "|"))"
            return "\(f.rawValue) (ops \(f.ops.map(\.rawValue).joined(separator: "|"))\(choices))"
        }.joined(separator: "; ")
        return """
        A rule is {name, isEnabled, matchAll, conditions: [{field, op, values: [text], number}], \
        outcome: {printer, size, fit: fill|fit-page|direct|cover, scale: percent for direct, coverGrowth: maximum label zoom in percent for cover to line barcodes up with the printhead's dots, ink, snap: false to leave barcodes off the dot grid, cut: full|half|chain|none for tape printers, action: print|review|ask, copies, tag: default|none|{name, color}}}. \
        Outcome fields left out use the default printer and its settings; action review shows the preview. \
        tag default uses the tag in General, none adds no tag; nothing is tagged while General's Finder tag is off. \
        Rules run top to bottom; the first match wins, else Everything else, which always uses the default printer and its settings. \
        Fields: \(fields).
        """
    }

    static let fileSetFormat = """
        A file set prints files that belong together as one job, page by page in groups: for each order its note, then its label. \
        It is {name, isEnabled, files, order, keys, wait}. files is a regular expression for a file name, ignoring case: group 1 is what the files of one set share, group 2 says which file it is. \
        order lists the group 2 values in print order. keys are regular expressions for page text, each with a group: pages where the same key finds the same value print together, and earlier keys win. \
        wait is how many seconds a watched folder holds a file for the others, 1 to 60 (default 3). \
        Groups follow the first file's pages. Every page prints once; what matches nothing prints last, with a warning. \
        Each file follows its own rule; the rules need the same printer, size, copies and cut. \
        Check a set with preview_label and paths: printOrder lists the pages.
        """

    static let ruleInput: JSONValue = ["type": "object", "description": "Fields to set. Fields left out keep their value."]

    static func readOnly() -> MCPToolAnnotations { MCPToolAnnotations(readOnly: true, openWorld: false) }
    static func prints() -> MCPToolAnnotations { MCPToolAnnotations(readOnly: false, destructive: false, idempotent: false, openWorld: true) }
    static func edits(destructive: Bool = false) -> MCPToolAnnotations { MCPToolAnnotations(readOnly: false, destructive: destructive, idempotent: !destructive, openWorld: false) }

    static let localNote = " Needs \"Let MCP print files from this Mac\" in Settings > API."
    static let settingsNote = " Needs \"Let MCP change settings\" in Settings > API."

    static let catalog: [(tool: MCPTool, permission: MCPPermission)] = [
        entry(name: "list_printers", title: "List printers", description: "Printers that can take a 4x6 label or smaller, with their current size and settings.",
              inputSchema: schema(), annotations: readOnly(), .none),
        entry(name: "list_sizes", title: "List label sizes", description: "Label sizes for a printer, each marked supported or not.",
              inputSchema: schema(["printer": options["printer"]!]), annotations: readOnly(), .none),
        entry(name: "print_label", title: "Print label",
              description: "Prints a PDF, SVG or image. Every page becomes a label. Goes through the rules and the on-screen countdown, or waits for Print when Before printing is Show preview or the rule shows the preview or asks. Returns when the job ends, or after 120 seconds with status waiting (see list_jobs). The reply names the matching rule and, per label, the ink used, scale, rotation and codes. A path" + localNote,
              inputSchema: schema(fileInput, options, copies), annotations: prints(), .none),
        entry(name: "preview_label", title: "Preview label",
              description: "Shows each label as it would print, with the matching rule, the ink used, scale, rotation, and whether its barcodes and QR codes still scan. Nothing prints. A path" + localNote,
              inputSchema: schema(fileInput, options), annotations: readOnly(), .none),
        entry(name: "print_clipboard", title: "Print clipboard", description: "Prints the PDF, image or files on the clipboard. Goes through the rules and the on-screen countdown, or waits for Print when Before printing is Show preview or the rule shows the preview or asks. Returns when the job ends, or after 120 seconds with status waiting (see list_jobs). The reply names the matching rule and, per label, the ink used, scale, rotation and codes." + localNote,
              inputSchema: schema(options, copies), annotations: prints(), .localFiles),
        entry(name: "reprint_last", title: "Reprint last label", description: "Sends the last printed labels again to the same printer, 1:1, with the on-screen countdown (or Print, when Before printing is Show preview). Returns when the job ends, or after 120 seconds with status waiting." + localNote,
              inputSchema: schema(copies), annotations: prints(), .localFiles),
        entry(name: "list_jobs", title: "List recent jobs", description: "Jobs sent through the API or MCP since Peel Good Inc. opened, newest first, with how each ended: printed, cancelled, failed or still waiting.",
              inputSchema: schema(), annotations: readOnly(), .none),
        entry(name: "get_settings", title: "Get settings",
              description: "All settings: general, files, per printer, watched folders, and the API switches and permissions.",
              inputSchema: schema(), annotations: readOnly(), .none),
        entry(name: "update_settings", title: "Change settings",
              description: "Changes app settings. Only the fields given change. MCP can't change the MCP switch, its permissions or the token." + settingsNote,
              inputSchema: schema(settingsProps), annotations: edits(), .settings),
        entry(name: "set_printer_settings", title: "Change printer settings",
              description: "Changes one printer's label size, scaling, ink, threshold or alignment, and a Zebra's darkness and print speed for Peel Good's labels." + settingsNote,
              inputSchema: schema(printerProps, required: ["printer"]), annotations: edits(), .settings),
        entry(name: "add_brother_printer", title: "Add Brother printer",
              description: "Adds a Brother P-touch tape printer, as Settings > Printers > Add Brother Printer does: target usb for the one on USB (usb/ID for one of several), or its address or host name. Peel Good asks the printer its model, serial and tape (USB status, or SNMP on the network). A printer added over USB and again by address is one printer with both connections. Nothing prints." + settingsNote,
              inputSchema: schema(["target": ["type": "string", "description": "usb, usb/ID, or an address or host name such as 192.168.1.60."]], required: ["target"]),
              annotations: MCPToolAnnotations(readOnly: false, destructive: false, idempotent: true, openWorld: true), .settings),
        entry(name: "remove_brother_printer", title: "Remove Brother printer",
              description: "Forgets a Brother printer added to Peel Good, by its name, display name or serial number, with its settings here. The printer isn't changed." + settingsNote,
              inputSchema: schema(["printer": ["type": "string", "description": "Name from list_printers, such as Brother_D5G936714."]], required: ["printer"]),
              annotations: edits(destructive: true), .settings),
        entry(name: "set_watched_folders", title: "Set watched folders",
              description: "Replaces the folders watched for new labels. Pass an empty list to stop watching." + settingsNote,
              inputSchema: schema(["folders": ["type": "array", "items": ["type": "string"], "description": "Existing folders, absolute or starting with ~."]], required: ["folders"]),
              annotations: edits(), .settings),
        entry(name: "list_rules", title: "List rules", description: "Rules in order, and Everything else. " + ruleFormat,
              inputSchema: schema(), annotations: readOnly(), .none),
        entry(name: "add_rule", title: "Add rule", description: "Adds a rule at the end of the list." + settingsNote + " " + ruleFormat,
              inputSchema: schema(["rule": ruleInput], required: ["rule"]), annotations: edits(), .settings),
        entry(name: "update_rule", title: "Change rule",
              description: "Changes a rule by id. Passing conditions replaces them all. Everything else can't be changed; it uses the default printer and its settings." + settingsNote,
              inputSchema: schema(["id": ["type": "string"], "rule": ruleInput], required: ["id", "rule"]), annotations: edits(), .settings),
        entry(name: "delete_rule", title: "Delete rule", description: "Deletes a rule by id." + settingsNote,
              inputSchema: schema(["id": ["type": "string"]], required: ["id"]), annotations: edits(destructive: true), .settings),
        entry(name: "reorder_rules", title: "Reorder rules", description: "Sets the rule order. List every rule id once." + settingsNote,
              inputSchema: schema(["ids": ["type": "array", "items": ["type": "string"]]], required: ["ids"]), annotations: edits(), .settings),
        entry(name: "list_file_sets", title: "List file sets", description: "File sets in the order they're tried. " + fileSetFormat,
              inputSchema: schema(), annotations: readOnly(), .none),
        entry(name: "save_file_set", title: "Save file set",
              description: "Adds a file set, or changes the one with the same name." + settingsNote + " " + fileSetFormat,
              inputSchema: schema(["fileSet": ["type": "object", "description": "name, and the fields to set. Fields left out keep their value."]], required: ["fileSet"]),
              annotations: edits(), .settings),
        entry(name: "delete_file_set", title: "Delete file set", description: "Deletes a file set by name." + settingsNote,
              inputSchema: schema(["name": ["type": "string"]], required: ["name"]), annotations: edits(destructive: true), .settings),
    ]

    static func entry(name: String, title: String, description: String, inputSchema: JSONValue, annotations: MCPToolAnnotations,
                      _ permission: MCPPermission) -> (tool: MCPTool, permission: MCPPermission) {
        let tool = MCPTool(name: name, title: title, description: description, inputSchemaJSON: inputSchema, annotations: annotations) { arguments in
            try await call(name, permission, arguments)
        }
        return (tool, permission)
    }

    static var tools: [MCPTool] { catalog.map(\.tool) }

    static func call(_ name: String, _ permission: MCPPermission, _ arguments: JSONValue) async throws -> MCPToolResult {
        if name == "list_jobs", let board = JobBoardSlot.board {
            return try listJobs(board.jobs, localFiles: APIController.mcpCanUseLocalFilesNow)
        }
        return try await callOnMain(name, permission, arguments)
    }

    @MainActor
    static func callOnMain(_ name: String, _ permission: MCPPermission, _ arguments: JSONValue) async throws -> MCPToolResult {
        guard let service = APIController.shared.service else { throw APIError.failed("Peel Good Inc. isn't ready.", code: "not_ready") }
        guard permission.isGranted else {
            Log.warning(.api, "MCP tool \(name) refused: needs \(permission.settingTitle)")
            throw permission.refusal
        }
        return try await run(name, MCPArguments(arguments), service)
    }

    private static func listJobs(_ jobs: [APIJob], localFiles: Bool) throws -> MCPToolResult {
        try encoded(localFiles ? jobs : jobs.map { var j = $0; j.savedPDF = nil; return j })
    }

    @MainActor
    private static func run(_ name: String, _ args: MCPArguments, _ service: LabelService) async throws -> MCPToolResult {
        let api = APIController.shared
        func config() throws -> AppConfigurator {
            guard let c = api.configurator else { throw APIError.failed("Peel Good Inc. isn't ready.", code: "not_ready") }
            return c
        }
        switch name {
        case "list_printers":
            return try encoded(service.printers())
        case "list_sizes":
            guard let printer = args["printer"]?.stringValue ?? service.printers().first(where: \.isDefault)?.name else {
                throw APIError.notFound("No label printer found.", code: "no_printer")
            }
            return try encoded(try service.sizes(printer: printer))
        case "print_label":
            let input = try await fileInput(args)
            var job: APIJob?
            defer { input.cleanUp(after: job) }
            let source = input.scratch == nil ? APIJob.Source.localFile : APIJob.Source.upload
            job = try await service.print(files: input.files, request: input.request, source: source)
            return try encoded(job!)
        case "preview_label":
            let input = try await fileInput(args)
            defer { input.cleanUp() }
            let preview = try await service.preview(files: input.files, request: input.request)
            var summary = preview
            summary.images = summary.images.map { var i = $0; i.png = nil; return i }
            let text = String(decoding: try APIJSON.encoder.encode(summary), as: UTF8.self)
            let images = preview.images.prefix(20).map { MCPToolResult.Part.png($0.png ?? Data()) }
            return MCPToolResult([.text(text)] + images)
        case "print_clipboard":
            var request = try request(args)
            request.path = nil
            return try encoded(try await service.printClipboard(request: request))
        case "reprint_last":
            return try encoded(try await service.reprintLast(copies: try int(args["copies"], "copies")))
        case "list_jobs":
            return try listJobs(service.jobs(), localFiles: api.mcpCanUseLocalFiles)
        case "get_settings":
            return .text(AppConfigurator.json(try config().settings()))
        case "update_settings":
            return .text(try config().updateSettings(try args.plain()).joined(separator: "\n"))
        case "set_printer_settings":
            return .text(try config().setPrinterSettings(try args.plain()).joined(separator: "\n"))
        case "add_brother_printer":
            guard let target = args["target"]?.stringValue else { throw APIError.badRequest("target is required: usb, or the printer's address.", code: "invalid_target") }
            return .text(AppConfigurator.json(try await config().addBrother(target)))
        case "remove_brother_printer":
            guard let name = args["printer"]?.stringValue else { throw APIError.badRequest("printer is required.", code: "invalid_printer") }
            return .text(try config().removeBrother(name))
        case "set_watched_folders":
            return .text(try config().setWatchedFolders(try args.plain()["folders"] ?? NSNull()).joined(separator: "\n"))
        case "list_rules":
            return .text(AppConfigurator.json(try config().listRules()))
        case "add_rule":
            return .text(AppConfigurator.json(try config().addRule(try ruleArg(args))))
        case "update_rule":
            return .text(AppConfigurator.json(try config().updateRule(try idArg(args), try ruleArg(args))))
        case "delete_rule":
            return .text(try config().deleteRule(try idArg(args)))
        case "reorder_rules":
            guard let ids = try args.plain()["ids"] as? [String] else { throw APIError.badRequest("ids must be a list of rule ids.", code: "invalid_ids") }
            return .text(try config().reorderRules(ids).joined(separator: "\n"))
        case "list_file_sets":
            return .text(AppConfigurator.json(try config().listFileSets()))
        case "save_file_set":
            guard let set = try args.plain()["fileSet"] as? [String: Any] else { throw APIError.badRequest("fileSet must be an object.", code: "invalid_file_set") }
            return .text(AppConfigurator.json(try config().saveFileSet(set)))
        case "delete_file_set":
            guard let name = args["name"]?.stringValue else { throw APIError.badRequest("name is required.", code: "invalid_name") }
            return .text(try config().deleteFileSet(name))
        default:
            throw APIError.notFound("No tool named \(name).", code: "no_tool")
        }
    }

    private static func encoded<T: Encodable>(_ value: T) throws -> MCPToolResult {
        .text(String(decoding: try APIJSON.encoder.encode(value), as: UTF8.self))
    }

    private static func ruleArg(_ args: MCPArguments) throws -> [String: Any] {
        guard let rule = try args.plain()["rule"] as? [String: Any] else { throw APIError.badRequest("rule must be an object.", code: "invalid_rule") }
        return rule
    }

    private static func idArg(_ args: MCPArguments) throws -> String {
        guard let id = args["id"]?.stringValue, !id.isEmpty else { throw APIError.badRequest("id is required.", code: "invalid_id") }
        return id == "everything-else" ? "everything else" : id
    }

    private static func request(_ args: MCPArguments) throws -> APIPrintRequest {
        APIPrintRequest(path: args["path"]?.stringValue, printer: args["printer"]?.stringValue, size: args["size"]?.stringValue,
                        fit: args["fit"]?.stringValue, ink: args["ink"]?.stringValue, copies: try int(args["copies"], "copies"),
                        scale: try number(args["scale"], "scale"), rotate: args["rotate"]?.stringValue, snap: try bool(args["snap"], "snap"))
    }

    private static func number(_ value: JSONValue?, _ name: String) throws -> Double? {
        guard let value, !value.isNull else { return nil }
        if let d = value.doubleValue { return d }
        if let s = value.stringValue { return try APIPrintRequest.given(s).map { try APIInput.number($0, name) } }
        throw APIError.badRequest("\(name) must be a number.", code: "invalid_\(name)")
    }

    private static func bool(_ value: JSONValue?, _ name: String) throws -> Bool? {
        guard let value, !value.isNull else { return nil }
        if let b = value.boolValue { return b }
        if let s = value.stringValue { return try APIPrintRequest.given(s).map { try APIInput.bool($0, name) } }
        throw APIError.badRequest("\(name) must be true or false.", code: "invalid_\(name)")
    }

    private static func int(_ value: JSONValue?, _ name: String) throws -> Int? {
        guard let value, !value.isNull else { return nil }
        if let d = value.doubleValue, d == d.rounded(), abs(d) < 1e15 { return Int(d) }
        if let s = value.stringValue { return try APIPrintRequest.given(s).map { try APIInput.int($0, name) } }
        throw APIError.badRequest("\(name) must be a whole number.", code: "invalid_\(name)")
    }

    @MainActor
    private static func fileInput(_ args: MCPArguments) async throws -> APIInput.PrintInput {
        var r = try request(args)
        var local: [URL] = []
        var paths = r.path.map { [$0] } ?? []
        if let list = args["paths"], !list.isNull {
            guard let more = list.arrayValue?.map(\.stringValue), !more.contains(nil) else { throw APIError.badRequest("paths must be a list of text.", code: "invalid_paths") }
            paths += more.compactMap { $0 }
        }
        if !paths.isEmpty {
            guard MCPPermission.localFiles.isGranted else {
                Log.warning(.api, "MCP path refused: needs \(MCPPermission.localFiles.settingTitle)")
                throw MCPPermission.localFiles.refusal
            }
            local = try paths.map(APIInput.resolvePath)
        }
        r.path = nil
        var uploads: [(name: String, data: Data)] = []
        if let b64 = args["content_base64"]?.stringValue {
            guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else {
                throw APIError.badRequest("content_base64 isn't valid base64.", code: "bad_base64")
            }
            uploads.append((try APIInput.uploadName(args["filename"]?.stringValue, contentType: Self.sniff(data), index: 0), data))
        }
        guard !uploads.isEmpty || !local.isEmpty else {
            throw APIError.badRequest("Pass content_base64 with filename, or a path.", code: "no_file")
        }
        try await FileAccess.check(local)
        let request = r, files = uploads, onDisk = local
        return try await Task.detached(priority: .userInitiated) { try APIInput.save(files, request: request, local: onDisk) }.value
    }

    static func sniff(_ data: Data) -> String? { Intake.format(of: data)?.mimeType }
}

struct MCPArguments {
    let object: [String: JSONValue]

    init(_ value: JSONValue) {
        guard case .object(let pairs) = value else { object = [:]; return }
        object = Dictionary(pairs, uniquingKeysWith: { _, last in last })
    }

    subscript(key: String) -> JSONValue? { object[key] }

    func plain() throws -> [String: Any] {
        let text = JSONValue.object(object.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }).serialized(.foundation)
        return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
    }
}

extension JSONValue {
    var isNull: Bool { if case .null = self { true } else { false } }
    var doubleValue: Double? { if case .number(let d) = self { d } else { nil } }
    var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
    var arrayValue: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
}
