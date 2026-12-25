import CoreGraphics
import CoreImage
import Foundation

/// Whole-document operations from the Image menu (owner: transform agent). Pure functions on
/// `PhotonDocument`, so photon-cli and the app share them.
public enum CanvasAnchor: String, Codable, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    /// 0, 0.5 or 1 across and down: where the old canvas sits inside the new one.
    public var fraction: (x: Double, y: Double) {
        switch self {
        case .topLeft: (0, 0)
        case .top: (0.5, 0)
        case .topRight: (1, 0)
        case .left: (0, 0.5)
        case .center: (0.5, 0.5)
        case .right: (1, 0.5)
        case .bottomLeft: (0, 1)
        case .bottom: (0.5, 1)
        case .bottomRight: (1, 1)
        }
    }
}

/// What Trim cuts away.
public enum TrimBasis: String, CaseIterable, Sendable { case transparent, topLeftColor, bottomRightColor }

/// The sides Trim may cut (Trim Away).
public struct TrimSides: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let top = TrimSides(rawValue: 1), bottom = TrimSides(rawValue: 2), left = TrimSides(rawValue: 4), right = TrimSides(rawValue: 8)
    public static let all: TrimSides = [.top, .bottom, .left, .right]
}

public enum DocumentOps {
    // MARK: Remaps (exposed so the app can convert its canvas-space selection the same way)

    public static func canvasSizeRemap(_ doc: PhotonDocument, width: Int, height: Int, anchor: CanvasAnchor) -> CanvasRemap {
        let W = Double(doc.canvas.width), H = Double(doc.canvas.height)
        let w = Double(width.asPixelSize), h = Double(height.asPixelSize)
        let f = anchor.fraction
        // Fractional offsets would blur nothing (layers re-render), but whole pixels match Photoshop.
        let dx = ((w - W) * f.x).rounded(.down), dy = ((h - H) * f.y).rounded(.down)
        return CanvasRemap(map: CGAffineTransform(translationX: dx, y: dy),
                           oldSize: doc.size, newSize: CGSize(width: w, height: h))
    }

