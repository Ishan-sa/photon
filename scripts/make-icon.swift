// Draws the app icon (a dark rounded square with a level horizon inside a viewfinder) into an .iconset.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: body, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.2, alpha: 1),
                        NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.09, alpha: 1)])!.draw(in: bg, angle: -90)
    // viewfinder corners
    NSColor.white.setStroke()
    let f = body.insetBy(dx: s * 0.16, dy: s * 0.16), l = s * 0.12
    let corners = NSBezierPath()
    corners.lineWidth = s * 0.035
    corners.lineCapStyle = .round
    for (x, y, dx, dy) in [(f.minX, f.minY, 1.0, 1.0), (f.maxX, f.minY, -1.0, 1.0), (f.minX, f.maxY, 1.0, -1.0), (f.maxX, f.maxY, -1.0, -1.0)] {
        corners.move(to: NSPoint(x: x, y: y + dy * l)); corners.line(to: NSPoint(x: x, y: y)); corners.line(to: NSPoint(x: x + dx * l, y: y))
    }
    corners.stroke()
    // house outline with straight verticals
    let hx = body.midX, hy = body.midY - s * 0.05, hw = s * 0.26, hh = s * 0.17
    let house = NSBezierPath()
    house.lineWidth = s * 0.03
    house.lineJoinStyle = .round
    house.move(to: NSPoint(x: hx - hw / 2, y: hy - hh / 2))
    house.line(to: NSPoint(x: hx - hw / 2, y: hy + hh / 2))
    house.line(to: NSPoint(x: hx, y: hy + hh / 2 + s * 0.13))
    house.line(to: NSPoint(x: hx + hw / 2, y: hy + hh / 2))
    house.line(to: NSPoint(x: hx + hw / 2, y: hy - hh / 2))
    house.close()
    NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.2, alpha: 1).setStroke()
    house.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
