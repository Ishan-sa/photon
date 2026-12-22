import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The canvas's outermost pixels are the same whatever else is being drawn at that moment, and
/// however much was drawn before (Core Image takes up pictures differently after some hundred of
/// them: see `TurnedPicture`).
struct CanvasEdgeTests {
    /// Documents whose layers are enlarged, turned and run past the canvas, with what reads a
    /// layer more than once: masks, effects, filters, clipping, blend modes.
    static func documents(_ zoo: ComposeZoo) throws -> [PhotonDocument] {
        var out: [PhotonDocument] = []
        for (i, scale) in [1.7, 2.6, 3.3, 5.1].enumerated() {
            for kind in 0..<6 {
                var l = i % 2 == 0 ? try zoo.photo() : try zoo.pixels()
                l.content.transform?.scaleX = scale; l.content.transform?.scaleY = scale * 0.93
                l.content.transform?.x = 30.3 + Double(kind); l.content.transform?.y = 21.7
                if kind == 1 { l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 1, y2: 0.6))])) }
                if kind == 2 { l.styles = [.innerShadow(StyleShadow())] }
                if kind == 3 { l.filters = [SmartFilter(.gaussianBlur)] }
                if kind == 4 { l.content.transform?.rotation = 7 }
                var layers = [l]
                if kind == 5 { var c = try zoo.pixels(); c.clipped = true; c.blend = .overlay; c.content.transform?.scaleX = 4; c.content.transform?.scaleY = 4; layers.append(c) }
                if kind % 2 == 0 { var a = Curves(); a.rgb = [CurvePoint(0, 10), CurvePoint(100, 140), CurvePoint(255, 250)]; layers.append(DocLayer(.adjustment(.curves(a)))) }
                out.append(zoo.document(layers))
            }
        }
        return out
    }

    static var rounds: Int { ProcessInfo.processInfo.environment["PHOTON_EDGE_ROUNDS"].flatMap(Int.init) ?? 6 }

    @Test func theCanvassEdgeIsTheSameWhateverElseIsDrawn() throws {
        for format in [ComposeZoo.formats[0], ComposeZoo.formats[3]] {
            let zoo = try ComposeZoo(format)
            let docs = try Self.documents(zoo)
            let alone = docs.map { ZooPixels.shown($0, DocumentRenderer(package: zoo.package)) }
            let again = docs.map { ZooPixels.shown($0, DocumentRenderer(package: zoo.package)) }
            for i in docs.indices { #expect(ZooPixels.worst(alone[i], again[i]) < 0.6, "document \(i), alone twice: \(ZooPixels.worst(alone[i], again[i]))") }
            for round in 0..<Self.rounds {
                let lock = NSLock(); nonisolated(unsafe) var got: [Int: [Float]] = [:]
                DispatchQueue.concurrentPerform(iterations: docs.count) { i in
                    let p = ZooPixels.shown(docs[i], DocumentRenderer(package: zoo.package))
                    lock.lock(); got[i] = p; lock.unlock()
                }
                for i in docs.indices {
                    let d = ZooPixels.worst(alone[i], got[i]!)
                    #expect(d < 0.6, "document \(i) in round \(round): \(d), at \(Self.wherever(alone[i], got[i]!, docs[i].canvas.width))")
                }
            }
        }
    }

    static func wherever(_ a: [Float], _ b: [Float], _ w: Int) -> String {
        let off = Set(a.indices.filter { abs(a[$0] - b[$0]) * 255 > 0.6 }.map { $0 / 4 })
        let xs = off.map { $0 % w }, ys = off.map { $0 / w }
        return "\(off.count) px, x \(xs.min() ?? -1)…\(xs.max() ?? -1), y \(ys.min() ?? -1)…\(ys.max() ?? -1)"
    }

    /// An enlarged picture of noise, turned or upright, is what bilinear sampling by hand makes of it, to its last pixel.
    @Test(arguments: [0.21, 0]) func aTurnedPictureIsExactToTheEdge(_ angle: Double) {
        let W = 400, H = 300, canvas = CGRect(x: 0, y: 0, width: 72, height: 48)
        var seed: UInt64 = 9
        func next() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
        for _ in 0..<20 {
            let red = (0..<(W * H)).map { _ in Float16(next()) }
            let px: [Float16] = red.flatMap { v -> [Float16] in [v, 0, 0, 1] }
            let img = CIImage(bitmapData: px.withUnsafeBytes { Data($0) }, bytesPerRow: W * 8, size: CGSize(width: W, height: H), format: .RGBAh, colorSpace: nil)
            let m = CGAffineTransform(translationX: -200, y: -150).concatenating(CGAffineTransform(rotationAngle: angle == 0 ? 0 : angle + Double(next()) * 0.1))
                .concatenating(CGAffineTransform(scaleX: 3.3, y: 3.1)).concatenating(CGAffineTransform(translationX: 35.3 + Double(next()), y: 26.3))
            var b = [Float](repeating: 0, count: 72 * 48 * 4)
            DocumentRenderer.context.render(TurnedPicture.place(img, m, extent: canvas), toBitmap: &b, rowBytes: 72 * 16, bounds: canvas, format: .RGBAf, colorSpace: nil)
            let n = m.inverted()
            var worst: Float = 0
            for y in 0..<48 { for x in 0..<72 {
                let q = CGPoint(x: Double(x) + 0.5, y: 47.5 - Double(y)).applying(n)
                let sx = Float(q.x) - 0.5, sy = Float(q.y) - 0.5, i = Int(sx.rounded(.down)), j = Int(sy.rounded(.down)), fx = sx - Float(i), fy = sy - Float(j)
                func at(_ x: Int, _ y: Int) -> Float { Float(red[(H - 1 - y) * W + x]) }
                let want = (at(i, j) * (1 - fx) + at(i + 1, j) * fx) * (1 - fy) + (at(i, j + 1) * (1 - fx) + at(i + 1, j + 1) * fx) * fy
                worst = max(worst, abs(want - b[(y * 72 + x) * 4]))
            } }
            #expect(worst * 255 < 0.5, "\(worst * 255) levels off")
        }
    }
}
