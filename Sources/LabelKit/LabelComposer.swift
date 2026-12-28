import CoreGraphics
import Foundation

/// Where the page goes on the label. API values are the raw values; `init(parsing:)` also takes the old names.
public enum FitMode: String, CaseIterable, Sendable {
    /// Fill label (the default): trim white margins, then scale (up or down) until the content touches
    /// the label's edges. Called "fit" up to 0.5.4, still accepted as an alias.
    case fill
    /// Fit page: the whole page as designed: no trim, turned only when it needs to be, never scaled up,
    /// scaled down only as far as the whole page (and the printer's nudge) needs to fit, centred.
    case fitPage = "fit-page"
    /// Direct: physical size, 1:1: a millimetre on the page is a millimetre on the label (times
    /// `LabelOptions.scalePercent`). No trim, no auto-scaling, turned only when the page's orientation
    /// doesn't match the label's, centred; whatever falls off the label is clipped and reported (`ComposedLabel.clip`).
    case direct
    /// Cover: trim white margins, then scale until the label is covered; the overflow is cut off.
    /// A page whose codes wouldn't scan that way prints as Fill label instead, with a warning (#47).
    /// Called "fill" up to 0.5.4: saved settings and rules from then are read as cover (`init(legacy:)`).
    case cover

    /// A value from a request, a rule sent over MCP or the command line, in any case. Old names still work:
    /// "fit" is Fill label; "as-is", "actual" are Fit page; "1:1" is Direct.
    public init?(parsing text: String) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let v = FitMode(rawValue: t) { self = v; return }
        switch t.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") {
        case "fit", "filllabel": self = .fill
        case "fitpage", "asis", "actual", "actualsize": self = .fitPage
        case "1:1", "physical", "realsize": self = .direct
        default: return nil
        }
    }

    /// A value saved by 0.5.4 or earlier, which had only fit (now Fill label) and fill (now Cover).
    public init?(legacy text: String) {
        switch text {
        case "fit": self = .fill
        case "fill": self = .cover
        default: return nil
        }
    }
}
public enum RotationMode: String, CaseIterable, Sendable { case auto, none, cw, ccw }
public enum InkMode: String, CaseIterable, Sendable {
    case auto
    /// Hard black/white cutoff: sharp text and barcodes.
    case crisp
    /// Error diffusion with dot-gain compensation: grays and photos.
    case photo
    /// Clustered-dot screen: big flat grays, steady across printer heat.
    case halftone

    /// Converts grays to dots rather than a hard cutoff.
    public var dithers: Bool { self == .photo || self == .halftone }
}

public struct LabelOptions: Sendable {
    public var size: LabelSize = .fourBySix
    public var fit: FitMode = .fill
    /// Ignored in `FitMode.fitPage` and `FitMode.direct`, which always use the whole page.
    public var crop: CropMode = .auto
    /// In `FitMode.direct` only: 100 is physical size, 95 a little smaller, 105 a little bigger.
    public var scalePercent: Double = 100
    /// In `FitMode.cover` only: how much bigger, in percent, lining codes up with the dots may make the label.
    public var coverGrowthPercent: Double = LabelOptions.defaultCoverGrowth
    public static let defaultCoverGrowth = 5.0
    public var paddingMM: Double = 2
    public var rotation: RotationMode = .auto
    public var ink: InkMode = .auto
    /// 0...1, the gray level below which a pixel prints black. In Photo and Halftone it shifts
    /// the midtones instead: above 0.5 prints darker.
    public var cutoff: Double = 0.5
    /// The printer's dot gain: a requested coverage c prints about c^toneGamma dark.
    /// 1 turns compensation off. Measure it with the step wedge (docs/CALIBRATION.md).
    public var toneGamma: Double = Dither.defaultGamma
    /// In Photo and Halftone, threshold solid text and lines on gray and give them a white halo.
    public var protectText = true
    public var dpi: Double = 200
    /// Shift in millimetres; positive x moves right, positive y moves down.
    public var nudgeMM: CGPoint = .zero
    /// Fit codes to the dot grid: scale so the main code's module is whole dots, align it to the dots,
    /// keep quiet zones, prefer bars along the feed, and redraw 2D codes as whole-dot modules.
    public var snapCodes = true
    /// What a tape printer does between labels and after the last. Composing ignores it.
    public var cut: Brother.Cut = .default
    /// On tape, each label is as long as its page (its long side, or the side `rotation` turns along the tape),
    /// times `scalePercent` in Direct: `size` gives only the tape. Pages of different lengths then print as one
    /// strip, with cuts between them (#39).
    public var tapeLengthFromPage = false

