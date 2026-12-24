import CoreImage
import Foundation
import Testing
@testable import PhotonCore

@Suite("Dust spots")
struct DustTests {
    /// Where a found spot sits on a speck.
    static func match(_ s: DustSpot, _ d: CleanupScenes.Speck, aspect: Double) -> Bool {
        hypot(s.x - d.x, (s.y - d.y) * aspect) < max(0.0015, d.radius * 0.6)
    }

    static func tally(_ found: [DustSpot], _ specks: [CleanupScenes.Speck], _ scene: CleanupScenes.Scene) -> (hits: Int, false: [DustSpot]) {
        let a = Double(scene.height) / Double(scene.width)
        return (specks.filter { d in found.contains { match($0, d, aspect: a) } }.count, found.filter { s in !specks.contains { match(s, $0, aspect: a) } })
    }

    /// Specks well inside a picture's plain parts, apart from one another.
    static func dust(on scene: CleanupScenes.Scene, seed: UInt64) -> [CleanupScenes.Speck] {
        CleanupScenes.dust(40, seed: seed, depth: 0.1...0.3).filter { d in
            scene.plain.contains { $0.insetBy(dx: d.radius * 3, dy: d.radius * 4).contains(CGPoint(x: d.x, y: d.y)) }
                && !scene.things.contains { $0.rect.insetBy(dx: -d.radius * 3, dy: -d.radius * 4).contains(CGPoint(x: d.x, y: d.y)) }
        }
    }

    @Test("a clean picture full of switches, sockets, lights, birds and knobs has no dust", arguments: CleanupScenes.Kind.allCases)
    func clean(_ kind: CleanupScenes.Kind) {
        let scene = CleanupScenes.make(kind, seed: 21, width: 1800)
        let found = DustDetector.find(in: scene.image)
        #expect(found.isEmpty, "\(found.map { f in (f.x, f.y, scene.things.filter { $0.rect.insetBy(dx: -0.01, dy: -0.01).contains(CGPoint(x: f.x, y: f.y)) }.map(\.name)) })")
    }

    @Test("dust on walls, sky and backdrop is found, and nothing else is", arguments: [CleanupScenes.Kind.livingRoom, .exterior, .portrait])
    func found(_ kind: CleanupScenes.Kind) {
        var scene = CleanupScenes.make(kind, seed: 22, width: 1800)
        let specks = Self.dust(on: scene, seed: 5)
        scene.add(specks)
        let (hits, wrong) = Self.tally(DustDetector.find(in: scene.image), specks, scene)
        #expect(specks.count >= 5)          // (clouds hide some)
        #expect(Double(hits) >= Double(specks.count) * (kind == .exterior ? 0.6 : 0.75), "\(hits) of \(specks.count)")
        #expect(wrong.isEmpty)
    }

    @Test("sensor places survive turning, lens distortion, Transform and the camera's orientation")
    func sensor() {
        for o in 1...8 {
            for turns in 0...3 {
                var e = EditSettings()
                e.quarterTurns = turns
                e.lens.distortion = 40
                e.transform.vertical = 20
                e.transform.rotate = 3
                let g = SensorGeometry(size: CGSize(width: 3000, height: 2000), orientation: o, e)
                for p in [CGPoint(x: 0.3, y: 0.4), CGPoint(x: 0.8, y: 0.2), CGPoint(x: 0.5, y: 0.5)] {
                    let q = g.photo(g.sensor(p))
                    #expect(hypot(q.x - p.x, q.y - p.y) < 1e-4, "orientation \(o), \(turns) turns")
                }
            }
        }
        // one clockwise turn takes the photo's top left to its top right
        var e = EditSettings()
        e.quarterTurns = 1
        let g = SensorGeometry(size: CGSize(width: 3000, height: 2000), orientation: 1, e)
        let p = g.photo(CGPoint(x: 0.1, y: 0.2))
        #expect(abs(p.x - 0.8) < 1e-6 && abs(p.y - 0.1) < 1e-6)
    }

