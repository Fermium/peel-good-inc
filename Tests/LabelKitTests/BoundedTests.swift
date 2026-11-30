import Foundation
import XCTest
@testable import LabelKit

/// Issue #6: a framework call that never returns must not hold the caller forever.
final class BoundedTests: XCTestCase {
    func testLaneGivesUpAndStaysStuckUntilTheCallReturns() {
        let lane = Lane("test", limit: 0.2)
        let release = DispatchSemaphore(value: 0)
        let started = Date()
        XCTAssertNil(lane.run { release.wait(); return 1 })
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertTrue(lane.isStuck)

        // While that call is out, the lane doesn't call again: no second thread left hanging, no second wait.
        let skipped = Date()
        XCTAssertNil(lane.run { 2 })
        XCTAssertLessThan(Date().timeIntervalSince(skipped), 0.1)

        release.signal()
        let deadline = Date().addingTimeInterval(5)
        while lane.isStuck && Date() < deadline { usleep(10_000) }
        XCTAssertFalse(lane.isStuck)
        XCTAssertEqual(lane.run { 3 }, 3)
    }

    func testBoundedRunFallsBackAfterTheLimit() async {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let queue = DispatchQueue(label: "test.bounded")
        let value = await Bounded.run(on: queue, limit: 0.2, { release.wait(); return "work" }, fallback: { "fallback" })
        XCTAssertEqual(value, "fallback")
        let fast = await Bounded.run(on: DispatchQueue(label: "test.fast"), limit: 5, { "work" }, fallback: { "fallback" })
        XCTAssertEqual(fast, "work")
    }

    /// Issue #21: the fallback ran at the deadline even when the work had finished long before, so every printed
    /// label logged "reading it for the rules took over 30 s", "reading it took over 60 s" and "composing took
    /// over 120 s" afterwards. The fallback (and the error it logs) must run only when the work really ran over.
    func testFallbackDoesNotRunWhenTheWorkFinishedInTime() async throws {
        let calls = Counter()
        let value = await Bounded.run(on: DispatchQueue(label: "test.quick"), limit: 0.2, { "work" },
                                      fallback: { calls.add(); return "fallback" })
        XCTAssertEqual(value, "work")
        try await Task.sleep(for: .milliseconds(600))   // well past the deadline
        XCTAssertEqual(calls.value, 0, "the fallback ran (and would have logged a timeout) after the work had finished")
    }

    func testFallbackRunsOnceWhenTheWorkRunsOver() async throws {
        let calls = Counter()
        let release = DispatchSemaphore(value: 0)
        let value = await Bounded.run(on: DispatchQueue(label: "test.slow"), limit: 0.2, { release.wait(); return "work" },
                                      fallback: { calls.add(); return "fallback" })
        XCTAssertEqual(value, "fallback")
        release.signal()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(calls.value, 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
