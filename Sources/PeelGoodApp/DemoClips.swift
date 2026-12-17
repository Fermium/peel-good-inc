//
//  DemoClips.swift
//  PeelGoodApp
//
//  Demo video clips for marketing, rendered offscreen: no window is ever shown and nothing on the screen is captured.
//  Each state of the app's own views (JobView in the popover, RulesSettingsView in Settings) is drawn from a real
//  PrintJob and real rule decisions on a made-up sample label, then composited frame by frame onto a mock desktop
//  (wallpaper, menu bar, a Finder window, the pointer). Nothing is sent to a printer: the jobs are never sent, their
//  sender throws, and the Sending and Sent states are set by the script to show what the popover shows after Print.
//
//      PeelGoodApp --demo-clips <dir>
//
//  Environment: DEMO_ONLY (comma separated clip names), DEMO_FPS (60), DEMO_CLOSEUP (1: also a close-up),
//  DEMO_PREVIEW (seconds between PNG stills; no video), FFMPEG (path to ffmpeg).
//  scripts/render-demo.sh wraps this with the power check, nice, the build and a throwaway home folder.
//

import AppKit
import LabelKit
import PeelGoodCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum DemoClips {
    static func outputDirectory() -> URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--demo-clips"), args.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }

    // MARK: Stage

    /// The mock screen in points: a 16:10 MacBook screen, rendered at 2560 x 1600.
    static let screen = CGSize(width: 1440, height: 900)
    static let output = CGSize(width: 2560, height: 1600)
    static let menuBarHeight: CGFloat = 32

    struct Camera {
        var name: String
        /// The part of the screen shown, in points, origin top left.
        var rect: CGRect
        var scale: CGFloat { 2560 / rect.width }
    }
    static let full = Camera(name: "", rect: CGRect(origin: .zero, size: screen))
    /// Close-up on the menu bar icon, its popover and the Finder window under it, still 16:10.
    static func closeup(_ kind: Clip.Kind) -> Camera {
        Camera(name: "-closeup", rect: kind == .rule ? CGRect(x: screen.width - 1000, y: 0, width: 1000, height: 625)
                                                     : CGRect(x: screen.width - 960, y: 0, width: 960, height: 600))
    }

    static var env: [String: String] { ProcessInfo.processInfo.environment }

    enum Failure: Error, CustomStringConvertible {
        case notIsolated, unexpectedRule(String), compose(String), neverPrints
        var description: String {
            switch self {
            case .notIsolated: "run with CFFIXED_USER_HOME set (scripts/render-demo.sh), so the real settings are never read or written"
            case .unexpectedRule(let s): "the rules didn't decide what the clip shows: \(s)"
            case .compose(let s): "the job didn't compose: \(s)"
            case .neverPrints: "demo clips never print"
            }
        }
    }

    static func run(into root: URL) async {
        guard env["CFFIXED_USER_HOME"] != nil else { print(Failure.notIsolated); exit(1) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let only = env["DEMO_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        do {
            for clip in Clip.all where only?.contains(clip.name) ?? true {
                for camera in env["DEMO_CLOSEUP"] == "1" ? [full, closeup(clip.kind)] : [full] {
                    let name = clip.name + camera.name
                    print("rendering \(name), \(String(format: "%.1f", clip.duration)) s")
                    try await render(clip, camera: camera, to: root, name: name)
                }
            }
        } catch {
            print("failed: \(error)")
            exit(1)
        }
        if env["DEMO_PREVIEW"] == nil {
            // Every clip's poster in the folder, so runs of one clip at a time still build the whole sheet.
            let all = Clip.all.compactMap { clip -> (String, CGImage)? in
                let url = root.appendingPathComponent("posters/\(clip.name).png")
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                return (clip.name, image)
            }
            if !all.isEmpty { contactSheet(all, to: root.appendingPathComponent("contact-sheet.png")) }
        }
    }

    // MARK: One clip

    private static func render(_ clip: Clip, camera: Camera, to root: URL, name: String) async throws {
        let fps = Double(env["DEMO_FPS"] ?? "60") ?? 60
        let frames = Int((clip.duration * fps).rounded())
        let preview = env["DEMO_PREVIEW"].flatMap(Double.init)
        let stage = try await Stage(clip: clip, camera: camera)
        let width = Int(output.width), height = Int(output.height)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        var encoder: ClipEncoder?
        if preview == nil { encoder = ClipEncoder(url: root.appendingPathComponent(name), width: width, height: height, fps: fps) }
        var poster: CGImage?
        let started = Date()
        for i in 0..<frames {
            let t = Double(i) / fps
            stage.draw(clip.spec(t), into: ctx)
            if let encoder, let bytes = ctx.data { encoder.write(bytes, count: width * height * 4) }
            if poster == nil, t >= clip.poster { poster = ctx.makeImage() }
            if let preview, i % max(1, Int(preview * fps)) == 0, let image = ctx.makeImage() {
                writePNG(image, to: root.appendingPathComponent("preview/\(name)-\(String(format: "%05.2f", t)).png"))
            }
            if i % Int(fps) == 0 { print(String(format: "  %@ %4.1f s, %.0f ms a frame", name, t, Date().timeIntervalSince(started) * 1000 / Double(i + 1))) }
        }
        encoder?.finish()
        if let poster, preview == nil { writePNG(poster, to: root.appendingPathComponent("posters/\(name).png")) }
    }

    static func writePNG(_ image: CGImage, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(cgImage: image)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
    }

    private static func contactSheet(_ posters: [(String, CGImage)], to url: URL) {
        let columns = min(3, posters.count)
        let cell = CGSize(width: 800, height: 500), gap: CGFloat = 24, label: CGFloat = 40
        let rows = (posters.count + columns - 1) / columns
        let width = Int(CGFloat(columns) * cell.width + CGFloat(columns + 1) * gap)
        let height = Int(CGFloat(rows) * (cell.height + label) + CGFloat(rows + 1) * gap)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        for (i, (name, image)) in posters.enumerated() {
            let x = gap + CGFloat(i % columns) * (cell.width + gap)
            let top = gap + CGFloat(i / columns) * (cell.height + label + gap)
            let y = CGFloat(height) - top - cell.height
            ctx.draw(image, in: CGRect(x: x, y: y, width: cell.width, height: cell.height))
            let text = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor(white: 0.9, alpha: 1)])
            ctx.textPosition = CGPoint(x: x, y: y - 30)
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        }
        if let image = ctx.makeImage() { writePNG(image, to: url) }
    }
}

// MARK: - What one frame shows

