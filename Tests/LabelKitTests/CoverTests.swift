import CoreGraphics
import Foundation
import Testing
@testable import LabelKit

// Issue #47: Cover printed A4 pages with a label in one corner at 165% with both codes and the address cut off, because
// lining the codes up with the dots took the scale up to the next whole dot. This page has the reported proportions.

/// A4 with a 233 x 364 pt label at the top left: a QR at its left edge and a Code128 with 0.652 pt bars.
private func cornerLabelPage() -> SourcePage {
    let qr = codeImage("CIQRCodeGenerator", "https://track.example/LX000000011GB"), bars = codeImage("CICode128BarcodeGenerator", "LX000000011GB")
    return SourcePage(size: CGSize(width: 595, height: 842)) { ctx in
        ctx.interpolationQuality = .none
        ctx.translateBy(x: 32, y: 446)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.stroke(CGRect(x: 0.5, y: 0.5, width: 232, height: 363))
        ctx.draw(qr, in: CGRect(x: 6, y: 246, width: 66, height: 66))
        // Bars as vectors, as in a carrier's PDF.
        let row = GrayBitmap.render(width: bars.width, height: 1) { $0.draw(bars, in: CGRect(x: 0, y: 0, width: bars.width, height: 1)) }
        ctx.setFillColor(gray: 0, alpha: 1)
        for x in 0..<bars.width where row[x, 0] < 128 { ctx.addRect(CGRect(x: 40 + CGFloat(x) * 0.652, y: 160, width: 0.652, height: 70)) }
        ctx.fillPath()
    }
}

private func cover(_ growth: Double? = nil) throws -> ComposedLabel {
    var o = LabelOptions()
    o.fit = .cover
    o.ink = .crisp
    o.nudgeMM = CGPoint(x: 2, y: 0)
    if let growth { o.coverGrowthPercent = growth }
    return try LabelComposer.compose(cornerLabelPage(), o)
}

/// The scale that just covers a 4x6 label.
private func covering(_ label: ComposedLabel) -> CGFloat { max(288 / label.crop.rect.width, 432 / label.crop.rect.height) }

@Test func coverGrowsAtMostFivePercentForBarcodes() throws {
    #expect(LabelOptions().coverGrowthPercent == 5)
    let label = try cover()
    #expect(label.fit == .cover && label.expectedCodes.count == 2 && label.missingCodes.isEmpty, "\(label.placementSummary)")
    #expect(label.scale >= covering(label) * CodeFit.maxShrink - 1e-9 && label.scale <= covering(label) * 1.05 + 1e-9, "\(label.scale)")
}

@Test func coverGrowthIsASetting() throws {
    #expect(try cover(0).scale <= covering(cover(0)) + 1e-9)
    // Room for the next whole dot, which cuts a code off: that prints as Fill label instead of at 165%.
    let roomy = try cover(100)
    #expect(roomy.fit == .fill && roomy.missingCodes.isEmpty)
    #expect(roomy.reportableWarnings.contains(LabelComposer.coverWarning))
}

/// A square page on a tall label: covering the label cuts off a code at the page's left edge.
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