    public init() {}
}

/// How far a drawing runs off each edge of the label, in millimetres (0 where it fits). Edges are the
/// label's as it prints: top is the end with the label's top row of dots.
public struct Clip: Sendable, Equatable, CustomStringConvertible {
    public var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0
    /// Below this, a clip is rounding or the half-dot shift that lines codes up with the dots (about a dot at 203 dpi).
    static let tolerance = 0.1

    public init(left: Double = 0, right: Double = 0, top: Double = 0, bottom: Double = 0) {
        (self.left, self.right, self.top, self.bottom) = (left, right, top, bottom)
    }

    /// `drawn` in label points (origin bottom-left) against a label `target` points big.
    public init(drawn r: CGRect, on target: CGSize) {
        let mm = 25.4 / 72
        func cut(_ v: CGFloat) -> Double { let d = Double(max(0, v)) * mm; return d < Self.tolerance ? 0 : (d * 10).rounded() / 10 }
        self.init(left: cut(-r.minX), right: cut(r.maxX - target.width), top: cut(r.maxY - target.height), bottom: cut(-r.minY))
    }

    public var isEmpty: Bool { left == 0 && right == 0 && top == 0 && bottom == 0 }

    /// "3.0 mm left/right, 3.0 mm top/bottom", "1.0 mm left, 5.0 mm right".
    public var description: String {
        func pair(_ a: Double, _ b: Double, _ na: String, _ nb: String) -> [String] {
            func mm(_ v: Double) -> String { String(format: "%.1f mm", v) }
            if a > 0 && a == b { return ["\(mm(a)) \(na)/\(nb)"] }
            return [(a, na), (b, nb)].filter { $0.0 > 0 }.map { "\(mm($0.0)) \($0.1)" }
        }
        let parts = pair(left, right, "left", "right") + pair(top, bottom, "top", "bottom")
        return parts.isEmpty ? "nothing" : parts.joined(separator: ", ")
    }
}

/// Where the cropped page lands on the label.
public struct Placement: Sendable {
    public var crop: CGRect
    public var rotated: Bool
    public var counterClockwise: Bool
    public var scale: CGFloat
    /// Shift in points, PDF orientation (+y up).
    public var offset: CGPoint
    public var target: CGSize

    /// Page coordinates to label coordinates (points, origin bottom-left).
    public var transform: CGAffineTransform {
        CGAffineTransform(translationX: target.width / 2 + offset.x, y: target.height / 2 + offset.y)
            .scaledBy(x: scale, y: scale)
            .rotated(by: rotated ? (counterClockwise ? .pi / 2 : -.pi / 2) : 0)
            .translatedBy(x: -crop.midX, y: -crop.midY)
    }

    /// Maps page coordinates onto a label-sized context (in points) and clips to the crop.
    public func apply(to ctx: CGContext) {
        ctx.concatenate(transform)
        ctx.clip(to: crop)
    }
}

public struct ComposedLabel {
    /// The source page, for vector output to printers that aren't 1-bit.
    public let page: SourcePage
    /// The size it was composed at: the size asked for, except a tape label that Direct made longer so the
    /// whole design prints (`TapeFit`).
    public let size: LabelSize
    public let placement: Placement
    /// The label as it will print: 0 or 255 per pixel at the printer's resolution.
    public let bitmap: GrayBitmap
    public let ink: InkMode
    /// Share of the drawing that is smooth gray (drives the auto ink choice).
    public let smoothGray: Double
    public let crop: CropResult
    public let rotated: Bool
    public let scale: CGFloat
    /// The placement mode used.
    public let fit: FitMode
    /// How much of the drawn page (the crop) falls off each edge of the label, in mm.
    public let clip: Clip
    /// Lines or gaps exactly one printer dot wide.
    public let oneDotFeatures: Int
    /// Codes found inside the crop on the source page.
    public let expectedCodes: [Barcode]
    /// Codes that still decode from the finished 1-bit label.
    public let scannableCodes: [Barcode]
    /// How each expected code lands on the dot grid, with its print-time severity.
    public let codeReports: [CodeReport]
    /// Codes and their quiet zones in bitmap pixels (row 0 at the top). Photo and Halftone
    /// threshold these exactly like Crisp.
    public let codeAreas: [CGRect]
    public internal(set) var warnings: [String]

