import AppKit
import LabelKit
import PeelGoodCore

/// Shows a print job the way a drop is shown: the popover with its countdown, or the preview
/// with Print and Cancel. `AppDelegate` is the real one; tests use a stand-in.
@MainActor
protocol JobPresenter: AnyObject {
    /// Shows the job and starts it. The job reports how it ended through `onOutcome`.
    func present(_ job: PrintJob)
}

/// What a print will do, decided once for drops, the menu, watched folders, the API and MCP.
struct JobPlan {
    var files: [URL]
    var printer: PrinterInfo
    var options: LabelOptions
    var copies: Int
    /// The rule's action (Ask only for watched folders; see `RuleBook.decide`).
    var action: RuleAction
    /// Wait for Print in the preview instead of counting down.
    var review: Bool
    var decision: RuleDecision?
    /// The print settings saved in the files, when they have any and the plan used them.
    var fileSettings: FileSettings?
    /// The options as they'd be without the files' settings, so the job can turn them off.
    var optionsWithoutFile: LabelOptions?
    /// What the files' settings couldn't do here, and what reading them ignored.
    var fileNotes: [String] = []
    /// The files as one file set, printed group by group. `decision` is every file's rule in one.
    var fileSet: FileSetJob?
    /// The matching rule's name, "Everything else", or nil for reprints and test labels.
    var rule: String? { decision?.ruleName }
}

/// How a file set prints: its page order, and each file's options and tag from its own rule.
struct FileSetJob: Sendable {
    var pages: FileSetPages
    /// For each of `pages.files`.
    var options: [LabelOptions]
    var tags: [RuleTag]
}

/// The steps every print shares, whether the file was dropped or arrived over the API:
/// pick the rule, build the job, and do what a print does afterwards.
@MainActor
enum JobFlow {
    /// The first file's matching rule, with its printer, options, copies and action.
    static func decide(_ files: [URL], trigger: RuleTrigger, store: Store, engine: RuleEngine,
                       forcedPrinter: PrinterInfo? = nil, sizeGiven: Bool = false) async throws -> RuleDecision? {
        guard let first = files.first else { return nil }
        let context = await inspect(first, trigger: trigger, codes: engine.needsCodes, text: engine.needsText)
        func decide() throws -> RuleDecision? {
            try engine.decide(context, resolver: store.resolver, defaults: { [store] in store.options(for: $0) },
                              forcedPrinter: forcedPrinter, sizeGiven: sizeGiven, unattended: store.newFilesAction)
        }
        var decision: RuleDecision?
        do { decision = try decide() } catch is PrinterUnavailable {
            await store.reload()
            decision = try decide()
        }
        decision?.notes.insert(contentsOf: context.unread, at: 0)
        if let d = decision {
            Log.info(.rules, "\(first.lastPathComponent): rule \"\(d.rule.name)\" → \(d.printer.name), \(d.options.size), \(d.action.rawValue), \(d.copies) cop\(d.copies == 1 ? "y" : "ies")")
            for note in d.notes { Log.warning(.rules, note) }
        }
        return decision
    }

    /// Reading a file for the rules blocks (Spotlight, PDFKit, Vision), so it runs on its own queue: on the Swift
    /// concurrency pool, a batch of calls that never return took every thread and hung the whole app (issue #6).
    nonisolated static let inspection = DispatchQueue(label: "PeelGood.inspection", qos: .userInitiated, attributes: .concurrent)
    /// After this, the rules go on with the quick facts only (`RuleContext.quick`) and say so in the notes.
    nonisolated(unsafe) static var inspectionLimit: TimeInterval = 30

    nonisolated static func inspect(_ url: URL, trigger: RuleTrigger, codes: Bool, text: Bool) async -> RuleContext {
        await Bounded.run(on: inspection, limit: inspectionLimit) {
            RuleContext.inspect(url, trigger: trigger, detectCodes: codes, readText: text)
        } fallback: {
            Log.warning(.rules, "\(url.lastPathComponent): reading it for the rules took over \(Int(inspectionLimit)) s; going on without codes and text")
            return RuleContext.quick(url, trigger: trigger, wanted: (codes, text))
        }
    }

