import CoreGraphics
import Foundation

/// Direct on tape (#39). A tape label has no fixed length and a printable band narrower than the tape, so a design
/// drawn on the whole tape keeps its ink instead of losing it:
///
/// - Across the tape, ink outside the band (15.8 mm of 18 mm tape, 7.1 mm of 9 mm) is moved into it; only ink
///   wider than the band is shrunk, as little as fits.
/// - Along the tape, ink running into the blank tape the printer feeds at each end (`Brother.feedInches`) makes
///   the label longer by that much at both ends, so the design prints whole and centred.
///
/// White page margin may still fall off; only ink counts, and ink measured on a finer grid than the printer's may
/// overhang by up to a dot: that is left alone, so a code drawn on whole dots stays on them.
enum TapeFit {
    struct Result {
        var scale: CGFloat
        var offset: CGPoint
        var size: LabelSize
        var notes: [String]
    }

    static func fit(ink: CGRect, placement p: Placement, size: LabelSize, tape: (width: Double, length: Double), dpi: Double) -> Result {
        var result = Result(scale: p.scale, offset: p.offset, size: size, notes: [])
        guard !ink.isNull, ink.width > 0, ink.height > 0 else { return result }
        let mm: CGFloat = 72 / 25.4
        let band = p.target.width
        let dot = CGFloat(72 / dpi)
        func mmText(_ v: CGFloat) -> String { String(format: "%.1f mm", Double(v / mm)) }
        var q = p
        var r = ink.applying(q.transform)

        if r.width > band + dot {
            let k = band / r.width
            result.scale *= k
            q.scale = result.scale
            r = ink.applying(q.transform)
            result.notes.append("Shrunk to \(Int((k * 100).rounded(.down)))% so it fits the \(mmText(band)) that \(LabelSize.format(tape.width)) mm tape prints on")
        }
        let dx: CGFloat = r.width > band ? band / 2 - r.midX
            : r.minX < -dot / 2 ? -r.minX : r.maxX > band + dot / 2 ? band - r.maxX : 0
        result.offset.x += dx
        if abs(dx) / mm >= Clip.tolerance {
            result.notes.append("Moved \(mmText(abs(dx))) across the tape so its edge prints: \(LabelSize.format(tape.width)) mm tape prints on \(mmText(band)) of it")
        }

        let over = max(0, -r.minY, r.maxY - p.target.height)
        if over > dot / 2, over / mm >= Clip.tolerance {
            let feedMM = Brother.feedInches * 25.4
            let wanted = tape.length + 2 * Double(over / mm)
            let length = min((wanted * 10).rounded(.up) / 10, Brother.lengthMM.upperBound)
            let grow = (length - tape.length) / 25.4
            result.size = LabelSize(width: size.width, height: size.height + grow,
                                    mediaName: "tape_\(LabelSize.format(tape.width))x\(LabelSize.format(length))mm")
            result.notes.append("Tape made \(LabelSize.format(length)) mm long so the design prints whole: "
                + "the printer leaves \(String(format: "%.0f", feedMM)) mm blank at each end")
        }
        return result
    }
}
