@testable import PeelGoodApp
import XCTest

/// Settings' label preview: tape labels get a usable width, other labels don't shrink.
final class PreviewFitTests: XCTestCase {
    func testATapeLabelIsWideEnoughToRead() {
        // 24 x 50 mm tape, shown along the tape: 50 mm wide, 18 mm printable high.
        let s = PreviewFit.size(for: CGSize(width: 141.7, height: 51.2))
        XCTAssertGreaterThanOrEqual(s.width, 300)
        XCTAssertLessThanOrEqual(s.height, PreviewFit.maxHeight)
        XCTAssertEqual(s.width / s.height, 141.7 / 51.2, accuracy: 0.03)
    }

    func testAShortTapeLabelStillGetsTheMinimumWidth() {
        let s = PreviewFit.size(for: CGSize(width: 70.9, height: 51.2))
        XCTAssertGreaterThanOrEqual(s.width, PreviewFit.minWidth)
    }

    func testAShippingLabelIsNoSmallerThanBefore() {
        // 4 x 6 in used a fixed 120 pt height.
        let s = PreviewFit.size(for: CGSize(width: 288, height: 432))
        XCTAssertGreaterThanOrEqual(s.height, 120)
        XCTAssertLessThanOrEqual(s.height, PreviewFit.maxHeight)
    }

    func testAVeryLongTapeLabelStaysInside() {
        let s = PreviewFit.size(for: CGSize(width: 2834, height: 51.2))
        XCTAssertLessThanOrEqual(s.width, PreviewFit.maxWidth)
        XCTAssertGreaterThan(s.height, 4)
    }
}
