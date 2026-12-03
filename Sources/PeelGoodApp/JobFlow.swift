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
    /// The matching rule's name, "Everything else", or nil for reprints and test labels.
    var rule: String? { decision?.ruleName }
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
    static func plan(_ files: [URL], trigger: RuleTrigger, store: Store, engine: RuleEngine, forcedPrinter: PrinterInfo? = nil,
                     overrides: OptionOverrides = OptionOverrides(), copies: Int? = nil, review: Bool = false,
                     action: RuleAction? = nil) async throws -> JobPlan? {
        guard let d = try await decide(files, trigger: trigger, store: store, engine: engine, forcedPrinter: forcedPrinter,
                                       sizeGiven: overrides.size != nil) else { return nil }
        let options = try overrides.apply(to: d.options, on: d.printer)
        let action = action ?? d.action
        return JobPlan(files: files, printer: d.printer, options: options, copies: try copies.map { try OptionOverrides.copies($0) } ?? d.copies,
                       action: action, review: review || store.alwaysReview || action != .print, decision: d)
    }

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
        job.notes = plan.decision?.notes ?? []
        let tag = (plan.decision?.tag ?? .general).resolve(store.settings)
        job.onSent = { [weak job] url in
            guard let job else { return }
            store.lastPrint = Store.LastPrint(file: url, printer: job.printer.name, size: job.options.size)
            Sounds.play(Sounds.sent, if: store.playSounds)
            // A dry run prints nothing, so it doesn't tag, rename or move the user's files either.
            if !PrintJob.isDryRun { AfterPrint.apply(to: job.files, store: store, tag: tag) }
            History.prune(keepingDays: store.historyDays)
        }
        return job
    }
}