    /// The rule's decision with the request's options on top: the one plan for every way a file arrives.
    /// - Parameters:
    ///   - overrides: size, fit and ink asked for (API, MCP); they win over the rule's.
    ///   - copies: copies asked for; else the rule's.
    ///   - review: show the preview whatever the rule says (⌥ on drop).
    ///   - action: replaces the rule's action (a notification's Print or Preview button).
    /// - Returns: nil when there's no printer.
    /// - Throws: `PrinterUnavailable` when the printer it should go to isn't there, even after looking again.
    ///   - fileSettings: use the print settings saved in the files (Peel Good label metadata). They win over the
    ///     rule's and lose to `overrides`. They never change the printer.
    static func plan(_ files: [URL], trigger: RuleTrigger, store: Store, engine: RuleEngine, forcedPrinter: PrinterInfo? = nil,
                     overrides: OptionOverrides = OptionOverrides(), copies: Int? = nil, review: Bool = false,
                     action: RuleAction? = nil, fileSettings useFileSettings: Bool = true) async throws -> JobPlan? {
        let settings = useFileSettings ? try await readFileSettings(files) : nil
        var setNote: String?
        if settings?.usable == true {
            // Files that say how they print keep to that.
            if FileSetPages.find(files, in: engine.fileSets) != nil { setNote = FileSetPages.ownSettings }
        } else {
            let found = await readFileSet(files, sets: engine.fileSets)
            setNote = found.note
            if let pages = found.pages {
                if let plan = try await fileSetPlan(pages, trigger: trigger, store: store, engine: engine, forcedPrinter: forcedPrinter,
                                                    overrides: overrides, copies: copies, review: review, action: action) { return plan }
                setNote = FileSetPages.disagreement
            }
        }
        let fileGivesSize = settings.map { $0.usable && $0.record.width != nil && $0.record.media != nil } ?? false
        guard let d = try await decide(files, trigger: trigger, store: store, engine: engine, forcedPrinter: forcedPrinter,
                                       sizeGiven: overrides.size != nil || fileGivesSize) else { return nil }
        var fileNotes = (settings?.readNotes ?? []) + (setNote.map { [$0] } ?? [])
        var options: LabelOptions
        var without: LabelOptions?
        if let settings, settings.usable {
            let fromFile = settings.overrides(on: d.printer)
            if overrides.size == nil, let size = fromFile.overrides.size, let missing = settings.tapeNotLoaded(on: d.printer, size: size) {
                Log.error(.rules, missing.message)
                throw missing
            }
            options = try overrides.over(fromFile.overrides).apply(to: d.options, on: d.printer)
            fileNotes += fromFile.notes
            fileNotes += try settings.check(options, on: d.printer)
            // Without the file's settings the rule's size may not be what was decided; keep the printer's then.
            without = try? overrides.apply(to: d.options, on: d.printer)
            Log.info(.rules, "\(settings.file.lastPathComponent): settings from the file: \(settings.record.summary)")
        } else {
            options = try overrides.apply(to: d.options, on: d.printer)
        }
        for note in fileNotes { Log.warning(.rules, note) }
        for line in settings?.unknownNotes ?? [] { Log.info(.rules, line) }
        let action = action ?? d.action
        return JobPlan(files: files, printer: d.printer, options: options, copies: try copies.map { try OptionOverrides.copies($0) } ?? d.copies,
                       action: action, review: review || store.alwaysReview || action != .print, decision: d,
                       fileSettings: settings?.usable == true ? settings : nil, optionsWithoutFile: without, fileNotes: fileNotes)
    }

    /// One job for a file set, with each file's own rule for its pages; nil when the rules can't share a job.
    private static func fileSetPlan(_ pages: FileSetPages, trigger: RuleTrigger, store: Store, engine: RuleEngine, forcedPrinter: PrinterInfo?,
                                    overrides: OptionOverrides, copies: Int?, review: Bool, action: RuleAction?) async throws -> JobPlan? {
        var each: [RuleDecision] = []
        for file in pages.files {
            guard let d = try await decide([file], trigger: trigger, store: store, engine: engine, forcedPrinter: forcedPrinter,
                                           sizeGiven: overrides.size != nil) else { return nil }
            each.append(d)
        }
        guard let main = pages.decision(each, copiesGiven: copies != nil) else { return nil }
        let options = try each.map { try overrides.apply(to: $0.options, on: $0.printer) }
        let action = action ?? main.action
        Log.info(.rules, "file set \"\(pages.set)\": \(pages.pages.count) pages of \(pages.files.map(\.lastPathComponent).joined(separator: ", ")) in groups")
        for note in pages.notes { Log.warning(.rules, note) }
        return JobPlan(files: pages.files, printer: main.printer, options: options[0], copies: try copies.map { try OptionOverrides.copies($0) } ?? main.copies,
                       action: action, review: review || store.alwaysReview || action != .print, decision: main, fileNotes: pages.notes,
                       fileSet: FileSetJob(pages: pages, options: options, tags: each.map(\.tag)))
    }

    nonisolated private static func readFileSet(_ files: [URL], sets: [FileSet]) async -> (pages: FileSetPages?, note: String?) {
        guard files.count > 1, !sets.isEmpty else { return (nil, nil) }
        return await Bounded.run(on: inspection, limit: inspectionLimit) { FileSetPages.read(files, sets: sets) } fallback: {
            (nil, "These files took too long to read, so they print one after another")
        }
    }

