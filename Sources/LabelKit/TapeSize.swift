import CoreGraphics
import Foundation

// Tape labels as `LabelSize`s. Width and height are what the head prints on (the tape's printable pins across,
// the length less the feed at each end along), so composing, clipping and code snapping work on real dots;
// the media name keeps the tape's own width and the label's whole length, which is how menus, rules and saved
// settings name it ("24x50mm").

extension LabelSize {
    /// A label `lengthMM` long, the feed at both ends included, on `tape`.
    public static func tape(_ tape: Brother.Tape, lengthMM: Double, dpi: Double) -> LabelSize {
        let length = min(max(lengthMM, Brother.lengthMM.lowerBound), Brother.lengthMM.upperBound)
        let feed = 2 * Brother.feedInches
        return LabelSize(width: Double(tape.printPins) / dpi, height: length / 25.4 - feed,
                         mediaName: "tape_\(format(tape.widthMM))x\(format(length))mm")
    }

    /// The tape's width and the label's whole length in mm, for a tape size.
    public var tapeMM: (width: Double, length: Double)? {
        guard let name = mediaName, name.hasPrefix("tape_"), name.hasSuffix("mm") else { return nil }
        let parts = name.dropFirst(5).dropLast(2).split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    /// For a tape size, the unprinted tape on each side of the printable band, in points: white on the label as it
    /// comes out, so codes may use it as their quiet zone. 0 for other media.
    public var tapeEdgePoints: CGFloat {
        guard let tape = tapeMM else { return 0 }
        return CGFloat(max(0, (tape.width - width * 25.4) / 2)) * 72 / 25.4
    }

    /// `size` on `tape`, when it names that tape: by the tape's width ("24x50mm", or "50x24mm" the other way
    /// round), by a tape size's own name, or by the printable width. Nil for another width or a length out of range.
    static func tape(matching size: LabelSize, on tape: Brother.Tape, dpi: Double) -> LabelSize? {
        let printable = Double(tape.printPins) / dpi
        let w = size.width * 25.4, h = size.height * 25.4
        let length: Double
        if let named = size.tapeMM {
            guard abs(named.width - tape.widthMM) < 0.6 else { return nil }
            length = named.length
        } else if abs(w - tape.widthMM) < 0.6 {
            length = h
        } else if abs(h - tape.widthMM) < 0.6 {
            length = w
        } else if abs(size.width - printable) < 0.01 {
            length = h + 2 * Brother.feedInches * 25.4
        } else {
            return nil
        }
        guard Brother.lengthMM.contains(length.rounded()) else { return nil }
        return .tape(tape, lengthMM: (length * 10).rounded() / 10, dpi: dpi)
    }
}
