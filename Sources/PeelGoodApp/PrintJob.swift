import AppKit
import LabelKit
import PeelGoodCore

/// One drop: compose every page, optionally wait for review, count down, print.
@MainActor
final class PrintJob: ObservableObject {
    enum Phase: Equatable { case composing, review, countdown, printing, done, failed(String) }

    /// How the job ended, for callers that wait on it (the API).
    enum Outcome: Equatable {
        case printed(file: URL, printerJobID: String)
        case cancelled
        case failed(String)
    }

    /// `cut` is what a tape printer does between labels; other printers ignore it.
    typealias Sender = @Sendable (_ file: URL, _ printer: PrinterInfo, _ size: LabelSize, _ copies: Int, _ cut: Brother.Cut) throws -> String

    @Published var phase: Phase = .composing
    @Published var labels: [ComposedLabel] = []
    @Published var previews: [NSImage] = []
    @Published var progress = 0.0
    @Published var options: LabelOptions
    @Published var printer: PrinterInfo

    let files: [URL]
    private(set) var reviewFirst: Bool
    /// Seconds to wait (cancellable) before printing; 0 prints as soon as the labels are ready.
    let countdownSeconds: Double
    /// Copies of the whole set of labels.
    var copies = 1
    /// Notes from the matching rule (e.g. the printer can't take its size), shown with the warnings.
    var notes: [String] = []
    /// The print settings saved in the files, when the plan used them: the "Settings from file" chip.
    var fileSettings: FileSettings?
    var optionsWithFile: LabelOptions?
    var optionsWithoutFile: LabelOptions?
    /// The files as one file set: the page order, with each file's own options.
    var fileSet: FileSetJob?
    @Published private(set) var usesFileSettings = true
    var onFinish: () -> Void = {}
    /// Called with the saved PDF once the printer has accepted the job.
    var onSent: (URL) -> Void = { _ in }
    /// Called once, when the job prints, is cancelled or fails.
    var onOutcome: (Outcome) -> Void = { _ in }
    /// Hands the saved PDF to the print system. Swapped in tests and dry runs.
    var sender: Sender = PrintJob.defaultSender

    /// A Zebra also gets its darkness and speed for Peel Good's labels, read at send time so a change
    /// made over MCP applies to the next job.
    static let liveSender: Sender = { file, printer, size, copies, cut in
        let tuning = AppSettings.userDefaults(.standard).zplTuning(printer.name)
        if printer.speaksZPL, let summary = tuning.summary { Log.info(.print, "\(printer.name): \(summary) for this job") }
        if printer.isTapePrinter { Log.info(.print, "\(printer.name): \(cut.title.lowercased()) for this job") }
        return try LabelPrint.send(file: file, printer: printer, size: size, copies: copies, tuning: tuning, cut: cut)
    }

    /// Logs instead of printing: `-dryRunPrinting` for the whole app, `-apiDryRun` for API and MCP jobs.
    static let dryRunSender: Sender = { file, printer, size, copies, _ in
        Log.notice(.print, "dry run: would send \(file.lastPathComponent) to \(printer.name) at \(size), \(copies) copies")
        return "dry-run"
    }

    static var isDryRun: Bool { ProcessInfo.processInfo.arguments.contains("-dryRunPrinting") }
    static var defaultSender: Sender { isDryRun ? dryRunSender : liveSender }
    private(set) var outcome: Outcome?
    private var countdown: Task<Void, Never>?

    private func finish(_ o: Outcome) {
        guard outcome == nil else { return }
        outcome = o
        onOutcome(o)
    }

    init(files: [URL], printer: PrinterInfo, options: LabelOptions, reviewFirst: Bool, countdownSeconds: Double) {
        self.files = files
        self.printer = printer
        self.options = options
        self.reviewFirst = reviewFirst
        self.countdownSeconds = countdownSeconds
    }

    /// Waiting for Print, Cancel or Close: it can't go on or end by itself.
    var awaitsAnswer: Bool {
        switch phase {
        case .composing, .review: reviewFirst
        case .failed: true
        default: false
        }
    }

    var title: String {
        let n = labels.count
        return "\(n) label\(n == 1 ? "" : "s"), \(options.size.display)"
    }

    var codeSummary: String? {
        let counts = labels.codeCounts, expected = counts.expected, missing = counts.missing.count
        guard expected > 0 else { return nil }
        return missing == 0 ? "\(expected)/\(expected) codes scan" : "\(missing) of \(expected) codes won't scan"
    }

    /// Problems worth showing: everything except cautions about codes that should still scan.
    var warnings: [String] { notes + labels.reportableWarnings }

    func start() {
        Task {
            await compose()
            guard phase == .composing else { return }
            if reviewFirst { phase = .review } else { beginCountdown() }
        }
    }

    /// Turns the files' print settings off or back on, and waits for Print with the labels made again.
    func setUsesFileSettings(_ on: Bool) {
        guard on != usesFileSettings, let with = optionsWithFile, let without = optionsWithoutFile else { return }
        countdown?.cancel()
        reviewFirst = true
        usesFileSettings = on
        Log.info(.job, "settings from \(fileSettings?.file.lastPathComponent ?? "the file") turned \(on ? "on" : "off")")
        update { $0 = on ? with : without }
    }

    /// Re-composes after a change in review.
    func update(_ change: (inout LabelOptions) -> Void) {
        change(&options)
        if let n = fileSet?.options.count { for i in 0..<n { change(&fileSet!.options[i]) } }
        Task {
            phase = .composing
            await compose()
            if phase == .composing { phase = .review }
        }
    }

