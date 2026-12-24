import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// A made-up photo: a red disc (the subject) in front of a striped wall with small lamps, and a green
/// post nearer than the disc. Its depths are known exactly.
enum DepthScene {
    static let w = 720, h = 480
    static func disc(_ x: Int, _ y: Int) -> Bool { hypot(Double(x) - 320, Double(y) - 240) < 110 }
    static func post(_ x: Int, _ y: Int) -> Bool { x >= 520 && x < 580 && y >= 90 }
    static let lamps = [(60, 60), (160, 70), (420, 50), (660, 60), (660, 400), (60, 420)]
    static let photo = TestImages.cgImage(w, h) { x, y in
        if post(x, y) { return (60, 160, 80) }
        if disc(x, y) { return (230, 50, 50) }
        if lamps.contains(where: { hypot(Double(x - $0.0), Double(y - $0.1)) < 3 }) { return (255, 250, 220) }
        return (x / 24) % 2 == 0 ? (90, 100, 120) : (50, 55, 70)
    }
    /// Quarter size, as a portrait's depth map is smaller than its photo.
    static var depth: DepthMap {
        let k = 4, W = w / k, H = h / k
        return DepthMap(width: W, height: H, values: (0..<(W * H)).map { i in
            let x = (i % W) * k + 2, y = (i / W) * k + 2
            return post(x, y) ? 0 : disc(x, y) ? 0.4 : 1
        })
    }

    static func write(to url: URL, type: UTType = .heic, withDepth: Bool = true, orientation: Int? = nil) {
        let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(d, photo, props as CFDictionary)
        if withDepth { CGImageDestinationAddAuxiliaryDataInfo(d, kCGImageAuxiliaryDataTypeDisparity, depth.fileInfo) }
        precondition(CGImageDestinationFinalize(d))
    }
}

struct StubDepth: DepthEngine {
    let name = "Stub"
    func depth(of image: CGImage) throws -> DepthMap { DepthScene.depth }
}

private func scoped<T>(_ engine: (any DepthEngine)? = nil, _ body: (URL) throws -> T) rethrows -> T {
    let dir = TestImages.dir()
    var s = EngineScope(models: dir.appendingPathComponent("models"))
    s.depthMaps = dir.appendingPathComponent("depth")
    s.depth = engine
    return try EngineScope.$current.withValue(s) { try body(dir) }
}

private typealias Pixels = (w: Int, h: Int, p: [Float])
private func at(_ g: Pixels, _ x: Int, _ y: Int) -> (r: Float, g: Float, b: Float) { let i = (y * g.w + x) * 4; return (g.p[i], g.p[i + 1], g.p[i + 2]) }

private var on: LensBlurParams { var p = LensBlurParams(); p.active = true; p.amount = 100; p.range = FocalRange(sharp: 35, 45); return p }

private func blurred(_ p: LensBlurParams, near: Bool = true) -> Pixels {
    TestImages.pixels(LensBlur.apply(CIImage(cgImage: DepthScene.photo), depth: full, p, range: p.range!, near: near))
}
/// The scene's depth at the photo's own size.
private let full: CIImage = {
    let (w, h) = (DepthScene.w, DepthScene.h)
    return DepthMap(width: w, height: h, values: (0..<(w * h)).map { DepthScene.post($0 % w, $0 / w) ? 0 : DepthScene.disc($0 % w, $0 / w) ? 0.4 : 1 }).image
}()

// MARK: - The blur

@Test func lensBlurDrawsNothingBesideThePhoto() throws {
    let img = CIImage(cgImage: DepthScene.photo), range = FocalRange(sharp: 35, 45)
    let depth = DepthScene.depth.image.transformed(by: CGAffineTransform(scaleX: 4, y: 4)).cropped(to: img.extent)
    for amount in [5.0, 20, 80] {
        var p = LensBlurParams(); p.active = true; p.amount = amount
        #expect(HDRTests.besideIsUntouched(LensBlur.apply(img, depth: depth, p, range: range)), "\(amount)")
    }
}

