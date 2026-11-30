@testable import PeelGoodApp
import XCTest

final class ProseTests: XCTestCase {
    func testOneSentencePerLineWithNoFinalFullStop() {
        XCTAssertEqual(Prose.lines("Prints files. Every page prints."), "Prints files\nEvery page prints")
        XCTAssertEqual(Prose.lines("Queue name or display name."), "Queue name or display name")
    }

    func testKeepsDotsThatAreNotSentenceEnds() {
        XCTAssertEqual(Prose.lines("Listens on 127.0.0.1. Send the token."), "Listens on 127.0.0.1\nSend the token")
        XCTAssertEqual(Prose.lines("countdown: prints. review: waits."), "countdown: prints. review: waits")
        XCTAssertEqual(Prose.lines("Set in Peel Good Inc. Settings."), "Set in Peel Good Inc. Settings")
        XCTAssertEqual(Prose.lines("Returns ok while Peel Good Inc."), "Returns ok while Peel Good Inc.")
    }
}
