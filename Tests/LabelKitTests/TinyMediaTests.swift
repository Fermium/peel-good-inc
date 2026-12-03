import CoreGraphics
import Testing
@testable import LabelKit

/// Issue #31: a shipping label sent to 57 × 32 mm labels crashed in `CodeFit.redraw`.

/// The QR near one corner of a 4x6 page, far from the middle.
private func cornerCodePage(_ at: CGPoint) -> SourcePage {
    let qr = codeImage("CIQRCodeGenerator", "https://track.example/1Z999AA10123456784")
    return SourcePage(size: CGSize(width: 288, height: 432)) { ctx in
        ctx.interpolationQuality = .none
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.stroke(CGRect(x: 4, y: 4, width: 280, height: 424), width: 2)
        ctx.draw(qr, in: CGRect(x: at.x, y: at.y, width: 72, height: 72))
    }
}

@Test(arguments: [CGPoint(x: 12, y: 12), CGPoint(x: 204, y: 12), CGPoint(x: 12, y: 348), CGPoint(x: 204, y: 348)], [FitMode.cover, .direct])
func aCodeOffTheLabelIsAnError(_ corner: CGPoint, _ fit: FitMode) {
    var o = LabelOptions()
    o.size = LabelSize(width: 57 / 25.4, height: 32 / 25.4)
    o.dpi = 203
    o.fit = fit
    o.rotation = .none
    #expect(throws: LabelComposer.Failed.codeOffLabel("QR", o.size)) { try LabelComposer.compose(cornerCodePage(corner), o) }
}

@Test func tinyMediaNeverCrashes() throws {
    for (w, h) in [(0.001, 0.001), (0.01, 4), (0.02, 0.02), (0.25, 0.25), (0.75, 0.25), (1, 0.5), (57 / 25.4, 32 / 25.4)] {
        for fit in FitMode.allCases {
            for ink in [InkMode.crisp, .photo, .halftone] {
                var o = LabelOptions()
                o.size = LabelSize(width: w, height: h)
                o.fit = fit
                o.ink = ink
                do { _ = try LabelComposer.compose(codePage(), o) } catch let e as LabelComposer.Failed { #expect(!e.message.isEmpty) }
            }
        }
    }
    var o = LabelOptions()
    o.size = LabelSize(width: 0.01, height: 0.01)
    #expect(throws: LabelComposer.Failed.tooSmall(o.size)) { try LabelComposer.compose(codePage(), o) }
}
