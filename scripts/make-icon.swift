// Renders the app icon into an .icns from its flat SVG sources: graphite printer, white label, one coral
// button, on a light squircle (Apple's grid: an 824 body on a 1024 canvas). No gradient, glow or shadow.
// docs/brand/app-icon.svg is the full drawing, with a real EAN-8 on the label (it scans as 96385074).
// docs/brand/app-icon-32.svg is the simpler one used at 64 px and below: a bigger button and four
// pixel-aligned bars (guard, thick, thin, guard) that stay a barcode at 32 px. Both barcodes come from
// scripts/make-icon-barcode.py.
// Usage: swiftc -O scripts/make-icon.swift -o /tmp/make-icon
//        /tmp/make-icon docs/brand/app-icon.svg docs/brand/app-icon-32.svg Resources/PeelGood.icns [docs/brand/app-icon.png]
import AppKit

let args = CommandLine.arguments
guard args.count >= 4,
      let full = NSImage(contentsOf: URL(fileURLWithPath: args[1])),
      let small = NSImage(contentsOf: URL(fileURLWithPath: args[2])) else {
    FileHandle.standardError.write("usage: make-icon app-icon.svg app-icon-32.svg out.icns [preview.png]\n".data(using: .utf8)!)
    exit(1)
}
let out = args[3]
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PeelGood.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    (px <= 64 ? small : full).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
if args.count > 4 { try render(1024).write(to: URL(fileURLWithPath: args[4])) }   // optional preview PNG
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out]
try task.run()
task.waitUntilExit()
exit(task.terminationStatus)