    /// White margins were cut off: the crop is smaller than the page.
    public var trimmed: Bool {
        let p = page.bounds, c = crop.rect
        return c.minX > p.minX + 0.5 || c.minY > p.minY + 0.5 || c.maxX < p.maxX - 0.5 || c.maxY < p.maxY - 0.5
    }

    /// "direct, whole page, no trim, 100.0%, turned clockwise, clipped 3.0 mm left/right":
    /// how the page landed on the label.
    public var placementSummary: String {
        var parts = [fit.rawValue, trimmed ? "trimmed (\(crop.reason))" : "whole page, no trim",
                     String(format: "%.1f%%", Double(scale) * 100)]
        parts.append(rotated ? (placement.counterClockwise ? "turned counter-clockwise" : "turned clockwise") : "not turned")
        if !clip.isEmpty { parts.append("clipped \(clip)") }
        return parts.joined(separator: ", ")
    }

    public var missingCodes: [Barcode] {
        expectedCodes.filter { e in !scannableCodes.contains { $0.payload == e.payload } }
    }
}

public enum LabelComposer {
    /// Above this share of smooth gray, auto ink switches to photo.
    static let photoThreshold = 0.04
    /// Above this share of perfectly flat gray (among smooth gray), auto picks halftone over photo.
    static let flatThreshold = 0.7

    /// The page can't become a label of this size.
    public enum Failed: Error, Equatable, LocalizedError, CustomStringConvertible {
        /// A code would land wholly off the label.
        case codeOffLabel(String, LabelSize)
        case tooSmall(LabelSize)

        public var message: String {
            switch self {
            case .codeOffLabel(let symbology, let size): "The \(symbology) code doesn't fit on \(size.primary) labels"
            case .tooSmall(let size): "Peel Good can't print labels as small as \(size.primary)"
            }
        }
        public var fix: String { "Use a bigger label" }
        public var description: String { "\(message)\n\(fix)" }
        public var errorDescription: String? { message }
        public var recoverySuggestion: String? { fix }
    }

    /// Cover never costs a code: when one is cut off, or too close to the edge to scan, and Fill label keeps it,
    /// the page prints as Fill label and says so (#47).
    public static func compose(_ page: SourcePage, _ o: LabelOptions) throws -> ComposedLabel {
        guard o.fit == .cover else { return try composeBest(page, o) }
        let covered = Result { try composeBest(page, o) }
        if case .success(let label) = covered, label.missingCodes.isEmpty { return label }
        if case .failure(let error) = covered {
            guard case Failed.codeOffLabel = error else { throw error }
        }
        var fill = o
        fill.fit = .fill
        guard var filled = try? composeBest(page, fill) else { return try covered.get() }
        switch covered {
        case .success(let label): if filled.missingCodes.count >= label.missingCodes.count { return label }
        // Shrunk until its codes are too small to print isn't a way out: the label is for bigger media (#31).
        case .failure(let error): if !filled.missingCodes.isEmpty || filled.codeReports.contains(where: { $0.severity == .error }) { throw error }
        }
        filled.warnings.insert(coverWarning, at: 0)
        return filled
    }

    static let coverWarning = "Cover would cut off a code, so this label prints as Fill label"

    private static func composeBest(_ page: SourcePage, _ o: LabelOptions) throws -> ComposedLabel {
        let label = try compose(page, o, redraw: true)
        // A redrawn code that no longer scans means the redraw went wrong: fall back to the drawing as is.
        let broken = label.missingCodes.contains { m in label.codeReports.contains { $0.payload == m.payload && $0.redrawn } }
        guard broken else { return label }
        let plain = try compose(page, o, redraw: false)
        return plain.missingCodes.count < label.missingCodes.count ? plain : label
    }