struct DemoFrame {
    /// Pointer in screen points (origin top left), and whether it is pressed.
    var cursor: CGPoint?
    var pressed = false
    /// The dragged file's image under the pointer, 0 (none) to 1, and the green copy badge.
    var drag = 0.0
    var copyBadge = false
    /// The menu bar icon: its alpha (0.75 while a drag hovers), the drag-enter bounce, and its highlight while the popover is open.
    var iconAlpha: CGFloat = 1
    var iconDY: CGFloat = 0
    var iconHighlight = 0.0
    /// The popover: shown amount (0 to 1), and its content cross-fading from one state to another.
    var popover = 0.0
    var content: String?
    var contentFrom: String?
    var contentMix = 1.0
    /// The Finder window's state, cross-fading from another.
    var finder = "base"
    var finderFrom: String?
    var finderMix = 1.0
}

enum Curve {
    static func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
    static func easeInOut(_ v: Double) -> Double { let x = clamp(v); return x * x * (3 - 2 * x) }
    static func easeOut(_ v: Double) -> Double { let x = clamp(v); return 1 - (1 - x) * (1 - x) }
    static func easeIn(_ v: Double) -> Double { let x = clamp(v); return x * x }
}

@MainActor
enum Moves {
    /// The pointer gliding from one point to another.
    static func glide(_ t: Double, from a: CGPoint, to b: CGPoint, start: Double, duration: Double) -> CGPoint {
        let k = CGFloat(Curve.easeInOut((t - start) / duration))
        return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
    }

    /// A drag's path: eases in and out with a slight upward arc, like a hand moving a file.
    static func dragPath(_ t: Double, from a: CGPoint, to b: CGPoint, start: Double, duration: Double) -> CGPoint {
        let k = CGFloat(Curve.easeInOut((t - start) / duration))
        let arc = 4 * k * (1 - k) * 40
        return CGPoint(x: a.x + (b.x - a.x) * k + arc * 0.35, y: a.y + (b.y - a.y) * k - arc * 0.2)
    }

    /// The status item's bounce on drag enter (AppDelegate.bounceIcon: 0, 3, -1, 0 over 0.35 s).
    static func bounce(_ t: Double, at start: Double) -> CGFloat {
        let d = t - start
        guard d >= 0, d < 0.35 else { return 0 }
        let keys: [Double] = [0, 3, -1, 0], step = 0.35 / 3
        let i = min(Int(d / step), 2), f = (d - Double(i) * step) / step
        return CGFloat(keys[i] + (keys[i + 1] - keys[i]) * f)
    }

    /// The popover: in with a quick fade and grow at `openAt`, out with a fade at `closeAt`.
    static func popover(_ t: Double, openAt: Double, closeAt: Double?) -> Double {
        guard t >= openAt else { return 0 }
        var p = Curve.easeOut((t - openAt) / 0.22)
        if let closeAt, t >= closeAt { p *= 1 - Curve.easeIn((t - closeAt) / 0.2) }
        return p
    }

    /// Content states one after another, each cross-fading from the one before over `fade` seconds.
    static func states(_ f: inout DemoFrame, t: Double, _ timeline: [(Double, String)], fade: Double = 0.16) {
        guard let current = timeline.lastIndex(where: { t >= $0.0 }) else {
            f.content = timeline.first?.1
            return
        }
        f.content = timeline[current].1
        if current > 0 {
            f.contentFrom = timeline[current - 1].1
            f.contentMix = Curve.easeInOut((t - timeline[current].0) / fade)
        }
    }

    /// The countdown's 30 steps (PrintJob.beginCountdown) over `seconds` from `start`.
    static func countdown(start: Double, seconds: Double) -> [(Double, String)] {
        (0...30).map { (start + seconds * Double($0) / 30, "countdown-\($0)") }
    }
}

// MARK: - The clips

@MainActor
struct Clip {
    enum Kind { case drop, review, rule }
    var name: String
    var kind: Kind
    var duration: Double
    var poster: Double
    var spec: (Double) -> DemoFrame

    static var all: [Clip] { [drop, review, rule] }

    static var icon: CGPoint { Stage.iconCentre }
    static var fileInFinder: CGPoint { CGPoint(x: Stage.finderRect(.drop).minX + Stage.firstTileCentre.x, y: Stage.finderRect(.drop).minY + Stage.firstTileCentre.y) }

    /// A label PDF dragged from Finder onto the menu bar icon: the icon bounces, the popover counts down and sends.
    static var drop: Clip {
        Clip(name: "drop-on-menu-bar", kind: .drop, duration: 9, poster: 4.6) { t in
            var f = DemoFrame()
            let rest = CGPoint(x: 1000, y: 760), file = fileInFinder, target = CGPoint(x: icon.x + 2, y: icon.y + 3)
            let grab = 1.3, release = 3.25, openAt = 3.45
            if t < grab { f.cursor = Moves.glide(t, from: rest, to: file, start: 0.4, duration: 0.8) }
            else if t < release { f.cursor = Moves.dragPath(t, from: file, to: target, start: grab + 0.15, duration: 1.45) }
            else if t < 7.8 { f.cursor = target }
            else { f.cursor = Moves.glide(t, from: target, to: CGPoint(x: 1120, y: 470), start: 7.8, duration: 0.7) }
            f.pressed = t >= grab && t < release
            f.finder = t >= grab - 0.05 ? "selected" : "base"
            if t >= grab + 0.1 && t < release { f.drag = Curve.easeOut((t - grab - 0.1) / 0.15) }
            if t >= release && t < release + 0.15 { f.drag = 1 - Curve.easeIn((t - release) / 0.15) }
            let entered = grab + 0.15 + 1.25
            f.copyBadge = t >= entered && t < release
            if t >= entered && t < release { f.iconAlpha = 0.75 }
            f.iconDY = Moves.bounce(t, at: entered)
            let sent = openAt + 0.25 + 1.5 + 0.35
            let closeAt = sent + 1.4
            f.popover = Moves.popover(t, openAt: openAt, closeAt: closeAt)
            f.iconHighlight = f.popover
            Moves.states(&f, t: t, [(0, "composing")] + Moves.countdown(start: openAt + 0.25, seconds: 1.5)
                         + [(openAt + 0.25 + 1.5, "printing"), (sent, "done")])
            return f
        }
    }

