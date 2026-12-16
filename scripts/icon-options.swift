// Renders the Photon icon candidates and a comparison sheet.
//   swift scripts/icon-options.swift <out-folder>
// Each option is drawn at 1024 px on the macOS icon grid (824 px body, continuous corners).
import AppKit
import CoreText

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first { !$0.hasPrefix("--") } ?? "build/icon-options")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: locs)!
}

/// Apple-style continuous-corner squircle (superellipse, n = 5).
func squircle(_ r: CGRect) -> CGPath {
    let p = CGMutablePath()
    let n = 5.0, a = r.width / 2, b = r.height / 2, cx = r.midX, cy = r.midY
    for i in 0...360 {
        let t = Double(i) * .pi / 180
        let c = cos(t), s = sin(t)
        let x = cx + a * CGFloat(copysign(pow(abs(c), 2 / n), c))
        let y = cy + b * CGFloat(copysign(pow(abs(s), 2 / n), s))
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

/// Glyph outlines of `text`, centred on `c`, at `size`.
func textPath(_ text: String, font: CTFont, center c: CGPoint, opticalNudge: CGFloat = 0) -> CGPath {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let n = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
        let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for i in 0..<n {
            if let g = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
                path.addPath(g, transform: CGAffineTransform(translationX: pos[i].x, y: pos[i].y))
            }
        }
    }
    let bb = path.boundingBoxOfPath
    var t = CGAffineTransform(translationX: c.x - bb.midX + opticalNudge, y: c.y - bb.midY)
    return path.copy(using: &t)!
}

func systemFont(_ size: CGFloat, _ weight: NSFont.Weight, rounded: Bool = false) -> CTFont {
    var f = NSFont.systemFont(ofSize: size, weight: weight)
    if rounded, let d = f.fontDescriptor.withDesign(.rounded) { f = NSFont(descriptor: d, size: size)! }
    return f as CTFont
}

typealias Painter = (CGContext, CGRect) -> Void   // body rect (824 px squircle area)

func fillGradient(_ ctx: CGContext, _ path: CGPath, _ g: CGGradient, from a: CGPoint, to b: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func strokeGradient(_ ctx: CGContext, _ path: CGPath, width: CGFloat, _ g: CGGradient, from a: CGPoint, to b: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// Soft top sheen and a hairline edge every option shares, so they sit well in the Dock.
func finish(_ ctx: CGContext, _ body: CGRect, sheen: CGFloat = 0.10) {
    let shape = squircle(body)
    ctx.saveGState(); ctx.addPath(shape); ctx.clip()
    ctx.drawLinearGradient(gradient([hex(0xFFFFFF, sheen), hex(0xFFFFFF, 0)]),
                           start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.midY), options: [])
    ctx.restoreGState()
    ctx.addPath(shape); ctx.setStrokeColor(hex(0xFFFFFF, 0.10)); ctx.setLineWidth(2); ctx.strokePath()
}


/// Option 4's artwork: dark tile, two frosted layers, a sunset photo card in front.
/// `shift` moves the stack (to make room for a sticker), `finishTile` adds the sheen/edge.
func drawLayers(_ ctx: CGContext, _ b: CGRect, shift: CGPoint = .zero, finishTile: Bool = true) {
    ctx.saveGState()
    let shape0 = squircle(b)
    fillGradient(ctx, shape0, gradient([hex(0x23262E), hex(0x0E0F13)]), from: CGPoint(x: b.midX, y: b.maxY), to: CGPoint(x: b.midX, y: b.minY))
    ctx.translateBy(x: shift.x, y: shift.y)

        let w: CGFloat = 470, h: CGFloat = 360
        for (i, a) in [(2, 0.16), (1, 0.30)] as [(Int, CGFloat)] {
            let r = CGRect(x: b.midX - w / 2 + CGFloat(i) * 52, y: b.midY - h / 2 + CGFloat(i) * 52, width: w, height: h)
            let p = CGPath(roundedRect: r, cornerWidth: 46, cornerHeight: 46, transform: nil)
            ctx.addPath(p); ctx.setFillColor(hex(0xFFFFFF, a)); ctx.fillPath()
            ctx.addPath(p); ctx.setStrokeColor(hex(0xFFFFFF, a + 0.15)); ctx.setLineWidth(3); ctx.strokePath()
        }
        let card = CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
        let cp = CGPath(roundedRect: card, cornerWidth: 46, cornerHeight: 46, transform: nil)
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: hex(0x000000, 0.55))
        ctx.addPath(cp); ctx.setFillColor(hex(0x000000)); ctx.fillPath(); ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(cp); ctx.clip()
        ctx.drawLinearGradient(gradient([hex(0xFFC46B), hex(0xFF7A7A), hex(0x8A5BFF)], [0, 0.55, 1]),
                               start: CGPoint(x: card.midX, y: card.minY), end: CGPoint(x: card.midX, y: card.maxY), options: [])
        ctx.addPath(CGPath(ellipseIn: CGRect(x: card.midX + 40, y: card.midY - 10, width: 110, height: 110), transform: nil))
        ctx.setFillColor(hex(0xFFF3D6)); ctx.fillPath()
        let m1 = CGMutablePath()
        m1.move(to: CGPoint(x: card.minX, y: card.minY + 120)); m1.addLine(to: CGPoint(x: card.minX + 170, y: card.minY + 230))
        m1.addLine(to: CGPoint(x: card.minX + 300, y: card.minY + 110)); m1.addLine(to: CGPoint(x: card.maxX, y: card.minY + 190))
        m1.addLine(to: CGPoint(x: card.maxX, y: card.minY)); m1.addLine(to: CGPoint(x: card.minX, y: card.minY)); m1.closeSubpath()
        ctx.addPath(m1); ctx.setFillColor(hex(0x3B2A7A)); ctx.fillPath()
        let m2 = CGMutablePath()
        m2.move(to: CGPoint(x: card.minX, y: card.minY + 60)); m2.addLine(to: CGPoint(x: card.minX + 220, y: card.minY + 140))
        m2.addLine(to: CGPoint(x: card.maxX, y: card.minY + 50)); m2.addLine(to: CGPoint(x: card.maxX, y: card.minY))
        m2.addLine(to: CGPoint(x: card.minX, y: card.minY)); m2.closeSubpath()
        ctx.addPath(m2); ctx.setFillColor(hex(0x24174F)); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(cp); ctx.setStrokeColor(hex(0xFFFFFF, 0.35)); ctx.setLineWidth(3); ctx.strokePath()
        ctx.restoreGState()
    if finishTile { finish(ctx, b, sheen: 0.06) }
}