@Test func lensBlurKeepsTheSubjectAndLeavesNoHaloAroundIt() {
    let a = TestImages.pixels(CIImage(cgImage: DepthScene.photo)), b = blurred(on)
    // the subject is the same, right up to its edge
    for d in [2, 5, 20, 100] {
        let p = at(a, 320 - 110 + d, 240), q = at(b, 320 - 110 + d, 240)
        #expect(abs(p.r - q.r) < 0.004 && abs(p.g - q.g) < 0.004, "\(d) px inside")
    }
    // the wall beside it has none of its red: the wall is always bluer than red
    for angle in stride(from: 0.0, to: 360, by: 15) { for d in [2.0, 4, 8, 14] {
        let x = Int(320 + (110 + d) * cos(angle * .pi / 180)), y = Int(240 + (110 + d) * sin(angle * .pi / 180))
        let q = at(b, x, y)
        #expect(q.r < q.b, "\(angle)°, \(d) px outside: \(q)")
    } }
    // the wall itself is blurred: its stripes have less contrast
    func stripes(_ g: Pixels) -> Float { let v = (100..<200).map { at(g, $0, 440).g }; return v.max()! - v.min()! }
    #expect(stripes(b) < stripes(a) * 0.75)
}

@Test func whatIsNearSpreadsOverTheBackgroundAndTurnsSeeThrough() {
    let a = TestImages.pixels(CIImage(cgImage: DepthScene.photo)), b = blurred(on)
    #expect(at(b, 550, 300).g > 0.25)                                   // the post's middle
    let out = at(b, 516, 300), before = at(a, 516, 300)
    #expect(out.g - out.b > before.g - before.b + 0.02)                 // some green beyond its old edge
    #expect(at(b, 524, 300).g < at(b, 550, 300).g - 0.02)               // and less of it inside
}

@Test func anEvenPictureStaysAsBrightAsItWas() {
    let grey = CIImage(color: CIColor(red: 0.95, green: 0.95, blue: 0.95)).cropped(to: CGRect(x: 0, y: 0, width: DepthScene.w, height: DepthScene.h))
    let v = Double(TestImages.pixels(grey).p[0])
    for s in BokehShape.allCases {
        var p = on; p.shape = s; p.boost = 100
        let o = TestImages.pixels(LensBlur.apply(grey, depth: full, p, range: p.range!))
        let r = stride(from: 0, to: o.p.count, by: 4).map { Double(o.p[$0]) }
        #expect(r.min()! > v - 0.01 && r.max()! < v + 0.01, "\(s)")
        #expect(stride(from: 3, to: o.p.count, by: 4).allSatisfy { abs(o.p[$0] - 1) < 0.001 })
    }
}

@Test func boostBrightensLampsAndShapesDiffer() {
    var p = on
    p.boost = 0
    let plain = at(blurred(p), 60, 60).r
    p.boost = 100
    let bright = blurred(p)
    #expect(at(bright, 60, 60).r > plain * 2)
    // in the middle of a disc: a ring is empty, a bubble darker than its rim
    let r = Int(LensBlur.radius(amount: 100, longEdge: CGFloat(DepthScene.w)))
    p.shape = .ring
    let ring = blurred(p)
    #expect(at(ring, 60, 60).r < at(ring, 60 + Int(Double(r) * 0.8), 60).r * 0.7)
    p.shape = .bubble
    let bubble = blurred(p)
    #expect(at(bubble, 60, 60).r < at(bubble, 60 + Int(Double(r) * 0.85), 60).r)
    // a cat's eye in the corner is narrow towards the middle of the picture and long across it
    p.shape = .catEye
    let eye = blurred(p)
    func reach(_ g: Pixels, _ dx: Double, _ dy: Double) -> Int {
        let l = hypot(dx, dy)
        return (0..<40).last { at(g, Int(60 + dx / l * Double($0)), Int(60 + dy / l * Double($0))).r > 0.35 } ?? 0
    }
    #expect(reach(eye, 300, 180) < reach(eye, -180, 300))
    p.shape = .blade
    #expect(at(blurred(p), 60, 60).r > plain * 2)
}