    static func compose(_ page: SourcePage, _ o: LabelOptions, redraw: Bool) throws -> ComposedLabel {
        var o = o
        if o.tapeLengthFromPage, let tape = o.size.tapeMM {
            let p = page.bounds.size
            let along: CGFloat = switch o.rotation {
            case .auto: max(p.width, p.height)
            case .none: p.height
            case .cw, .ccw: p.width
            }
            let scale = o.fit == .direct ? o.scalePercent / 100 : 1
            let mm = min(max((Double(along) * 25.4 / 72 * scale * 10).rounded() / 10, Brother.lengthMM.lowerBound), Brother.lengthMM.upperBound)
            o.size = LabelSize(width: o.size.width, height: o.size.height + (mm - tape.length) / 25.4,
                               mediaName: "tape_\(LabelSize.format(tape.width))x\(LabelSize.format(mm))mm")
        }
        let mm: CGFloat = 72 / 25.4
        let dots = CGFloat(o.dpi) / 72
        // The checks below look at each dot's neighbours.
        guard min(o.size.points.width, o.size.points.height) * dots >= 3 else { throw Failed.tooSmall(o.size) }
        let asIs = o.fit == .fitPage, direct = o.fit == .direct
        var crop = Cropper.crop(page, mode: asIs || direct ? .none : o.crop, padding: CGFloat(o.paddingMM) * mm, target: o.size)
        let expected = crop.barcodes.filter { crop.rect.intersects($0.rect) }
        let geometry = expected.compactMap { CodeFit.measure($0, on: page) }
        let primary = o.snapCodes ? CodeFit.primary(geometry) : nil
        var target = o.size.points
        let plainCrop = crop.rect
        if o.snapCodes && !geometry.isEmpty && !asIs && !direct {
            // Quiet zones grow the crop, which shrinks the label: only within snapping's 5%.
            let grown = CodeFit.withQuietZones(crop.rect, geometry, page: page.bounds)
            func best(_ r: CGRect) -> CGFloat {
                max(min(target.width / r.width, target.height / r.height), min(target.width / r.height, target.height / r.width))
            }
            if best(grown) >= best(plainCrop) * CodeFit.maxShrink { crop.rect = grown }
        }
        let c = crop.rect

        // Fit page keeps the whole page on the label even after the nudge shifts it; it never scales up,
        // so a label-sized page prints 1:1 when there's no nudge.
        // Fill label keeps the ink (not its white padding) inside the same room (#12).
        let nudged = CGSize(width: max(1, target.width - 2 * abs(o.nudgeMM.x) * mm),
                            height: max(1, target.height - 2 * abs(o.nudgeMM.y) * mm))
        let room = asIs ? nudged : target
        let cap: (CGFloat) -> CGFloat = { asIs ? min(1, $0) : $0 }
        let straight = cap(min(room.width / c.width, room.height / c.height))
        let turned = cap(min(room.width / c.height, room.height / c.width))
        var rotated: Bool = switch o.rotation {
        case .none: false
        case .cw, .ccw: true
        // Direct turns only to match the label's orientation (landscape page, portrait label).
        case .auto: direct ? (c.width > c.height) != (target.width > target.height) && c.width != c.height
                           : turned > straight * 1.05
        }
        // Near a tie, turn so 1D bars run along the feed (picket fence): each bar edge then sits on
        // fixed head elements, while bars across the feed blur with paper stepping and heat build-up.
        // Fit page turns only when the page needs it to fit.
        // Like snapping, this may cost at most 5% of the size.
        if o.rotation == .auto, !asIs, !direct, let p = primary, p.isLinear, min(straight, turned) >= max(straight, turned) * CodeFit.maxShrink {
            rotated = !p.scanAlongX
        }
        let (cw, ch) = rotated ? (c.height, c.width) : (c.width, c.height)
        var scale: CGFloat = switch o.fit {
        case .fill: min(target.width / cw, target.height / ch)
        case .cover: max(target.width / cw, target.height / ch)
        case .fitPage: min(1, room.width / cw, room.height / ch)
        case .direct: CGFloat(o.scalePercent / 100)
        }
        if o.fit == .fill {
            // The nudge shifts the drawing; keep the ink on the label after the shift (#12). White padding may go.
            scale = min(scale, CodeFit.fitLimit(content: crop.ink.intersection(c), crop: c, rotated: rotated, target: nudged, margin: 0))
        }
        // The size before snapping, for snapping's 5% rule: the crop without quiet zones, as with snapping off.
        let unsnapped: CGFloat = {
            guard o.fit == .fill || o.fit == .cover, plainCrop != c else { return scale }
            let (pw, ph) = rotated ? (plainCrop.height, plainCrop.width) : (plainCrop.width, plainCrop.height)
            let s = o.fit == .fill ? min(target.width / pw, target.height / ph) : max(target.width / pw, target.height / ph)
            return o.fit == .fill ? min(s, CodeFit.fitLimit(content: crop.ink.intersection(plainCrop), crop: plainCrop, rotated: rotated, target: nudged, margin: 0)) : s
        }()
        // Direct keeps its exact scale: codes print at their designed size.
        if let p = primary, !direct {
            // Scaling up is fine while the ink (with its padding) still fits; white margins may go.
            let content = geometry.reduce(crop.ink) { $0.union($1.bounds) }
                .insetBy(dx: -CGFloat(o.paddingMM) * mm, dy: -CGFloat(o.paddingMM) * mm).intersection(c)
            // Fit page may only shrink to whole-dot modules, so the page never grows past 100% or off the label.
            let limit: CGFloat = switch o.fit {
            case .fill: max(scale, min(CodeFit.fitLimit(content: content, crop: c, rotated: rotated, target: target, margin: 1 / dots),
                                       CodeFit.fitLimit(content: crop.ink.intersection(c), crop: c, rotated: rotated, target: nudged, margin: 1 / dots)))
            // A whole dot more can be 40% more, which cut codes and addresses off (#47).
            case .cover: scale * (1 + CGFloat(o.coverGrowthPercent) / 100)
            case .fitPage, .direct: scale
            }
            scale = CodeFit.snappedScale(scale, module: p.narrow, dotsPerPoint: dots, limit: limit,
                                         floor: CGFloat(p.isLinear ? CodeFit.minLinear : CodeFit.minGrid), baseline: unsnapped)
        }

        var offset = CGPoint(x: o.nudgeMM.x * mm, y: -o.nudgeMM.y * mm)
        var size = o.size
        var tapeNotes: [String] = []
        if direct, let tape = o.size.tapeMM {
            let fitted = TapeFit.fit(ink: crop.ink, placement: Placement(crop: c, rotated: rotated, counterClockwise: o.rotation == .ccw,
                                                                          scale: scale, offset: offset, target: target),
                                     size: o.size, tape: tape, dpi: o.dpi)
            (scale, offset, size, tapeNotes) = (fitted.scale, fitted.offset, fitted.size, fitted.notes)
            target = size.points
        }
        var placement = Placement(crop: c, rotated: rotated, counterClockwise: o.rotation == .ccw, scale: scale,
                                  offset: offset, target: target)
        if let p = primary { placement.offset = CodeFit.snappedOffset(placement, point: p.origin, dotsPerPoint: dots) }
        var bitmap = GrayBitmap.render(
            width: Int((target.width * dots).rounded()), height: Int((target.height * dots).rounded())
        ) { ctx in
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: dots, y: dots)
            placement.apply(to: ctx)
            page.draw(in: ctx)
        }
        let smoothGray = smoothGrayShare(bitmap)