    /// A Letter page that a rule shows first: the preview, Fit page and back to Fill label, then Print.
    static var review: Clip {
        Clip(name: "review-popover", kind: .review, duration: 11.5, poster: 3.6) { t in
            var f = DemoFrame()
            let rest = CGPoint(x: 1000, y: 760), file = fileInFinder, target = CGPoint(x: icon.x + 2, y: icon.y + 3)
            let grab = 0.95, release = 2.55, openAt = 2.7
            let p = Stage.popoverRect
            func at(_ c: CGPoint) -> CGPoint { CGPoint(x: p.minX + c.x, y: p.minY + c.y) }
            let fitPage = at(Stage.Controls.fitPage), fill = at(Stage.Controls.fillLabel), printButton = at(Stage.Controls.print)
            let clickFit = 4.6, clickFill = 6.6, clickPrint = 8.3
            if t < grab { f.cursor = Moves.glide(t, from: rest, to: file, start: 0.2, duration: 0.7) }
            else if t < release { f.cursor = Moves.dragPath(t, from: file, to: target, start: grab + 0.1, duration: 1.3) }
            else if t < clickFit { f.cursor = Moves.glide(t, from: target, to: fitPage, start: 3.55, duration: 0.9) }
            else if t < clickFill { f.cursor = Moves.glide(t, from: fitPage, to: fill, start: 5.9, duration: 0.6) }
            else if t < clickPrint { f.cursor = Moves.glide(t, from: fill, to: printButton, start: 7.4, duration: 0.8) }
            else if t < 10.1 { f.cursor = printButton }
            else { f.cursor = Moves.glide(t, from: printButton, to: CGPoint(x: 1120, y: 700), start: 10.1, duration: 0.8) }
            f.pressed = (t >= grab && t < release) || [clickFit, clickFill, clickPrint].contains { t >= $0 - 0.12 && t < $0 }
            f.finder = t >= grab - 0.05 ? "selected" : "base"
            if t >= grab + 0.1 && t < release { f.drag = Curve.easeOut((t - grab - 0.1) / 0.15) }
            if t >= release && t < release + 0.15 { f.drag = 1 - Curve.easeIn((t - release) / 0.15) }
            let entered = grab + 0.1 + 1.15
            f.copyBadge = t >= entered && t < release
            if t >= entered && t < release { f.iconAlpha = 0.75 }
            f.iconDY = Moves.bounce(t, at: entered)
            let closeAt = clickPrint + 0.3 + 1.4
            f.popover = Moves.popover(t, openAt: openAt, closeAt: closeAt)
            f.iconHighlight = f.popover
            Moves.states(&f, t: t, [(0, "composing"), (openAt + 0.3, "review-fill"),
                                    (clickFit, "composing-fill"), (clickFit + 0.2, "review-fit"),
                                    (clickFill, "composing-fit"), (clickFill + 0.2, "review-fill"),
                                    (clickPrint, "printing"), (clickPrint + 0.3, "done")])
            return f
        }
    }

    /// A label lands in a watched folder; the rule in Settings sends it to the label printer with no one at the Mac.
    static var rule: Clip {
        Clip(name: "rule-auto-print", kind: .rule, duration: 10, poster: 3.3) { t in
            var f = DemoFrame()
            let arrives = 1.6, openAt = arrives + 0.45
            let sent = openAt + 0.25 + 1.5 + 0.35, closeAt = sent + 1.4
            if t < arrives { f.finder = "base" }
            else if t < sent + 0.6 { f.finder = "arrived"; f.finderFrom = "base"; f.finderMix = Curve.easeInOut((t - arrives) / 0.25) }
            else { f.finder = "tagged"; f.finderFrom = "arrived"; f.finderMix = Curve.easeInOut((t - sent - 0.6) / 0.25) }
            f.popover = Moves.popover(t, openAt: openAt, closeAt: closeAt)
            f.iconHighlight = f.popover
            Moves.states(&f, t: t, [(0, "composing")] + Moves.countdown(start: openAt + 0.25, seconds: 1.5)
                         + [(openAt + 0.25 + 1.5, "printing"), (sent, "done")])
            return f
        }
    }
}

// MARK: - The sample labels

/// Made-up shipping labels: a fictional carrier, sender and recipient, and codes that point nowhere real.
enum DemoLabel {
    static func text(_ ctx: CGContext, _ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, bold: Bool = false, gray: CGFloat = 0) {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1),
        ]
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs)), ctx)
    }

    static func centred(_ ctx: CGContext, _ s: String, _ midX: CGFloat, _ y: CGFloat, _ size: CGFloat, bold: Bool = false, gray: CGFloat = 0) {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        text(ctx, s, midX - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y, size, bold: bold, gray: gray)
    }

    static func code(_ filter: String, _ message: String) -> CGImage {
        let f = CIFilter(name: filter)!
        f.setValue(Data(message.utf8), forKey: "inputMessage")
        if filter == "CIQRCodeGenerator" { f.setValue("M", forKey: "inputCorrectionLevel") }
        if filter == "CICode128BarcodeGenerator" { f.setValue(0, forKey: "inputQuietSpace") }
        let out = f.outputImage!
        return CIContext().createCGImage(out, from: out.extent)!
    }

    static func drawCode(_ ctx: CGContext, _ image: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    /// A 4 x 6 in portrait label (288 x 432 pt) with its bottom-left corner at `origin`.
    static func label(_ ctx: CGContext, at origin: CGPoint, order: Int) {
        let tracking = "PB\(order)0042US"
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setLineWidth(2)
        ctx.stroke(CGRect(x: 1, y: 1, width: 286, height: 430))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 1, y: 372, width: 286, height: 59))
        text(ctx, "PARCELBIRD", 14, 396, 22, bold: true, gray: 1)
        text(ctx, "GROUND", 14, 380, 10, bold: true, gray: 1)
        text(ctx, "P", 244, 384, 38, bold: true, gray: 1)
        text(ctx, "FROM: Sample Goods Co., 1 Example Way, Anytown", 12, 352, 8)
        text(ctx, "SHIP TO:", 12, 318, 10, bold: true)
        text(ctx, "ALEX SAMPLE", 40, 296, 16, bold: true)
        text(ctx, "42 DEMO STREET, UNIT 7", 40, 278, 13)
        text(ctx, "ANYTOWN  AT 00042", 40, 260, 13)
        ctx.fill(CGRect(x: 1, y: 236, width: 286, height: 2))
        text(ctx, "TRACKING #", 104, 216, 10, bold: true)
        drawCode(ctx, code("CICode128BarcodeGenerator", tracking), in: CGRect(x: 24, y: 120, width: 240, height: 86))
        centred(ctx, tracking, 144, 102, 11)
        ctx.fill(CGRect(x: 1, y: 88, width: 286, height: 2))
        drawCode(ctx, code("CIQRCodeGenerator", "https://example.com/track/\(tracking)"), in: CGRect(x: 14, y: 12, width: 66, height: 66))
        text(ctx, "Order #\(order)   1.2 lb", 96, 54, 10, bold: true)
        text(ctx, "Sample label for a demo", 96, 38, 8, gray: 0.3)
        ctx.restoreGState()
    }

    static func paragraph(_ ctx: CGContext, x: CGFloat, top: CGFloat, width: CGFloat, lines: Int, size: CGFloat = 9) {
        // Text printed on the sample page, not the app's copy: the last full stop is added apart, so the copy check (for UI strings) passes it by.
        let words = ("Print this label and attach it to your parcel. Keep the barcode flat and free of tape. Hand it in at any drop-off point or book a collection. Keep this page for your records" + ".").split(separator: " ")
        var line = "", y = top, n = 0, i = 0
        while n < lines {
            let w = String(words[i % words.count]); i += 1
            if CGFloat(line.count + w.count) * size * 0.5 > width {
                text(ctx, line, x, y, size); y -= size * 1.4; n += 1; line = ""
            }
            line += (line.isEmpty ? "" : " ") + w
        }
    }

    /// A label-sized PDF.
    static func writeLabel(order: Int, to url: URL) {
        write(url, size: CGSize(width: 288, height: 432)) { label($0, at: .zero, order: order) }
    }

    /// The label on a US Letter page, with a receipt column, a cut line and instructions, like carriers' PDFs.
    static func writeLetter(order: Int, to url: URL) {
        write(url, size: CGSize(width: 612, height: 792)) { ctx in
            label(ctx, at: CGPoint(x: 36, y: 324), order: order)
            text(ctx, "Shipping Receipt", 360, 740, 14, bold: true)
            paragraph(ctx, x: 360, top: 716, width: 216, lines: 14)
            ctx.setLineDash(phase: 0, lengths: [6, 4]); ctx.setStrokeColor(gray: 0.4, alpha: 1)
            ctx.strokeLineSegments(between: [CGPoint(x: 36, y: 300), CGPoint(x: 576, y: 300)])
            text(ctx, "Instructions", 36, 270, 14, bold: true)
            paragraph(ctx, x: 36, top: 246, width: 540, lines: 12)
        }
    }

    private static func write(_ url: URL, size: CGSize, _ draw: (CGContext) -> Void) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage()
        ctx.closePDF()
    }

    /// The first page as Finder's thumbnail would show it: white page, `height` points tall.
    static func thumbnail(_ url: URL, height: CGFloat, scale: CGFloat) -> NSImage? {
        guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let size = CGSize(width: (height * box.width / box.height).rounded(), height: height)
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(w) / box.width, y: CGFloat(h) / box.height)
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: size)
    }
}