    /// Reads the files' print settings off the main thread. Two files for different tapes are refused.
    nonisolated static func readFileSettings(_ files: [URL]) async throws -> FileSettings? {
        let result = await Bounded.run(on: inspection, limit: inspectionLimit) {
            SendableResult(result: Result { try FileSettings.read(files) })
        } fallback: {
            Log.warning(.rules, "reading the print settings in \(files.first?.lastPathComponent ?? "the file") took over \(Int(inspectionLimit)) s; going on without them")
            return SendableResult(result: .success(nil))
        }
        return try result.result.get()
    }

    private struct SendableResult: @unchecked Sendable { let result: Result<FileSettings?, Error> }

    /// Reprint Last Label: the saved label PDF is already label-sized, so it prints 1:1 on the same printer, never another.
    static func reprintPlan(store: Store, copies: Int? = nil, review: Bool = false) throws -> JobPlan? {
        guard let last = store.lastPrint else { return nil }
        guard let printer = store.resolver.find(last.printer), let size = printer.resolve(last.size) else {
            throw PrinterUnavailable.last(store.resolver.displayName(last.printer))
        }
        var options = store.options(for: printer)
        options.size = size
        options.crop = .none
        options.fit = .fill   // the saved PDF is label-sized: 1:1 whatever the printer's Scaling
        options.nudgeMM = .zero
        return JobPlan(files: [last.file], printer: printer, options: options, copies: try OptionOverrides.copies(copies),
                       action: .print, review: review || store.alwaysReview, decision: nil)
    }

    /// A generated test page for a printer at its size. Doesn't change the default printer.
    static func testLabelPlan(_ kind: TestLabel = .pattern, printer: PrinterInfo, store: Store, review: Bool) -> JobPlan? {
        var options = store.options(for: printer)
        let size = options.size
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(kind.fileStem(size)).pdf")
        do { try kind.writePDF(size: size, title: TestLabel.title(printer: printer, size: size), to: url) } catch {
            Log.error(.job, "couldn't write the test label: \(error)")
            return nil
        }
        kind.adjust(&options)
        return JobPlan(files: [url], printer: printer, options: options, copies: 1, action: .print, review: review || store.alwaysReview, decision: nil)
    }

    /// Runs a plan with nothing on screen and reports how it ended: for labels nobody handed over, so
    /// they don't take focus. `labels` is what it printed, copies included.
    static func runQuietly(_ plan: JobPlan, store: Store, sender: PrintJob.Sender? = nil) async -> (outcome: PrintJob.Outcome, labels: Int) {
        var plan = plan
        plan.review = false
        let job = makeJob(plan, store: store, countdown: 0)
        if let sender { job.sender = sender }
        let outcome = await withCheckedContinuation { (done: CheckedContinuation<PrintJob.Outcome, Never>) in
            job.onOutcome = { done.resume(returning: $0) }
            job.start()
        }
        return (outcome, job.labels.count * max(1, plan.copies))
    }

    /// A job with the app's after-print steps: remember it for reprinting, play the sound,
    /// tag (see `RuleTag`) and rename, move or trash the originals.
    /// Temporary copies (uploads, clipboard, reprints) are never tagged or moved.
    static func makeJob(_ plan: JobPlan, store: Store, countdown: Double? = nil) -> PrintJob {
        let job = PrintJob(files: plan.files, printer: plan.printer, options: plan.options, reviewFirst: plan.review, countdownSeconds: countdown ?? store.countdown)
        job.copies = plan.copies
        job.notes = (plan.decision?.notes ?? []) + plan.fileNotes
        job.fileSettings = plan.fileSettings
        job.optionsWithFile = plan.fileSettings == nil ? nil : plan.options
        job.optionsWithoutFile = plan.optionsWithoutFile
        job.fileSet = plan.fileSet
        let tag = (plan.decision?.tag ?? .general).resolve(store.settings)
        job.onSent = { [weak job] url in
            guard let job else { return }
            store.lastPrint = Store.LastPrint(file: url, printer: job.printer.name, size: job.options.size)
            if job.usesFileSettings, let record = job.fileSettings?.record { History.saveSettings(record, beside: url) }
            Sounds.play(Sounds.sent, if: store.playSounds)
            // A dry run prints nothing, so it doesn't tag, rename or move the user's files either.
            if !PrintJob.isDryRun {
                if let set = plan.fileSet {
                    for (file, tag) in zip(set.pages.files, set.tags) { AfterPrint.apply(to: [file], store: store, tag: tag.resolve(store.settings)) }
                } else {
                    AfterPrint.apply(to: job.files, store: store, tag: tag)
                }
            }
            History.prune(keepingDays: store.historyDays)
        }
        return job
    }
}
