import CoreGraphics
import Foundation

/// How much of each pixel a stroke covers: its dabs built up at the flow, then held to the
/// opacity. Paint, erasing and brushed masks all draw through this.
///
/// While a stroke is being painted it is drawn again for every refresh, a little longer each time.
/// Its build-up is kept, so each refresh stamps only the new dabs: a long stroke stays as quick as
/// a short one.
enum StrokeCoverage {
    /// Everything but the points: two strokes alike in this lay the same dabs.
    struct Look: Hashable {
        var size, hardness, flow, opacity: Double
        var spacing: Double?
        var aliased = false, square = false
        /// What the pen's pressure sets.
        var pressureSize = false, pressureOpacity = false, pressureFlow = false
        /// 16 bits a pixel: for masks that hold gradients.
        var deep = false
        /// The layer's size, px.
        var W, H: CGFloat
        /// A brush with settings: its own dabs (BrushEngine.swift), and the colour they start from.
        var brush: BrushMark?
        var color: RGB?
    }

    /// The coverage of a stroke painted with a brush with settings, and its dabs' own colours
    /// (opaque) when Color Dynamics gives them some.
    static func brushed(points: [CurvePoint], pressures: [Double]?, pen: PenTrack?, look: Look, box: CGRect) -> (mask: CGImage, colour: CGImage?)? {
        guard let mark = look.brush, !points.isEmpty, !box.isEmpty else { return nil }
        let was = take(look, points, pressures, pen)
        var build = was?.brushed
        func make(_ area: CGRect) -> BrushBuild? {
            BrushBuild(mark, size: look.size * Double(look.W), flow: look.flow, opacity: look.opacity, aliased: look.aliased, color: look.color ?? .black,
                       W: Double(look.W), H: Double(look.H), area: area)
        }
        // the engine counts from the top
        let area = CGRect(x: box.minX, y: look.H - box.maxY, width: box.width, height: box.height)
        if build == nil, let was, was.points.count < points.count { build = make(CGRect(x: 0, y: 0, width: look.W, height: look.H)) }
        func at(_ i: Int) -> PenPoint {
            var p = pen?.at(i) ?? PenPoint()
            if let pressures, i < pressures.count { p.pressure = min(max(pressures[i], 0), 1) }
            return p
        }
        guard let b = build ?? make(area) else { return nil }
        b.add(points, at)
        keep(Kept(look: look, points: points, pressures: pressures, pen: pen, brushed: build))
        guard b.waiting else { return b.picture(area) }
        // a click: the pointer never set off, so its dab lies as it is
        guard let one = make(area) else { return nil }
        one.add(points, at)
        one.finish()
        return one.picture(area)
    }

    /// The stroke's coverage over `box` (whole px of the layer, y up): white where it paints.
    static func image(points: [CurvePoint], pressures: [Double]?, look: Look, box: CGRect) -> CGImage? {
        guard !points.isEmpty, !box.isEmpty else { return nil }
        let was = take(look, points, pressures)
        var build = was?.build
        if build == nil, let was, was.points.count < points.count {
            // the same stroke, longer than last time: it is being painted
            build = Build(look, area: CGRect(x: 0, y: 0, width: look.W, height: look.H))
        }
        guard let b = build ?? Build(look, area: box) else { return nil }
        b.add(points, pressures)
        keep(Kept(look: look, points: points, pressures: pressures, pen: nil, build: build))
        return b.picture(box)
    }

    // MARK: Strokes being painted

    private struct Kept {
        var look: Look, points: [CurvePoint], pressures: [Double]?, pen: PenTrack?
        var build: Build?
        var brushed: BrushBuild?
    }
    nonisolated(unsafe) private static var kept: [Kept] = []
    private static let lock = NSLock()

    /// The start of this stroke as drawn last time, taken out so that only one thread adds to it.
    private static func take(_ look: Look, _ points: [CurvePoint], _ pressures: [Double]?, _ pen: PenTrack? = nil) -> Kept? {
        lock.lock(); defer { lock.unlock() }
        guard let i = kept.indices.filter({ i in
            let k = kept[i]
            return k.look == look && k.points.count <= points.count && (k.pressures == nil) == (pressures == nil)
                && points.starts(with: k.points) && (pressures ?? []).starts(with: k.pressures ?? [])
                && (k.pen == nil) == (pen == nil) && (pen.map { $0.starts(with: k.pen!) } ?? true)
        }).max(by: { kept[$0].points.count < kept[$1].points.count }) else { return nil }
        return kept.remove(at: i)
    }

    private static func keep(_ k: Kept) {
        lock.lock(); defer { lock.unlock() }
        kept.append(k)
        if kept.count > 8 { kept.removeFirst(kept.count - 8) }
        // the canvas's, and a thumbnail's or two
        let building = kept.indices.filter { kept[$0].build != nil || kept[$0].brushed != nil }
        for i in building.dropLast(3) { kept[i].build = nil; kept[i].brushed = nil }
    }

    // MARK: Building up