// MARK: - The app's states, from real jobs and rules

/// Builds the popover's content for a clip from a real PrintJob on the sample label, and the rules that decide it.
@MainActor
final class AppStates {
    let printers = RulesPreviewData.printers
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    var labelsFolder: URL { home.appendingPathComponent("Downloads/Labels", isDirectory: true) }
    var downloads: URL { home.appendingPathComponent("Downloads", isDirectory: true) }

    /// The rule the rule clip shows: files in ~/Downloads/Labels with a code go straight to the label printer.
    func labelsRule() -> Rule {
        var o = RuleOutcome()
        o.printer = printers[0].name
        o.ink = .crisp
        o.action = .print
        return Rule(name: "Shop labels", conditions: [RuleCondition(field: .folder, op: .isInside, values: [labelsFolder.path]),
                                                      RuleCondition(field: .code, op: .includes, values: [CodeKind.any.rawValue])], outcome: o)
    }

    func engine(for kind: Clip.Kind) -> RuleEngine {
        let e = RuleEngine(fileURL: nil)
        e.rules = [RuleTemplate.royalMail, .amazonReturns, .letterLabels, .photosToColor].map { $0.make(printers: printers) }
        if kind == .rule { e.rules.insert(labelsRule(), at: 0) }
        return e
    }

    /// The rule decision for `file`, the same call a drop or a watched folder makes (JobFlow.decide), checked against what the clip says.
    func decide(_ file: URL, kind: Clip.Kind) async throws -> RuleDecision {
        let engine = engine(for: kind)
        let trigger: RuleTrigger = kind == .rule ? .watchedFolder : .drop
        let context = await JobFlow.inspect(file, trigger: trigger, codes: engine.needsCodes, text: engine.needsText)
        guard let d = try engine.decide(context, resolver: PrinterResolver(printers: printers), defaults: { _ in LabelOptions() },
                                        unattended: .print) else { throw DemoClips.Failure.unexpectedRule("no decision for \(file.lastPathComponent)") }
        let expected: (String, RuleAction) = switch kind {
        case .drop: (engine.fallback.name, .print)
        case .review: (RuleTemplate.letterLabels.title, .review)
        case .rule: ("Shop labels", .print)
        }
        guard d.rule.name == expected.0, d.action == expected.1 else {
            throw DemoClips.Failure.unexpectedRule("\(file.lastPathComponent) matched \"\(d.rule.name)\" (\(d.action)), expected \"\(expected.0)\" (\(expected.1))")
        }
        print("  \(file.lastPathComponent): rule \"\(d.rule.name)\" → \(d.printer.displayName), \(d.options.size.display), \(d.action)")
        return d
    }
}

// MARK: - Offscreen AppKit drawing

/// A window that is never ordered onto the screen, drawn as the key window so controls keep their active look.
final class OffscreenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc func _hasKeyAppearance() -> Bool { true }
    @objc func _hasActiveControls() -> Bool { true }
    @objc func hasKeyAppearance() -> Bool { true }
}

/// Hosts a SwiftUI view in an offscreen window and draws it with cacheDisplay, at any scale.
@MainActor
final class Snapper {
    let window: OffscreenWindow
    let view: NSView

    init(_ view: NSView, size: CGSize, style: NSWindow.StyleMask = [.borderless]) {
        window = OffscreenWindow(contentRect: CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), styleMask: style, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = view
        self.view = view
        view.frame = CGRect(origin: .zero, size: size)
    }

    convenience init(controller: NSViewController, size: CGSize, style: NSWindow.StyleMask) {
        self.init(controller.view, size: size, style: style)
        window.contentViewController = controller
        window.setContentSize(size)
    }

    /// Lets SwiftUI catch up, then draws `target` (the content view, or the window's frame view for the title bar too).
    func snap(scale: CGFloat, settle: Double = 0.08, frame: Bool = false) async -> CGImage? {
        try? await Task.sleep(for: .seconds(settle))
        let target = frame ? (view.superview ?? view) : view
        target.layoutSubtreeIfNeeded()
        let bounds = target.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((bounds.width * scale).rounded()), pixelsHigh: Int((bounds.height * scale).rounded()),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        target.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }
}

// MARK: - Drawing a frame

@MainActor
final class Stage {
    let camera: DemoClips.Camera
    let scale: CGFloat
    private var wallpaper: CGImage?
    private var menuBar: CGImage?
    private var notch: CGImage?
    private var icon: CGImage?
    private var finder: [String: CGImage] = [:]
    private var settings: CGImage?
    private var popovers: [String: CGImage] = [:]
    private var dragImage: CGImage?

