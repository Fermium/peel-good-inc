import XCTest
@testable import PeelGoodApp

@MainActor
class GoldenTestCase: XCTestCase {
    var h: GoldenHarness!

    var startsHTTP: Bool { true }
    var startsMCP: Bool { true }
    var grantsLocalFiles: Bool { false }
    var grantsSettings: Bool { false }

    override func setUp() async throws {
        h = GoldenHarness()
        try await h.start(http: startsHTTP, mcp: startsMCP, localFiles: grantsLocalFiles, settings: grantsSettings)
    }

    override func tearDown() async throws {
        try await h.stop()
        h = nil
    }
}