@Test func focalRangeSaysHowBlurredEachDepthIs() {
    let r = FocalRange(nearEdge: 10, near: 30, far: 50, farEdge: 90)
    #expect(r.blur(at: 40) == 0 && r.blur(at: 30) == 0 && r.blur(at: 50) == 0)
    #expect(r.blur(at: 20) == -0.5 && r.blur(at: 0) == -1 && r.blur(at: 70) == 0.5 && r.blur(at: 100) == 1)
    #expect(FocalRange(text: "-20 10 40 90") == FocalRange(nearEdge: -20, near: 10, far: 40, farEdge: 90))
    #expect(FocalRange(text: r.text) == r)
    #expect(FocalRange(text: "1 2 3") == nil && FocalRange(text: "0 60 40 90") == nil)
    let m = r.moved(by: 80)
    #expect(m.near == 80 && m.far == 100 && m.nearEdge == 60)
    // out of order and broken numbers are put right
    let odd = FocalRange(nearEdge: 50, near: 40, far: 20, farEdge: .nan)
    #expect(odd.nearEdge <= odd.near && odd.near <= odd.far && odd.far <= odd.farEdge)
}

@Test func theBrushesRefineWhatIsBlurred() {
    let a = TestImages.pixels(CIImage(cgImage: DepthScene.photo))
    var p = on
    let wall = BrushStroke(points: [CurvePoint(150.0 / 720, 400.0 / 480), CurvePoint(210.0 / 720, 400.0 / 480)], size: 0.12, hardness: 1)
    p.strokes = [LensBlurStroke(kind: .focus, stroke: wall)]
    let focus = blurred(p)
    #expect((160..<200).allSatisfy { abs(at(focus, $0, 400).g - at(a, $0, 400).g) < 0.004 })
    // and the Blur brush, on the sharp subject
    p.strokes = [LensBlurStroke(kind: .blur, stroke: BrushStroke(points: [CurvePoint(214.0 / 720, 0.5), CurvePoint(230.0 / 720, 0.5)], size: 0.1, hardness: 1))]
    let blur = blurred(p)
    #expect(abs(at(blur, 214, 240).r - at(a, 214, 240).r) > 0.02)
    #expect(abs(at(blur, 380, 240).r - at(a, 380, 240).r) < 0.004)
}

// MARK: - Depth