// MARK: - Options

let options: [(name: String, note: String, paint: Painter)] = [
    ("1 · Ph Tile", "Your Ps-style tile, done properly: violet-black, cyan→violet letters", { ctx, b in
        let shape = squircle(b)
        fillGradient(ctx, shape, gradient([hex(0x1E1238), hex(0x0B0717)]), from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.minY))
        let accent = gradient([hex(0x72F0FF), hex(0x8FA8FF), hex(0xB78CFF)], [0, 0.5, 1])
        let inner = squircle(b.insetBy(dx: 44, dy: 44))
        strokeGradient(ctx, inner, width: 13, accent, from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.minY))
        let ph = textPath("Ph", font: systemFont(372, .semibold), center: CGPoint(x: b.midX, y: b.midY - 6), opticalNudge: -6)
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 40, color: hex(0x7CB8FF, 0.45)); ctx.addPath(ph); ctx.setFillColor(hex(0x8FA8FF)); ctx.fillPath(); ctx.restoreGState()
        fillGradient(ctx, ph, accent, from: CGPoint(x: b.minX + 150, y: b.maxY - 250), to: CGPoint(x: b.maxX - 150, y: b.minY + 250))
        finish(ctx, b, sheen: 0.06)
    }),
    ("2 · Glint", "A photon: one bright spark on deep indigo. Minimal, Apple-like", { ctx, b in
        let shape = squircle(b)
        ctx.saveGState(); ctx.addPath(shape); ctx.clip()
        ctx.drawRadialGradient(gradient([hex(0x3A3F9E), hex(0x161A4A), hex(0x07081A)], [0, 0.45, 1]),
                               startCenter: CGPoint(x: b.midX, y: b.midY + 40), startRadius: 0,
                               endCenter: CGPoint(x: b.midX, y: b.midY + 40), endRadius: b.width * 0.78, options: [.drawsAfterEndLocation])
        ctx.restoreGState()
        func star(_ c: CGPoint, _ r: CGFloat, _ waist: CGFloat) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: c.x, y: c.y + r))
            for k in 0..<4 {
                let a0 = .pi / 2 - CGFloat(k) * .pi / 2, a1 = a0 - .pi / 2
                let tip = CGPoint(x: c.x + cos(a1) * r, y: c.y + sin(a1) * r)
                p.addQuadCurve(to: tip, control: CGPoint(x: c.x + cos(a0 - .pi / 4) * r * waist, y: c.y + sin(a0 - .pi / 4) * r * waist))
            }
            p.closeSubpath(); return p
        }
        let c = CGPoint(x: b.midX - 10, y: b.midY - 10)
        ctx.saveGState(); ctx.addPath(shape); ctx.clip()
        ctx.drawRadialGradient(gradient([hex(0xBFD0FF, 0.55), hex(0x8FA2FF, 0)]), startCenter: c, startRadius: 0, endCenter: c, endRadius: 330, options: [])
        ctx.restoreGState()
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 70, color: hex(0xC9D6FF, 0.95))
        ctx.addPath(star(c, 250, 0.16)); ctx.setFillColor(hex(0xFFFFFF)); ctx.fillPath(); ctx.restoreGState()
        ctx.addPath(star(c, 250, 0.16)); ctx.setFillColor(hex(0xFFFDF5)); ctx.fillPath()
        let c2 = CGPoint(x: b.maxX - 215, y: b.maxY - 205)
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 24, color: hex(0xC9D6FF, 0.9))
        ctx.addPath(star(c2, 62, 0.18)); ctx.setFillColor(hex(0xFFFFFF, 0.92)); ctx.fillPath(); ctx.restoreGState()
        finish(ctx, b, sheen: 0.07)
    }),
    ("3 · Iris", "A camera aperture in a warm sunset gradient. Says 'photos' at any size", { ctx, b in
        let shape = squircle(b)
        fillGradient(ctx, shape, gradient([hex(0xFFB547), hex(0xFF5A6E), hex(0x8E3BFF)], [0, 0.5, 1]),
                     from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.minY))
        let c = CGPoint(x: b.midX, y: b.midY), R: CGFloat = 300, r: CGFloat = 104
        let circle = CGPath(ellipseIn: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R), transform: nil)
        let hexPts = (0..<6).map { k -> CGPoint in let a = CGFloat(k) * .pi / 3 + .pi / 12; return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r) }
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: hex(0x40104A, 0.45))
        ctx.addPath(circle); ctx.setFillColor(hex(0xFFFFFF, 0.9)); ctx.fillPath(); ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(circle); ctx.clip()
        for k in 0..<6 {
            let h0 = hexPts[k], h1 = hexPts[(k + 1) % 6], h2 = hexPts[(k + 2) % 6]
            func dir(_ a: CGPoint, _ b: CGPoint) -> CGPoint { let d = hypot(b.x - a.x, b.y - a.y); return CGPoint(x: (b.x - a.x) / d, y: (b.y - a.y) / d) }
            let d0 = dir(h0, h1), d1 = dir(h1, h2), big: CGFloat = 900
            let blade = CGMutablePath()
            blade.move(to: h1)
            blade.addLine(to: CGPoint(x: h1.x + d0.x * big, y: h1.y + d0.y * big))
            blade.addLine(to: CGPoint(x: h2.x + d1.x * big, y: h2.y + d1.y * big))
            blade.addLine(to: h2)
            blade.closeSubpath()
            let shade = [1.0, 0.93, 0.86, 0.80, 0.86, 0.93][k]
            ctx.addPath(blade); ctx.setFillColor(CGColor(srgbRed: shade, green: shade * 0.97, blue: shade, alpha: 1)); ctx.fillPath()
            ctx.move(to: h1); ctx.addLine(to: CGPoint(x: h1.x + d0.x * big, y: h1.y + d0.y * big))
            ctx.setStrokeColor(hex(0x9A5A86, 0.35)); ctx.setLineWidth(4); ctx.strokePath()
        }
        ctx.restoreGState()
        let hole = CGMutablePath(); hole.addLines(between: hexPts); hole.closeSubpath()
        fillGradient(ctx, hole, gradient([hex(0x2A0F3D), hex(0x5A1E66)]), from: CGPoint(x: c.x, y: c.y + r), to: CGPoint(x: c.x, y: c.y - r))
        ctx.addPath(CGPath(ellipseIn: CGRect(x: c.x - 26, y: c.y + 14, width: 30, height: 30), transform: nil))
        ctx.setFillColor(hex(0xFFFFFF, 0.85)); ctx.fillPath()
        finish(ctx, b, sheen: 0.12)
    }),
    ("4 · Layers", "Stacked layers with a photo on top: 'Lightroom + Photoshop' in one picture", { ctx, b in drawLayers(ctx, b) }),
    ("5 · Ph Sunset", "Bold white Ph on a bright gradient. Loud, friendly, stands out in the Dock", { ctx, b in
        let shape = squircle(b)
        fillGradient(ctx, shape, gradient([hex(0xFF9F43), hex(0xFF3F7A), hex(0x6C3BFF)], [0, 0.55, 1]),
                     from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.minY))
        let ph = textPath("Ph", font: systemFont(410, .heavy, rounded: true), center: CGPoint(x: b.midX, y: b.midY - 4), opticalNudge: -4)
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 34, color: hex(0x3A0A4A, 0.45))
        ctx.addPath(ph); ctx.setFillColor(hex(0xFFFFFF)); ctx.fillPath(); ctx.restoreGState()
        finish(ctx, b, sheen: 0.16)
    }),
    ("6 · Lens P", "A 'P' whose bowl is a lens with a photon of light inside", { ctx, b in
        let shape = squircle(b)
        fillGradient(ctx, shape, gradient([hex(0x17191F), hex(0x0A0B0E)]), from: CGPoint(x: b.midX, y: b.maxY), to: CGPoint(x: b.midX, y: b.minY))
        let accent = gradient([hex(0x5CE1FF), hex(0x8C7BFF), hex(0xFF6FB5)], [0, 0.5, 1])
        let bowlC = CGPoint(x: b.midX + 40, y: b.midY + 80), R: CGFloat = 170
        let stemX = bowlC.x - R
        let p = CGMutablePath()
        p.move(to: CGPoint(x: stemX, y: b.midY - 270))
        p.addLine(to: CGPoint(x: stemX, y: bowlC.y))
        p.addArc(center: bowlC, radius: R, startAngle: .pi, endAngle: .pi * 3, clockwise: false)
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 50, color: hex(0x8C7BFF, 0.6))
        ctx.addPath(p); ctx.setStrokeColor(hex(0x8C7BFF)); ctx.setLineWidth(78); ctx.setLineCap(.round); ctx.strokePath(); ctx.restoreGState()
        strokeGradient(ctx, p, width: 78, accent, from: CGPoint(x: b.minX + 200, y: b.minY + 200), to: CGPoint(x: b.maxX - 150, y: b.maxY - 150))
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 46, color: hex(0xFFFFFF, 0.95))
        ctx.addPath(CGPath(ellipseIn: CGRect(x: bowlC.x - 40, y: bowlC.y - 40, width: 80, height: 80), transform: nil))
        ctx.setFillColor(hex(0xFFFFFF)); ctx.fillPath(); ctx.restoreGState()
        finish(ctx, b, sheen: 0.05)
    }),
]


