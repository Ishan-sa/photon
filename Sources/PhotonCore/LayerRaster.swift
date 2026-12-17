import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO

/// Rasterises the layer content that is drawn rather than developed: paint strokes, text, shapes,
/// gradients and vector paths. Colour images come out gamma-encoded sRGB and premultiplied (the
/// compositor's working form), tagged with no colour space so Core Image passes the numbers
/// through; grey masks come out as plain values. All images are y-up with their origin at (0,0).
enum LayerRaster {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let gray = CGColorSpaceCreateDeviceGray()

    static func rgbaContext(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func grayContext(_ w: Int, _ h: Int) -> CGContext? {
        let c = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: gray,
                          bitmapInfo: CGImageAlphaInfo.none.rawValue)
        c?.setFillColor(gray: 0, alpha: 1)
        c?.fill(CGRect(x: 0, y: 0, width: max(1, w), height: max(1, h)))
        return c
    }

    static func color(_ c: RGB, alpha: Double = 1) -> CGColor {
        CGColor(colorSpace: srgb, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), CGFloat(alpha)])!
    }

    /// The compositor's view of a drawn bitmap: its numbers, untouched.
    static func encoded(_ cg: CGImage) -> CIImage { CIImage(cgImage: cg, options: [.colorSpace: NSNull()]) }

    /// A grey CIImage (value in r, g and b) as a DeviceGray CGImage, without colour matching.
    static func grayCG(_ img: CIImage, context: CIContext) -> CGImage? {
        let ext = img.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        context.render(img, toBitmap: &rgba, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: nil)
        var g = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { g[i] = rgba[i * 4] }
        guard let provider = CGDataProvider(data: Data(g) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: gray,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Paint layers

    /// A paint layer at `w`×`h` px: the embedded bitmap, then fills, then strokes (erase strokes
    /// take paint away), all in content space normalised to the layer.
    /// Fills and strokes are two lists, so the order is fixed (fills first) rather than the order
    /// they were made in: a fill made after a stroke still lands under it. Phase 3 (paint tools)
    /// should merge them into one ordered list.
    static func paint(_ p: PaintContent, w: Int, h: Int, bitmap: CGImage?, fillMask: (Mask) -> CGImage?) -> CIImage {
        guard let ctx = rgbaContext(w, h) else { return CIImage.empty() }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        if let bitmap { ctx.interpolationQuality = .high; ctx.draw(bitmap, in: full) }
        for f in p.fills where f.opacity > 0 {
            guard let m = fillMask(f.area) else { continue }
            ctx.saveGState()
            ctx.clip(to: full, mask: m)
            ctx.setFillColor(color(f.color, alpha: min(max(f.opacity, 0), 1)))
            ctx.fill(full)
            ctx.restoreGState()
        }
        let W = CGFloat(w), H = CGFloat(h)
        for s in p.strokes where !s.stroke.points.isEmpty {
            let r = max(CGFloat(s.stroke.size) * W / 2, 0.5) + 2
            let xs = s.stroke.points.map { CGFloat($0.x) * W }, ys = s.stroke.points.map { (1 - CGFloat($0.y)) * H }
            let box = CGRect(x: xs.min()! - r, y: ys.min()! - r, width: xs.max()! - xs.min()! + 2 * r,
                             height: ys.max()! - ys.min()! + 2 * r).integral.intersection(full)
            guard !box.isEmpty, let g = grayContext(Int(box.width), Int(box.height)) else { continue }
            g.translateBy(x: -box.minX, y: -box.minY)
            MaskRenderer.drawStroke(s.stroke, in: g, W: W, H: H)
            guard let dab = g.makeImage() else { continue }
            ctx.saveGState()
            ctx.clip(to: box, mask: dab)
            if s.erase {
                ctx.setBlendMode(.destinationOut)
                ctx.setFillColor(gray: 0, alpha: 1)
            } else {
                ctx.setFillColor(color(s.color))
            }
            ctx.fill(box)
            ctx.restoreGState()
        }
        guard let cg = ctx.makeImage() else { return CIImage.empty() }
        return encoded(cg)
    }

    // MARK: Text

    /// Core Text string for a text layer at the document's ppi (px = pt × ppi / 72).
    static func attributed(_ t: TextContent, ppi: Double) -> NSAttributedString {
        let k = CGFloat(ppi / 72)
        let s = NSMutableAttributedString()
        var align: CTTextAlignment
        switch t.alignment {
        case .left: align = .left
        case .center: align = .center
        case .right: align = .right
        case .justify: align = .justified
        }
        for run in t.runs where !run.text.isEmpty {
            let px = max(CGFloat(run.size) * k, 0.5)
            let font = CTFontCreateWithName(run.font as CFString, px, nil)
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(run.color),
                NSAttributedString.Key(kCTKernAttributeName as String): CGFloat(run.tracking / 1000) * px,
            ]
            if run.underline { attrs[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue }
            if run.baselineShift != 0 { attrs[NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)] = CGFloat(run.baselineShift) * k }
            var settings: [CTParagraphStyleSetting] = []
            withUnsafeBytes(of: &align) { p in
                settings.append(CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: p.baseAddress!))
            }
            var lead = CGFloat(run.leading ?? 0) * k
            if run.leading != nil {
                withUnsafeBytes(of: &lead) { p in
                    settings.append(CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: p.baseAddress!))
                    settings.append(CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: p.baseAddress!))
                }
            }
            attrs[NSAttributedString.Key(kCTParagraphStyleAttributeName as String)] = CTParagraphStyleCreate(settings, settings.count)
            s.append(NSAttributedString(string: run.allCaps ? run.text.uppercased() : run.text, attributes: attrs))
        }
        return s
    }

    /// The text's own size in px: the box for paragraph text, the measured lines for point text.
    static func textSize(_ t: TextContent, ppi: Double) -> CGSize {
        if let w = t.boxWidth, let h = t.boxHeight { return CGSize(width: max(1, w), height: max(1, h)) }
        let fs = CTFramesetterCreateWithAttributedString(attributed(t, ppi: ppi))
        let s = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil,
                                                             CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), nil)
        return CGSize(width: max(1, ceil(s.width) + 1), height: max(1, ceil(s.height)))
    }

    /// The text drawn at `r` raster px per content px, covering (0, 0, size).
    static func text(_ t: TextContent, ppi: Double, size: CGSize, r: CGFloat) -> CIImage {
        let w = Int((size.width * r).rounded(.up)), h = Int((size.height * r).rounded(.up))
        guard let ctx = rgbaContext(w, h) else { return CIImage.empty() }
        ctx.scaleBy(x: r, y: r)
        let fs = CTFramesetterCreateWithAttributedString(attributed(t, ppi: ppi))
        let path = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), path, nil), ctx)
        guard let cg = ctx.makeImage() else { return CIImage.empty() }
        return encoded(cg)
    }

    // MARK: Paths

    /// Draws `v` white on black at `w`×`h`, honouring each subpath's path operation.
    /// `t` maps path units to pixels with a top-left origin.
    static func pathMask(_ v: VectorPath, w: Int, h: Int, transform t: CGAffineTransform) -> CGImage? {
        guard let ctx = grayContext(w, h) else { return nil }
        let toPx = t.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h)))
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setShouldAntialias(true)
        for (i, sp) in v.subpaths.enumerated() where !sp.nodes.isEmpty {
            let one = VectorPath(subpaths: [sp], evenOdd: v.evenOdd).applying(toPx).cgPath
            let rule: CGPathFillRule = v.evenOdd ? .evenOdd : .winding
            switch i == 0 ? .combine : sp.operation {
            case .combine:
                ctx.setFillColor(gray: 1, alpha: 1); ctx.addPath(one); ctx.fillPath(using: rule)
            case .subtract:
                ctx.setFillColor(gray: 0, alpha: 1); ctx.addPath(one); ctx.fillPath(using: rule)
            case .exclude:
                ctx.saveGState(); ctx.setBlendMode(.difference)
                ctx.setFillColor(gray: 1, alpha: 1); ctx.addPath(one); ctx.fillPath(using: rule)
                ctx.restoreGState()
            case .intersect:
                guard let so = ctx.makeImage() else { continue }
                ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(full)
                ctx.saveGState(); ctx.addPath(one); ctx.clip(using: rule); ctx.draw(so, in: full); ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }

    /// Room a shape's stroke needs beyond its path bounds, content px.
    static func shapePad(_ s: ShapeContent) -> CGFloat {
        ShapeGeometry.strokeOutset(s.stroke) + 1
    }

    /// A shape's fill area (grey) and stroke (encoded RGBA) at `r` px per content px over `rect`.
    /// Strokes follow the outline of the combined shape: with several components (or path
    /// operations) each component's stroke is kept only near the combined edge, so overlapping
    /// and subtracted parts don't leave lines inside or outside the shape.
    static func shape(_ s: ShapeContent, rect: CGRect, r: CGFloat) -> (fill: CGImage?, stroke: CIImage?, w: Int, h: Int) {
        let w = max(1, Int((rect.width * r).rounded(.up))), h = max(1, Int((rect.height * r).rounded(.up)))
        let t = CGAffineTransform(translationX: -rect.minX, y: -rect.minY).concatenating(CGAffineTransform(scaleX: r, y: r))
        let area = pathMask(PathEditing.closedForFill(s.path), w: w, h: h, transform: t)
        let fill = s.fill == nil ? nil : area
        var stroke: CIImage?
        if let st = s.stroke, st.width > 0, let ctx = rgbaContext(w, h) {
            let toPx = t.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h)))
            let path = s.path.applying(toPx).cgPath
            let lw = CGFloat(st.width) * r
            let full = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.setShouldAntialias(true)
            ctx.setStrokeColor(color(st.color))
            let join: CGLineJoin = switch st.join ?? .miter { case .miter: .miter; case .round: .round; case .bevel: .bevel }
            let cap: CGLineCap = switch st.cap ?? .butt { case .butt: .butt; case .round: .round; case .square: .square }
            ctx.setLineJoin(join)
            ctx.setLineCap(cap)
            ctx.setMiterLimit(ShapeGeometry.miterLimit)
            if !st.dash.isEmpty {
                // a dot (0 length) needs round or square caps to show
                if st.dash.contains(0), (st.cap ?? .butt) == .butt { ctx.setLineCap(.round) }
                ctx.setLineDash(phase: 0, lengths: st.dash.map { max(CGFloat($0) * lw, 0.001) })
            }
            let live = s.path.subpaths.filter { $0.nodes.count > 1 }
            let compound = live.count > 1 || s.path.evenOdd
            if compound, let area {
                let (grow, shrink): (CGFloat, CGFloat) = switch st.alignment {
                case .center: (lw / 2 + 1.5, lw / 2 + 1.5)
                case .inside: (1, lw + 1.5)
                case .outside: (lw + 1.5, 1)
                }
                if let band = edgeBand(area, grow: grow, shrink: shrink) { ctx.clip(to: full, mask: band) }
            }
            switch st.alignment {
            case .center:
                ctx.setLineWidth(lw); ctx.addPath(path); ctx.strokePath()
            case .inside:
                ctx.saveGState()
                if let area { ctx.clip(to: full, mask: area) }
                ctx.setLineWidth(lw * 2); ctx.addPath(path); ctx.strokePath()
                ctx.restoreGState()
            case .outside:
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.setLineWidth(lw * 2); ctx.addPath(path); ctx.strokePath()
                if let area {
                    ctx.saveGState(); ctx.clip(to: full, mask: area)
                    ctx.setBlendMode(.clear); ctx.fill(full); ctx.restoreGState()
                }
                ctx.endTransparencyLayer()
            }
            stroke = ctx.makeImage().map(encoded)
        }
        return (fill, stroke, w, h)
    }

    /// The pixels within `grow` px outside and `shrink` px inside the edge of a grey area mask.
    static func edgeBand(_ area: CGImage, grow: CGFloat, shrink: CGFloat) -> CGImage? {
        let img = CIImage(cgImage: area, options: [.colorSpace: NSNull()])
        let ext = img.extent
        let dilated = grow > 0.5 ? img.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": grow]).cropped(to: ext) : img
        // outside the raster counts as outside the shape when shrinking
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: ext.insetBy(dx: -shrink - 2, dy: -shrink - 2))
        let eroded = shrink > 0.5 ? img.composited(over: black).applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": shrink]).cropped(to: ext) : img
        let band = eroded.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: dilated]).cropped(to: ext)
        return grayCG(band, context: DocumentRenderer.context)
    }

    // MARK: Gradients

    /// Colour and opacity along a gradient fill as an encoded premultiplied 1-px-high strip.
    static func gradientLUT(_ g: GradientFill) -> CIImage {
        let n = 256
        let pairs = g.stops.enumerated().map { (i, s) in (s.location, i < g.opacities.count ? g.opacities[i] : 1.0) }
            .sorted { $0.0 < $1.0 }
        func opacity(_ t: Double) -> Double {
            guard let f = pairs.first, let l = pairs.last else { return 1 }
            if t <= f.0 { return f.1 }
            if t >= l.0 { return l.1 }
            for i in 0..<(pairs.count - 1) where t <= pairs[i + 1].0 {
                let a = pairs[i], b = pairs[i + 1], u = (t - a.0) / max(b.0 - a.0, 1e-9)
                return a.1 + (b.1 - a.1) * u
            }
            return l.1
        }
        var data = [Float](repeating: 0, count: n * 4)
        for i in 0..<n {
            let t = Double(i) / Double(n - 1)
            let c = LUT.gradient(g.stops, t), a = min(max(opacity(t), 0), 1)
            data[i * 4] = Float(c.r * a); data[i * 4 + 1] = Float(c.g * a); data[i * 4 + 2] = Float(c.b * a); data[i * 4 + 3] = Float(a)
        }
        return CIImage(bitmapData: Data(bytes: data, count: data.count * 4), bytesPerRow: n * 16,
                       size: CGSize(width: n, height: 1), format: .RGBAf, colorSpace: nil)
    }

    /// A gradient fill spanning `box` (CI pixels, y up), drawn over `extent`. Photoshop's angle
    /// convention: degrees counter-clockwise from left→right, so 90° runs bottom to top.
    static func gradient(_ g: GradientFill, box: CGRect, extent: CGRect) -> CIImage {
        let lut = gradientLUT(g)
        let a = g.angle * .pi / 180
        let span = abs(box.width * CGFloat(cos(a))) + abs(box.height * CGFloat(sin(a)))
        let half = max(span / 2 * CGFloat(g.scale / 100), 1e-3)
        let style: Double = switch g.style { case .linear: 0; case .radial: 1; case .angle: 2; case .reflected: 3; case .diamond: 4 }
        let k = DocKernels.kernel("docGradient")
        return k.apply(extent: extent, roiCallback: { _, _ in lut.extent },
                       arguments: [lut, CIVector(x: box.midX, y: box.midY, z: CGFloat(a), w: half), style, g.reverse ? 1.0 : 0.0])
            ?? CIImage.empty()
    }
}