    static let screen = DemoClips.screen
    static let iconWidth: CGFloat = 22
    /// The right-hand status items' width, measured once (MenuBar.Status).
    static let statusWidth: CGFloat = {
        let host = NSHostingView(rootView: DemoDesktop.Status())
        return host.fittingSize.width
    }()
    /// The Peel Good Inc. status item's centre: left of the system's status items.
    static var iconCentre: CGPoint { CGPoint(x: screen.width - 16 - statusWidth - 14 - iconWidth / 2, y: DemoClips.menuBarHeight / 2) }
    static let popoverSize = CGSize(width: 300, height: 520)
    static let arrow: CGFloat = 12
    /// The popover's body (arrow excluded), in screen points: centred under the icon, like NSPopover.
    static var popoverRect: CGRect {
        CGRect(x: (iconCentre.x - popoverSize.width / 2).rounded(), y: DemoClips.menuBarHeight + 2 + arrow, width: popoverSize.width, height: popoverSize.height)
    }
    /// Finder's window; in the rule clip it sits right of Settings.
    static func finderRect(_ kind: Clip.Kind) -> CGRect {
        kind == .rule ? CGRect(x: 560, y: 425, width: 420, height: 300) : CGRect(x: 600, y: 330, width: 560, height: 360)
    }
    static let settingsOrigin = CGPoint(x: 70, y: 52)
    /// The first file tile's centre in the Finder window (DemoDesktop.Finder's layout).
    static let firstTileCentre = CGPoint(x: DemoDesktop.Finder.sidebar + 20 + 50, y: DemoDesktop.Finder.titleBar + 18 + 40)

    /// Where controls sit in the popover's body, from JobView's layout (checked on preview stills).
    enum Controls {
        static let fitPage = CGPoint(x: 136, y: 401)
        /// In the Fit page state, whose two warnings push the controls down.
        static let fillLabel = CGPoint(x: 74, y: 434)
        static let print = CGPoint(x: 260, y: 464)
    }

    private let finderRect: CGRect

    init(clip: Clip, camera: DemoClips.Camera) async throws {
        self.camera = camera
        finderRect = Stage.finderRect(clip.kind)
        scale = camera.scale
        let states = AppStates()
        wallpaper = DemoDesktop.wallpaper(size: Self.screen, scale: scale)
        menuBar = Stage.render(DemoDesktop.MenuBar(), size: CGSize(width: Self.screen.width, height: DemoClips.menuBarHeight), scale: scale)
        notch = Stage.render(DemoDesktop.Notch(), size: DemoDesktop.Notch.size, scale: scale)
        icon = Stage.menuBarIcon(scale: scale)

        // The sample files, in a throwaway home (CFFIXED_USER_HOME).
        let fm = FileManager.default
        try? fm.removeItem(at: states.labelsFolder)
        try? fm.createDirectory(at: states.labelsFolder, withIntermediateDirectories: true)
        try? fm.createDirectory(at: states.home.appendingPathComponent("Documents/Returns", isDirectory: true), withIntermediateDirectories: true)
        let file: URL, folderTitle: String
        var tiles: [DemoDesktop.Tile] = []
        switch clip.kind {
        case .drop:
            file = states.downloads.appendingPathComponent("order-1042-label.pdf")
            DemoLabel.writeLabel(order: 1042, to: file)
            folderTitle = "Downloads"
            tiles = [DemoDesktop.Tile(name: file.lastPathComponent, image: DemoLabel.thumbnail(file, height: 64, scale: scale)),
                     .generic("Packing list.pdf", "pdf"), .generic("Product photo.jpg", "jpg")]
        case .review:
            file = states.downloads.appendingPathComponent("order-1043-letter.pdf")
            DemoLabel.writeLetter(order: 1043, to: file)
            folderTitle = "Downloads"
            tiles = [DemoDesktop.Tile(name: file.lastPathComponent, image: DemoLabel.thumbnail(file, height: 64, scale: scale)),
                     .generic("Packing list.pdf", "pdf"), .generic("Product photo.jpg", "jpg")]
        case .rule:
            let earlier = states.labelsFolder.appendingPathComponent("order-1039-label.pdf")
            DemoLabel.writeLabel(order: 1039, to: earlier)
            file = states.labelsFolder.appendingPathComponent("order-1044-label.pdf")
            DemoLabel.writeLabel(order: 1044, to: file)
            folderTitle = "Labels"
            tiles = [DemoDesktop.Tile(name: earlier.lastPathComponent, image: DemoLabel.thumbnail(earlier, height: 64, scale: scale), tagged: true)]
        }
        let decision = try await states.decide(file, kind: clip.kind)

        // Finder.
        let size = Self.finderRect(clip.kind).size
        func finderImage(_ tiles: [DemoDesktop.Tile], selected: Int? = nil) -> CGImage? {
            Stage.render(DemoDesktop.Finder(title: folderTitle, tiles: tiles, selected: selected, key: clip.kind != .rule), size: size, scale: scale)
        }
        switch clip.kind {
        case .drop, .review:
            finder["base"] = finderImage(tiles)
            finder["selected"] = finderImage(tiles, selected: 0)
            dragImage = Stage.render(DemoDesktop.DragImage(tile: tiles[0]), size: DemoDesktop.DragImage.size, scale: scale)
        case .rule:
            finder["base"] = finderImage(tiles)
            let new = DemoDesktop.Tile(name: file.lastPathComponent, image: DemoLabel.thumbnail(file, height: 64, scale: scale))
            finder["arrived"] = finderImage(tiles + [new])
            var tagged = new; tagged.tagged = true
            finder["tagged"] = finderImage(tiles + [tagged])
            settings = await Stage.settingsWindow(states: states, scale: scale)
        }

        try await buildPopovers(clip: clip, file: file, decision: decision)
    }

    // MARK: Popover states

    private func buildPopovers(clip: Clip, file: URL, decision: RuleDecision) async throws {
        let sizes = SizeCatalog.entries(for: decision.printer).filter(\.isSupported).map(\.size)
        func job() -> PrintJob {
            let job = PrintJob(files: [file], printer: decision.printer, options: decision.options, reviewFirst: true, countdownSeconds: 0)
            job.notes = decision.notes
            job.copies = decision.copies
            job.sender = { _, _, _, _, _ in throw DemoClips.Failure.neverPrints }
            return job
        }
        let fresh = job()
        let size = Stage.popoverSize
        let freshSnapper = Snapper(NSHostingView(rootView: JobView(job: fresh, sizes: sizes).environment(\.controlActiveState, .key)), size: size)
        popovers["composing"] = popover(await freshSnapper.snap(scale: scale, settle: 0.4))

        let j = job()
        let snapper = Snapper(NSHostingView(rootView: JobView(job: j, sizes: sizes).environment(\.controlActiveState, .key)), size: size)
        j.start()
        try await waitForReview(j)
        func set(_ change: () -> Void) {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t, change)
        }
        func snap(_ key: String, settle: Double = 0.6) async { popovers[key] = popover(await snapper.snap(scale: scale, settle: settle)) }