        // 2D codes inside the crop become whole-dot modules. 1D codes never are: re-encoding them
        // can drop characters carriers rely on (GS1 FNC1), and the scale already fits the main one.
        var redrawnDots: [String: Int] = [:]
        if o.snapCodes && redraw {
            for g in geometry where !g.isLinear && c.contains(g.bounds) {
                guard let symbol = CodeFit.symbol(g, on: page) else { continue }
                do {
                    redrawnDots[g.code.payload] = try CodeFit.redraw(symbol, at: g, into: &bitmap, placement: placement, dots: dots)
                } catch is CodeFit.OffLabel {
                    throw Failed.codeOffLabel(g.code.symbology, o.size)
                }
            }
        }

        let level = UInt8(o.cutoff * 255)
        let codeAreas = codeRects(expected: expected, geometry: geometry, placement: placement, dots: dots, height: bitmap.height)
        let gray = bitmap
        func convert(_ ink: InkMode) -> (GrayBitmap, [Barcode]) {
            var b = gray
            if ink.dithers {
                dither(&b, ink: ink, options: o, codes: codeAreas)
            } else {
                threshold(&b, level: level)
            }
            // The bitmap is the band; the tape's unprinted edges around it are white too.
            return (b, expected.isEmpty ? [] : BarcodeReader.read(b, quietZone: Int((size.tapeEdgePoints * dots).rounded())))
        }
        func scanCount(_ found: [Barcode]) -> Int { expected.filter { e in found.contains { $0.payload == e.payload } }.count }