    public static func rotateRemap(_ doc: PhotonDocument, quarterTurns: Int, flipHorizontal: Bool = false, flipVertical: Bool = false) -> CanvasRemap {
        let q = ((quarterTurns % 4) + 4) % 4
        let W = CGFloat(doc.canvas.width), H = CGFloat(doc.canvas.height)
        let newSize = q % 2 == 1 ? CGSize(width: H, height: W) : CGSize(width: W, height: H)
        // exact quarter-turn rotation (no 1e-16 noise), clockwise on screen (y down)
        let (c, s): (CGFloat, CGFloat) = [(1, 0), (0, 1), (-1, 0), (0, -1)][q]
        var m = CGAffineTransform(translationX: -W / 2, y: -H / 2)
            .concatenating(CGAffineTransform(a: c, b: s, c: -s, d: c, tx: 0, ty: 0))
        if flipHorizontal { m = m.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        if flipVertical { m = m.concatenating(CGAffineTransform(scaleX: 1, y: -1)) }
        m = m.concatenating(CGAffineTransform(translationX: newSize.width / 2, y: newSize.height / 2))
        return CanvasRemap(map: m, oldSize: doc.size, newSize: newSize)
    }

    /// `rect` is the crop box before rotation (canvas px); `angle` turns it clockwise about its
    /// centre. The result is the inside of the turned box, made upright.
    public static func cropRemap(_ doc: PhotonDocument, to rect: CGRect, angle: Double = 0) -> CanvasRemap {
        let r = rect.standardized
        let newSize = CGSize(width: min(max(1, r.width.rounded()), 300_000), height: min(max(1, r.height.rounded()), 300_000))
        let m: CGAffineTransform
        if abs(angle) < 1e-9 {
            m = CGAffineTransform(translationX: -r.minX.rounded(), y: -r.minY.rounded())
        } else {
            m = CGAffineTransform(translationX: -r.midX, y: -r.midY)
                .concatenating(CGAffineTransform(rotationAngle: -angle * .pi / 180))
                .concatenating(CGAffineTransform(translationX: newSize.width / 2, y: newSize.height / 2))
        }
        return CanvasRemap(map: m, oldSize: doc.size, newSize: newSize)
    }

    /// The canvas grown to every layer's full bounds (nil if nothing sticks out).
    public static func revealAllRemap(_ doc: PhotonDocument) -> CanvasRemap? {
        let canvasRect = doc.canvasRect
        guard let all = doc.layers.compactMap({ doc.bounds(of: $0) }).reduce(nil, { (r: CGRect?, b: CGRect) in r.map { $0.union(b) } ?? b })
        else { return nil }
        // a hair of slack so float noise on an exactly-fitting layer doesn't add a pixel
        let grown = largest(canvasRect.union(all.insetBy(dx: 0.001, dy: 0.001)).integral, keeping: canvasRect)
        guard grown != canvasRect else { return nil }
        return CanvasRemap(map: CGAffineTransform(translationX: -grown.minX, y: -grown.minY),
                           oldSize: doc.size, newSize: grown.size)
    }

    /// `r` within the largest document's sides (300,000 px), keeping all of `canvas`.
    static func largest(_ r: CGRect, keeping canvas: CGRect) -> CGRect {
        func side(_ lo: CGFloat, _ hi: CGFloat, _ c0: CGFloat, _ c1: CGFloat) -> (CGFloat, CGFloat) {
            guard hi - lo > 300_000 else { return (lo, hi) }
            let a = max(lo, c1 - 300_000)
            return (a, min(hi, a + 300_000))
        }
        let x = side(r.minX, r.maxX, canvas.minX, canvas.maxX), y = side(r.minY, r.maxY, canvas.minY, canvas.maxY)
        return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }

    // MARK: Operations

    /// Image Size: scales the canvas and every layer (transforms, unlinked masks, paths, text size).
    /// Layers re-render from their sources, so nothing is lost; ppi is unchanged.
    public static func resizeImage(_ doc: PhotonDocument, width: Int, height: Int) -> PhotonDocument {
        let w = width.asPixelSize, h = height.asPixelSize
        guard w != doc.canvas.width || h != doc.canvas.height else { return doc }
        if doc.hasLooks { return doc.carryingComps { resizeImage($0, width: width, height: height) } }     // LayerComps.swift
        let sx = Double(w) / Double(doc.canvas.width), sy = Double(h) / Double(doc.canvas.height)
        let remap = CanvasRemap(map: CGAffineTransform(scaleX: sx, y: sy), oldSize: doc.size,
                                newSize: CGSize(width: w, height: h))
        var d = remap.apply(to: doc)
        d.layers = d.layers.map { resizedContent($0, sx: sx, sy: sy) }
        return d
    }

    /// After the placement was scaled: grows content that has its own pixel size (paint, text,
    /// shapes, styles) and takes that back out of the placement, so it renders sharp.
    static func resizedContent(_ layer: DocLayer, sx: Double, sy: Double) -> DocLayer {
        var l = layer
        let s = (sx * sy).squareRoot()
        var contentScale: (Double, Double) = (1, 1)
        switch layer.content {
        case .group(var g):
            g.children = g.children.map { resizedContent($0, sx: sx, sy: sy) }
            l.content = .group(g)
        case .paint(var p):
            let nw = max(1, Int((Double(p.width) * sx).rounded())), nh = max(1, Int((Double(p.height) * sy).rounded()))
            contentScale = (Double(nw) / Double(p.width), Double(nh) / Double(p.height))
            p.width = nw; p.height = nh
            p.transform.scaleX /= contentScale.0; p.transform.scaleY /= contentScale.1
            p.transform.distortion = grown(p.transform.distortion, contentScale.0, contentScale.1)
            l.content = .paint(p)
        case .text(var t):
            // type grows uniformly (by the height factor); any difference stays in the placement
            contentScale = (sy, sy)
            t.runs = t.runs.map { r in
                var r = r
                r.size *= sy; r.leading = r.leading.map { $0 * sy }; r.baselineShift *= sy
                return r
            }
            t.boxWidth = t.boxWidth.map { $0 * sy }; t.boxHeight = t.boxHeight.map { $0 * sy }
            if let along = t.path { t.path?.path = along.path.applying(CGAffineTransform(scaleX: sy, y: sy)) }
            t.paragraphs = t.paragraphs.map { p in
                var p = p
                p.indentLeft *= sy; p.indentRight *= sy; p.indentFirst *= sy; p.spaceBefore *= sy; p.spaceAfter *= sy
                return p
            }
            t.transform.scaleX /= sy; t.transform.scaleY /= sy
            t.transform.distortion = grown(t.transform.distortion, sy, sy)
            l.content = .text(t)
        case .shape(var sh):
            contentScale = (sx, sy)
            sh.path = sh.path.applying(CGAffineTransform(scaleX: sx, y: sy))
            sh.live = sh.live.map { scaled($0, sx: sx, sy: sy) }
            sh.stroke = sh.stroke.map { var k = $0; k.width *= s; return k }
            sh.transform.scaleX /= sx; sh.transform.scaleY /= sy
            sh.transform.distortion = grown(sh.transform.distortion, sx, sy)
            l.content = .shape(sh)
        default: break
        }
        if contentScale != (1, 1), var v = l.vectorMask, v.linked {
            v.path = v.path.applying(CGAffineTransform(scaleX: contentScale.0, y: contentScale.1))
            l.vectorMask = v
        }
        if var m = l.mask { m.feather *= s; l.mask = m }
        if var m = l.filterMask { m.feather *= s; l.filterMask = m }
        if var v = l.vectorMask { v.feather *= s; l.vectorMask = v }
        l.styles = l.styles.map { scaled($0, by: s) }
        return l
    }

    /// Distortion offsets (content px) after the content grew by `sx`, `sy`.
    static func grown(_ d: [Double]?, _ sx: Double, _ sy: Double) -> [Double]? {
        d.map { d in d.enumerated().map { $0.offset % 2 == 0 ? $0.element * sx : $0.element * sy } }
    }

    static func scaled(_ live: LiveShape, sx: Double, sy: Double) -> LiveShape {
        let s = (sx * sy).squareRoot()
        switch live {
        case .rectangle(let w, let h, let radii): return .rectangle(width: w * sx, height: h * sy, radii: radii.map { $0 * s })
        case .ellipse(let w, let h): return .ellipse(width: w * sx, height: h * sy)
        case .polygon(let r, let n, let star, let cr): return .polygon(radius: r * s, sides: n, starRatio: star, cornerRadius: cr * s)
        case .line(let len, let weight): return .line(length: len * sx, weight: weight * sy)
        case .triangle(let w, let h, let c): return .triangle(width: w * sx, height: h * sy, cornerRadius: c * s)
        }
    }

    static func scaled(_ style: LayerStyle, by s: Double) -> LayerStyle { style.scaled(by: s) }

    /// Canvas Size: changes the canvas, keeping layers where they are relative to `anchor`.
    /// New area is transparent (a fill-layer Background simply covers it).
    public static func resizeCanvas(_ doc: PhotonDocument, width: Int, height: Int, anchor: CanvasAnchor) -> PhotonDocument {
        guard width != doc.canvas.width || height != doc.canvas.height else { return doc }
        return canvasSizeRemap(doc, width: width, height: height, anchor: anchor).apply(to: doc)
    }

    /// Image Rotation: quarter turns clockwise (1…3) and flips of the whole canvas.
    public static func rotateCanvas(_ doc: PhotonDocument, quarterTurns: Int, flipHorizontal: Bool = false, flipVertical: Bool = false) -> PhotonDocument {
        rotateRemap(doc, quarterTurns: quarterTurns, flipHorizontal: flipHorizontal, flipVertical: flipVertical).apply(to: doc)
    }

    /// Crop (C) / Crop to Selection: `rect` in canvas px; `angle` (degrees, clockwise) turns the
    /// crop box about its centre, and the result is made upright. Nothing is deleted: layers just
    /// move, so Reveal All brings cropped-off areas back.
    public static func crop(_ doc: PhotonDocument, to rect: CGRect, angle: Double = 0) -> PhotonDocument {
        cropRemap(doc, to: rect, angle: angle).apply(to: doc)
    }

    /// Reveal All: grows the canvas to show every layer's full bounds.
    public static func revealAll(_ doc: PhotonDocument) -> PhotonDocument {
        revealAllRemap(doc)?.apply(to: doc) ?? doc
    }

    /// Trim: the canvas rect (px) holding visible content, or nil if there's nothing to cut
    /// (or nothing at all is visible).
    public static func trimRect(_ doc: PhotonDocument, renderer: DocumentRenderer, basis: TrimBasis = .transparent, sides: TrimSides = .all) -> CGRect? {
        guard var r = contentRect(doc, renderer: renderer, basis: basis) else { return nil }
        let c = doc.canvasRect
        let x0 = sides.contains(.left) ? r.minX : c.minX, x1 = sides.contains(.right) ? r.maxX : c.maxX
        let y0 = sides.contains(.top) ? r.minY : c.minY, y1 = sides.contains(.bottom) ? r.maxY : c.maxY
        r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        return r == c || r.isEmpty ? nil : r
    }

    /// The canvas rect (px) holding what is to be seen; nil when nothing is.
    static func contentRect(_ doc: PhotonDocument, renderer: DocumentRenderer, basis: TrimBasis) -> CGRect? {
        let maxEdge = CGFloat(max(doc.canvas.width, doc.canvas.height))
        // a reduced render finds the edges to a pixel or two, then each is looked at in full
        let scale = min(1, 2048 / maxEdge)
        let img = renderer.render(doc, scale: scale)
        guard let cg = DocumentRenderer.context.createCGImage(img, from: CGRect(x: 0, y: 0, width: (CGFloat(doc.canvas.width) * scale).rounded(),
                                                                                    height: (CGFloat(doc.canvas.height) * scale).rounded()),
                                                              format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!),
              let r = contentBounds(cg, basis: basis) else { return nil }
        let full = CGRect(x: r.minX / scale, y: r.minY / scale, width: r.width / scale, height: r.height / scale)
            .integral.intersection(doc.canvasRect)
        guard scale < 1, !full.isEmpty else { return full.isEmpty ? nil : full }
        let whole = renderer.render(doc, scale: 1), H = CGFloat(doc.canvas.height), band = (2 / scale).rounded(.up) + 1
        func pixels(_ r: CGRect) -> CGImage? {
            DocumentRenderer.context.createCGImage(whole, from: CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height), format: .RGBA8,
                                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let corner = basis == .bottomRightColor ? CGRect(x: doc.canvasRect.maxX - 1, y: H - 1, width: 1, height: 1) : CGRect(x: 0, y: 0, width: 1, height: 1)
        let ref = pixels(corner).flatMap(firstPixel)
        /// What a strip along one side of `full` really has in it, canvas px.
        func content(_ strip: CGRect) -> CGRect? {
            let s = strip.intersection(doc.canvasRect).integral
            guard !s.isEmpty, let cg = pixels(s) else { return nil }
            return contentBounds(cg, basis: basis, reference: ref)?.offsetBy(dx: s.minX, dy: s.minY)
        }
        let top = content(CGRect(x: full.minX, y: full.minY - 1, width: full.width, height: band))?.minY ?? full.minY
        let bottom = content(CGRect(x: full.minX, y: full.maxY - band + 1, width: full.width, height: band))?.maxY ?? full.maxY
        let left = content(CGRect(x: full.minX - 1, y: full.minY, width: band, height: full.height))?.minX ?? full.minX
        let right = content(CGRect(x: full.maxX - band + 1, y: full.minY, width: band, height: full.height))?.maxX ?? full.maxX
        return right > left && bottom > top ? CGRect(x: left, y: top, width: right - left, height: bottom - top) : full
    }

    private static func firstPixel(_ cg: CGImage) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return ctx == nil ? nil : px
    }

    /// The pixel rect (top-left origin) of what isn't transparent / the corner's colour
    /// (`reference`: that colour, when the picture is only a part and hasn't the corner).
    public static func contentBounds(_ image: CGImage, basis: TrimBasis = .transparent, reference: [UInt8]? = nil) -> CGRect? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        // CGContext memory: row 0 is the top of the image.
        let at = basis == .bottomRightColor ? (w * h - 1) * 4 : 0
        let ref = reference.map { ($0[0], $0[1], $0[2], $0[3]) } ?? (px[at], px[at + 1], px[at + 2], px[at + 3])
        func keep(_ i: Int) -> Bool {
            switch basis {
            case .transparent: return px[i + 3] > 2
            case .topLeftColor, .bottomRightColor:
                return abs(Int(px[i]) - Int(ref.0)) > 2 || abs(Int(px[i + 1]) - Int(ref.1)) > 2
                    || abs(Int(px[i + 2]) - Int(ref.2)) > 2 || abs(Int(px[i + 3]) - Int(ref.3)) > 2
            }
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w where keep(row + x * 4) {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
