import AppKit
import Darwin
import PeelGoodShared

/// How each run of the app ends, in the log (issue #21). 0.7.3 was gone overnight with no crash report and no log
/// line: launchd says another process (Orca's `orca-provider-exec`, ending the agent session that had launched it)
/// sent it SIGKILL once and SIGTERM twice. AppKit doesn't handle SIGTERM, so the process just ended, and a SIGKILL
/// can't be caught at all. Now:
/// - Quit from the menu, logout and SIGTERM, SIGINT or SIGHUP log why the app is quitting (naming the process that
///   sent the signal) and then quit the normal way, so the rules are saved.
/// - Each run leaves a marker while it runs. A launch that finds the last run's marker logs that the last run was
///   killed or crashed, when it started and when it last wrote to the log.
@MainActor
enum Lifecycle {
    struct Run: Codable, Equatable {
        var pid: Int32
        var version: String
        var started: Date
    }

    nonisolated static var marker: URL { AppPaths.support.appendingPathComponent("running.json") }
    private static var quitReason: String?

    /// What to say about the last run; call before this run logs anything, so its last log line is the last run's.
    static func lastRun() -> String? {
        Log.flush()
        return previousRunNote(marker: marker, logFile: AppPaths.logFile, isRunning: isPeelGood)
    }

    /// Call once at launch, with `lastRun()`'s note.
    static func launched(version: String, lastRun: String?) {
        if let lastRun { Log.warning(.app, lastRun) }
        write(Run(pid: getpid(), version: version, started: Date()), to: marker)
        watchSignals()
    }

    /// The last line about this run before the app quits; also takes the marker away.
    static func quitting(_ reason: String? = nil) {
        let reason = reason ?? quitReason ?? "Quit"
        Log.notice(.app, "quitting: \(reason)")
        try? FileManager.default.removeItem(at: marker)
        Log.flush()
    }

    // MARK: The last run

    /// What to log when the last run left its marker behind, or nil when it quit properly (or is still running:
    /// a second copy of the app).
    nonisolated static func previousRunNote(marker: URL, logFile: URL?, isRunning: (Int32) -> Bool) -> String? {
        guard let data = try? Data(contentsOf: marker), let run = try? decoder.decode(Run.self, from: data) else { return nil }
        guard !isRunning(run.pid) else { return nil }
        let started = stamp.string(from: run.started)
        var note = "the last run (\(run.version), pid \(run.pid), started \(started)) ended without quitting: it was killed or crashed."
        if let logFile, let last = lastLine(of: logFile, since: run.started) {
            note += " Its last log line was at \(last)."
        }
        note += " If no crash report is in ~/Library/Logs/DiagnosticReports, another process ended it: `log show --predicate 'process == \"launchd\" AND eventMessage CONTAINS \"peelgood\"'` names it."
        return note
    }

    /// The time of the log's last line, if it was written after `since` (the file holds earlier runs too).
    nonisolated static func lastLine(of logFile: URL, since: Date) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: logFile) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 4096 ? size - 4096 : 0)
        guard let tail = try? handle.readToEnd() else { return nil }
        let text = String(decoding: tail, as: UTF8.self)   // may start mid-character; only the last line matters
        guard let line = text.split(separator: "\n").last, line.count >= 23 else { return nil }
        let time = String(line.prefix(23))
        guard let date = logStamp.date(from: time), date >= since.addingTimeInterval(-1) else { return nil }
        return time
    }

    // MARK: Signals

    nonisolated(unsafe) private static var signalWriteEnd: Int32 = -1
    nonisolated(unsafe) private static var lastSignal: Int32 = 0
    nonisolated(unsafe) private static var lastSender: Int32 = 0
    private static var sources: [DispatchSourceRead] = []

    /// SIGTERM, SIGINT and SIGHUP quit through `NSApp.terminate`, after logging which process sent them.
    /// The handler only does what's safe in a signal handler: it notes the signal and its sender and writes a byte
    /// to a pipe; the main queue does the rest.
    private static func watchSignals() {
        guard signalWriteEnd < 0 else { return }
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return }
        signalWriteEnd = fds[1]
        _ = fcntl(fds[0], F_SETFL, O_NONBLOCK)
        _ = fcntl(fds[1], F_SETFL, O_NONBLOCK)
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        // Not the main queue: if the main thread is stuck, a SIGTERM must still end the app (it used to, at once).
        let source = DispatchSource.makeReadSource(fileDescriptor: fds[0], queue: signalQueue)
        source.setEventHandler {
            var byte: UInt8 = 0
            while Darwin.read(fds[0], &byte, 1) == 1 {}
            received(lastSignal, from: lastSender)
        }
        source.resume()
        sources.append(source)
        for signal in [SIGTERM, SIGINT, SIGHUP] {
            var action = sigaction()
            action.__sigaction_u.__sa_sigaction = { signal, info, _ in
                Lifecycle.lastSignal = signal
                Lifecycle.lastSender = info?.pointee.si_pid ?? 0
                var byte: UInt8 = 1
                _ = Darwin.write(Lifecycle.signalWriteEnd, &byte, 1)
            }
            action.sa_flags = SA_SIGINFO
            sigemptyset(&action.sa_mask)
            sigaction(signal, &action, nil)
        }
    }

    nonisolated private static let signalQueue = DispatchQueue(label: "PeelGood.signals")
    nonisolated(unsafe) private static var quittingForSignal = false
    /// How long a normal quit may take after a signal before the app exits anyway.
    nonisolated(unsafe) static var signalGrace: TimeInterval = 10

    /// On `signalQueue`.
    nonisolated private static func received(_ signal: Int32, from sender: Int32) {
        let reason = "\(signalName(signal)) from \(processName(sender))"
        if quittingForSignal {
            // A second signal while the first is still quitting: don't wait any longer.
            finalWords(reason)
            exit(128 + signal)
        }
        quittingForSignal = true
        signalQueue.asyncAfter(deadline: .now() + signalGrace) {
            finalWords("\(reason), and quitting normally took over \(Int(signalGrace)) s")
            exit(128 + signal)
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                quitReason = reason
                NSApp.terminate(nil)
            }
        }
    }

    /// `quitting` for when the main thread can't be waited for.
    nonisolated private static func finalWords(_ reason: String) {
        Log.notice(.app, "quitting: \(reason)")
        try? FileManager.default.removeItem(at: marker)
        Log.flush()
    }

    nonisolated static func signalName(_ signal: Int32) -> String {
        switch signal {
        case SIGTERM: "SIGTERM"
        case SIGINT: "SIGINT"
        case SIGHUP: "SIGHUP"
        default: "signal \(signal)"
        }
    }

    /// "name[pid]", or "pid N" when the process has already gone, or "an unknown process".
    nonisolated static func processName(_ pid: Int32) -> String {
        guard pid > 0 else { return "an unknown process" }
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? "\(String(cString: buffer))[\(pid)]" : "pid \(pid)"
    }

    /// True when `pid` is a running copy of this app (not a process that got the same pid later).
    nonisolated static func isPeelGood(_ pid: Int32) -> Bool {
        guard pid != getpid(), kill(pid, 0) == 0 || errno == EPERM else { return false }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer) == Bundle.main.executablePath
    }

    // MARK: Files

    private static func write(_ run: Run, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(run).write(to: url, options: .atomic)
    }

    nonisolated static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    nonisolated static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
    nonisolated private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    nonisolated private static let logStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
}