func rotated(_ ctx: CGContext, around c: CGPoint, by deg: CGFloat, _ draw: () -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: deg * .pi / 180); ctx.translateBy(x: -c.x, y: -c.y)
    draw()
    ctx.restoreGState()
}

func condensed(_ size: CGFloat, _ weight: NSFont.Weight) -> CTFont {
    NSFont.systemFont(ofSize: size, weight: weight, width: .condensed) as CTFont
}

/// The "no subscription" variations on option 4, for the meme version.
let funOptions: [(name: String, note: String, paint: Painter)] = [
    ("4 · Layers", "The one you liked, as is", { ctx, b in drawLayers(ctx, b) }),
    ("A · $0/mo", "A price tag hanging off the photo: zero dollars a month, forever", { ctx, b in
        drawLayers(ctx, b, shift: CGPoint(x: -40, y: 46), finishTile: false)
        let c = CGPoint(x: b.maxX - 210, y: b.minY + 176)
        // string from the photo's corner to the tag's hole
        ctx.move(to: CGPoint(x: b.midX + 195, y: b.midY - 140)); ctx.addQuadCurve(to: CGPoint(x: c.x - 118, y: c.y + 38), control: CGPoint(x: b.midX + 170, y: c.y + 40))
        ctx.setStrokeColor(hex(0xF5F0E6, 0.9)); ctx.setLineWidth(6); ctx.strokePath()
        rotated(ctx, around: c, by: -18) {
            let tag = CGMutablePath()
            let w: CGFloat = 330, h: CGFloat = 156, x0 = c.x - w / 2, y0 = c.y - h / 2
            tag.move(to: CGPoint(x: x0 + 50, y: y0)); tag.addLine(to: CGPoint(x: x0 + w - 22, y: y0))
            tag.addQuadCurve(to: CGPoint(x: x0 + w, y: y0 + 22), control: CGPoint(x: x0 + w, y: y0))
            tag.addLine(to: CGPoint(x: x0 + w, y: y0 + h - 22))
            tag.addQuadCurve(to: CGPoint(x: x0 + w - 22, y: y0 + h), control: CGPoint(x: x0 + w, y: y0 + h))
            tag.addLine(to: CGPoint(x: x0 + 50, y: y0 + h)); tag.addLine(to: CGPoint(x: x0, y: y0 + h / 2)); tag.closeSubpath()
            ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 26, color: hex(0x000000, 0.5))
            ctx.addPath(tag); ctx.setFillColor(hex(0xFFF3CF)); ctx.fillPath(); ctx.restoreGState()
            ctx.addPath(tag); ctx.setStrokeColor(hex(0xE2B95A)); ctx.setLineWidth(5); ctx.strokePath()
            ctx.addPath(CGPath(ellipseIn: CGRect(x: x0 + 34, y: c.y - 13, width: 26, height: 26), transform: nil))
            ctx.setFillColor(hex(0x1A1B20)); ctx.fillPath()
            let t = textPath("$0/mo", font: systemFont(76, .black, rounded: true), center: CGPoint(x: c.x + 30, y: c.y))
            ctx.addPath(t); ctx.setFillColor(hex(0xE5352F)); ctx.fillPath()
        }
        finish(ctx, b, sheen: 0.06)
    }),
    ("B · CANCELLED", "A rubber stamp across the stack: subscription cancelled", { ctx, b in
        drawLayers(ctx, b, finishTile: false)
        let c = CGPoint(x: b.midX, y: b.midY - 40)
        rotated(ctx, around: c, by: 16) {
            let w: CGFloat = 640, h: CGFloat = 190
            let r = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
            let red = hex(0xFF3B30, 0.93)
            ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: hex(0x000000, 0.45))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 26, cornerHeight: 26, transform: nil)); ctx.setStrokeColor(red); ctx.setLineWidth(16); ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 20, dy: 20), cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.setStrokeColor(red); ctx.setLineWidth(5); ctx.strokePath()
            let t = textPath("CANCELLED", font: condensed(128, .black), center: c)
            ctx.addPath(t); ctx.setFillColor(red); ctx.fillPath()
        }
        finish(ctx, b, sheen: 0.06)
    }),
    ("C · FREE ribbon", "A gold 'FREE' ribbon across the corner, like a sale sticker", { ctx, b in
        drawLayers(ctx, b, shift: CGPoint(x: -18, y: -12), finishTile: false)
        let shape = squircle(b)
        ctx.saveGState(); ctx.addPath(shape); ctx.clip()
        let c = CGPoint(x: b.maxX - 168, y: b.maxY - 168)
        rotated(ctx, around: c, by: -45) {
            let band = CGRect(x: c.x - 360, y: c.y - 62, width: 720, height: 124)
            ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: hex(0x000000, 0.55))
            ctx.addRect(band); ctx.setFillColor(hex(0xFFC53D)); ctx.fillPath(); ctx.restoreGState()
            fillGradient(ctx, CGPath(rect: band, transform: nil), gradient([hex(0xFFE08A), hex(0xFFB020)]),
                         from: CGPoint(x: c.x, y: band.maxY), to: CGPoint(x: c.x, y: band.minY))
            for y in [band.minY + 12, band.maxY - 12] {
                ctx.move(to: CGPoint(x: band.minX, y: y)); ctx.addLine(to: CGPoint(x: band.maxX, y: y))
                ctx.setStrokeColor(hex(0x8A5A00, 0.45)); ctx.setLineWidth(3); ctx.setLineDash(phase: 0, lengths: [14, 10]); ctx.strokePath()
            }
            ctx.setLineDash(phase: 0, lengths: [])
            let t = textPath("FREE", font: systemFont(86, .black, rounded: true), center: c)
            ctx.addPath(t); ctx.setFillColor(hex(0x4A2E00)); ctx.fillPath()
        }
        ctx.restoreGState()
        finish(ctx, b, sheen: 0.06)
    }),
    ("D · Snipped card", "A credit card cut in half in front of the photos", { ctx, b in
        drawLayers(ctx, b, shift: CGPoint(x: 0, y: 70), finishTile: false)
        let w: CGFloat = 400, h: CGFloat = 250
        let c = CGPoint(x: b.midX + 10, y: b.minY + 210)
        for (half, dx, dy, rot) in [(0, -34.0, 8.0, 10.0), (1, 34.0, -10.0, -6.0)] as [(Int, CGFloat, CGFloat, CGFloat)] {
            rotated(ctx, around: CGPoint(x: c.x + dx, y: c.y + dy), by: rot) {
                ctx.saveGState()
                ctx.translateBy(x: dx, y: dy)
                let card = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                // jagged cut down the middle
                let cut = CGMutablePath()
                var pts: [CGPoint] = []
                for i in 0...8 { pts.append(CGPoint(x: c.x + (i % 2 == 0 ? -10 : 10), y: card.maxY + 10 - CGFloat(i) * (h + 20) / 8)) }
                if half == 0 {
                    cut.move(to: CGPoint(x: card.minX - 10, y: card.maxY + 10)); cut.addLines(between: [CGPoint(x: card.minX - 10, y: card.maxY + 10)] + pts)
                    cut.addLine(to: CGPoint(x: card.minX - 10, y: card.minY - 10))
                } else {
                    cut.move(to: CGPoint(x: card.maxX + 10, y: card.maxY + 10)); cut.addLines(between: [CGPoint(x: card.maxX + 10, y: card.maxY + 10)] + pts)
                    cut.addLine(to: CGPoint(x: card.maxX + 10, y: card.minY - 10))
                }
                cut.closeSubpath()
                ctx.addPath(cut); ctx.clip()
                let cp = CGPath(roundedRect: card, cornerWidth: 28, cornerHeight: 28, transform: nil)
                ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: hex(0x000000, 0.6))
                ctx.addPath(cp); ctx.setFillColor(hex(0x2A2D38)); ctx.fillPath(); ctx.restoreGState()
                fillGradient(ctx, cp, gradient([hex(0x3B3F52), hex(0x181A22)]), from: CGPoint(x: card.minX, y: card.maxY), to: CGPoint(x: card.maxX, y: card.minY))
                let chip = CGRect(x: card.minX + 46, y: card.midY + 6, width: 70, height: 54)
                fillGradient(ctx, CGPath(roundedRect: chip, cornerWidth: 10, cornerHeight: 10, transform: nil), gradient([hex(0xF3D27A), hex(0xC8962E)]),
                             from: CGPoint(x: chip.minX, y: chip.maxY), to: CGPoint(x: chip.maxX, y: chip.minY))
                for k in 0..<4 {
                    for d in 0..<4 {
                        let x = card.minX + 46 + CGFloat(k) * 84 + CGFloat(d) * 16
                        ctx.addPath(CGPath(ellipseIn: CGRect(x: x, y: card.minY + 62, width: 10, height: 10), transform: nil))
                    }
                }
                ctx.setFillColor(hex(0xFFFFFF, 0.55)); ctx.fillPath()
                ctx.addPath(cp); ctx.setStrokeColor(hex(0xFFFFFF, 0.18)); ctx.setLineWidth(3); ctx.strokePath()
                ctx.restoreGState()
            }
        }
        finish(ctx, b, sheen: 0.06)
    }),
    ("E · Cancel plan", "The 'Cancel plan' button you finally found, being clicked", { ctx, b in
        drawLayers(ctx, b, shift: CGPoint(x: 0, y: 64), finishTile: false)
        let r = CGRect(x: b.midX - 290, y: b.minY + 118, width: 470, height: 124)
        let pill = CGPath(roundedRect: r, cornerWidth: 64, cornerHeight: 64, transform: nil)
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: hex(0x000000, 0.55))
        ctx.addPath(pill); ctx.setFillColor(hex(0xFF453A)); ctx.fillPath(); ctx.restoreGState()
        fillGradient(ctx, pill, gradient([hex(0xFF6B5E), hex(0xE5281F)]), from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.minY))
        let t = textPath("Cancel plan", font: systemFont(66, .bold), center: CGPoint(x: r.midX, y: r.midY))
        ctx.addPath(t); ctx.setFillColor(hex(0xFFFFFF)); ctx.fillPath()
        // pointer + click burst
        let tip = CGPoint(x: r.maxX + 34, y: r.midY + 34)
        for k in 0..<5 {
            let a = CGFloat(k) * .pi / 5 + .pi * 0.55
            ctx.move(to: CGPoint(x: tip.x + cos(a) * 36, y: tip.y + sin(a) * 36)); ctx.addLine(to: CGPoint(x: tip.x + cos(a) * 64, y: tip.y + sin(a) * 64))
        }
        ctx.setStrokeColor(hex(0xFFFFFF, 0.9)); ctx.setLineWidth(9); ctx.setLineCap(.round); ctx.strokePath()
        let arrow = CGMutablePath()
        let pts = [(0, 0), (0, -120), (29, -93), (50, -138), (70, -128), (50, -85), (88, -85)].map { CGPoint(x: tip.x + CGFloat($0.0), y: tip.y + CGFloat($0.1)) }
        arrow.addLines(between: pts); arrow.closeSubpath()
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: hex(0x000000, 0.6))
        ctx.addPath(arrow); ctx.setFillColor(hex(0x111111)); ctx.fillPath(); ctx.restoreGState()
        ctx.addPath(arrow); ctx.setStrokeColor(hex(0xFFFFFF)); ctx.setLineWidth(9); ctx.setLineJoin(.round); ctx.strokePath()
        ctx.addPath(arrow); ctx.setFillColor(hex(0x111111)); ctx.fillPath()
        finish(ctx, b, sheen: 0.06)
    }),
]


