import Darwin
import Foundation
import XCTest
@testable import PeelGoodApp

/// Issue #21: 0.7.3 was killed twice overnight (SIGKILL, then SIGTERM, both from another process) and the log said
/// nothing. The next launch now says the last run ended without quitting, and a signal names its sender.
final class LifecycleTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func marker(_ run: Lifecycle.Run) throws -> URL {
        let url = folder.appendingPathComponent("running.json")
        try Lifecycle.encoder.encode(run).write(to: url)
        return url
    }

    private func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f.date(from: s)!
    }

    func testAMarkerLeftBehindIsReportedWithTheLastLogLine() throws {
        let started = date("2026-11-29 23:00:07.195")
        let url = try marker(.init(pid: 16496, version: "0.7.3", started: started))
        let log = folder.appendingPathComponent("Peel Good.log")
        try """
        2026-11-29 23:00:07.195  NOTE   app     Peel Good Inc. 0.7.3 started, 3 printers
        2026-11-29 23:59:39.574  INFO   api     MCP session started: FD18195D

        """.write(to: log, atomically: true, encoding: .utf8)

        let note = try XCTUnwrap(Lifecycle.previousRunNote(marker: url, logFile: log, isRunning: { _ in false }))
        XCTAssertTrue(note.contains("0.7.3, pid 16496"), note)
        XCTAssertTrue(note.contains("ended without quitting"), note)
        XCTAssertTrue(note.contains("last log line was at 2026-11-29 23:59:39.574"), note)
    }

    func testNoMarkerMeansTheLastRunQuitProperly() {
        XCTAssertNil(Lifecycle.previousRunNote(marker: folder.appendingPathComponent("running.json"), logFile: nil, isRunning: { _ in false }))
    }

    func testAnotherCopyStillRunningIsNotReported() throws {
        let url = try marker(.init(pid: 123, version: "0.7.3", started: Date()))
        XCTAssertNil(Lifecycle.previousRunNote(marker: url, logFile: nil, isRunning: { $0 == 123 }))
    }

    func testALogFromAnEarlierRunIsNotQuoted() throws {
        let url = try marker(.init(pid: 9, version: "0.7.3", started: date("2026-11-30 02:00:42.000")))
        let log = folder.appendingPathComponent("Peel Good.log")
        try "2026-11-29 23:59:39.574  INFO   api     older run\n".write(to: log, atomically: true, encoding: .utf8)
        let note = try XCTUnwrap(Lifecycle.previousRunNote(marker: url, logFile: log, isRunning: { _ in false }))
        XCTAssertFalse(note.contains("last log line"), note)
    }

    func testSignalSendersAreNamed() {
        XCTAssertEqual(Lifecycle.signalName(SIGTERM), "SIGTERM")
        XCTAssertEqual(Lifecycle.processName(getpid()).hasSuffix("[\(getpid())]"), true)
        XCTAssertEqual(Lifecycle.processName(0), "an unknown process")
        XCTAssertFalse(Lifecycle.isPeelGood(getpid()))
    }
}
