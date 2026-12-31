import AppKit
// Vykreslí ikonu aplikácie do priečinka .iconset
let dir = CommandLine.arguments[1]
func c(_ h: Int, _ a: Double = 1) -> NSColor { NSColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: a) }
for (size, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let k = CGFloat(size) / 100
    let t = NSAffineTransform(); t.scale(by: k); t.concat()
    let box = NSBezierPath(roundedRect: NSRect(x: 9, y: 9, width: 82, height: 82), xRadius: 18, yRadius: 18)
    NSGradient(starting: c(0x0F4C81), ending: c(0x2AA7E8))!.draw(in: box, angle: 90)
    let pts = [(17, 40), (31, 40), (40, 68), (52, 26), (62, 52), (68, 42), (83, 42)].map { NSPoint(x: $0.0, y: $0.1) }
    let l = NSBezierPath(); l.move(to: pts[0]); pts.dropFirst().forEach { l.line(to: $0) }
    l.lineWidth = 6; l.lineJoinStyle = .round; l.lineCapStyle = .round
    c(0xFFFFFF).setStroke(); l.stroke()
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
