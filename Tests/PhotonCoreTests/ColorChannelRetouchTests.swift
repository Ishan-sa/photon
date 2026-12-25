import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The retouching tools with one colour channel selected change that channel and nothing else, in
/// every mode that has several.
@Suite struct ColorChannelRetouchTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-ccr-\(UUID().uuidString)")

    /// 200 × 100: a soft scene with a dark spot at 60,50 and a plain light half on the right.
    func document(_ space: DocColorSpace, bits: Int = 8) throws -> (PhotonDocument, DocumentPackage, UUID) {
        let pkg = DocumentPackage(directory: dir.appendingPathComponent("\(UUID().uuidString).photon"))
        var c = DocCanvas(width: 200, height: 100, colorSpace: space); c.bitDepth = bits
        var d = PhotonDocument(canvas: c)
        var l = DocumentLayerOps.makePixelLayer(in: d)
        func fill(_ r: CGRect, _ c: RGB) -> PaintItem { .fill(PaintFill(color: c, area: DocumentSelection.rect(r, canvas: CGSize(width: 200, height: 100)))) }
        if case .paint(var p) = l.content {
            p.items = [fill(CGRect(x: 0, y: 0, width: 200, height: 100), RGB(0.7, 0.5, 0.4)), fill(CGRect(x: 100, y: 0, width: 100, height: 100), RGB(0.4, 0.75, 0.65)),
                       fill(CGRect(x: 54, y: 44, width: 12, height: 12), RGB(0.2, 0.15, 0.3))]
            l.content = .paint(p)
        }
        d.layers = [l]
        try pkg.write(d)
        return (d, pkg, l.id)
    }

    /// The composite's own channels at a point: RGB, CMYK or Lab numbers, 0…1.
    func numbers(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) throws -> [Double] {
        let ch: [ColorChannels] = ColorChannels.each(in: d.canvas.colorSpace)
        let source: (ColorChannels) -> ApplyImage.Channel = { $0 == .black ? .black : $0 == .red ? .red : $0 == .green ? .green : .blue }
        return try ch.map { c in
            let v = try DocumentChannels.values(source(c), in: d, renderer: r)
            return Double(v.pixels[y * v.width + x]) / 255
        }
    }

    static let modes: [(DocColorSpace, ColorChannels, Int)] = [(.sRGB, .green, 1), (.workingCMYK, .green, 1), (.workingCMYK, .black, 3), (.lab, .red, 0)]

    /// `edit` changes channel `n` at `at`, and only it, there and everywhere.
    func check(_ what: String, _ space: DocColorSpace, _ n: Int, at: (Int, Int), min change: Double = 0.02,
               _ edit: (inout PhotonDocument, UUID, DocumentRenderer) throws -> Void) throws {
        let (d, pkg, id) = try document(space), r = DocumentRenderer(package: pkg)
        var e = d
        try edit(&e, id, r)
        for p in [at, (150, 50), (20, 20)] {
            let was = try numbers(d, r, p.0, p.1), now = try numbers(e, r, p.0, p.1)
            for i in was.indices where i != n { #expect(abs(was[i] - now[i]) < 0.012, "\(what) \(space.modeName): channel \(i) at \(p) went \(was[i]) → \(now[i])") }
            if p == at { #expect(abs(was[n] - now[n]) > change, "\(what) \(space.modeName): channel \(n) stayed \(was[n])") }
        }
    }

    @Test(arguments: 0..<4) func onlyThatChannel(_ m: Int) throws {
        let (space, c, n) = Self.modes[m]
        func sp(_ d: PhotonDocument) -> DocumentMaskSpace { DocumentMaskSpace(canvas: d.canvas) }
        for heal in [false, true] {
            try check(heal ? "healing" : "clone", space, n, at: (60, 50)) { d, id, r in
                let l = RetouchTools.target(active: id, channels: c, in: &d)
                let dab = RetouchStroke(heal: heal, stroke: sp(d).stroke([CGPoint(x: 60, y: 50)], diameter: 30, hardness: 0.9), dx: -0.15, dy: 0)
                RetouchTools.update(l, in: &d) { $0.strokes.append(dab) }
                // the next stroke goes on the same layer; one for all channels, or another, doesn't
                #expect(RetouchTools.target(active: l, channels: c, in: &d) == l && d.retouchLayer(active: l, channels: nil) == nil)
                #expect(d.retouchLayer(active: l, channels: c == .red ? .blue : .red) == nil)
            }
        }
        try check("patch", space, n, at: (60, 50)) { d, id, r in
            let o = ContentAwarePatchOp.Options()
            let p = try ContentAwareTools.patch(DocumentSelection.rect(CGRect(x: 48, y: 38, width: 24, height: 24), canvas: d.size), offset: CGPoint(x: -32, y: 0), options: o, in: d, active: id, renderer: r)
            try ContentAwareTools.addPatch(p, options: o, active: id, channels: c, in: &d, package: r.package)
        }
        try check("burn", space, n, at: (60, 50)) { d, id, r in
            let l = d.holding(DodgeBurn.makeLayer(sponge: false, in: d), to: c)
            d.insert(l, above: id)
            #expect(DodgeBurn.isOwnLayer(l, sponge: false, channels: c, in: space) && !DodgeBurn.isOwnLayer(l, sponge: false, channels: nil, in: space))
            PaintOps.append(.stroke(PaintOps.stroke([CGPoint(x: 60, y: 50)], layer: l, in: d, color: .black, diameter: 24, hardness: 0.9, opacity: 0.8, flow: 1, spacing: nil,
                                                    aliased: false, erase: false, clip: nil)), to: l.id, in: &d)
        }
        try check("blur", space, n, at: (54, 50)) { d, id, r in
            var j = PixelBrush.Job(kind: .blur, points: [CGPoint(x: 54, y: 50)], radius: 14)
            j.strength = 100
            var load = PixelBrush.MixerBrushLoad()
            let src = try #require(PixelBrush.source(d, layer: id, sampleAll: false, renderer: r))
            let (img, rect) = try #require(PixelBrush.work(j, source: src, brush: &load))
            var s = PixelBrush.stroke(j, asset: try r.package.addAsset(image: img, format: d.canvas.pixelFormat), rect: rect, layer: d.layer(id)!, in: d, clip: nil)
            s.channels = c
            PaintOps.append(.stroke(s), to: id, in: &d)
        }
        try check("history brush", space, n, at: (60, 50)) { d, id, r in
            var was = d
            was.update(id) { l in if case .paint(var p) = l.content { p.items.removeLast(); l.content = .paint(p) } }
            let a = try DocHistoryBrush.freezeSource(for: .layer(id), current: d, source: was, renderer: r)
            var s = DocHistoryBrush.stroke([CGPoint(x: 60, y: 50)], layer: d.layer(id)!, in: d, source: a, diameter: 20, hardness: 0.9, opacity: 1, flow: 1, spacing: nil, clip: nil)
            s.channels = c
            PaintOps.append(.stroke(s), to: id, in: &d)
        }
    }

    /// Moves channels of the pixel layer by `by`, as the Move tool does.
    static func move(_ c: ColorChannels, _ sel: Mask?, by: CGPoint, bg: RGB = .white, keep: Bool = false, _ d: inout PhotonDocument, _ id: UUID, _ r: DocumentRenderer) throws {
        let l = try DocumentPixelMove.lift(id, selection: sel, rest: keep ? .keep : .cutTo(c.paintColor(bg, in: d.canvas.colorSpace)), channels: c, in: d, renderer: r, package: r.package)
        let f = try #require(DocumentPixelMove.place(l, target: id, offset: by, in: &d, package: r.package))
        #expect(d.layer(f)?.shows(only: c, in: d.canvas.colorSpace) == true)
        try DocumentPixelMove.drop(f, onto: id, channels: c, in: &d, renderer: r, package: r.package)
    }

    @Test(arguments: 0..<4, [8, 16]) func movesOnlyThatChannel(_ m: Int, _ bits: Int) throws {
        let (space, c, n) = Self.modes[m]
        let (d, pkg, id) = try document(space, bits: bits), r = DocumentRenderer(package: pkg)
        let at = [(60, 50), (90, 50), (20, 20), (150, 50)], was = try at.map { try numbers(d, r, $0.0, $0.1) }
        // the dark spot, 30 px to the right: there in that channel, white (or no ink) where it was
        let spot = DocumentSelection.rect(CGRect(x: 54, y: 44, width: 12, height: 12), canvas: d.size)
        var e = d
        try Self.move(c, spot, by: CGPoint(x: 30, y: 0), &e, id, r)
        var now = try at.map { try numbers(e, r, $0.0, $0.1) }
        for p in at.indices { for i in was[p].indices where i != n { #expect(abs(now[p][i] - was[p][i]) < 0.012, "\(space.modeName) channel \(i) at \(at[p]): \(was[p][i]) → \(now[p][i])") } }
        #expect(abs(now[1][n] - was[0][n]) < 0.012 && now[0][n] > 0.98, "\(space.modeName): \(was[0][n]) went to \(now[1][n]), left \(now[0][n])")
        #expect(abs(now[2][n] - was[2][n]) < 0.012 && abs(now[3][n] - was[3][n]) < 0.012)
        // ⌥: it stays there too
        e = d
        try Self.move(c, spot, by: CGPoint(x: 30, y: 0), keep: true, &e, id, r)
        now = try at.map { try numbers(e, r, $0.0, $0.1) }
        #expect(abs(now[1][n] - was[0][n]) < 0.012 && abs(now[0][n] - was[0][n]) < 0.012)
        // without a selection all of it goes, and back again: nothing past the canvas is lost
        e = d
        try Self.move(c, nil, by: CGPoint(x: 30, y: 0), &e, id, r)
        now = try at.map { try numbers(e, r, $0.0, $0.1) }
        #expect(abs(now[1][n] - was[0][n]) < 0.012 && now[2][n] > 0.98 && zip(now[2], was[2]).enumerated().allSatisfy { $0 == n || abs($1.0 - $1.1) < 0.012 })
        try Self.move(c, nil, by: CGPoint(x: -30, y: 0), &e, id, r)
        now = try at.map { try numbers(e, r, $0.0, $0.1) }
        #expect(zip(now, was).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) < 0.012 } }, "\(space.modeName): \(was) → \(now)")
    }

    /// Where the layer is see-through it stays so, and the hole isn't cut through it.
    @Test func aMovedChannelLeavesTheTransparency() throws {
        var (d, pkg, id) = try document(.sRGB)
        d.update(id) { l in if case .paint(var p) = l.content { p.items.removeFirst(); l.content = .paint(p) } }      // nothing left of x = 100 but the spot
        let r = DocumentRenderer(package: pkg)
        func alpha(_ x: Int, _ y: Int) throws -> Float {
            let i = DocumentPixelMove.layerPixels([d.layer(id)!], frame: d.canvasRect, in: d, renderer: r)
            let cg = try #require(r.cgImage(i, format: d.canvas.pixelFormat))
            let p = try #require(PixelPatch(cgImage: cg))
            return p.px[(y * p.width + x) * 4 + 3]
        }
        let solid = try alpha(150, 50)
        try Self.move(.green, DocumentSelection.rect(CGRect(x: 40, y: 30, width: 100, height: 40), canvas: d.size), by: CGPoint(x: 0, y: 20), &d, id, r)
        #expect(try alpha(20, 20) == 0 && alpha(45, 35) == 0 && alpha(60, 50) == solid && alpha(120, 35) == solid)
    }
}
