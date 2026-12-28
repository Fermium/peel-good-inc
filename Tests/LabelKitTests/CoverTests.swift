import CoreGraphics
import Foundation
import Testing
@testable import LabelKit

// Issue #47: Cover printed Click & Drop's A4 pages at 165% with both codes and the address cut off, because lining the
// codes up with the dots took the scale up to the next whole dot. The pages here are synthetic, with the same layout.

private func bulkLabels() throws -> [SourcePage] {
    try DocumentLoader.load(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("PeelGoodCoreTests/Fixtures/BulkOrders/orders-2026-01-01-12-00-00-label.pdf"))
}

@Test(arguments: [CropMode.auto, .content]) func coverKeepsTheCodesOfClickAndDropPages(_ crop: CropMode) throws {
    for page in try bulkLabels() {
        var o = LabelOptions()
        o.crop = crop
        o.ink = .crisp
        o.nudgeMM = CGPoint(x: 2, y: 0)
        let fill = try LabelComposer.compose(page, o)
        #expect(fill.expectedCodes.count == 2 && fill.missingCodes.isEmpty)
        o.fit = .cover
        let cover = try LabelComposer.compose(page, o)
        #expect(cover.expectedCodes.count == 2 && cover.missingCodes.isEmpty, "\(cover.placementSummary)")
        let c = cover.crop.rect
        #expect(cover.scale <= max(288 / c.width, 432 / c.height) / CodeFit.maxShrink + 1e-9, "snapping adds at most 5%: \(cover.scale)")
    }
}

/// A wide page on a tall label, with a code at its left end: covering the label cuts the code off.
@Test func coverThatWouldLoseACodePrintsAsFillLabel() throws {
    let qr = codeImage("CIQRCodeGenerator", "https://track.example/1")
    func page(codeX: CGFloat) -> SourcePage {
        SourcePage(size: CGSize(width: 400, height: 400)) { ctx in
            ctx.interpolationQuality = .none
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 10, y: 10, width: 380, height: 4))
            ctx.fill(CGRect(x: 10, y: 386, width: 380, height: 4))
            ctx.draw(qr, in: CGRect(x: codeX, y: 160, width: 80, height: 80))
        }
    }
    var o = LabelOptions()
    o.fit = .cover
    let safe = try LabelComposer.compose(page(codeX: 12), o)
    #expect(safe.fit == .fill && safe.missingCodes.isEmpty && safe.expectedCodes.count == 1)
    #expect(safe.reportableWarnings.contains(LabelComposer.coverWarning))
    // In the middle the code is safe, so it still covers.
    let covered = try LabelComposer.compose(page(codeX: 160), o)
    #expect(covered.fit == .cover && !covered.clip.isEmpty && covered.missingCodes.isEmpty)
    #expect(!covered.warnings.contains(LabelComposer.coverWarning))
}