    private func compose() async {
        let files = files, options = options, fileSet = fileSet
        do {
            let labels = try await Self.composeBounded(files, options, fileSet: fileSet)
            self.labels = labels
            self.previews = labels.compactMap { l in
                l.bitmap.cgImage().map { NSImage(cgImage: $0, size: l.placement.target) }
            }
            let counts = labels.codeCounts
            Log.info(.job, "composed \(labels.count) label(s) at \(options.size), \(counts.expected) code(s), \(counts.missing.count) unreadable")
            for (i, l) in labels.enumerated() { Log.info(.job, "label \(i + 1): \(l.placementSummary)") }
            for w in labels.reportableWarnings { Log.warning(.job, w) }
            // Codes the file says it has must scan on the labels as they print.
            if usesFileSettings, let settings = fileSettings {
                let (missing, skipped) = settings.unreadCodes(labels)
                if !skipped.isEmpty { Log.info(.job, "\(settings.file.lastPathComponent) names \(skipped.joined(separator: ", ")) codes, which aren't checked") }
                if !missing.isEmpty {
                    let message = "\(settings.file.lastPathComponent) says it has codes that don't scan: \(missing.joined(separator: "; "))"
                    Log.error(.job, message)
                    phase = .failed(message)
                    finish(.failed(message))
                    return
                }
            }
            if labels.isEmpty {
                Log.error(.job, "nothing to print in \(files.map(\.lastPathComponent).joined(separator: ", "))")
                phase = .failed("Nothing to print")
                finish(.failed("Nothing to print"))
            }
        } catch {
            Log.error(.job, "couldn't read \(files.map(\.lastPathComponent).joined(separator: ", ")): \(error)")
            phase = .failed("\(error)")
            finish(.failed("\(error)"))
        }
    }

    /// Composing reads the files and checks every code with Vision, which has hung before (issue #6), so it runs on
    /// its own Dispatch queue, never the Swift concurrency pool, and gives up after `composeLimit` seconds (issue #10).
    /// A job that runs over fails; it never prints labels whose codes weren't checked.
    nonisolated static let composing = DispatchQueue(label: "PeelGood.compose", qos: .userInitiated, attributes: .concurrent)
    nonisolated(unsafe) static var composeLimit: TimeInterval = 120

    struct ComposeTimeout: Error, CustomStringConvertible {
        let seconds: TimeInterval
        var description: String {
            "Reading the file and checking its codes took over \(Int(seconds)) seconds, so it stopped and nothing printed\nTry again, and if it keeps happening, quit Peel Good Inc. and open it again"
        }
    }

    nonisolated static func composeBounded(_ files: [URL], _ o: LabelOptions, fileSet: FileSetJob? = nil) async throws -> [ComposedLabel] {
        let limit = composeLimit
        let outcome = await Bounded.run(on: composing, limit: limit) {
            Composed(result: Result { try composeAll(files, o, fileSet: fileSet) })
        } fallback: {
            Log.error(.job, "composing \(files.map(\.lastPathComponent).joined(separator: ", ")) took over \(Int(limit)) s; stopped")
            return Composed(result: .failure(ComposeTimeout(seconds: limit)))
        }
        return try outcome.result.get()
    }

    /// Labels are only handed from the compose queue to one waiting caller.
    private struct Composed: @unchecked Sendable { let result: Result<[ComposedLabel], Error> }

    /// Every page of every file becomes a label, in order; a file set's pages go group by group.
    nonisolated static func composeAll(_ files: [URL], _ o: LabelOptions, fileSet: FileSetJob? = nil) throws -> [ComposedLabel] {
        if let fileSet {
            return try fileSet.pages.arrange(try zip(fileSet.pages.files, fileSet.options).map { file, o in
                try DocumentLoader.load(file).map { try LabelComposer.compose($0, o) }
            })
        }
        return try files.flatMap { try DocumentLoader.load($0).map { try LabelComposer.compose($0, o) } }
    }

    func beginCountdown() {
        guard countdownSeconds > 0 else {
            Task { await send() }
            return
        }
        phase = .countdown
        progress = 0
        countdown = Task {
            let steps = 30
            for i in 1...steps {
                try? await Task.sleep(for: .seconds(countdownSeconds / Double(steps)))
                if Task.isCancelled { return }
                progress = Double(i) / Double(steps)
            }
            await send()
        }
    }

    func cancel() {
        Log.info(.job, "cancelled")
        countdown?.cancel()
        finish(.cancelled)
        onFinish()
    }

    func send() async {
        phase = .printing
        guard outcome == nil else { return }
        let url = History.folder.appendingPathComponent(History.fileName(for: fileSet?.pages.source ?? files.first))
        let labels = labels, printer = printer, size = options.size, copies = copies, sender = sender, cut = options.cut
        do {
            let id = try await Task.detached {
                try LabelWriter.write(labels, size: size, forLabelPrinter: printer.isLabelPrinter, to: url)
                let id = try sender(url, printer, size, copies, cut)
                Log.notice(.print, "sent \(labels.count) label(s) to \(printer.name) (media \(size.cupsMedia)): \(id)")
                return id
            }.value
            phase = .done
            onSent(url)
            finish(.printed(file: url, printerJobID: id))
            try? await Task.sleep(for: .seconds(1.4))
            onFinish()
        } catch {
            Log.error(.print, "print failed on \(printer.name): \(error)")
            phase = .failed("\(error)")
            finish(.failed("\(error)"))
        }
    }
}
