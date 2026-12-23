import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = n * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> NSBezierPath {
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
        }
        let tile = rounded(85, 85, 854, 854, 198)
        NSGradient(colors: [
            NSColor(srgbRed: 0.04, green: 0.12, blue: 0.24, alpha: 1),
            NSColor(srgbRed: 0.11, green: 0.34, blue: 0.53, alpha: 1),
        ])!.draw(in: tile, angle: 70)
        for (index, color) in [NSColor.systemIndigo, NSColor.systemMint, NSColor.white].enumerated() {
            let x = Double(index)
            ctx.saveGState()
            ctx.translateBy(x: 512, y: 515)
            ctx.rotate(by: (1 - x) * 0.18)
            ctx.setShadow(
                offset: .init(width: 0, height: -15), blur: 24, color: NSColor.black.withAlphaComponent(0.24).cgColor)
            color.setFill()
            rounded(-300 + 50 * x, -140 - 70 * x, 500, 390, 67).fill()
            ctx.restoreGState()
        }
        NSColor(srgbRed: 0.06, green: 0.24, blue: 0.35, alpha: 1).setFill()
        rounded(431, 445, 282, 39, 19).fill()
        rounded(431, 358, 182, 39, 19).fill()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: dir.appendingPathComponent("icon_\(n)x\(n)\(suffix).png"))
    }
}