    private final class Build {
        let look: Look
        let area: CGRect
        let dabs: CGContext
        /// With pressure on the opacity: each dab's own cap, lightened dab by dab.
        let cap: CGContext?
        private var dabber: PaintRaster.Dabber
        private var done = 0
        private var gradients: [Int: CGGradient] = [:]
        private let r: CGFloat

        init?(_ look: Look, area: CGRect) {
            guard let d = StrokeCoverage.context(area.size, deep: look.deep) else { return nil }
            self.look = look; self.area = area; dabs = d
            r = max(CGFloat(look.size) * look.W / 2, 0.5)
            let spacing = PaintRaster.dabSpacing(radius: r, hardness: look.aliased ? 1 : look.hardness, spacing: look.square ? min(look.spacing ?? 0.25, 1) : look.spacing)
            dabber = PaintRaster.Dabber(spacing: spacing, within: CGRect(x: 0, y: 0, width: look.W, height: look.H).insetBy(dx: -1.5 * r - 2, dy: -1.5 * r - 2))
            cap = look.pressureOpacity ? StrokeCoverage.context(area.size, deep: false) : nil
            for c in [d, cap].compactMap({ $0 }) {
                c.translateBy(x: -area.minX, y: -area.minY)
                c.setShouldAntialias(!look.aliased)
            }
            cap?.setBlendMode(.lighten)
        }

        private func gradient(_ flow: Double) -> CGGradient? {
            guard !look.aliased else { return nil }
            let k = Int((min(max(flow, 0.01), 1) * 128).rounded())
            if let g = gradients[k] { return g }
            let g = PaintRaster.dabGradient(look.hardness, flow: Double(k) / 128)
            gradients[k] = g
            return g
        }

        /// Stamps the points that haven't been.
        func add(_ points: [CurvePoint], _ pressures: [Double]?) {
            let opacity = CGFloat(min(max(look.opacity, 0), 1))
            for i in done..<max(done, points.count) {
                let q = CGPoint(x: CGFloat(points[i].x) * look.W, y: (1 - CGFloat(points[i].y)) * look.H)
                let pr = pressures.flatMap { i < $0.count ? CGFloat(min(max($0[i], 0.05), 1)) : nil } ?? 1
                for (c, k) in dabber.add(q, pressure: pr) {
                    let rad = look.pressureSize ? max(r * k, 0.5) : r
                    let flow = look.pressureFlow ? look.flow * Double(k) : look.flow
                    PaintRaster.stamp(c, radius: rad, aliased: look.aliased, gradient: gradient(flow), flow: flow, square: look.square, in: dabs)
                    if let cap {
                        cap.setFillColor(gray: opacity * k, alpha: 1)
                        let box = CGRect(x: c.x - rad, y: c.y - rad, width: 2 * rad, height: 2 * rad)
                        if look.square { cap.fill(box) } else { cap.fillEllipse(in: box) }
                    }
                }
            }
            done = max(done, points.count)
        }

        /// The coverage over `box`, held to the opacity.
        func picture(_ box: CGRect) -> CGImage? {
            guard let d = cut(dabs, box) else { return nil }
            if cap == nil, look.opacity >= 1 { return d }
            guard let out = StrokeCoverage.context(box.size, deep: look.deep) else { return nil }
            let full = CGRect(origin: .zero, size: box.size)
            out.interpolationQuality = .none
            if let cap {
                guard let c = cut(cap, box) else { return nil }
                out.draw(d, in: full)
                out.setBlendMode(.multiply)
                out.draw(c, in: full)
            } else {
                out.setAlpha(CGFloat(max(look.opacity, 0)))
                out.draw(d, in: full)
            }
            return out.makeImage()
        }

        /// A copy of `box` from a bitmap of `area`.
        private func cut(_ c: CGContext, _ box: CGRect) -> CGImage? {
            let b = box.intersection(area)
            guard b == box, let data = c.data else { return nil }
            let bytes = c.bitsPerPixel / 8
            let from = data + Int(area.maxY - box.maxY) * c.bytesPerRow + Int(box.minX - area.minX) * bytes
            return CGContext(data: from, width: Int(box.width), height: Int(box.height), bitsPerComponent: c.bitsPerComponent,
                             bytesPerRow: c.bytesPerRow, space: LayerRaster.gray, bitmapInfo: c.bitmapInfo.rawValue)?.makeImage()
        }
    }

    /// A black grey bitmap.
    static func context(_ size: CGSize, deep: Bool) -> CGContext? {
        guard deep else { return LayerRaster.grayContext(Int(size.width), Int(size.height)) }
        let c = CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)), bitsPerComponent: 16, bytesPerRow: 0, space: LayerRaster.gray,
                          bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        c?.setFillColor(gray: 0, alpha: 1)
        c?.fill(CGRect(origin: .zero, size: size))
        return c
    }
}

/// Pictures asked for and not found. One asked for a second time is worth drawing and keeping:
/// what lies under a stroke being painted is wanted for every refresh, but nothing else wants it.
final class WantedTwice: @unchecked Sendable {
    private var asked: [Int] = []
    private let lock = NSLock()

    func again(_ key: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if asked.contains(key) { return true }
        asked.append(key)
        if asked.count > 32 { asked.removeFirst() }
        return false
    }
}