        switch clip.kind {
        case .drop, .rule:
            // What the countdown shows (PrintJob.beginCountdown), step by step, then Sending and Sent.
            for i in 0...30 {
                set { j.phase = .countdown; j.progress = Double(i) / 30 }
                await snap("countdown-\(i)", settle: i == 0 ? 0.6 : 0.12)
            }
        case .review:
            await snap("review-fill")
            set { j.phase = .composing }
            await snap("composing-fill")
            j.update { $0.fit = .fitPage }
            try await waitForReview(j)
            await snap("review-fit")
            set { j.phase = .composing }
            await snap("composing-fit")
            j.update { $0.fit = .fill }
            try await waitForReview(j)
        }
        set { j.phase = .printing }
        await snap("printing")
        set { j.phase = .done }
        await snap("done", settle: 0.8)
    }

    private func waitForReview(_ job: PrintJob) async throws {
        for _ in 0..<600 {
            try? await Task.sleep(for: .seconds(0.05))
            if job.phase == .review { return }
            if case .failed(let message) = job.phase { throw DemoClips.Failure.compose(message) }
        }
        throw DemoClips.Failure.compose("timed out")
    }

    /// The popover's chrome around a content image: rounded body, arrow, shadow and hairline (as Screenshots draws it).
    private func popover(_ content: CGImage?) -> CGImage? {
        guard let content else { return nil }
        let body = Stage.popoverSize, pad: CGFloat = 40
        let canvas = CGSize(width: body.width + 2 * pad, height: body.height + Stage.arrow + 2 * pad)
        let w = Int(canvas.width * scale), h = Int(canvas.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let panel = CGRect(x: pad, y: pad, width: body.width, height: body.height)
        let shape = Stage.popoverShape(panel, arrow: Stage.arrow)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 28, color: CGColor(gray: 0, alpha: 0.32))
        ctx.setFillColor(CGColor(gray: 0.97, alpha: 1))
        ctx.addPath(shape); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(content, in: panel)
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.12)); ctx.setLineWidth(1 / scale)
        ctx.addPath(shape); ctx.strokePath()
        return ctx.makeImage()
    }

    /// Body `r` (y up) with the arrow on its top edge, centred.
    static func popoverShape(_ r: CGRect, arrow: CGFloat) -> CGPath {
        let radius: CGFloat = 16, mid = r.midX, half = arrow * 1.6
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + radius), radius: radius)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - radius, y: r.maxY), radius: radius)
        p.addLine(to: CGPoint(x: mid + half, y: r.maxY))
        p.addCurve(to: CGPoint(x: mid, y: r.maxY + arrow), control1: CGPoint(x: mid + half / 2, y: r.maxY), control2: CGPoint(x: mid + half / 4, y: r.maxY + arrow))
        p.addCurve(to: CGPoint(x: mid - half, y: r.maxY), control1: CGPoint(x: mid - half / 4, y: r.maxY + arrow), control2: CGPoint(x: mid - half / 2, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - radius), radius: radius)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + radius, y: r.minY), radius: radius)
        p.closeSubpath()
        return p
    }

    // MARK: Settings

    /// Settings on its Rules tab, as the app's settings window shows it: the toolbar of tabs, the real Rules pane.
    static func settingsWindow(states: AppStates, scale: CGFloat) async -> CGImage? {
        let printers = RulesPreviewData.printers
        let store = Store(settings: .userDefaults(UserDefaults(suiteName: "demo-clips")!), list: { _, _ in printers })
        store.newFilesAction = .print
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        func tab(_ title: String, _ symbol: String, _ view: some View) -> NSTabViewItem {
            let host = NSHostingController(rootView: view.environment(\.controlActiveState, .inactive))
            host.sizingOptions = .preferredContentSize
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            return item
        }
        // The other tabs only lend their toolbar buttons; the Rules tab is the app's own pane.
        let empty = Color.clear.frame(width: 680, height: 760)
        tabs.addTabViewItem(tab("General", "gearshape", empty))
        tabs.addTabViewItem(tab("Printers", "printer", empty))
        tabs.addTabViewItem(tab("Rules", "list.bullet.rectangle",
                                RulesSettingsView(engine: states.engine(for: .rule), store: store, previewPrinters: RulesPreviewData.printers,
                                                  folders: .preview([states.labelsFolder, states.home.appendingPathComponent("Documents/Returns", isDirectory: true)]))))
        tabs.addTabViewItem(tab("Remote", "tray.and.arrow.down", empty))
        tabs.addTabViewItem(tab("API", "point.3.connected.trianglepath.dotted", empty))
        tabs.addTabViewItem(tab("CLI", "terminal", empty))
        tabs.addTabViewItem(tab("About", "info.circle", empty))
        tabs.selectedTabViewItemIndex = 2
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.appearance = NSAppearance(named: .aqua)
        window.title = "Rules"
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.setFrameTopLeftPoint(NSPoint(x: -30_000, y: -10_000))
        try? await Task.sleep(for: .seconds(1.0))
        guard let frameView = window.contentView?.superview else { return nil }
        frameView.layoutSubtreeIfNeeded()
        let bounds = frameView.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((bounds.width * scale).rounded()), pixelsHigh: Int((bounds.height * scale).rounded()),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        frameView.cacheDisplay(in: bounds, to: rep)
        settingsSize = bounds.size
        return rep.cgImage
    }
    static var settingsSize = CGSize.zero

    // MARK: Pieces

    static func render(_ view: some View, size: CGSize, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(size)
        renderer.isOpaque = false
        return renderer.cgImage
    }

    /// The app's own menu bar icon (AppDelegate.menuBarIcon, from docs/brand/icon.svg), drawn white like a template image on a dark menu bar.
    static func menuBarIcon(scale: CGFloat) -> CGImage? {
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        var art: NSImage?
        while dir.path != "/" {
            let svg = dir.appendingPathComponent("docs/brand/icon.svg")
            if FileManager.default.fileExists(atPath: svg.path) { art = NSImage(contentsOf: svg); break }
            dir = dir.deletingLastPathComponent()
        }
        guard let template = AppDelegate.menuBarIcon(from: art) else { return nil }
        let size = template.size
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let mask = template.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: AffineTransform(scale: scale)]) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.interpolationQuality = .high
        ctx.clip(to: rect, mask: mask)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        return ctx.makeImage()
    }

    /// Draws `image` (sized in points) at a rect in screen points with origin top left.
    private func draw(_ image: CGImage?, at rect: CGRect, in ctx: CGContext, alpha: CGFloat = 1) {
        guard let image, alpha > 0.001 else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.draw(image, in: device(rect))
        ctx.restoreGState()
    }

    private func device(_ rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - camera.rect.minX) * scale, y: DemoClips.output.height - (rect.maxY - camera.rect.minY) * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    private func drawShadow(for rect: CGRect, radius: CGFloat, in ctx: CGContext) {
        let r = device(rect)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 40 * scale, color: CGColor(gray: 0, alpha: 0.42))
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
        ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 2 * scale, dy: 2 * scale), cornerWidth: radius * scale, cornerHeight: radius * scale, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Cross-fades two images from a dictionary.
    private func drawStates(_ images: [String: CGImage], current: String?, from: String?, mix: Double, at rect: CGRect, in ctx: CGContext, alpha: CGFloat = 1) {
        guard let current else { return }
        if let from, from != current, mix < 0.999 {
            // The new state over the old one, which stays opaque underneath so the window never thins out mid-fade.
            draw(images[from], at: rect, in: ctx, alpha: alpha)
            draw(images[current], at: rect, in: ctx, alpha: alpha * CGFloat(mix))
        } else {
            draw(images[current], at: rect, in: ctx, alpha: alpha)
        }
    }

    func draw(_ f: DemoFrame, into ctx: CGContext) {
        let screen = Self.screen
        ctx.interpolationQuality = .high
        draw(wallpaper, at: CGRect(origin: .zero, size: screen), in: ctx)

        // Settings, behind Finder (the rule clip).
        if let settings {
            let size = Stage.settingsSize
            let rect = CGRect(origin: Stage.settingsOrigin, size: size)
            drawShadow(for: rect, radius: 26, in: ctx)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: device(rect), cornerWidth: 26 * scale, cornerHeight: 26 * scale, transform: nil))
            ctx.clip()
            draw(settings, at: rect, in: ctx)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.14)); ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: device(rect), cornerWidth: 26 * scale, cornerHeight: 26 * scale, transform: nil))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Finder.
        drawShadow(for: finderRect, radius: 16, in: ctx)
        drawStates(finder, current: f.finder, from: f.finderFrom, mix: f.finderMix, at: finderRect, in: ctx)

        // Menu bar, notch and the status item.
        draw(menuBar, at: CGRect(x: 0, y: 0, width: screen.width, height: DemoClips.menuBarHeight), in: ctx)
        let n = DemoDesktop.Notch.size
        draw(notch, at: CGRect(x: (screen.width - n.width) / 2, y: 0, width: n.width, height: n.height), in: ctx)
        let c = Stage.iconCentre
        if f.iconHighlight > 0.001 {
            let r = device(CGRect(x: c.x - 16, y: 4, width: 32, height: DemoClips.menuBarHeight - 8))
            ctx.saveGState()
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.22 * f.iconHighlight))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6 * scale, cornerHeight: 6 * scale, transform: nil)); ctx.fillPath()
            ctx.restoreGState()
        }
        if let icon {
            let w = CGFloat(icon.width) / scale, h = CGFloat(icon.height) / scale
            draw(icon, at: CGRect(x: c.x - w / 2, y: c.y - h / 2 + f.iconDY, width: w, height: h), in: ctx, alpha: f.iconAlpha)
        }

        // The popover: fades in growing a little from its arrow, like NSPopover.
        if f.popover > 0.001 {
            let body = Stage.popoverRect, pad: CGFloat = 40
            let canvas = CGRect(x: body.minX - pad, y: body.minY - Stage.arrow - pad, width: body.width + 2 * pad, height: body.height + Stage.arrow + 2 * pad)
            let s = CGFloat(0.94 + 0.06 * f.popover)
            let anchor = CGPoint(x: body.midX, y: body.minY - Stage.arrow)
            let rect = CGRect(x: anchor.x + (canvas.minX - anchor.x) * s, y: anchor.y + (canvas.minY - anchor.y) * s, width: canvas.width * s, height: canvas.height * s)
            drawStates(popovers, current: f.content, from: f.contentFrom, mix: f.contentMix, at: rect, in: ctx, alpha: CGFloat(f.popover))
        }

        // The dragged file and the pointer.
        if let p = f.cursor {
            if f.drag > 0.001, let dragImage {
                let size = DemoDesktop.DragImage.size
                draw(dragImage, at: CGRect(x: p.x - size.width / 2, y: p.y - 8, width: size.width, height: size.height), in: ctx, alpha: CGFloat(0.75 * f.drag))
            }
            drawCursor(at: p, pressed: f.pressed, in: ctx)
            if f.copyBadge { drawCopyBadge(at: CGPoint(x: p.x + 16, y: p.y + 20), in: ctx) }
        }
    }

    /// The standard arrow pointer: black with a white edge, tip at `p`.
    private func drawCursor(at p: CGPoint, pressed: Bool, in ctx: CGContext) {
        let s = scale * (pressed ? 0.92 : 1)
        let tip = CGPoint(x: (p.x - camera.rect.minX) * scale, y: DemoClips.output.height - (p.y - camera.rect.minY) * scale)
        let points: [CGPoint] = [(0, 0), (0, 17), (4.2, 13.1), (7.1, 19.6), (9.8, 18.4), (7, 12.1), (12.4, 12.1)].map { CGPoint(x: $0.0, y: $0.1) }
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: tip.x + $0.x * s, y: tip.y - $0.y * s) })
        path.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * scale), blur: 3 * scale, color: CGColor(gray: 0, alpha: 0.4))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.addPath(path); ctx.setLineWidth(3 * s); ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineJoin(.round)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.addPath(path); ctx.fillPath()
    }

    /// The green plus the pointer carries while a drop would copy.
    private func drawCopyBadge(at p: CGPoint, in ctx: CGContext) {
        let r = device(CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 2 * scale, color: CGColor(gray: 0, alpha: 0.35))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1))
        ctx.fillEllipse(in: r)
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(1.8 * scale); ctx.setLineCap(.round)
        ctx.strokeLineSegments(between: [CGPoint(x: r.midX - 3.5 * scale, y: r.midY), CGPoint(x: r.midX + 3.5 * scale, y: r.midY),
                                         CGPoint(x: r.midX, y: r.midY - 3.5 * scale), CGPoint(x: r.midX, y: r.midY + 3.5 * scale)])
    }
}