/// Glyph outlines for each character of `text`, in one shared coordinate space.
func glyphPaths(_ text: String, font: CTFont) -> [CGPath] {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    var out: [CGPath] = []
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let n = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
        let f = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for i in 0..<n {
            let p = CGMutablePath()
            if let g = CTFontCreatePathForGlyph(f, glyphs[i], nil) { p.addPath(g, transform: CGAffineTransform(translationX: pos[i].x, y: pos[i].y)) }
            out.append(p)
        }
    }
    return out
}

func moved(_ paths: [CGPath], centerOn c: CGPoint) -> [CGPath] {
    let all = CGMutablePath(); paths.forEach { all.addPath($0) }
    let bb = all.boundingBoxOfPath
    var t = CGAffineTransform(translationX: c.x - bb.midX, y: c.y - bb.midY)
    return paths.map { $0.copy(using: &t)! }
}

let photonAccent = gradient([hex(0x72F0FF), hex(0x8FA8FF), hex(0xB78CFF)], [0, 0.5, 1])

/// The two-letter tile (Photon colours): dark violet body and a thin gradient inner border.
func tile(_ ctx: CGContext, _ b: CGRect, top: UInt32 = 0x1E1238, bottom: UInt32 = 0x0B0717, border: CGGradient = photonAccent) {
    fillGradient(ctx, squircle(b), gradient([hex(top), hex(bottom)]), from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.minY))
    strokeGradient(ctx, squircle(b.insetBy(dx: 44, dy: 44)), width: 13, border, from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.minY))
}

