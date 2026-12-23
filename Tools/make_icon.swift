import AppKit

// Draws the app icon into an .iconset folder: swift make_icon.swift <out.iconset>

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(px)
    let inset = s * 0.098
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
    NSGradient(colors: [NSColor(srgbRed: 0.30, green: 0.88, blue: 0.56, alpha: 1),
                        NSColor(srgbRed: 0.03, green: 0.52, blue: 0.38, alpha: 1)])!.draw(in: shape, angle: -90)

    let cx = s * 0.525, cy = s * 0.5
    let play = NSBezierPath()
    play.move(to: NSPoint(x: cx - 0.13 * s, y: cy + 0.19 * s))
    play.line(to: NSPoint(x: cx - 0.13 * s, y: cy - 0.19 * s))
    play.line(to: NSPoint(x: cx + 0.20 * s, y: cy))
    play.close()
    play.lineJoinStyle = .round
    play.lineWidth = s * 0.05
    NSColor.white.setFill()
    NSColor.white.setStroke()
    play.fill()
    play.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512),
                   ("512x512@2x", 1024)] {
    try render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