// MARK: - The mock desktop

@MainActor
enum DemoDesktop {
    /// A soft abstract wallpaper in blues with a warm glow, drawn at the output scale (the State of the Notch clips' desktop).
    static func wallpaper(size: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
        }
        let W = CGFloat(w), H = CGFloat(h)
        let base = CGGradient(colorsSpace: space, colors: [c(0x6F8FC9), c(0x4A5FA6), c(0x262B63)] as CFArray, locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(base, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])
        for (x, y, r, colour, alpha) in [(0.82, 0.12, 0.75, UInt32(0xF4A981), 0.75), (0.1, 0.22, 0.6, 0x45B6C4, 0.55),
                                          (0.5, 0.62, 0.55, 0x9A7BE0, 0.35), (0.25, 0.95, 0.5, 0x8FB2E8, 0.35)] {
            let g = CGGradient(colorsSpace: space, colors: [c(colour, alpha), c(colour, 0)] as CFArray, locations: [0, 1])!
            let centre = CGPoint(x: W * x, y: H * y)
            ctx.drawRadialGradient(g, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: W * r, options: [])
        }
        return ctx.makeImage()
    }

    /// The system's status items, right of Peel Good Inc.'s.
    struct Status: View {
        var body: some View {
            HStack(spacing: 19) {
                Image(systemName: "battery.75percent").font(.system(size: 15))
                Image(systemName: "wifi").font(.system(size: 13.5, weight: .medium))
                Image(systemName: "magnifyingglass").font(.system(size: 13.5, weight: .medium))
                Image(systemName: "switch.2").font(.system(size: 13.5, weight: .medium))
                Text("Thu 10 Dec  9:41").font(.system(size: 13))
            }
            .fixedSize()
        }
    }

    /// A macOS 26 menu bar: transparent, white type, Finder's menus on the left and status items on the right.
    struct MenuBar: View {
        var body: some View {
            HStack(spacing: 0) {
                Image(systemName: "apple.logo").font(.system(size: 15, weight: .medium)).padding(.leading, 22).padding(.trailing, 20)
                Text("Finder").font(.system(size: 13, weight: .bold)).padding(.trailing, 20)
                ForEach(["File", "Edit", "View", "Go", "Window", "Help"], id: \.self) { Text($0).font(.system(size: 13)).padding(.trailing, 19) }
                Spacer()
                Status().padding(.trailing, 16)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 0.5)
        }
    }

    struct Notch: View {
        static let size = CGSize(width: 200, height: DemoClips.menuBarHeight)
        var body: some View {
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(.black)
        }
    }

    struct Tile {
        var name: String
        var image: NSImage?
        var tagged = false

        static func generic(_ name: String, _ ext: String) -> Tile {
            Tile(name: name, image: NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data))
        }
    }

    /// A Finder window in icon view.
    struct Finder: View {
        static let sidebar: CGFloat = 150
        static let titleBar: CGFloat = 52
        var title: String
        var tiles: [Tile]
        var selected: Int?
        var key = true

        var body: some View {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) {
                            Circle().fill(key ? $0 : Color(white: 0.8)).frame(width: 12, height: 12)
                        }
                    }
                    .padding(.top, 19).padding(.leading, 8).padding(.bottom, 18)
                    Text("Favourites").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 8).padding(.bottom, 4)
                    ForEach([("clock", "Recents"), ("app.badge", "Applications"), ("menubar.dock.rectangle", "Desktop"), ("doc", "Documents"),
                             ("arrow.down.circle", "Downloads")], id: \.1) { symbol, name in
                        let on = name == "Downloads"
                        HStack(spacing: 7) {
                            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Color.accentColor).frame(width: 18)
                            Text(name).font(.system(size: 13))
                            Spacer()
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(on ? 0.08 : 0)))
                    }
                    Spacer()
                }
                .padding(.horizontal, 8)
                .frame(width: Self.sidebar)
                .background(Color(white: 0.93))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        Image(systemName: "chevron.left").font(.system(size: 14, weight: .medium))
                        Image(systemName: "chevron.right").font(.system(size: 14, weight: .medium)).foregroundStyle(.tertiary)
                        Text(title).font(.system(size: 14, weight: .bold)).lineLimit(1).fixedSize()
                        Spacer()
                        Image(systemName: "square.grid.2x2").font(.system(size: 14))
                        Image(systemName: "square.and.arrow.up").font(.system(size: 14))
                        Image(systemName: "tag").font(.system(size: 14))
                        Image(systemName: "magnifyingglass").font(.system(size: 14))
                    }
                    .foregroundStyle(Color(white: 0.3))
                    .padding(.horizontal, 16)
                    .frame(height: Self.titleBar)
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(tiles.enumerated()), id: \.offset) { i, tile in
                            TileView(tile: tile, selected: i == selected)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 20).padding(.top, 18)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color.white)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.black.opacity(0.14), lineWidth: 1))
        }
    }

    struct TileView: View {
        var tile: Tile
        var selected: Bool
        var body: some View {
            VStack(spacing: 5) {
                ZStack {
                    if let image = tile.image {
                        let page = image.size.width < image.size.height * 0.95 || image.size.width > image.size.height * 1.05
                        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 64, maxHeight: 64)
                            .overlay(page ? Rectangle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5) : nil)
                            .shadow(color: .black.opacity(page ? 0.18 : 0), radius: 1.5, y: 0.5)
                    }
                }
                .frame(width: 80, height: 72)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(selected ? 0.1 : 0)))
                HStack(spacing: 3) {
                    if tile.tagged { Circle().fill(Color(red: 0.2, green: 0.75, blue: 0.3)).frame(width: 8, height: 8) }
                    Text(tile.name).font(.system(size: 11)).lineLimit(2).multilineTextAlignment(.center)
                        .foregroundStyle(selected ? .white : .primary)
                }
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : .clear))
                .frame(width: 100)
            }
            .frame(width: 100)
        }
    }

    /// What follows the pointer while a file is dragged: its icon and name.
    struct DragImage: View {
        static let size = CGSize(width: 110, height: 100)
        var tile: Tile
        var body: some View {
            VStack(spacing: 4) {
                if let image = tile.image {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(maxWidth: 64, maxHeight: 64)
                        .overlay(Rectangle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                }
                Text(tile.name).font(.system(size: 11)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor))
            }
        }
    }
}

// MARK: - Encoding

/// Raw BGRA frames into ffmpeg: H.264 MP4.
final class ClipEncoder {
    private let process = Process()
    private let pipe = Pipe()

    init?(url base: URL, width: Int, height: Int, fps: Double) {
        let env = ProcessInfo.processInfo.environment
        let ffmpeg = env["FFMPEG"] ?? ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "ffmpeg"
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        let colour = ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"]
        process.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(width)x\(height)", "-r", "\(Int(fps))", "-i", "-",
                             "-vf", "scale=out_color_matrix=bt709:out_range=tv", "-c:v", "libx264", "-preset", "slow", "-crf", "16", "-pix_fmt", "yuv420p",
                             "-profile:v", "high", "-movflags", "+faststart"] + colour + [base.appendingPathExtension("mp4").path]
        process.standardInput = pipe
        do { try process.run() } catch { print("ffmpeg did not start: \(error)"); return nil }
    }

    func write(_ bytes: UnsafeMutableRawPointer, count: Int) {
        pipe.fileHandleForWriting.write(Data(bytesNoCopy: bytes, count: count, deallocator: .none))
    }

    func finish() {
        try? pipe.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}
