import CoreGraphics
import Foundation
import PeelGoodCLI
import PeelGoodCore
import LabelKit
import PeelGoodShared

/// print, preview, test-label and step-wedge: compose labels, write them, maybe send them.
struct LabelRun {
    struct Page: Encodable {
        var page: Int
        var sourceInches: [Double]
        var crop: [Double]
        var cropReason: String
        var rotated: Bool
        var scalePercent: Int
        /// fill, fit-page, direct or cover.
        var fit: String
        /// White margins were cut off (never in fit-page or direct).
        var trimmed: Bool
        /// What falls off the label, like "3.0 mm left/right"; nil when nothing does.
        var clipped: String?
        var ink: String
        var codes: Int
        var codesReadable: Int
        var codeKinds: [String]
        var warnings: [String]
        var png: String?
    }

    struct File: Encodable {
        var input: String
        /// The print settings saved in the file (Peel Good label metadata), when it has any.
        var fileSettings: LabelMetadataReading?
        var pages: [Page]
        /// This file's labels on their own.
        var pdf: String
        /// The same labels as the ZPL a Zebra gets, for previews on ZPL printers.
        var zpl: String?
    }

    struct Report: Encodable {
        var command: String
        var printer: String?
        var printerModel: String?
        var printerFrom: String?
        var size: String
        var media: String
        var ink: String
        var cutoffPercent: Int
        var nudgeMM: [Double]
        /// A Zebra's darkness adjustment (^MD) and print speed (^PR) for this job; nil leaves the printer's.
        var darkness: Int?
        var printSpeed: Int?
        /// Sent after the labels have printed to put the printer's darkness and speed back.
        var zplRestore: String?
        var fromApp: [String]
        /// Settings taken from the files' label metadata, by name ("size", "cut"...).
        var fromFile: [String]
        /// The record that applied, and the file it came from.
        var fileSettings: LabelMetadata?
        var fileSettingsFrom: String?
        var copies: Int
        /// The app's rule that matched the first file, when rules were applied.
        var rule: String?
        var notes: [String]
        var dryRun: Bool
        var sent: Bool
        var outputFolder: String
        var files: [File]
        /// Every label of every file, in order: the one PDF that is sent (or would be), as the app sends a drop.
        var pdf: String?
        var lp: [String]?
        /// The raster job sent (or that would be) to a tape printer, instead of `lp`.
        var tapeJob: String?
        /// For a file set: each label's file and page, in the order they print.
        var printOrder: [String]?
        /// The ZPL sent (or that would be) to a Zebra, instead of `lp`.
        var zpl: String?
        var job: String?
        /// The copy saved to History, when it was sent.
        var history: String?
    }

    enum Kind { case print, preview, testLabel, stepWedge }

    let ctx: Context
    let kind: Kind

