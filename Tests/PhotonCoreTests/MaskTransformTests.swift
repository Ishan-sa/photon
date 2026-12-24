import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// A whole layer mask moved, turned or distorted by itself.
@Suite struct MaskTransformTests {
    let renderer: DocumentRenderer
    init() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("mask-transform-\(UUID().uuidString).photondoc")
        let p = DocumentPackage(directory: u)
        try FileManager.default.createDirectory(at: p.maskURL("x").deletingLastPathComponent(), withIntermediateDirectories: true)
        renderer = DocumentRenderer(package: p)
    }

    private func document(_ mask: Mask, linked: Bool = false) -> (PhotonDocument, UUID) {
        let canvas = DocCanvas(width: 100, height: 60)
        var l = DocLayer(.paint(PaintContent(width: 100, height: 60, transform: .centred(in: canvas))), name: "L")
        l.mask = LayerMask(mask, linked: linked)
        return (PhotonDocument(canvas: canvas, layers: [l]), l.id)
    }
    private func grey(_ d: PhotonDocument, _ id: UUID) throws -> (Int, Int) -> Int {
        let b = try #require(DocumentChannels.maskPicture(of: id, in: d, width: 100, height: 60, renderer: renderer))
        return { Int(b.pixels[$1 * 100 + $0]) }
    }
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> MaskShape { .path(.rectangle(CGRect(x: x / 100, y: y / 60, width: w / 100, height: h / 60))) }
    /// White with a black box at 10…30 × 10…30, as greys in a file.
    private func painted(outside: Bool) throws -> Mask {
        let m = Mask(base: 1, items: [MaskItem(.subtract, box(10, 10, 20, 20))])
        return try DocumentMasks.mask(DocumentSelection.bitmap(m, width: 100, height: 60, rasters: nil), outside: outside, package: renderer.package)
    }

    @Test func whatLeavesTheCanvasComesBack() throws {
        for m in [Mask(base: 0, items: [MaskItem(.add, box(10, 10, 20, 20))]), try painted(outside: true)] {
            var (d, id) = document(m)
            let before = try grey(d, id), layer = d.layer(id)!.content
            try DocumentMasks.transform(id, by: .translate(-60, 0), in: &d, renderer: renderer)
            let gone = try grey(d, id)
            #expect(gone(5, 20) == before(50, 50) && gone(20, 20) == before(50, 50))
            try DocumentMasks.transform(id, by: .translate(60, 0), in: &d, renderer: renderer)
            let back = try grey(d, id)
            for (x, y) in [(20, 20), (12, 12), (5, 5), (40, 20), (95, 55)] { #expect(back(x, y) == before(x, y), "\(x) \(y)") }
            #expect(d.layer(id)!.content == layer)
        }
    }

    @Test func theEdgesTakeWhatTheMaskHoldsOutside() throws {
        for (white, m) in [(true, try painted(outside: true)), (false, try painted(outside: false)), (true, Mask(base: 1)), (false, Mask(base: 0))] {
            var (d, id) = document(m)
            #expect(DocumentMasks.outside(m) == white)
            try DocumentMasks.transform(id, by: .translate(30, 0), in: &d, renderer: renderer)
            #expect(try grey(d, id)(3, 50) == (white ? 255 : 0))
        }
    }

    /// Turned, scaled and in perspective: white stays white right across where the canvas's edge was.
    @Test func noSeam() throws {
        let turn = Matrix3.translate(50, 30) * Matrix3([cos(0.5), -sin(0.5), 0, sin(0.5), cos(0.5), 0, 0, 0, 1]) * Matrix3.translate(-50, -30)
        let small = Matrix3.translate(20.5, 10.5) * Matrix3.scale(0.5, 0.5), bent = Matrix3([0.8, 0, 5, 0, 0.8, 5, 0.002, 0, 1])
        var edited = try painted(outside: true)
        do {     // an edit by a tool leaves the greys in a hole
            var (d, id) = document(edited)
            try DocumentChannels.onMask(of: id, in: &d, renderer: renderer) { try DocumentChannels.invert($0, selection: Mask(base: 0, items: [MaskItem(.add, box(80, 40, 10, 10))]), in: &$1, package: renderer.package) }
            edited = d.layer(id)!.mask!.mask
            #expect(DocumentMasks.outside(edited))
        }
        for m in [try painted(outside: true), edited] {
            for (k, H) in [turn, small, bent].enumerated() {
                var (d, id) = document(m)
                try DocumentMasks.transform(id, by: H, in: &d, renderer: renderer)
                let v = try grey(d, id)
                // nothing in between except round the boxes
                let boxes = [CGRect(x: 7, y: 7, width: 26, height: 26), CGRect(x: 77, y: 37, width: 16, height: 16)].map { r -> CGRect in
                    let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].compactMap { H.map($0) }
                    return CGRect(x: c.map(\.x).min()!, y: c.map(\.y).min()!, width: c.map(\.x).max()! - c.map(\.x).min()!, height: c.map(\.y).max()! - c.map(\.y).min()!).insetBy(dx: -1, dy: -1)
                }
                var worst = 255
                for y in 0..<60 { for x in 0..<100 where !boxes.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { worst = min(worst, v(x, y)) } }
                #expect(worst >= 253, "map \(k): \(worst)")
                let c = try #require(H.map(CGPoint(x: 20, y: 20)))
                #expect(v(Int(c.x), Int(c.y)) < 3, "map \(k)")
            }
        }
    }

    /// The History Brush on a mask: under the stroke the mask of the earlier state, at the stroke's opacity.
    @Test func theHistoryBrushPaintsAMaskBack() throws {
        let (earlier, id) = document(Mask(base: 1, items: [MaskItem(.subtract, box(40, 0, 20, 60))]))
        var d = earlier
        d.update(id) { $0.mask?.mask = Mask(base: 1) }
        func brush(_ opacity: Double, from: PhotonDocument, clip: Mask? = nil) throws -> (Int, Int) -> Int {
            var out = d
            let canvas = DocLayer(.paint(PaintContent(width: 100, height: 60, transform: .centred(in: d.canvas))))
            let s = DocHistoryBrush.stroke([CGPoint(x: 20, y: 30), CGPoint(x: 80, y: 30)], layer: canvas, in: d, source: "earlier", diameter: 20, hardness: 1,
                                           opacity: opacity, flow: 1, spacing: nil, clip: clip)
            try DocumentChannels.onMask(of: id, in: &out, renderer: renderer) { try DocumentChannels.historyBrush(s, from: from, on: $0, in: &$1, renderer: renderer) }
            return try grey(out, id)
        }
        let whole = try brush(1, from: earlier)
        #expect(whole(50, 30) == 0 && whole(30, 30) == 255 && whole(50, 50) == 255)
        let half = try brush(0.5, from: earlier)
        #expect(abs(half(50, 30) - 128) <= 2 && half(30, 30) == 255)
        let part = try brush(1, from: earlier, clip: Mask(base: 0, items: [MaskItem(.add, box(0, 0, 50, 60))]))
        #expect(part(45, 30) == 0 && part(55, 30) == 255)
        var bare = earlier, small = earlier
        bare.update(id) { $0.mask = nil }
        small.canvas = DocCanvas(width: 50, height: 60)
        #expect(throws: DocHistoryBrush.Refusal.noCorrespondingChannel) { try brush(1, from: bare) }
        #expect(throws: DocHistoryBrush.Refusal.canvasChanged) { try brush(1, from: small) }
    }

    /// A Gradient tool mask goes on past the canvas, so turned or made smaller its white end stays white.
    @Test func aGradientGoesOnPastTheCanvas() throws {
        let turn = Matrix3([cos(0.6), -sin(0.6), 0, sin(0.6), cos(0.6), 0, 0, 0, 1])
        // turned and half the size; then narrower and slanted, where its lines aren't at right angles to it
        for m in [turn * Matrix3.scale(0.5, 0.5), Matrix3([0.5, 0.4, 0, 0, 0.7, 0, 0, 0, 1]) * turn] {
        let H = Matrix3.translate(50, 30) * m * Matrix3.translate(-50, -30)
        var (d, id) = document(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0.3, y1: 0.5, x2: 0.7, y2: 0.5))]))
        let before = try grey(d, id), white = before(95, 30) > 128 ? 95 : 5
        try DocumentMasks.transform(id, by: H, in: &d, renderer: renderer)
        let v = try grey(d, id)
        for (x, y) in [(50, 30), (42, 38), (60, 20), (45, 15)] {
            let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), q = try #require(H.map(p))
            let at = CGPoint(x: q.x - 0.5, y: q.y - 0.5)
            #expect(abs(v(Int(at.x.rounded()), Int(at.y.rounded())) - before(x, y)) <= 10, "\(x) \(y)")
        }
        // far out on the white side, where nothing of the old canvas reaches
        let far = white == 95 ? (92, 55) : (8, 5)
        #expect(v(far.0, far.1) >= 253, "\(v(far.0, far.1))")
        }
    }

    @Test func aLinkedMaskFeatherAndDensity() throws {
        var (d, id) = document(Mask(base: 0, items: [MaskItem(.add, box(10, 10, 20, 20))]), linked: true)
        d.update(id) { l in
            var t = l.content.transform!; t.scaleX = 0.5; t.scaleY = 0.5; l.content.transform = t
            l.mask?.feather = 3; l.mask?.mask.density = 0.6
        }
        let b = try #require(DocumentChannels.maskBounds(of: id, in: d, renderer: renderer))
        try DocumentMasks.transform(id, by: .translate(20, 5), in: &d, renderer: renderer)
        let c = try #require(DocumentChannels.maskBounds(of: id, in: d, renderer: renderer))
        #expect(abs(c.minX - b.minX - 20) <= 1 && abs(c.minY - b.minY - 5) <= 1 && abs(c.width - b.width) <= 1)
        let m = try #require(d.layer(id)?.mask)
        #expect(m.linked && m.feather == 3 && m.mask.density == 0.6)
        d.update(id) { $0.locks.all = true }
        #expect(throws: (any Error).self) { try DocumentMasks.transform(id, by: .translate(1, 0), in: &d, renderer: renderer) }
    }

    @Test func bounds() throws {
        let (d, id) = document(try painted(outside: true))
        #expect(DocumentChannels.maskBounds(of: id, in: d, renderer: renderer) == CGRect(x: 10, y: 10, width: 20, height: 20))
        let (e, other) = document(Mask(base: 1))
        #expect(DocumentChannels.maskBounds(of: other, in: e, renderer: renderer) == nil)
    }
}
