// Draws the Photon app icon into an .iconset: a deep plum rounded square with a thin amber
// inner border and "Ph" in amber (the two-letter tile style, in Photon's own colours).
//   swift scripts/make-icon.swift build/AppIcon.iconset [preview.png]
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let plumTop = NSColor(srgbRed: 0.17, green: 0.07, blue: 0.24, alpha: 1)
let plumBottom = NSColor(srgbRed: 0.10, green: 0.04, blue: 0.15, alpha: 1)
let amber = NSColor(srgbRed: 1.0, green: 0.71, blue: 0.28, alpha: 1)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: 824/1024 body with ~185 radius
    let inset = s * 0.098
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let r = body.width * 0.225
    let bg = NSBezierPath(roundedRect: body, xRadius: r, yRadius: r)
    NSGradient(colors: [plumTop, plumBottom])!.draw(in: bg, angle: -90)

    // thin inner border
    let bw = max(1, s * 0.014)
    let inner = body.insetBy(dx: s * 0.05, dy: s * 0.05)
    let border = NSBezierPath(roundedRect: inner, xRadius: r * 0.72, yRadius: r * 0.72)
    border.lineWidth = bw
    amber.setStroke()
    border.stroke()

    // "Ph"
    let font = NSFont.systemFont(ofSize: s * 0.40, weight: .semibold)
    let text = NSAttributedString(string: "Ph", attributes: [.font: font, .foregroundColor: amber, .kern: -s * 0.01])
    let size = text.size()
    text.draw(at: NSPoint(x: body.midX - size.width / 2, y: body.midY - size.height / 2 + s * 0.005))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
if CommandLine.arguments.count > 2 { try! draw(512).write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
