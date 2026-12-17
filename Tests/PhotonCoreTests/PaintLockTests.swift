import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Lock Transparent Pixels (Preserve Transparency) for every way of painting a paint layer, the
/// Eraser's Block tip and pen pressure on opacity and flow. Rasters are checked straight out of
/// `PaintRaster` (8-bit premultiplied RGBA), so the numbers are exact.
struct PaintLockTests {
    static let n = 40
    let canvas = DocCanvas(width: 40, height: 40)

    /// A 40×40 layer: opaque red on the left half (x < 20), red at half alpha in x 20…23, the rest
    /// transparent. Returns the pixels after drawing `items` on it, (r, g, b, a) premultiplied,
    /// top-left origin.
    func raster(_ items: [PaintItem], base: Bool = true, source: CGImage? = nil) -> (Int, Int) -> (Int, Int, Int, Int) {
        let ctx = LayerRaster.rgbaContext(Self.n, Self.n)!
        if base {
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
            ctx.fill(CGRect(x: 20, y: 0, width: 4, height: 40))
        }
        let white = TestImages.cgImage(Self.n, Self.n) { _, _ in (255, 255, 255) }
        let gray = LayerRaster.grayContext(Self.n, Self.n)!
        gray.draw(white, in: CGRect(x: 0, y: 0, width: Self.n, height: Self.n))
        let m = gray.makeImage()!
        PaintRaster.draw(items, in: ctx, w: Self.n, h: Self.n, source: { _ in source }, mask: { _ in m })
        let row = ctx.bytesPerRow
        let bytes = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: row * Self.n))
        return { x, y in
            let i = y * row + x * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
        }
    }

    let across = BrushStroke(points: [CurvePoint(0.02, 0.5), CurvePoint(0.98, 0.5)], size: 0.25, hardness: 1)

    func near(_ a: Int, _ b: Int, _ tol: Int = 2) -> Bool { abs(a - b) <= tol }

    func layer(locked: Bool) -> DocLayer {
        var l = DocLayer(.paint(PaintContent(width: 40, height: 40, transform: .centred(in: canvas))), name: "P")
        l.locks.transparency = locked
        return l
    }

    // MARK: Brush, Pencil

    @Test func lockedBrushPaintsOnlyWherePixelsAreAndKeepsAlpha() {
        let blue = PaintStroke(stroke: across, color: RGB(0, 0, 1), preserveAlpha: true)
        let px = raster([.stroke(blue)])
        #expect(px(5, 20) == (0, 0, 255, 255))
        #expect(px(30, 20) == (0, 0, 0, 0), "transparent stays transparent: \(px(30, 20))")
        let half = px(21, 20)
        #expect(near(half.3, 128) && near(half.2, 128) && half.0 <= 1, "half-alpha pixel keeps its alpha: \(half)")
        // without the lock the transparent part is painted
        let free = raster([.stroke(PaintStroke(stroke: across, color: RGB(0, 0, 1)))])
        #expect(free(30, 20) == (0, 0, 255, 255))
    }

    @Test func lockedStrokeAtHalfOpacityMixesColourOnly() {
        var b = across; b.opacity = 0.5
        let px = raster([.stroke(PaintStroke(stroke: b, color: RGB(0, 0, 1), preserveAlpha: true))])
        let p = px(5, 20)
        #expect(p.3 == 255 && near(p.0, 128) && near(p.2, 128), "\(p)")
        #expect(px(30, 20).3 == 0)
    }

    @Test func lockedBlendModeStrokeKeepsAlpha() {
        // Multiply: red × blue = black where there are pixels; Screen: magenta. Transparent stays.
        let mul = raster([.stroke(PaintStroke(stroke: across, color: RGB(0, 0, 1), mode: .multiply, preserveAlpha: true))])
        #expect(mul(5, 20) == (0, 0, 0, 255), "\(mul(5, 20))")
        #expect(mul(30, 20).3 == 0)
        #expect(near(mul(21, 20).3, 128))
        let hue = raster([.stroke(PaintStroke(stroke: across, color: RGB(0, 0, 1), mode: .hue, preserveAlpha: true))])
        #expect(hue(5, 20).3 == 255 && hue(30, 20).3 == 0 && near(hue(21, 20).3, 128), "\(hue(21, 20))")
    }

    @Test func behindAndEraseDoNothingUnderTheLock() {
        let behind = raster([.stroke(PaintStroke(stroke: across, color: RGB(0, 0, 1), behind: true, preserveAlpha: true))])
        #expect(behind(30, 20).3 == 0 && behind(5, 20) == (255, 0, 0, 255))
        let erase = raster([.stroke(PaintStroke(stroke: across, color: .black, erase: true, preserveAlpha: true))])
        #expect(erase(5, 20) == (255, 0, 0, 255))
    }

    @Test func paintOpsFollowsTheLayersLock() {
        let d = PhotonDocument(canvas: canvas, layers: [layer(locked: true)])
        let s = PaintOps.stroke([CGPoint(x: 1, y: 20), CGPoint(x: 39, y: 20)], layer: d.layers[0], in: d, color: RGB(0, 1, 0),
                                diameter: 8, hardness: 1, opacity: 1, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil)
        #expect(s.preserveAlpha == true)
        let g = PaintOps.gradient(GradientFill(), from: .zero, to: CGPoint(x: 40, y: 0), layer: d.layers[0], in: d, opacity: 1, area: nil)
        #expect(g.preserveAlpha == true)
        let free = PhotonDocument(canvas: canvas, layers: [layer(locked: false)])
        let u = PaintOps.stroke([CGPoint(x: 1, y: 20)], layer: free.layers[0], in: free, color: .black, diameter: 8, hardness: 1,
                                opacity: 1, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil)
        #expect(u.preserveAlpha == nil)
    }

    // MARK: Eraser

    @Test func lockedEraserPaintsTheBackgroundColour() {
        let d = PhotonDocument(canvas: canvas, layers: [layer(locked: true)])
        let s = PaintOps.stroke([CGPoint(x: 1, y: 20), CGPoint(x: 39, y: 20)], layer: d.layers[0], in: d, color: RGB(1, 1, 1),
                                diameter: 10, hardness: 1, opacity: 1, flow: 1, spacing: nil, aliased: false, erase: true, clip: nil,
                                mode: .multiply)
        #expect(!s.erase && s.color == RGB(1, 1, 1) && s.preserveAlpha == true && s.mode == nil)
        let px = raster([.stroke(s)])
        #expect(px(5, 20) == (255, 255, 255, 255), "background colour, not a hole: \(px(5, 20))")
        #expect(px(30, 20).3 == 0)
        #expect(near(px(21, 20).3, 128))
    }

    @Test func blockEraserIsAHardSquare() {
        let d = PhotonDocument(canvas: canvas, layers: [layer(locked: false)])
        let s = PaintOps.stroke([CGPoint(x: 20, y: 20)], layer: d.layers[0], in: d, color: .black, diameter: 10, hardness: 0.2,
                                opacity: 0.3, flow: 0.4, spacing: nil, aliased: false, erase: true, clip: nil, square: true)
        #expect(s.square == true && s.aliased && s.stroke.opacity == 1 && s.stroke.flow == 1 && s.stroke.hardness == 1)
        let fill = PaintItem.fill(PaintFill(color: .black, area: Mask()))
        let px = raster([fill, .stroke(s)], base: false)
        #expect(px(20, 20).3 == 0 && px(15, 15).3 == 0 && px(24, 24).3 == 0, "a square's corners go too: \(px(15, 15)) \(px(24, 24))")
        #expect(px(26, 20).3 == 255 && px(20, 13).3 == 255)
        let alphas = (0..<40).flatMap { y in (0..<40).map { px($0, y).3 } }
        #expect(alphas.allSatisfy { $0 == 0 || $0 == 255 }, "hard edges")
        // a round brush eraser of the same size leaves the corner
        var round = s; round.square = nil
        #expect(raster([fill, .stroke(round)], base: false)(15, 15).3 == 255)
    }

    @Test func eraserModesRoundTrip() throws {
        var s = PaintStroke(stroke: across, color: .black, erase: true, aliased: true, square: true)
        s.preserveAlpha = true
        let back = try JSONDecoder().decode(PaintStroke.self, from: JSONEncoder().encode(s))
        #expect(back == s && back.square == true && back.preserveAlpha == true)
        // older strokes read without the new fields
        let old = #"{"stroke": {"points": [{"x": 0.1, "y": 0.5}], "size": 0.2, "hardness": 1, "flow": 1, "opacity": 1}, "color": {"r": 0, "g": 0, "b": 0}}"#
        let o = try JSONDecoder().decode(PaintStroke.self, from: Data(old.utf8))
        #expect(o.square == nil && o.preserveAlpha == nil && o.pressureControls == [])
    }

    // MARK: Gradient, fills, bucket

    @Test func lockedGradientKeepsAlpha() {
        var g = GradientFill(); g.stops = [GradientStop(0, RGB(0, 1, 0)), GradientStop(1, RGB(0, 1, 0))]
        let item = PaintGradient(gradient: g, from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 1, y: 0.5), opacity: 1, preserveAlpha: true)
        let px = raster([.gradient(item)])
        #expect(px(5, 20) == (0, 255, 0, 255), "\(px(5, 20))")
        #expect(px(30, 20).3 == 0)
        #expect(near(px(21, 20).3, 128) && near(px(21, 20).1, 128))
        // the diamond style draws in its own transparency layer: still kept
        g.style = .diamond
        let dia = raster([.gradient(PaintGradient(gradient: g, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 1, y: 0.5), preserveAlpha: true))])
        #expect(dia(30, 20).3 == 0 && dia(5, 20).3 == 255)
    }

    @Test func lockedFillAtHalfOpacity() {
        let px = raster([.fill(PaintFill(color: RGB(0, 1, 0), area: Mask(), opacity: 0.5, preserveAlpha: true))])
        let p = px(5, 20)
        #expect(p.3 == 255 && near(p.0, 128) && near(p.1, 128) && p.2 == 0, "colour lerps, alpha stays: \(p)")
        #expect(px(30, 20) == (0, 0, 0, 0))
        #expect(near(px(21, 20).3, 128))
    }

    @Test func lockedHistoryBrushBringsColoursBackNotTransparency() {
        let green = TestImages.cgImage(Self.n, Self.n) { _, _ in (0, 255, 0) }
        let s = PaintStroke(stroke: across, color: .black, sourceAssetID: "src", preserveAlpha: true)
        let px = raster([.stroke(s)], source: green)
        #expect(px(5, 20) == (0, 255, 0, 255))
        #expect(px(30, 20).3 == 0)
        #expect(near(px(21, 20).3, 128) && near(px(21, 20).1, 128))
    }

    @Test func paintFillFollowsTheLockAndTheCheckbox() throws {
        let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Lock.photon", isDirectory: true))
        try pkg.ensureFolders()
        var d = PhotonDocument(canvas: canvas, layers: [layer(locked: true)])
        let id = d.layers[0].id
        _ = try DocumentSelection.paintFill(DocumentSelection.all, color: .black, opacity: 1, layer: id, in: &d, package: pkg)
        guard case .paint(let p) = d.layers[0].content, case .fill(let f) = p.items.last else { Issue.record("no fill"); return }
        #expect(f.preserveAlpha == true)
        var e = PhotonDocument(canvas: canvas, layers: [layer(locked: false)])
        _ = try DocumentSelection.paintFill(DocumentSelection.all, color: .black, opacity: 1, layer: e.layers[0].id, in: &e, package: pkg)
        _ = try DocumentSelection.paintFill(DocumentSelection.all, color: .black, opacity: 1, layer: e.layers[0].id, in: &e, package: pkg,
                                            preserveTransparency: true)
        guard case .paint(let q) = e.layers[0].content, case .fill(let a) = q.items[0], case .fill(let b) = q.items[1] else { Issue.record("no fills"); return }
        #expect(a.preserveAlpha == nil && b.preserveAlpha == true)
        #expect(try JSONDecoder().decode(PaintFill.self, from: JSONEncoder().encode(b)) == b)
    }

    @Test func paintBucketOnALockedLayerLeavesTransparencyAlone() throws {
        let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Bucket.photon", isDirectory: true))
        try pkg.ensureFolders()
        let renderer = DocumentRenderer(package: pkg)
        // a red stroke on a locked layer; the bucket clicked on the red fills it blue, nowhere else
        var l = layer(locked: true)
        guard case .paint(var pc) = l.content else { return }
        pc.items = [.stroke(PaintStroke(stroke: across, color: RGB(1, 0, 0)))]
        l.content = .paint(pc)
        var d = PhotonDocument(canvas: canvas, layers: [l])
        let filled = try PaintBucket.fill(at: CGPoint(x: 20, y: 20), color: RGB(0, 0, 1), opacity: 1, layer: l.id, selection: nil,
                                          options: .init(tolerance: 255, contiguous: false), in: &d, renderer: renderer, package: pkg)
        #expect(filled == l.id)
        let out = renderer.render(d, scale: 1)
        let p = TestImages.pixels(out)
        func alpha(_ x: Int, _ y: Int) -> Float { p.p[(y * p.w + x) * 4 + 3] }
        func blue(_ x: Int, _ y: Int) -> Float { p.p[(y * p.w + x) * 4 + 2] }
        #expect(alpha(20, 2) == 0, "tolerance 255 selects everything, but the transparent part stays")
        #expect(alpha(20, 20) > 0.99 && blue(20, 20) > 0.9)
    }

    // MARK: Pen pressure

    @Test func pressureControlsOpacity() {
        // light pressure, opacity on: a fainter stroke of the same width
        var s = PaintStroke(stroke: across, color: .black, pressures: [0.25, 0.25], pressure: .opacity)
        let light = raster([.stroke(s)], base: false)
        #expect(near(light(20, 20).3, 64, 3), "opacity × pressure: \(light(20, 20))")
        #expect(light(20, 17).3 > 0 && near(light(20, 17).3, light(20, 20).3, 3), "size unchanged")
        // full pressure: full opacity
        s.pressures = [1, 1]
        #expect(raster([.stroke(s)], base: false)(20, 20).3 == 255)
        // a ramp gets more opaque along the stroke
        s.pressures = [0.2, 1]
        let ramp = raster([.stroke(s)], base: false)
        #expect(ramp(5, 20).3 < ramp(20, 20).3 && ramp(20, 20).3 < ramp(36, 20).3, "\(ramp(5, 20)) \(ramp(20, 20)) \(ramp(36, 20))")
        // on size: thin, full opacity
        s.pressures = [0.25, 0.25]
        s.pressureControls = .size
        let thin = raster([.stroke(s)], base: false)
        #expect(thin(20, 20).3 == 255 && thin(20, 17).3 == 0)
    }

    @Test func pressureControlsFlow() {
        // one dab at half pressure, flow on: half the paint
        let dab = BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.25, hardness: 1)
        let s = PaintStroke(stroke: dab, color: .black, pressures: [0.5], pressure: .flow)
        #expect(near(raster([.stroke(s)], base: false)(20, 20).3, 128, 3))
        #expect(PenPressure(parsing: "opacity,flow") == [.opacity, .flow] && PenPressure(parsing: "none") == [] && PenPressure(parsing: "x") == nil)
    }

    @Test func pressureSettingsRoundTrip() throws {
        let s = PaintStroke(stroke: across, color: .black, pressures: [0.3, 0.9], pressure: [.opacity, .flow])
        #expect(s.pressureSize == false && s.pressureOpacity == true && s.pressureFlow == true)
        let back = try JSONDecoder().decode(PaintStroke.self, from: JSONEncoder().encode(s))
        #expect(back.pressureControls == [.opacity, .flow])
        // strokes saved before kept pressure for size
        let legacy = PaintStroke(stroke: across, color: .black, pressures: [0.3, 0.9])
        #expect(legacy.pressureControls == .size)
    }
}