@Test func aFileWithDepthGivesItUprightAndIsKept() throws {
    try scoped { dir in
        for (type, name) in [(UTType.heic, "a.heic"), (.jpeg, "a.jpg")] {
            let u = dir.appendingPathComponent(name)
            DepthScene.write(to: u, type: type)
            let m = try #require(DepthMap.inFile(u))
            #expect(m.width == 180 && m.height == 120)
            #expect(m.depth(atX: 550.0 / 720, y: 0.8) < 3)
            #expect(abs(m.depth(atX: 320.0 / 720, y: 0.5) - 40) < 2)
            #expect(m.depth(atX: 0.05, y: 0.5) > 97)
            let d = try PhotoDepths.compute(url: u, isRAW: false)
            #expect(d.fromFile && d.map.width == 720 && d.map.height == 480)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: PhotoDepths.folder.path).count == 4)
        // read back from disk
        let u = dir.appendingPathComponent("a.heic")
        let first = try PhotoDepths.compute(url: u, isRAW: false)
        PhotoDepths.forgetAll()
        let again = try PhotoDepths.compute(url: u, isRAW: false)
        #expect(again.source == "file" && again.subject == first.subject)
        #expect(zip(again.map.values, first.map.values).allSatisfy { abs($0 - $1) < 0.0001 })
        // turned by its EXIF: the depth turns with the picture (6 = 90° clockwise)
        let t = dir.appendingPathComponent("t.heic")
        DepthScene.write(to: t, orientation: 6)
        let turned = try #require(DepthMap.inFile(t))
        #expect(turned.width == 120 && turned.height == 180)
        #expect(turned.depth(atX: 0.2, y: 550.0 / 720) < 3)
    }
}

@Test func theMapsEdgesMoveOntoThePhotos() throws {
    let m = DepthScene.depth.refined(to: DepthScene.photo)
    var wrong = 0
    for y in 0..<DepthScene.h { for x in 0..<DepthScene.w {
        let want: Float = DepthScene.post(x, y) ? 0 : DepthScene.disc(x, y) ? 0.4 : 1
        if abs(m.values[y * m.width + x] - want) > 0.15 { wrong += 1 }
    } }
    #expect(Double(wrong) / Double(m.values.count) < 0.004, "\(wrong)")
}

@Test func depthWithHolesAndWithoutAnyDepth() {
    var v = [Float](repeating: 1, count: 100)
    for i in 50..<100 { v[i] = 3 }
    v[5] = .nan; v[75] = .infinity
    let m = DepthMap(nearness: v, width: 10, height: 10)
    #expect(m?.values[0] == 1 && m?.values[99] == 0 && m?.values[5] == 1 && m?.values[75] == 0)
    #expect(DepthMap(nearness: [Float](repeating: 2, count: 100), width: 10, height: 10) == nil)
    #expect(DepthMap(nearness: [Float](repeating: .nan, count: 100), width: 10, height: 10) == nil)
}

@Test func withoutDepthTheReasonSaysHowToGetTheModel() throws {
    try scoped { dir in
        let u = dir.appendingPathComponent("plain.jpg")
        DepthScene.write(to: u, type: .jpeg, withDepth: false)
        #expect { try PhotoDepths.compute(url: u, isRAW: false) } throws: { $0.localizedDescription.contains("install-depth-model") }
        // and the photo is drawn as it is
        var e = EditSettings()
        e.lensBlur = on
        let src = try SourceImage(url: u, isRAW: false)
        #expect(TestImages.pixels(Pipeline.render(src, e, maxDimension: nil)).p == TestImages.pixels(Pipeline.render(src, EditSettings(), maxDimension: nil)).p)
    }
}

@Test func anEngineGivesDepthToAPhotoWithoutIt() throws {
    try scoped(StubDepth()) { dir in
        let u = dir.appendingPathComponent("plain.jpg")
        DepthScene.write(to: u, type: .jpeg, withDepth: false)
        let d = try PhotoDepths.compute(url: u, isRAW: false)
        #expect(d.source == "Stub")
        var e = EditSettings()
        e.lensBlur.active = true; e.lensBlur.amount = 100
        e.lensBlur.range = d.focus(x: 320.0 / 720, y: 0.5)
        #expect(e.lensBlur.range!.near < 40 && e.lensBlur.range!.far > 40)
        let src = try SourceImage(url: u, isRAW: false)
        let out = TestImages.pixels(Pipeline.render(src, e, maxDimension: nil)), was = TestImages.pixels(Pipeline.render(src, EditSettings(), maxDimension: nil))
        #expect(abs(at(out, 320, 240).r - at(was, 320, 240).r) < 0.005)
        #expect(at(out, 60, 60).r < at(was, 60, 60).r * 0.8)
        // half size: the same picture, smaller
        let small = TestImages.pixels(Pipeline.render(src, e, maxDimension: 360))
        for (x, y) in [(200, 440), (250, 60), (460, 430)] { #expect(abs(at(small, x / 2, y / 2).r - at(out, x, y).r) < 0.03, "\(x), \(y)") }
        #expect(abs(at(small, 30, 30).r - at(out, 60, 60).r) < 0.2)           // (a lamp of three pixels is less of one at half size)
        #expect(abs(at(small, 160, 120).r - at(out, 320, 240).r) < 0.02)
        // area focus on the wall: now the disc is blurred, being in front
        e.lensBlur.range = d.focus(x: 0.02, y: 0.1, w: 0.1, h: 0.2)
        #expect(e.lensBlur.range!.far == 100)
        let wall = TestImages.pixels(Pipeline.render(src, e, maxDimension: nil))
        #expect(abs(at(wall, 60, 60).r - at(was, 60, 60).r) < 0.01)
        #expect(abs(at(wall, 212, 240).r - at(was, 212, 240).r) > 0.03)
    }
}

@Test func theDepthFollowsTurnsTransformAndCrop() throws {
    try scoped(StubDepth()) { dir in
        let u = dir.appendingPathComponent("p.jpg")
        DepthScene.write(to: u, type: .jpeg, withDepth: false)
        let src = try SourceImage(url: u, isRAW: false)
        var e = EditSettings()
        e.lensBlur = on
        e.lensBlur.strokes = [LensBlurStroke(kind: .focus, stroke: BrushStroke(points: [CurvePoint(0.25, 0.85)], size: 0.1))]
        let straight = TestImages.pixels(Pipeline.render(src, e, maxDimension: nil))
        let r = e.rotated(clockwise: true, sourceSize: src.size)
        #expect(abs(r.lensBlur.strokes[0].stroke.points[0].x - 0.15) < 1e-9 && abs(r.lensBlur.strokes[0].stroke.points[0].y - 0.25) < 1e-9)
        let turned = TestImages.pixels(Pipeline.render(src, r, maxDimension: nil))
        #expect(turned.w == 480 && turned.h == 720)
        for (x, y) in [(320, 240), (60, 60), (205, 240), (180, 408), (516, 300), (400, 100)] {
            #expect(abs(at(turned, 479 - y, x).g - at(straight, x, y).g) < 0.02, "\(x), \(y)")
        }
        // the depth view follows crop and size
        e.crop = CropRect(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
        let v = try #require(Pipeline.depthView(src, e, maxDimension: nil))
        #expect(v.extent.size == CGSize(width: 360, height: 240))
        let c = TestImages.pixels(v)
        #expect(at(c, 5, 5).b > at(c, 5, 5).r)              // the far wall is cool
        #expect(at(c, 355, 200).r > at(c, 355, 200).b)      // the near post warm
        let f = TestImages.pixels(try #require(Pipeline.depthView(src, e, maxDimension: nil, focus: true)))
        let mid = at(f, 140, 120)
        #expect(abs(mid.r - mid.g) < 0.02 && abs(mid.g - mid.b) < 0.02 && mid.g > 0.3)      // what's in focus is white
    }
}

@Test func aCoreMLModelInstallsAndAnswers() async throws {
    let dir = TestImages.dir()
    var s = EngineScope(models: dir.appendingPathComponent("models"))
    s.depthMaps = dir.appendingPathComponent("depth")
    try await EngineScope.$current.withValue(s) {
        let file = dir.appendingPathComponent("tiny.mlmodel")
        try TinyModel.write(to: file, output: "depth")
        #expect(DepthModel.installedName == nil)
        // it takes a one-channel array: not a picture, so it's refused and nothing is installed
        await #expect(throws: DepthError.self) { try await DepthModel.install(package: file) }
        #expect(!DepthModel.isInstalled)
        try TinyDepthModel.write(to: file)
        try await DepthModel.install(package: file, name: "Tiny")
        #expect(DepthModel.installedName == "Tiny")
        // it answers with the red channel: a photo that's redder at the left is nearer there
        let photo = TestImages.cgImage(300, 200) { x, _ in (UInt8(255 - x * 200 / 300), 80, 80) }
        let m = try DepthModel.engine().depth(of: photo)
        #expect(m.depth(atX: 0.1, y: 0.5) < 20 && m.depth(atX: 0.9, y: 0.5) > 80)
        // a tall one goes in the middle of the model's frame and comes back in its own shape
        let tall = TestImages.cgImage(200, 600) { _, y in (UInt8(255 - y * 200 / 600), 80, 80) }
        let t = try DepthModel.engine().depth(of: tall)
        #expect(t.width < t.height)
        #expect(t.depth(atX: 0.5, y: 0.05) < 20 && t.depth(atX: 0.5, y: 0.95) > 80)
        try DepthModel.uninstall()
        #expect(!DepthModel.isInstalled)
    }
}

/// A Core ML model of one layer: [1, 3, 32, 32] in, its first channel out.
enum TinyDepthModel {
    static func write(to url: URL) throws {
        typealias PB = TinyModel.PB
        func array(_ name: String, _ channels: Int64) -> (inout PB) -> Void {
            { fd in
                fd.str(1, name)
                fd.msg(3) { ft in ft.msg(5) { a in
                    for s in [1, channels, 32, 32] { a.int(1, s) }
                    a.int(2, 65568)
                } }
            }
        }
        var m = PB()
        m.int(1, 4)
        m.msg(2) { d in d.msg(1, array("image", 3)); d.msg(10, array("depth", 1)) }
        m.msg(500) { nn in
            nn.msg(1) { l in
                l.str(1, "first"); l.str(2, "image"); l.str(3, "depth")
                l.msg(350) { s in s.int(1, 0); s.int(2, 1); s.int(3, 1); s.int(4, 0) }
            }
            nn.int(5, 1)
        }
        try m.d.write(to: url)
    }
}

// MARK: - Settings

@Test func settingsWithoutLensBlurAreWrittenAsBefore() throws {
    let plain = String(decoding: try JSONEncoder().encode(EditSettings()), as: UTF8.self)
    #expect(!plain.contains("lensBlur") && !plain.contains("\"hdr\""))
    var e = EditSettings()
    e.lensBlur = on; e.lensBlur.shape = .catEye
    e.lensBlur.strokes = [LensBlurStroke(kind: .blur, amount: 40, stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.1))]
    #expect(!e.isDefault)
    #expect(try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e)) == e)
    // odd values from a damaged file
    let odd = #"{"lensBlur":{"active":true,"amount":900,"boost":"x","shape":"star","range":{"near":80,"far":20},"strokes":[{"kind":"nope"}]}}"#
    let o = try JSONDecoder().decode(EditSettings.self, from: Data(odd.utf8)).lensBlur
    #expect(o.active && o.amount == 100 && o.boost == 50 && o.shape == .circle && o.strokes.isEmpty && o.range!.near <= o.range!.far)
}

@Test func lensBlurTravelsWithoutItsBrushes() {
    var e = EditSettings()
    e.lensBlur = on
    e.lensBlur.strokes = [LensBlurStroke(kind: .focus, stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.1))]
    var target = EditSettings()
    target.lensBlur.strokes = [LensBlurStroke(kind: .blur, stroke: BrushStroke(points: [CurvePoint(0.1, 0.1)], size: 0.2))]
    let pasted = e.pasting(onto: target)
    #expect(pasted.lensBlur.active && pasted.lensBlur.range == e.lensBlur.range && pasted.lensBlur.strokes == target.lensBlur.strokes)
    let p = Preset(name: "Blur", from: e, groups: [.lensBlur])
    #expect(p.values.lensBlur.strokes.isEmpty)
    #expect(p.apply(to: target).lensBlur.strokes == target.lensBlur.strokes && p.apply(to: target).lensBlur.active)
    let c = SettingsChange(from: EditSettings(), to: e)
    #expect(c.apply(to: target).lensBlur.active && c.apply(to: target).lensBlur.strokes == target.lensBlur.strokes)
    var painted = EditSettings()
    painted.lensBlur.strokes = e.lensBlur.strokes
    #expect(SettingsChange(from: EditSettings(), to: painted).isEmpty)
}

@Test func historyNamesLensBlurSteps() {
    let a = EditSettings()
    func step(_ f: (inout EditSettings) -> Void, from: EditSettings = EditSettings()) -> String { var b = from; f(&b); return HistoryLabel.describe(from: from, to: b) }
    #expect(step { $0.lensBlur.active = true } == "Lens Blur On")
    var b = a; b.lensBlur.active = true
    #expect(step({ $0.lensBlur.amount = 70 }, from: b) == "Blur Amount +20")
    #expect(step({ $0.lensBlur.shape = .catEye }, from: b) == "Bokeh: Cat Eye")
    #expect(step({ $0.lensBlur.range = FocalRange(sharp: 10, 20) }, from: b) == "Focal Range")
    #expect(step({ $0.lensBlur.strokes = [LensBlurStroke(kind: .focus, stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.1))] }, from: b) == "Focus Brush")
}