        // Codes need hard edges, so auto picks crisp whenever the page has any.
        var ink: InkMode = o.ink != .auto ? o.ink : (expected.isEmpty && smoothGray > photoThreshold ? .photo : .crisp)
        // Mostly flat grays (banners, backgrounds) print more evenly as a clustered halftone.
        if o.ink == .auto, ink == .photo, flatGrayShare(bitmap) > flatThreshold { ink = .halftone }
        var (finished, scannable) = convert(ink)
        // In auto, if a code breaks, try the other conversion and keep whichever scans more.
        if o.ink == .auto, scanCount(scannable) < expected.count {
            let other: InkMode = ink == .crisp ? .photo : .crisp
            let (alt, altCodes) = convert(other)
            if scanCount(altCodes) > scanCount(scannable) { (ink, finished, scannable) = (other, alt, altCodes) }
        }
        bitmap = finished

        // Judge codes by their module in dots before trusting Vision, which reads the ideal bitmap.
        let reports = geometry.map { g in
            let n = redrawnDots[g.code.payload]
            return CodeFit.report(g, moduleDots: n.map(Double.init) ?? Double(g.narrow * scale * dots), rotated: rotated,
                                  redrawn: n != nil, placed: CGSize(width: cw * scale, height: ch * scale), dpi: o.dpi,
                                  tape: size.tapeMM, direct: direct,
                                  decodes: scannable.contains { $0.payload == g.code.payload })
        }

        let thin = ink == .crisp ? oneDotFeatures(bitmap) : 0
        var warnings: [String] = []
        for code in expected where !scannable.contains(where: { $0.payload == code.payload })
            && !reports.contains(where: { $0.payload == code.payload && $0.severity == .error }) {
            warnings.append("\(code.symbology) won't scan at this size, so use a bigger label")
        }
        warnings += reports.compactMap(\.message)
        // Fill label trims to the ink, so only ink cut off counts; its white padding may run off with the nudge.
        let clip = Clip(drawn: (o.fit == .fill ? crop.ink.intersection(c) : c).applying(placement.transform), on: target)
        warnings += tapeNotes
        if direct {
            let inkClip = Clip(drawn: crop.ink.applying(placement.transform), on: target)
            if !inkClip.isEmpty { warnings.append("At this size the design doesn't fit: \(inkClip) of it is cut off") }
        }
        if scale < 0.5 && !page.isRaster {
            warnings.append("Shrunk to \(Int(scale * 100))%, so small text may be hard to read")
        }