let parodyOptions: [(name: String, note: String, paint: Painter)] = [
    ("4 · Layers", "The one you liked, untouched", { ctx, b in drawLayers(ctx, b) }),
    ("P1 · Proofread", "Ps, corrected to Ph in red pen", { ctx, b in
        tile(ctx, b)
        let g = moved(glyphPaths("Ps", font: systemFont(360, .semibold)), centerOn: CGPoint(x: b.midX - 4, y: b.midY - 52))
        for p in g { ctx.addPath(p) }
        ctx.setFillColor(hex(0xEDEAFF)); ctx.fillPath()
        let sb = g[1].boundingBoxOfPath
        let red = hex(0xFF4F45)
        // one confident strike through the s
        ctx.move(to: CGPoint(x: sb.minX - 22, y: sb.minY + 18)); ctx.addLine(to: CGPoint(x: sb.maxX + 22, y: sb.maxY - 12))
        ctx.setStrokeColor(red); ctx.setLineWidth(24); ctx.setLineCap(.round); ctx.strokePath()
        // the correction above it, with a proofreader's caret
        let h = textPath("h", font: systemFont(190, .bold), center: CGPoint(x: sb.midX + 6, y: sb.maxY + 128))
        ctx.addPath(h); ctx.setFillColor(red); ctx.fillPath()
        ctx.move(to: CGPoint(x: sb.midX - 34, y: sb.maxY + 14)); ctx.addLine(to: CGPoint(x: sb.midX + 4, y: sb.maxY + 52)); ctx.addLine(to: CGPoint(x: sb.midX + 42, y: sb.maxY + 14))
        ctx.setLineWidth(13); ctx.setLineJoin(.round); ctx.strokePath()
        finish(ctx, b, sheen: 0.06)
    }),
    ("1 · Ph Tile", "The plain two-letter tile, for comparison", { ctx, b in
        tile(ctx, b)
        let ph = moved(glyphPaths("Ph", font: systemFont(372, .semibold)), centerOn: CGPoint(x: b.midX - 6, y: b.midY - 6))
        let all = CGMutablePath(); ph.forEach { all.addPath($0) }
        fillGradient(ctx, all, photonAccent, from: CGPoint(x: b.minX + 150, y: b.maxY - 250), to: CGPoint(x: b.maxX - 150, y: b.minY + 250))
        finish(ctx, b, sheen: 0.06)
    }),
]