    func run() throws -> ExitCode {
        let inv = ctx.inv
        let printers = ctx.defaults.printers(brotherStatus: ctx.defaults.brotherStatus())
        let sends = kind != .preview && !inv.has("dry-run")
        // A rule may name its own printer, so for files a missing default only counts once the rules have been read.
        let followsRules = kind == .print || kind == .preview
        var chosen = try ctx.choosePrinter(printers, required: !followsRules)

        let outDir: URL
        if let out = inv["out"] {
            outDir = URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            outDir = FileManager.default.temporaryDirectory.appendingPathComponent("peelgood", isDirectory: true)
                .appendingPathComponent(kind == .preview ? "preview" : "print", isDirectory: true)
        }
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) } catch {
            throw CLIError("can't make the folder \(tilde(outDir.path))", hint: "\(error.localizedDescription)", code: .failure)
        }

        var inputs: [URL] = inv.arguments.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        for url in inputs where !FileManager.default.fileExists(atPath: url.path) {
            let nearby = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
            let near = Parser.closest(url.lastPathComponent, among: nearby)
            throw CLIError("no file at \(tilde(url.path))", hint: near.map { "Did you mean \($0)?" }, code: .input)
        }

        // The app's rules pick printer, size, fit, ink and copies for the first file, as for a drop, and the same
        // way for preview, so it shows what print will do. --printer wins over the rule's printer, like a printer
        // tile does in the app.
        var notes: [String] = []
        // Print settings saved in the files: above the rules, below the command line.
        var fileSettings: FileSettings?
        if followsRules, !inv.has("no-file-settings") {
            do { fileSettings = try FileSettings.read(inputs) } catch let e as OptionError {
                throw CLIError(e.message, hint: e.hint, code: .input)
            }
        }
        notes += fileSettings?.readNotes ?? []
        if ctx.verbose { for line in fileSettings?.unknownNotes ?? [] { ctx.say(ctx.out.dim(line)) } }
        let fileGivesSize = fileSettings.map { $0.usable && $0.record.width != nil && $0.record.media != nil } ?? false
        // Files that make up a file set print page by page in groups, each file by its own rule.
        var fileSet: FileSetPages?
        var setDecisions: [RuleDecision] = []
        var decision: RuleDecision?
        if followsRules {
            let sets = try fileSets()
            if fileSettings?.usable == true {
                if FileSetPages.find(inputs, in: sets) != nil { notes.append(FileSetPages.ownSettings) }
            } else if inputs.count > 1, !sets.isEmpty {
                let found = FileSetPages.read(inputs, sets: sets)
                if let note = found.note { notes.append(note) }
                fileSet = found.pages
            }
            if let set = fileSet {
                setDecisions = try set.files.compactMap { try decideByRules($0, printers: printers, chosen: chosen?.0, fileGivesSize: false) }
                decision = set.decision(setDecisions, copiesGiven: inv["copies"] != nil)
                if decision == nil, !setDecisions.isEmpty {
                    notes.append(FileSetPages.disagreement)
                    fileSet = nil
                } else {
                    inputs = set.files
                    notes += set.notes
                }
            }
            if fileSet == nil, let first = inputs.first {
                decision = try decideByRules(first, printers: printers, chosen: chosen?.0, fileGivesSize: fileGivesSize)
            }
        }
        if let d = decision {
            if ctx.requestedPrinter == nil, d.printer.name != chosen?.0.name { chosen = (d.printer, "rule “\(d.ruleName)”") }
            notes += d.notes
            if sends, d.action != .print {
                notes.append("“\(d.ruleName)” shows the preview in the app; \(ctx.tool) prints right away.")
            }
        }
        // Preview works without a printer, but not when print would fail because the chosen one is missing.
        if chosen == nil, kind != .preview || ctx.resolver(printers).chosenUnavailable != nil {
            chosen = try ctx.choosePrinter(printers, required: true)
        }
        var printer = chosen?.0
        var fromFile = fileSettings?.overrides(on: printer)
        let sizeText = inv["size"] ?? fromFile?.overrides.size
        // A preview or dry run may show a label on tape that isn't loaded; printing it still needs that tape.
        if !sends, let p = printer, let text = sizeText,
           let wanted = LabelSize(parsing: text) ?? OptionOverrides.tapeWidth(text).map({ LabelSize(width: $0 / 25.4, height: Brother.defaultLengthMM / 25.4) }),
           let other = p.withTape(for: wanted) {
            notes.append("\(other.tape.name) tape isn't loaded\(p.tape.map { " (\($0.name) is)" } ?? ""): shown on \(other.tape.name) tape. Load it to print.")
            printer = other.printer
            chosen = (other.printer, chosen?.1 ?? "")
            fromFile = fileSettings?.overrides(on: printer)
        }
        // The file never moves the job to another printer: without its tape, it doesn't print.
        if sends, inv["size"] == nil, let p = printer, let size = fromFile?.overrides.size, let missing = fileSettings?.tapeNotLoaded(on: p, size: size) {
            throw CLIError(missing.message, hint: missing.hint, code: .printer)
        }
        notes += fromFile?.notes ?? []
        if let note = printer?.queuedBrotherNote(among: printers, tool: ctx.tool) { notes.append(note) }

        // The app's settings for this printer (or the rule's options), then the command line on top.
        let saved = printer.map { ctx.defaults.options(for: $0) }
        if let note = saved?.note, inv["size"] == nil, decision == nil || decision?.options.size == saved?.options.size { notes.append(note) }
        let fileOverrides = fromFile?.overrides ?? OptionOverrides()
        var options = try Layout.apply(inv, to: decision?.options ?? saved?.options ?? LabelOptions(), on: printer, file: fileOverrides, tool: ctx.tool)
        let cliOverrides = try Layout.overrides(inv)
        var cliGiven = cliOverrides
        if inv["cut"] != nil { cliGiven.cut = .half }   // only whether --cut was given counts here
        let fromFileKeys = fileSettings?.keys(fileOverrides, given: cliGiven) ?? []
        let given = cliOverrides.given.union(fromFileKeys)
        var fromAppKeys = (saved?.saved ?? []).subtracting(given)
        if let fileSettings {
            do { notes += try fileSettings.check(options, on: printer) } catch let e as OptionError {
                throw CLIError(e.message, hint: e.hint, code: .printer)
            }
        }
        // A Zebra's darkness and speed: the app's for the printer, then the command line.
        let savedTuning = printer.map { ctx.defaults.zplTuning($0.name) } ?? .init()
        var tuning = try Layout.tuning(inv, base: savedTuning)
        if let v = inv["cut"] {
            guard let cut = Brother.Cut(parsing: v) else {
                throw CLIError.usage("--cut needs full, half, chain or none", hint: "half leaves the labels on one strip; full cuts each one off.")
            }
            if printer?.isTapePrinter == true { options.cut = cut } else if let printer {
                notes.append("--cut only applies to tape printers; \(printer.displayName) doesn't cut.")
            }
        }
        if printer?.speaksZPL == true {
            if savedTuning.darkness != nil, inv["darkness"] == nil { fromAppKeys.insert("darkness") }
            if savedTuning.speed != nil, inv["print-speed"] == nil { fromAppKeys.insert("printSpeed") }
        } else {
            if inv["darkness"] != nil || inv["print-speed"] != nil, let printer {
                notes.append("--darkness and --print-speed only apply to Zebra printers; \(printer.displayName) prints as its driver is set.")
            }
            tuning = .init()
        }
        var copies = try Layout.copies(inv)
        if inv["copies"] == nil, let d = decision { copies = d.copies }

        // Generated test pages print as drawn.
        let generated: TestLabel? = switch kind {
        case .testLabel: .pattern
        case .stepWedge: .stepWedge
        default: nil
        }
        if let generated {
            let url = outDir.appendingPathComponent("\(generated.fileStem(options.size)).pdf")
            do { try generated.writePDF(size: options.size, title: TestLabel.title(printer: printer, size: options.size), to: url) } catch {
                throw CLIError("can't write \(tilde(url.path))")
            }
            inputs = [url]
            generated.adjust(&options, keepInk: generated == .stepWedge && inv["ink"] != nil, keepToneGamma: inv["tone-gamma"] != nil)
            if generated == .pattern { fromAppKeys.subtract(["ink", "cutoff"]) }
            if generated == .stepWedge, inv["ink"] == nil { fromAppKeys.remove("ink") }
            fromAppKeys.remove("toneGamma")
        }

        var report = Report(command: name, printer: printer?.name, printerModel: printer?.displayName, printerFrom: chosen?.1,
                            size: options.size.description, media: options.size.cupsMedia, ink: options.ink.rawValue,
                            cutoffPercent: Int((options.cutoff * 100).rounded()), nudgeMM: [options.nudgeMM.x, options.nudgeMM.y],
                            darkness: tuning.darkness, printSpeed: tuning.speed, fromApp: fromAppKeys.sorted(), fromFile: fromFileKeys,
                            fileSettings: fileSettings?.usable == true ? fileSettings?.record : nil,
                            fileSettingsFrom: fileSettings?.usable == true ? fileSettings?.file.path : nil,
                            copies: copies, rule: decision?.ruleName, notes: notes,
                            dryRun: inv.has("dry-run"), sent: false, outputFolder: outDir.path, files: [])
        header(printer: printer, from: chosen?.1, options: options, tuning: tuning, fromApp: fromAppKeys, copies: copies,
               rule: decision.flatMap { $0.isFallback ? nil : $0.ruleName },
               fromFile: fileSettings.flatMap { $0.usable ? ($0, fromFileKeys) : nil })
        for note in notes { ctx.say("  \(ctx.out.warn) \(ctx.out.yellow(note))") }

        // Each file of a set by its own rule; the options typed still win.
        let ownOptions: [LabelOptions]? = fileSet == nil || setDecisions.isEmpty ? nil : try setDecisions.map {
            var o = try Layout.apply(inv, to: $0.options, on: printer, tool: ctx.tool)
            o.cut = options.cut
            return o
        }
        var failed = false
        var perFile: [[ComposedLabel]] = []
        for (i, url) in inputs.enumerated() {
            do {
                var (file, composed) = try process(url, options: ownOptions?[i] ?? options, tuning: tuning, printer: printer, outDir: outDir, sends: sends)
                file.fileSettings = fileSettings?.readings.first { $0.file == url }?.reading
                report.files.append(file)
                perFile.append(composed)
            } catch let e as CLIError {
                // Report every file that can't be read, then stop: like a drop in the app, the files print together or not at all.
                ctx.note("\(ctx.err.fail) \(e.message)" + (e.hint.map { "\n  \(ctx.err.dim($0))" } ?? ""))
                failed = true
                if inputs.count == 1 { throw ExitOnly(code: e.code) }
            }
        }
        var labels = perFile.flatMap { $0 }
        if let set = fileSet, !failed {
            do { labels = try set.arrange(perFile) } catch { throw CLIError("\(error)", code: .input) }
            report.printOrder = set.printOrder
            ctx.say("\(ctx.out.arrow) \(ctx.out.dim("“\(set.set)” prints in this order:"))")
            for (i, page) in set.printOrder.enumerated() { ctx.say("  \(i + 1). \(page)") }
            if kind == .preview {
                let pdf = outDir.appendingPathComponent("\(set.shared).label.pdf")
                do { try LabelWriter.write(labels, size: options.size, forLabelPrinter: printer?.isLabelPrinter != false, to: pdf) } catch { throw CLIError("\(error)") }
                report.pdf = pdf.path
                ctx.say("\(ctx.out.arrow) \(tilde(pdf.path))")
            }
        }
        // Codes the file names must scan on the labels as they print.
        if let fileSettings, !failed {
            let (missing, skipped) = fileSettings.unreadCodes(labels)
            if !skipped.isEmpty {
                let line = "\(fileSettings.file.lastPathComponent) names \(skipped.joined(separator: ", ")) codes, which Peel Good can't read back; not checked"
                report.notes.append(line)
                ctx.say("  \(ctx.out.warn) \(ctx.out.yellow(line))")
            }
            if !missing.isEmpty {
                let line = "\(fileSettings.file.lastPathComponent) says it has codes that don't scan on the label: \(missing.joined(separator: "; "))"
                report.notes.append(line)
                ctx.note("\(ctx.err.fail) \(line)")
                failed = true
            }
        }
        if let printer, kind != .preview {
            if failed {
                if sends { ctx.note("\(ctx.err.fail) nothing sent: every file has to be readable and every code it names has to scan") }
            } else {
                try send(labels, inputs: inputs, source: fileSet?.source, report: &report, printer: printer, options: options, tuning: tuning, outDir: outDir,
                         copies: copies, sends: sends)
            }
        }
        report.sent = sends && !failed && report.job != nil
        if ctx.json { ctx.emit(report) }
        // Only when asked: --open shows the PDFs in Preview.
        if kind == .preview, inv.has("open"), !report.files.isEmpty {
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-a", "Preview"] + (report.pdf.map { [$0] } ?? report.files.map(\.pdf))
            try? open.run()
        }
        return failed ? .failure : .ok
    }

    /// The set to try (--file-set), then the app's.
    private func fileSets() throws -> [FileSet] {
        let tried = try ctx.inv["file-set"].map { [try FileSetCommand.read($0)] } ?? []
        return tried + (ctx.inv.has("no-rules") ? [] : RuleBook.load(from: AppPaths.rulesFile, setAsideBroken: false)?.fileSets ?? [])
    }

    /// The rule book, when rules apply: --rules, or rules.json exists; never with --no-rules. Read only.
    private func decideByRules(_ file: URL, printers: [PrinterInfo], chosen: PrinterInfo?, fileGivesSize: Bool) throws -> RuleDecision? {
        let inv = ctx.inv
        guard !inv.has("no-rules") else { return nil }
        guard let book = RuleBook.load(from: AppPaths.rulesFile, setAsideBroken: false) else {
            if inv.has("rules") { ctx.note("\(ctx.err.warn) no rules to apply in \(tilde(AppPaths.rulesFile.path))") }
            return nil
        }
        let resolver = ctx.resolver(printers)
        let context = RuleContext.inspect(file, trigger: .cli, detectCodes: book.needsCodes, readText: book.needsText)
        do {
            return try book.decide(context, resolver: resolver, defaults: { ctx.defaults.options(for: $0).options },
                                   forcedPrinter: ctx.requestedPrinter != nil ? chosen : nil, sizeGiven: inv["size"] != nil || fileGivesSize,
                                   unattended: ctx.defaults.newFilesAction)
        } catch let e as PrinterUnavailable {
            throw CLIError(e)
        }
    }

    /// Saves the sent PDF to History and makes it Reprint Last Label, like the app does, unless --no-history.
    /// Reprint Last Label is the one setting the command line writes.
    private func record(_ pdf: URL, source: URL, printer: PrinterInfo, size: LabelSize) -> URL? {
        guard !ctx.inv.has("no-history") else { return nil }
        do {
            let saved = try History.save(pdf, source: source, in: ctx.historyFolder)
            let writer = AppSettings.system(environment: ctx.environment, writable: true)
            if writer.isWritable { writer.lastPrint = AppSettings.LastPrint(file: saved, printer: printer.name, size: size) }
            History.prune(keepingDays: ctx.defaults.historyDays, in: ctx.historyFolder)
            return saved
        } catch {
            ctx.note("\(ctx.err.warn) couldn't save to History: \(error.localizedDescription)")
            return nil
        }
    }

    var name: String {
        switch kind {
        case .print: "print"
        case .preview: "preview"
        case .testLabel: "test-label"
        case .stepWedge: "step-wedge"
        }
    }

    private func header(printer: PrinterInfo?, from: String?, options: LabelOptions, tuning: ZPL.Tuning, fromApp: Set<String>, copies: Int, rule: String?,
                        fromFile: (FileSettings, [String])?) {
        let s = ctx.out
        var parts = [s.bold(sizeText(options)), "ink \(options.ink.rawValue)"]
        if options.cutoff != 0.5 { parts.append("cutoff \(Int((options.cutoff * 100).rounded()))%") }
        if options.nudgeMM != .zero { parts.append(String(format: "nudge %g,%g mm", options.nudgeMM.x, options.nudgeMM.y)) }
        if let t = tuning.summary { parts.append(t) }
        if copies > 1 { parts.append("\(copies) copies") }
        if printer?.isTapePrinter == true, fromFile?.1.contains("cut") == true { parts.append(options.cut.title.lowercased()) }
        let on = printer.map { " on \(s.bold($0.displayName)) \(s.dim("(\($0.name))"))" } ?? ""
        ctx.say("\(s.accent("●")) \(parts.joined(separator: "\(s.dot) "))\(on)")
        if ctx.verbose || rule != nil || (!fromApp.isEmpty && kind != .preview) {
            var notes: [String] = []
            if let rule, from != "rule “\(rule)”" { notes.append("rule “\(rule)”") }
            if let from, from != "--printer" { notes.append("printer from \(from == "app" ? "the app" : from)") }
            if !fromApp.isEmpty { notes.append(fromApp.sorted().joined(separator: ", ") + " from the app's settings") }
            if !notes.isEmpty { ctx.say("  " + s.dim(notes.joined(separator: "; "))) }
        }
        // Always shown: settings that came from the file, not from anything typed or set in the app.
        if let (settings, keys) = fromFile {
            let what = keys.isEmpty ? "nothing used: options given win" : keys.joined(separator: ", ")
            ctx.say("  " + s.dim("settings from \(settings.file.lastPathComponent) (\(what)): \(settings.record.summary)"))
        }
    }

    /// "18 × 50 mm tape", or "18 mm tape, each label its page's length".
    private func sizeText(_ options: LabelOptions) -> String {
        guard options.tapeLengthFromPage, let tape = options.size.tapeMM else { return options.size.primary }
        return "\(LabelSize.format(tape.width)) mm tape, each label its page's length"
    }

    /// Composes one file's pages and writes its own label PDF (and PNGs for previews). Doesn't send.
    private func process(_ url: URL, options: LabelOptions, tuning: ZPL.Tuning, printer: PrinterInfo?, outDir: URL, sends: Bool) throws -> (File, [ComposedLabel]) {
        let s = ctx.out
        let pages: [SourcePage]
        do { pages = try DocumentLoader.load(url) } catch {
            throw CLIError("\(error)", hint: "Peel Good reads PDF, SVG, PNG, JPEG, HEIC and TIFF.", code: .input)
        }
        let base = url.deletingPathExtension().lastPathComponent
        var file = File(input: url.path, pages: [], pdf: "")
        var labels: [ComposedLabel] = []
        let writesPreviews = kind == .preview || ctx.inv["out"] != nil && kind == .print && ctx.inv.legacyHint != nil

        ctx.say("\(s.bold(url.lastPathComponent)) \(s.dim("\(pages.count) page\(pages.count == 1 ? "" : "s")"))")
        for (i, page) in pages.enumerated() {
            let label: ComposedLabel
            do { label = try LabelComposer.compose(page, options) } catch let e as LabelComposer.Failed {
                throw CLIError(e.message, hint: e.fix)
            }
            labels.append(label)
            let c = label.crop.rect
            let counts = label.codeCounts, readable = counts.verified
            let warnings = label.reportableWarnings
            var entry = Page(page: i + 1, sourceInches: [round3(page.size.width / 72), round3(page.size.height / 72)],
                             crop: [c.minX, c.minY, c.width, c.height].map { round3($0 / 72) }, cropReason: label.crop.reason,
                             rotated: label.rotated, scalePercent: Int((label.scale * 100).rounded()),
                             fit: label.fit.rawValue, trimmed: label.trimmed, clipped: label.clip.isEmpty ? nil : label.clip.description, ink: label.ink.rawValue,
                             codes: counts.expected, codesReadable: readable,
                             codeKinds: label.expectedCodes.map(\.symbology), warnings: warnings)
            if writesPreviews {
                let png = outDir.appendingPathComponent("\(base)-p\(i + 1).png")
                do { try LabelWriter.writePNG(label, to: png) } catch { throw CLIError("\(error)") }
                entry.png = png.path
            }
            file.pages.append(entry)

            var line = [label.crop.reason, "\(entry.scalePercent)%", "ink \(label.ink.rawValue)"]
            if label.rotated { line.insert("rotated", at: 1) }
            if counts.expected > 0 {
                let codes = "\(readable)/\(counts.expected) code\(counts.expected == 1 ? "" : "s") scan"
                line.append(counts.missing.isEmpty ? s.green(codes) : s.red(codes))
            }
            let mark = counts.missing.isEmpty ? s.ok : s.fail
            ctx.say("  \(mark) \(s.dim("page \(i + 1)"))  " + line.joined(separator: "\(s.dot) "))
            for w in warnings { ctx.say("    \(s.warn) \(s.yellow(w))") }
            if ctx.verbose {
                ctx.say(s.dim("    page \(inches(page.size.width))x\(inches(page.size.height)) in, crop \(inches(c.width))x\(inches(c.height)) at (\(inches(c.minX)), \(inches(c.minY)))"))
                ctx.say(s.dim("    smooth gray \(String(format: "%.1f", label.smoothGray * 100))%, 1-dot features \(label.oneDotFeatures)"))
                for d in CodeAnalysis.analyze(label, dpi: options.dpi) {
                    let hist = d.runs.sorted { $0.key < $1.key }.prefix(12).map { "\($0.key):\($0.value)" }.joined(separator: " ")
                    ctx.say(s.dim("    \(d.symbology) \(d.picketFence ? "picket" : "ladder"), module ≈ \(String(format: "%.2f", d.moduleDots)) dots, runs \(hist)"))
                }
                for r in label.codeReports {
                    ctx.say(s.dim("    \(r.symbology) fit, \(String(format: "%.2f", r.moduleDots)) dots/module\(r.redrawn ? ", redrawn" : ""), \(r.severity)"))
                }
            }
        }

        let pdf = outDir.appendingPathComponent("\(base).label.pdf")
        do {
            try LabelWriter.write(labels, size: options.size, forLabelPrinter: printer?.isLabelPrinter != false, to: pdf)
        } catch { throw CLIError("\(error)") }
        file.pdf = pdf.path
        if kind == .preview, let printer, printer.speaksZPL {
            let zpl = outDir.appendingPathComponent("\(base).label.zpl")
            do { try LabelPrint.zplJob(file: pdf, printer: printer, copies: 1, tuning: tuning).data.write(to: zpl) } catch { throw CLIError("\(error)") }
            file.zpl = zpl.path
        }

        if kind == .preview || (ctx.inv["out"] != nil && !sends && !ctx.inv.has("dry-run")) {
            ctx.say("  \(s.arrow) \(tilde(pdf.path))")
            if let zpl = file.zpl { ctx.say("    \(s.dim(tilde(zpl)))") }
            for p in file.pages.compactMap(\.png) { ctx.say("    \(s.dim(tilde(p)))") }
        }
        return (file, labels)
    }

    /// Writes every label into one PDF and sends it once with the copies, then saves it to History once,
    /// with the first file as its source: what the app does with a drop of several files.
    private func send(_ labels: [ComposedLabel], inputs: [URL], source: URL?, report: inout Report, printer: PrinterInfo, options: LabelOptions,
                      tuning: ZPL.Tuning, outDir: URL, copies: Int, sends: Bool) throws {
        let s = ctx.out
        guard let first = inputs.first, !labels.isEmpty else { return }
        let base = (source ?? first).deletingPathExtension().lastPathComponent
        let pdf: URL
        if inputs.count == 1, let own = report.files.first?.pdf {
            pdf = URL(fileURLWithPath: own)
        } else {
            pdf = outDir.appendingPathComponent(source == nil ? "\(base) and \(inputs.count - 1) more.label.pdf" : "\(base).label.pdf")
            do {
                try LabelWriter.write(labels, size: options.size, forLabelPrinter: printer.isLabelPrinter, to: pdf)
            } catch { throw CLIError("\(error)") }
        }
        report.pdf = pdf.path
        let args = LabelPrint.lpArguments(file: pdf, printer: printer.name, size: options.size, copies: copies)
        // A Zebra gets ZPL, built once: the file written is exactly what is (or would be) sent, except that
        // a job with darkness or speed is followed, once it has printed, by `zplRestore`.
        var zpl: LabelPrint.ZPLJob?
        if printer.speaksZPL {
            let url = pdf.deletingPathExtension().appendingPathExtension("zpl")
            do {
                zpl = try LabelPrint.zplJob(file: pdf, printer: printer, copies: copies, tuning: tuning)
                try zpl?.data.write(to: url)
                report.zplRestore = zpl?.restore.map { String(decoding: $0, as: UTF8.self) }
            } catch { throw CLIError("\(error)", hint: "`\(ctx.tool) doctor` checks the printer.", code: .printer) }
            report.zpl = url.path
        } else if printer.isTapePrinter {
            // The raster job a tape printer gets, written for the record: what is (or would be) sent.
            let url = pdf.deletingPathExtension().appendingPathExtension("ptouch")
            do {
                try LabelPrint.tapeJob(file: pdf, printer: printer, size: options.size, copies: copies, cut: options.cut).data.write(to: url)
            } catch { throw CLIError("\(error)", hint: "Choose a size on the loaded tape.", code: .printer) }
            report.tapeJob = url.path
        } else {
            report.lp = ["lp"] + args
        }
        let what = "\(labels.count) label\(labels.count == 1 ? "" : "s")"
        if sends {
            do {
                let id = try zpl.map { try LabelPrint.send($0, to: printer) }
                    ?? LabelPrint.send(file: pdf, printer: printer, size: options.size, copies: copies, cut: options.cut)
                report.job = id
                ctx.say("\(s.ok) \(s.green("Sent \(what) to \(printer.displayName)")) \(s.dim(id))")
                if let saved = record(pdf, source: source ?? first, printer: printer, size: options.size) {
                    report.history = saved.path
                    if ctx.verbose { ctx.say(s.dim("  saved to History: \(tilde(saved.path))")) }
                }
            } catch {
                throw CLIError("printing failed on \(printer.name): \(error)",
                               hint: "`\(ctx.tool) doctor` checks the printer and CUPS.", code: .printer)
            }
        } else {
            if printer.isTapePrinter {
                let over = printer.brotherLinks.first?.label ?? "USB"
                let lengths = Set(labels.compactMap { $0.size.tapeMM?.length })
                let on = lengths == [options.size.tapeMM?.length ?? 0] ? options.size.primary
                    : "\(LabelSize.format(options.size.tapeMM?.width ?? 0)) mm tape (" + labels.compactMap { $0.size.tapeMM.map { "\(LabelSize.format($0.length)) mm" } }.joined(separator: ", ") + " long)"
                ctx.say("\(s.arrow) \(s.dim("dry run, \(what) on \(on), \(options.cut.title.lowercased()), would send to \(printer.displayName) over \(over):")) \(tilde(report.tapeJob ?? ""))")
            } else if let link = printer.zebraLink, let path = report.zpl {
                ctx.say("\(s.arrow) \(s.dim("dry run, \(what), would send ZPL to \(link.label):")) \(tilde(path))")
            } else {
                let shown = (["lp"] + args).map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
                ctx.say("\(s.arrow) \(s.dim("dry run, \(what), would run:")) \(shown)")
            }
        }
    }
}

/// An error already reported; only the exit code is left.
struct ExitOnly: Error { var code: ExitCode }

private func round3(_ v: CGFloat) -> Double { (Double(v) * 1000).rounded() / 1000 }