        return ComposedLabel(page: page, size: size, placement: placement, bitmap: bitmap, ink: ink, smoothGray: smoothGray, crop: crop, rotated: rotated,
                             scale: scale, fit: o.fit, clip: clip, oneDotFeatures: thin, expectedCodes: expected,
                             scannableCodes: scannable, codeReports: reports, codeAreas: codeAreas, warnings: warnings)
    }

    /// Mid-gray pixels whose neighbours are also mid-gray, as a share of all non-white pixels.
    /// Antialiased edges of text and barcodes touch black or white, so they don't count.
    static func smoothGrayShare(_ b: GrayBitmap) -> Double {
        func mid(_ v: UInt8) -> Bool { v > 40 && v < 215 }
        var ink = 0, smooth = 0
        for y in 1..<(b.height - 1) {
            for x in 1..<(b.width - 1) {
                let v = b[x, y]
                guard v < 250 else { continue }
                ink += 1
                if mid(v) && mid(b[x - 1, y]) && mid(b[x + 1, y]) && mid(b[x, y - 1]) && mid(b[x, y + 1]) {
                    smooth += 1
                }
            }
        }
        return ink == 0 ? 0 : Double(smooth) / Double(ink)
    }

    /// Of the smooth mid-gray pixels, the share that equals its neighbours 8 dots away (within one level).
    /// Flat fills score near 1; photos (texture) and gradients (steady change) score low.
    static func flatGrayShare(_ b: GrayBitmap) -> Double {
        func mid(_ v: UInt8) -> Bool { v > 40 && v < 215 }
        let d = 8
        var smooth = 0, flat = 0
        for y in stride(from: 0, to: b.height - d, by: 2) {
            for x in stride(from: 0, to: b.width - d, by: 2) {
                let v = b[x, y]
                guard mid(v), mid(b[x + d, y]), mid(b[x, y + d]) else { continue }
                smooth += 1
                if abs(Int(v) - Int(b[x + d, y])) <= 1 && abs(Int(v) - Int(b[x, y + d])) <= 1 { flat += 1 }
            }
        }
        return smooth == 0 ? 0 : Double(flat) / Double(smooth)
    }

    static func threshold(_ b: inout GrayBitmap, level: UInt8) {
        for i in b.pixels.indices { b.pixels[i] = b.pixels[i] < level ? 0 : 255 }
    }

    /// Photo or halftone, keeping codes and (optionally) solid text on the crisp threshold.
    static func dither(_ b: inout GrayBitmap, ink: InkMode, options o: LabelOptions, codes: [CGRect]) {
        let level = UInt8(o.cutoff * 255)
        let mask = Dither.mask(b, level: level, codes: codes, text: o.protectText)
        let lut = Dither.toneLUT(gamma: o.toneGamma, cutoff: o.cutoff)
        if ink == .halftone { Dither.halftone(&b, lut: lut, mask: mask) } else { Dither.floydSteinberg(&b, lut: lut, mask: mask) }
    }

    /// Codes on the label in bitmap pixels (row 0 at the top), with their quiet zones.
    static func codeRects(expected: [Barcode], geometry: [CodeGeometry], placement p: Placement, dots: CGFloat, height: Int) -> [CGRect] {
        let t = p.transform
        func toBitmap(_ r: CGRect) -> CGRect {
            let l = r.applying(t)
            return CGRect(x: l.minX * dots, y: CGFloat(height) - l.maxY * dots, width: l.width * dots, height: l.height * dots)
        }
        var rects: [CGRect] = []
        for g in geometry {
            let m = g.narrow
            // 1D: a generous quiet zone along the scan (dither texture next to the bars reads as
            // bars to some scanners), four modules across. 2D: four modules all round.
            let (qx, qy): (CGFloat, CGFloat) = g.isLinear ? (g.scanAlongX ? (15 * m, 4 * m) : (4 * m, 15 * m)) : (4 * m, 4 * m)
            rects.append(toBitmap(g.bounds.insetBy(dx: -qx, dy: -qy)).insetBy(dx: -1, dy: -1))
        }
        // Vision's box as a backstop (and the only box for codes that couldn't be measured).
        for c in expected {
            let pad = max(c.rect.width, c.rect.height) * 0.05
            rects.append(toBitmap(c.rect.insetBy(dx: -pad, dy: -pad)))
        }
        return rects
    }

    /// Counts black or white runs exactly one dot long, bounded by the other colour, in both directions.
    static func oneDotFeatures(_ b: GrayBitmap) -> Int {
        var count = 0
        for y in 0..<b.height {
            for x in 1..<(b.width - 1) where b[x, y] != b[x - 1, y] && b[x, y] != b[x + 1, y] { count += 1 }
        }
        for x in 0..<b.width {
            for y in 1..<(b.height - 1) where b[x, y] != b[x, y - 1] && b[x, y] != b[x, y + 1] { count += 1 }
        }
        return count
    }
}
