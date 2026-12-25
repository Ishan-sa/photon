import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Split Warp: the patch grid, exact splits, removing them, the file, and rendering with seams
/// that don't show.
struct SplitWarpTests {
    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-9) -> Bool { abs(a.x - b.x) <= tol && abs(a.y - b.y) <= tol }

    /// A bent single patch to split.
    var bent: WarpMesh { WarpMesh(WarpPatch.identity.moving(point: 15, by: CGPoint(x: 0.3, y: 0.2)).moving(point: 5, by: CGPoint(x: -0.1, y: 0.15))) }

    @Test func splittingKeepsTheShapeExactly() {
        let m = bent
        let s = m.splitting(u: 0.4).splitting(v: 0.7).splitting(u: 0.8)
        #expect(s.columns == 3 && s.rows == 2 && s.width == 10 && s.height == 7)
        #expect(s.us == [0, 0.4, 0.8, 1] && s.vs == [0, 0.7, 1])
        for (u, v) in [(0.1, 0.1), (0.39, 0.69), (0.41, 0.71), (0.5, 0.95), (0.99, 0.2), (0.8, 0.7), (0, 1)] {
            #expect(close(s.point(u, v), m.point(u, v), 1e-9), "\(u),\(v)")
        }
        // a split on an existing line, or at the edge, does nothing
        #expect(s.splitting(u: 0.4) == s && s.splitting(u: 0) == s)
        // removing the splits gives the original back
        let back = s.removingColumnSplit(2).removingRowSplit(1).removingColumnSplit(1)
        #expect(back.columns == 1 && back.rows == 1)
        for (a, b) in zip(back.p, m.p) { #expect(close(a, b, 1e-9)) }
        #expect(s.removingSplits().p.count == 16)
    }

    @Test func regriddingKeepsABentShape() {
        let g = WarpMesh.grid(columns: 3, rows: 3).bending(at: 0.5, 0.5, by: CGPoint(x: 0.05, y: 0.08))
        let r = g.regridded(columns: 4, rows: 4)
        #expect(r.columns == 4 && r.rows == 4 && !r.isIdentity(1e-6))
        for (u, v) in [(0.5, 0.5), (0.4, 0.6), (0.25, 0.75), (0.1, 0.1)] {
            #expect(close(r.point(u, v), g.point(u, v), 0.01), "\(u),\(v)")
        }
        #expect(WarpMesh.grid(columns: 2, rows: 2).regridded(columns: 5, rows: 5) == WarpMesh.grid(columns: 5, rows: 5))
    }

    @Test func gridAndRoles() {
        let g = WarpMesh.grid(columns: 3, rows: 3)
        #expect(g.columns == 3 && g.rows == 3 && g.isIdentity(1e-12))
        #expect(close(g.point(0.37, 0.81), CGPoint(x: 0.37, y: 0.81), 1e-12))
        #expect(g.role(0) == .anchor && g.role(3) == .anchor && g.role(1) == .handle && g.role(g.width + 1) == .inner)
        // an anchor in the middle carries four handles
        let k = 3 * g.width + 3
        #expect(g.handles(ofAnchor: k).count == 4)
        let moved = g.moving(point: k, by: CGPoint(x: 0.05, y: 0))
        #expect(close(moved.point(1.0 / 3, 1.0 / 3), CGPoint(x: 1.0 / 3 + 0.05, y: 1.0 / 3), 1e-12))
        // only that anchor's patches change
        #expect(close(moved.point(0.9, 0.9), CGPoint(x: 0.9, y: 0.9), 1e-12))
        // the surface drag moves the spot exactly
        let b = g.bending(at: 0.5, 0.5, by: CGPoint(x: 0.02, y: -0.03))
        #expect(close(b.point(0.5, 0.5), CGPoint(x: 0.52, y: 0.47), 1e-12))
    }

    @Test func inverseFindsTheRightPatch() {
        let s = bent.splitting(u: 0.4, v: 0.7)
        for (u, v) in [(0.2, 0.3), (0.45, 0.72), (0.9, 0.9), (0.39, 0.1)] {
            let q = s.point(u, v)
            let uv = s.inverse(q)
            #expect(uv.map { close($0, CGPoint(x: u, y: v), 1e-6) } == true, "\(u),\(v) → \(String(describing: uv))")
        }
        #expect(s.splitLine(near: s.point(0.4, 0.5), tolerance: 0.01).map { $0.vertical && $0.index == 1 } == true)
        #expect(s.splitLine(near: s.point(0.2, 0.7), tolerance: 0.01).map { !$0.vertical && $0.index == 1 } == true)
    }

    @Test func layerWarpStoresTheGrid() throws {
        let mesh = bent.splitting(u: 0.5).splitting(v: 0.25)
        let w = LayerWarp(custom: mesh)
        #expect(w.isSplit && w.columns == [0.5] && w.rows == [0.25] && w.points?.count == 7 * 7 * 2)
        #expect(w.mesh(content: CGSize(width: 10, height: 10)) == mesh)
        #expect(w.summary == "custom split 2×2")
        let back = try JSONDecoder().decode(LayerWarp.self, from: JSONEncoder().encode(w))
        #expect(back == w)
        // splits whose points don't fit: the flat split grid
        let odd = LayerWarp(style: .custom, points: [1, 2, 3], columns: [0.5])
        #expect(odd.isSplit && odd.isIdentity)
        // an old file (16 points, no splits) still loads
        #expect(!LayerWarp(custom: WarpPatch.identity).isSplit)
        // the flat split grid is no warp at all
        #expect(LayerWarp(custom: WarpMesh.grid(columns: 4, rows: 4)).isIdentity)
    }

    @Test func aSplitWarpRendersWithoutSeams() throws {
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("SplitWarp.photon", isDirectory: true))
        try p.ensureFolders()
        let r = DocumentRenderer(package: p)
        let id = try p.addAsset(image: TestImages.cgImage(100, 100) { _, _ in (255, 0, 0) }, format: .legacy)
        // a 3×3 grid with its middle anchor pulled: only the middle bends
        let g = WarpMesh.grid(columns: 3, rows: 3)
        let mesh = g.moving(point: 3 * g.width + 3, by: CGPoint(x: 0.08, y: 0.05))
        let t = LayerTransform(x: 150, y: 150, warp: LayerWarp(custom: mesh))
        let doc = PhotonDocument(canvas: DocCanvas(width: 300, height: 300),
                                 layers: [DocLayer(.image(ImageContent(assetID: id, pixelWidth: 100, pixelHeight: 100, transform: t)))])
        let px = TestImages.pixels(r.render(doc, scale: 1))
        func a(_ x: Int, _ y: Int) -> Float { px.p[(y * px.w + x) * 4 + 3] }
        // inside the box everything is covered (no gaps or doubled seams along the split lines)
        var low = 0, high = 0
        for y in 104...196 { for x in 104...196 { let v = a(x, y); if v < 0.98 { low += 1 }; if v > 1.02 { high += 1 } } }
        #expect(low == 0 && high == 0, "gaps \(low), doubled \(high)")
        #expect(a(96, 150) < 0.02 && a(204, 150) < 0.02)
        // the mask space works through the grid
        let l = doc.layers[0]
        let space = DocumentMaskSpace(layer: l, canvas: doc.canvas)
        let q = t.toCanvas(CGPoint(x: 37, y: 41), content: CGSize(width: 100, height: 100))
        #expect(close(space.normalised(q), CGPoint(x: 0.37, y: 0.41), 1e-5))
    }

    /// A mask drawn on the canvas and taken into a split-warped layer: each patch reads its own part.
    @Test func aCanvasMaskIsReadThroughEveryPatch() {
        let size = CGSize(width: 300, height: 60), rect = CGRect(origin: .zero, size: size)
        let ramp = PanoMerge.maskImage((0..<(300 * 60)).map { Float($0 % 300) / 300 }, w: 300, h: 60, to: size)
        let out = MergePixels(DocPatchWarp.pull(ramp, mesh: WarpMesh.grid(columns: 3, rows: 2).scaled(to: size), destToUV: CGAffineTransform(scaleX: 1 / 300, y: 1 / 60),
                                                contentToSource: .identity, extent: rect))
        var worst: Float = 0
        for y in 2..<58 { for x in 2..<298 { worst = max(worst, abs(out.px[(y * 300 + x) * 4] - Float(x) / 300)) } }
        #expect(worst < 1.5 / 300, "\(worst * 300) px off")
    }
}