let chosen = CommandLine.arguments.contains("--parody") ? parodyOptions : CommandLine.arguments.contains("--fun") ? funOptions : options

func render(_ paint: Painter, size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(size) / 1024
    ctx.scaleBy(x: k, y: k)
    ctx.interpolationQuality = .high
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    // drop shadow like real macOS icons
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: hex(0x000000, 0.35))
    ctx.addPath(squircle(body)); ctx.setFillColor(hex(0x000000)); ctx.fillPath(); ctx.restoreGState()
    paint(ctx, body)
    return ctx.makeImage()!
}

func savePNG(_ cg: CGImage, _ url: URL) {
    let rep = NSBitmapImageRep(cgImage: cg)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

// individual 1024 px files
for (i, o) in chosen.enumerated() { savePNG(render(o.paint, size: 1024), out.appendingPathComponent("option-\(i + 1).png")) }

// comparison sheet: big icon + Dock-size previews on light and dark desktops
let cellW = 620, cellH = 700, cols = chosen.count == 4 ? 2 : 3
let sheetW = cellW * cols, sheetH = cellH * ((chosen.count + cols - 1) / cols) + 90
let sheet = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(hex(0x1C1C1F)); sheet.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
func label(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, at p: CGPoint, width: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false)
    let para = NSMutableParagraphStyle(); para.alignment = .center
    NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: para])
        .draw(in: CGRect(x: p.x, y: p.y, width: width, height: size * 2.8))
    NSGraphicsContext.restoreGraphicsState()
}
label(CommandLine.arguments.contains("--parody") ? "Photon: parody concepts" : CommandLine.arguments.contains("--fun") ? "Photon: no-subscription versions of 4" : "Photon: icon options", 34, .bold, .white, at: CGPoint(x: 0, y: CGFloat(sheetH) - 100), width: CGFloat(sheetW))
for (i, o) in chosen.enumerated() {
    let col = i % cols, row = i / cols
    let x0 = CGFloat(col * cellW), y0 = CGFloat(sheetH - 90 - (row + 1) * cellH)
    sheet.draw(render(o.paint, size: 420), in: CGRect(x: x0 + CGFloat(cellW - 420) / 2, y: y0 + 230, width: 420, height: 420))
    // Dock-size previews on a light and a dark strip
    for (j, bg) in [hex(0xE9E9EC), hex(0x2B2B30)].enumerated() {
        let strip = CGRect(x: x0 + 110 + CGFloat(j) * 205, y: y0 + 120, width: 190, height: 96)
        sheet.addPath(CGPath(roundedRect: strip, cornerWidth: 18, cornerHeight: 18, transform: nil)); sheet.setFillColor(bg); sheet.fillPath()
        sheet.draw(render(o.paint, size: 128), in: CGRect(x: strip.minX + 14, y: strip.minY + 16, width: 64, height: 64))
        sheet.draw(render(o.paint, size: 64), in: CGRect(x: strip.minX + 100, y: strip.minY + 32, width: 32, height: 32))
        sheet.draw(render(o.paint, size: 32), in: CGRect(x: strip.minX + 148, y: strip.minY + 40, width: 16, height: 16))
    }
    label(o.name, 26, .semibold, .white, at: CGPoint(x: x0, y: y0 + 30), width: CGFloat(cellW))
    label(o.note, 16, .regular, NSColor(white: 0.7, alpha: 1), at: CGPoint(x: x0 + 40, y: y0 - 20), width: CGFloat(cellW - 80))
}
savePNG(sheet.makeImage()!, out.appendingPathComponent("sheet.png"))
print("wrote", out.path)