    @Test("a distorted, turned photo's dust maps to where it is on the sensor")
    func sensorAgainstPixels() throws {
        // a dot on a plain picture, drawn through the real pipeline
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let W = 900, H = 600
        var scene = CleanupScenes.Scene(kind: .livingRoom, width: W, height: H, pixels: [Float](repeating: 0.8, count: W * H * 4), things: [], plain: [])
        for i in stride(from: 3, to: scene.pixels.count, by: 4) { scene.pixels[i] = 1 }
        let at = CGPoint(x: 0.22, y: 0.3)
        scene.add([.init(x: at.x, y: at.y, radius: 0.012, blur: 0.004, depth: 0.95)])
        let url = dir.appendingPathComponent("a.jpg")
        for o in [1, 6, 8, 3] {
            try scene.write(to: url, orientation: o)
            let src = try SourceImage(url: url, isRAW: false)
            for (turns, distortion, vertical) in [(0, 0.0, 0.0), (1, 0, 0), (3, 60, 0), (0, -60, 15), (2, 30, -20)] {
                var e = EditSettings()
                e.quarterTurns = turns; e.lens.distortion = distortion; e.transform.vertical = vertical
                let img = Pipeline.render(src, e, maxDimension: 900, crop: false)
                let w = Int(img.extent.width.rounded()), h = Int(img.extent.height.rounded())
                var px = [UInt8](repeating: 0, count: w * h * 4)
                SpotHeal.ctx.render(img, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: img.extent.minX, y: img.extent.minY, width: CGFloat(w), height: CGFloat(h)), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                var sx = 0.0, sy = 0.0, n = 0.0
                for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] == 255 && px[(y * w + x) * 4] < 110 { sx += Double(x) + 0.5; sy += Double(y) + 0.5; n += 1 } }
                let g = SensorGeometry(src, e), p = g.photo(at), q = CGPoint(x: sx / n / Double(w), y: sy / n / Double(h))
                #expect(n > 20)
                #expect(hypot(p.x - q.x, p.y - q.y) < 0.004, "orientation \(o), turns \(turns), distortion \(distortion), vertical \(vertical): \(p) but it's at \(q)")
            }
        }
    }

    private func look(_ sure: [DustSpot], _ possible: [DustSpot] = [], view: Int, rough: Float = 0.001) -> DustDetector.Frame {
        var rng = CleanupScenes.Random(UInt64(view + 1))
        let v = DustDetector.Grid(w: 24, h: 16, v: (0..<384).map { _ in Float(rng.value(0...1)) })
        return .init(id: URL(fileURLWithPath: "/\(view)-\(sure.count)"), look: .init(sure: sure, possible: possible, rough: .init(w: 24, h: 16, v: [Float](repeating: rough, count: 384)), view: v),
                     geometry: SensorGeometry(size: CGSize(width: 3000, height: 2000), orientation: 1, EditSettings()), fNumber: 8)
    }

    @Test("several photos: a faint spot counts when another view has it, a thing that's only in one doesn't")
    func confirm() {
        let dust = DustSpot(x: 0.3, y: 0.3, radius: 0.003, depth: 0.12, confidence: 0.5), thing = DustSpot(x: 0.7, y: 0.4, radius: 0.003, depth: 0.12, confidence: 0.8)
        let frames = [look([dust, thing], view: 1), look([], [dust], view: 2), look([], [], view: 3), look([], [dust], view: 4)]
        let r = DustDetector.confirm(frames)
        #expect(r[0].count == 1 && r[0][0].x == 0.3 && r[0][0].frames == 3)
        #expect(r[1].count == 1 && r[2].isEmpty && r[3].count == 1)
        // where the others are too busy to have shown it, one clear spot still counts
        let busy = [look([thing], view: 1), look([], view: 2, rough: 0.2), look([], view: 3, rough: 0.2)]
        #expect(DustDetector.confirm(busy)[0].count == 1)
        // a bracket is one view: it can't confirm itself
        let bracket = [look([], [thing], view: 5), look([], [thing], view: 5), look([], [thing], view: 5)]
        let own = DustDetector.confirm(bracket)
        #expect(own.allSatisfy { $0.isEmpty })
        // one photo is as it was
        #expect(DustDetector.confirm([look([thing], [dust], view: 1)])[0].count == 1)
    }

    @Test("healing takes the specks away and leaves the rest")
    func heal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clean = CleanupScenes.make(.livingRoom, seed: 22, width: 1500)
        var dirty = clean
        let specks = Self.dust(on: clean, seed: 5)
        dirty.add(specks)
        let url = dir.appendingPathComponent("a.jpg")
        try dirty.write(to: url, quality: 1)
        let src = try SourceImage(url: url, isRAW: false)
        let spots = specks.map { DustSpot(x: $0.x, y: $0.y, radius: $0.radius + $0.blur / 2, depth: $0.depth, confidence: 1) }
        let healed = try #require(DustDetector.healed(src, EditSettings(), spots: spots))
        #expect(healed.layers.count == 1 && healed.layers[0].name == "Dust")
        guard case .retouch(let r) = healed.layers[0].adjustment else { Issue.record("no Remove layer"); return }
        #expect(r.strokes.count == specks.count && r.strokes.allSatisfy { $0.heal && $0.finds && !$0.pending && hypot($0.dx, $0.dy) > 0.002 })
        let a = Self.light(Pipeline.render(src, healed, maxDimension: nil)), b = Self.light(clean.image), c = Self.light(dirty.image)
        for d in specks {
            let x = Int(d.x * 1500), y = Int(d.y * Double(clean.height)), n = max(1, Int(d.radius * 1500 * 0.6))
            func mean(_ p: [Float]) -> Float { var s: Float = 0, k: Float = 0; for j in y - n...y + n { for i in x - n...x + n { s += p[j * 1500 + i]; k += 1 } }; return s / k }
            #expect(abs(log(mean(a) / mean(b))) < 0.03, "left \(log(mean(a) / mean(b))) of \(log(mean(c) / mean(b)))")
        }
        // away from the specks it's untouched
        var worst: Float = 0
        for y in stride(from: 5, to: clean.height, by: 7) { for x in stride(from: 5, to: 1500, by: 7) where !specks.contains(where: { hypot(Double(x) - $0.x * 1500, Double(y) - $0.y * Double(clean.height)) < ($0.radius + $0.blur) * 1500 * 3 }) { worst = max(worst, abs(a[y * 1500 + x] - c[y * 1500 + x])) } }
        #expect(worst < 0.03)
    }

    static func light(_ img: CIImage) -> [Float] {
        let w = Int(img.extent.width.rounded()), h = Int(img.extent.height.rounded())
        var px = [Float](repeating: 0, count: w * h * 4)
        SpotHeal.ctx.render(img, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: img.extent.minX, y: img.extent.minY, width: CGFloat(w), height: CGFloat(h)), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        return (0..<w * h).map { px[$0 * 4 + 1] }
    }

    // MARK: Spots on other photos

    @Test("a Remove spot that found its own source looks again on another photo; one with a chosen source doesn't")
    func travels() throws {
        var from = EditSettings()
        let dab = BrushStroke(points: [CurvePoint(0.3, 0.3)], size: 0.01)
        from.layers = [Layer(.retouch(Retouch(strokes: [RetouchStroke(heal: true, stroke: dab, dx: 0.02, dy: 0, finds: true), RetouchStroke(heal: true, stroke: dab, dx: 0.04, dy: 0)])), name: "Dust")]
        func strokes(_ e: EditSettings) -> [RetouchStroke] { if case .retouch(let r)? = e.layers.first?.adjustment { r.strokes } else { [] } }
        let pasted = from.pasting(onto: EditSettings())
        #expect(strokes(pasted).map(\.pending) == [true, false] && pasted.isPending && !from.isPending)
        // pasted again, where it has found one: that's kept
        var there = pasted
        if case .retouch(var r) = there.layers[0].adjustment { r.strokes[0].pending = false; r.strokes[0].dx = 0.09; there.layers[0].adjustment = .retouch(r) }
        let again = from.pasting(onto: there)
        #expect(strokes(again)[0].dx == 0.09 && !again.isPending)
    }

    @Test("a pending spot finds a clean source on its new photo")
    func resolves() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let W = 900, H = 600
        var scene = CleanupScenes.Scene(kind: .livingRoom, width: W, height: H, pixels: [Float](repeating: 0.8, count: W * H * 4), things: [], plain: [])
        // a dark thing on the right, where the spot copied from on the first photo
        for y in 0..<H { for x in 0..<W { let i = (y * W + x) * 4; if x > 290 { for c in 0..<3 { scene.pixels[i + c] = 0.2 } }; scene.pixels[i + 3] = 1 } }
        scene.add([.init(x: 0.3, y: 0.5, radius: 0.004, blur: 0.003, depth: 0.3)])
        let url = dir.appendingPathComponent("a.jpg")
        try scene.write(to: url)
        let src = try SourceImage(url: url, isRAW: false)
        var e = EditSettings()
        e.layers = [Layer(.retouch(Retouch(strokes: [RetouchStroke(heal: true, stroke: BrushStroke(points: [CurvePoint(0.3, 0.5)], size: 0.02), dx: 0.03, dy: 0, finds: true, pending: true)])))]
        let r = e.resolved(src)
        #expect(!r.isPending)
        guard case .retouch(let t) = r.layers[0].adjustment else { return }
        #expect(0.3 + t.strokes[0].dx + 0.01 < 290.0 / 900, "still copies from the dark side: \(t.strokes[0].dx)")
    }

    @Test("strokes without the new fields are written and read as before")
    func files() throws {
        let old = #"{"dx":0.1,"dy":0,"heal":true,"stroke":{"flow":1,"hardness":0.5,"opacity":1,"points":[{"x":0.5,"y":0.5}],"size":0.02}}"#
        let s = try JSONDecoder().decode(RetouchStroke.self, from: Data(old.utf8))
        #expect(!s.finds && !s.pending)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        #expect(String(data: try enc.encode(s), encoding: .utf8) == old)
        var t = s
        t.finds = true; t.pending = true
        #expect(try JSONDecoder().decode(RetouchStroke.self, from: enc.encode(t)) == t)
    }
}
