import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Face-Aware Liquify, Load/Save Mesh, Mask Options and precision (LiquifyFace.swift,
/// LiquifyMeshFile.swift). The usual subject is a synthetic face in a 600×600 mesh: eyes at
/// (250, 260) and (350, 260), nose at (300, 320), mouth at (300, 371), chin at (300, 440).
struct LiquifyFaceTests {
    static func ring(_ c: CGPoint, _ rx: Double, _ ry: Double, _ n: Int = 8) -> [CGPoint] {
        (0..<n).map { k in
            let a = Double(k) / Double(n) * 2 * .pi
            return CGPoint(x: c.x + rx * cos(a), y: c.y + ry * sin(a))
        }
    }

    static let face: LiquifyFaceLandmarks = {
        let contour = (0...16).map { k -> CGPoint in
            let a = Double(k) / 16 * .pi                                      // right ear → chin → left ear
            return CGPoint(x: 300 + 100 * cos(a), y: 260 + 180 * sin(a))
        }
        return LiquifyFaceLandmarks(
            box: CGRect(x: 200, y: 180, width: 200, height: 260), contour: contour,
            leftEye: ring(CGPoint(x: 250, y: 260), 25, 10), rightEye: ring(CGPoint(x: 350, y: 260), 25, 10),
            leftBrow: [CGPoint(x: 225, y: 238), CGPoint(x: 250, y: 232), CGPoint(x: 275, y: 236)],
            rightBrow: [CGPoint(x: 325, y: 236), CGPoint(x: 350, y: 232), CGPoint(x: 375, y: 238)],
            nose: ring(CGPoint(x: 300, y: 320), 20, 25),
            outerLips: [CGPoint(x: 265, y: 371), CGPoint(x: 282, y: 360), CGPoint(x: 300, y: 358), CGPoint(x: 318, y: 360),
                        CGPoint(x: 335, y: 371), CGPoint(x: 318, y: 382), CGPoint(x: 300, y: 385), CGPoint(x: 282, y: 382)],
            innerLips: ring(CGPoint(x: 300, y: 371), 24, 3, 6))
    }()

    /// A mesh over 600×600 with the synthetic face and `set` applied to its sliders.
    func mesh(_ set: (inout LiquifyFaceSettings) -> Void) -> LiquifyMesh {
        var m = LiquifyMesh(width: 600, height: 600)
        var f = LiquifyFace(landmarks: Self.face)
        set(&f.settings)
        m.faces = [f]
        return m
    }

    /// Where the content at `p` shows after the warp.
    func moved(_ m: LiquifyMesh, _ p: CGPoint) -> CGPoint { m.destination(of: p) }

    // MARK: Settings

    @Test func slidersClampLinkAndReset() {
        var s = LiquifyFaceSettings()
        s.set(.smile, 250)
        #expect(s.value(.smile) == 100)
        s.set(.eyeSize, -300)
        #expect(s.value(.eyeSize, eye: .left) == -100 && s.value(.eyeSize, eye: .right) == -100, "linked by default")
        s.setLinked(.eyeSize, false)
        s.set(.eyeSize, 20, eye: .right)
        #expect(s.value(.eyeSize, eye: .left) == -100 && s.value(.eyeSize, eye: .right) == 20)
        s.setLinked(.eyeSize, true)
        #expect(s.value(.eyeSize, eye: .right) == -100, "linking makes the right eye match the left")
        s.set(.eyeSize, 30, eye: .right)
        #expect(s.value(.eyeSize, eye: .left) == 30, "one eye moves both while linked")
        s.setLinked(.eyeDistance, false)
        #expect(s.isLinked(.eyeTilt) && !s.isLinked(.eyeDistance), "Eye Distance is one value, never linked")
        #expect(!s.isNeutral)
        s.reset()
        #expect(s.isNeutral)
        #expect(LiquifyFaceSlider.allCases.count == 16)
        #expect(LiquifyFaceSlider.named("eye-size") == .eyeSize && LiquifyFaceSlider.named("chin-height") == .chinHeight
            && LiquifyFaceSlider.named("Forehead Height") == .forehead && LiquifyFaceSlider.eyeDistance.cliName == "eye-distance")
        #expect(LiquifyFaceGroup.faceShape.sliders.map(\.label) == ["Forehead", "Chin Height", "Jawline", "Face Width"])
    }

    @Test func neutralSlidersMoveNothing() {
        let m = mesh { _ in }
        #expect(m.isIdentity && m.faceField.isEmpty)
        var n = mesh { $0.set(.smile, 40) }
        #expect(!n.isIdentity && n.hasFaceEdits)
        n.restoreAll()
        #expect(n.isIdentity && !n.hasFaceEdits && n.faces.count == 1, "Restore All resets the sliders, keeps the face")
    }

    // MARK: Eyes

    @Test func eyeSizeGrowsBothLinkedEyes() {
        let m = mesh { $0.set(.eyeSize, 60) }
        for (c, corner) in [(CGPoint(x: 250, y: 260), CGPoint(x: 225, y: 260)), (CGPoint(x: 350, y: 260), CGPoint(x: 375, y: 260))] {
            let a = moved(m, c), b = moved(m, corner)
            #expect(hypot(a.x - c.x, a.y - c.y) < 0.5, "the eye's centre stays: \(a)")
            #expect(abs(b.x - a.x) > 28.5, "the corner moves out: \(b)")
        }
        // a point far from the eyes doesn't move
        let far = moved(m, CGPoint(x: 300, y: 420))
        #expect(hypot(far.x - 300, far.y - 420) < 0.01)
    }

    @Test func unlinkedEyesChangeAlone() {
        let m = mesh { s in s.setLinked(.eyeSize, false); s.set(.eyeSize, 60, eye: .left) }
        #expect(moved(m, CGPoint(x: 225, y: 260)).x < 222)
        let r = moved(m, CGPoint(x: 375, y: 260))
        #expect(abs(r.x - 375) < 0.3, "the right eye stays: \(r)")
    }

    @Test func eyeHeightWidthTiltAndDistance() {
        let up = moved(mesh { $0.set(.eyeHeight, 80) }, CGPoint(x: 250, y: 260))
        #expect(up.y < 255, "+ Eye Height raises the eye: \(up)")
        let wide = mesh { $0.set(.eyeWidth, 80) }
        #expect(moved(wide, CGPoint(x: 225, y: 260)).x < 221.5)
        #expect(abs(moved(wide, CGPoint(x: 250, y: 250)).y - 250) < 0.5, "width doesn't move the top")
        let tilt = mesh { $0.set(.eyeTilt, 80) }
        #expect(moved(tilt, CGPoint(x: 225, y: 260)).y < 258, "the left eye's outer corner goes up")
        #expect(moved(tilt, CGPoint(x: 375, y: 260)).y < 258, "the right eye's outer corner goes up")
        let apart = mesh { $0.set(.eyeDistance, 80) }
        let l = moved(apart, CGPoint(x: 250, y: 260)), r = moved(apart, CGPoint(x: 350, y: 260))
        #expect(r.x - l.x > 110, "+ Eye Distance moves the eyes apart: \(l) \(r)")
        let closer = mesh { $0.set(.eyeDistance, -80) }
        #expect(moved(closer, CGPoint(x: 350, y: 260)).x - moved(closer, CGPoint(x: 250, y: 260)).x < 90)
    }

    // MARK: Nose, mouth, face shape

    @Test func noseSliders() {
        let up = moved(mesh { $0.set(.noseHeight, 80) }, CGPoint(x: 300, y: 320))
        #expect(up.y < 315, "+ Nose Height raises the nose (− elongates it): \(up)")
        let narrow = moved(mesh { $0.set(.noseWidth, -80) }, CGPoint(x: 320, y: 320))
        #expect(narrow.x < 316, "− Nose Width narrows it: \(narrow)")
    }

    @Test func mouthSliders() {
        let smile = mesh { $0.set(.smile, 80) }
        let lc = moved(smile, CGPoint(x: 265, y: 371)), rc = moved(smile, CGPoint(x: 335, y: 371))
        #expect(lc.y < 366 && rc.y < 366, "+ Smile lifts both corners: \(lc) \(rc)")
        #expect(moved(mesh { $0.set(.upperLip, 80) }, CGPoint(x: 300, y: 358)).y < 355, "+ Upper Lip moves its edge up (thicker)")
        let thick = moved(mesh { $0.set(.lowerLip, -80) }, CGPoint(x: 300, y: 385))
        #expect(thick.y > 388, "− Lower Lip thickens it (Adobe: drag left): \(thick)")
        let wide = mesh { $0.set(.mouthWidth, 80) }
        #expect(moved(wide, CGPoint(x: 335, y: 371)).x - moved(wide, CGPoint(x: 265, y: 371)).x > 77)
        let tall = mesh { $0.set(.mouthHeight, 80) }
        #expect(moved(tall, CGPoint(x: 300, y: 385)).y - moved(tall, CGPoint(x: 300, y: 358)).y > 33)
    }

    @Test func faceShapeSliders() {
        let fh = mesh { $0.set(.forehead, 80) }
        #expect(moved(fh, CGPoint(x: 300, y: 180)).y < 170, "+ Forehead raises the hairline")
        let eye = moved(fh, CGPoint(x: 250, y: 260))
        #expect(abs(eye.y - 260) < 0.5, "the eyes stay: \(eye)")
        let chin = mesh { $0.set(.chinHeight, 80) }
        #expect(moved(chin, CGPoint(x: 300, y: 440)).y > 448, "+ Chin Height lengthens the chin")
        #expect(abs(moved(chin, CGPoint(x: 300, y: 371)).y - 371) < 0.5, "the mouth stays")
        let jaw = mesh { $0.set(.jawline, 80) }
        let g = LiquifyFaceGeometry(Self.face)
        #expect(moved(jaw, g.jaw.0).x < g.jaw.0.x - 8 && moved(jaw, g.jaw.1).x > g.jaw.1.x + 8, "+ Jawline widens the jaw")
        let narrow = mesh { $0.set(.faceWidth, -80) }
        #expect(moved(narrow, g.cheek.0).x > g.cheek.0.x + 8 && moved(narrow, g.cheek.1).x < g.cheek.1.x - 8, "− Face Width narrows it")
    }

    @Test func aTiltedFaceUsesItsOwnAxes() {
        // the same face turned 90° (eyes one above the other): Eye Height moves along the face, not the image
        let rot = { (p: CGPoint) in CGPoint(x: 600 - p.y, y: p.x) }
        var l = Self.face
        l.leftEye = l.leftEye.map(rot); l.rightEye = l.rightEye.map(rot); l.nose = l.nose.map(rot)
        l.outerLips = l.outerLips.map(rot); l.innerLips = l.innerLips.map(rot); l.contour = l.contour.map(rot)
        l.leftBrow = l.leftBrow.map(rot); l.rightBrow = l.rightBrow.map(rot)
        l.box = CGRect(x: 160, y: 200, width: 260, height: 200)
        var m = LiquifyMesh(width: 600, height: 600)
        var f = LiquifyFace(landmarks: l)
        f.settings.set(.eyeHeight, 80)
        m.faces = [f]
        let c = rot(CGPoint(x: 250, y: 260))
        let d = moved(m, c)
        #expect(abs(d.y - c.y) < 0.5 && abs(d.x - c.x) > 4, "\(c) → \(d)")
    }

    // MARK: With the brushes, the freeze mask and the smart filter

    @Test func facesCombineWithBrushWorkAndTheFreezeMask() throws {
        var m = mesh { $0.set(.eyeSize, 60) }
        let eyeOnly = moved(m, CGPoint(x: 225, y: 260))
        m.stroke(.forwardWarp, from: CGPoint(x: 300, y: 500), to: CGPoint(x: 330, y: 500), brush: LiquifyBrush(size: 120, density: 100))
        #expect(m.displacement(at: CGPoint(x: 315, y: 500)).dx < -5, "the stroke works")
        let both = moved(m, CGPoint(x: 225, y: 260))
        #expect(hypot(both.x - eyeOnly.x, both.y - eyeOnly.y) < 0.5, "and the eye keeps its change")
        // a brush stroke over the eye drags the enlarged eye
        var over = m
        over.stroke(.forwardWarp, from: CGPoint(x: 250, y: 260), to: CGPoint(x: 250, y: 280), brush: LiquifyBrush(size: 160, density: 100))
        #expect(moved(over, CGPoint(x: 250, y: 260)).y > 270)
        // frozen: the faces' warp is held back too
        var frozen = m
        frozen.freezeAll()
        #expect(hypot(moved(frozen, CGPoint(x: 225, y: 260)).x - 225, 0) < 0.5)
        // codable: the faces and their sliders survive, the field is rebuilt
        let back = try JSONDecoder().decode(LiquifyMesh.self, from: JSONEncoder().encode(m))
        #expect(back == m)
        #expect(back.faces[0].settings.value(.eyeSize, eye: .right) == 60)
        var f = SmartFilter(.liquify)
        f.liquify = m
        let sf = try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(f))
        #expect(sf.liquify == m && sf.summary.contains("1 face reshaped"))
    }

    @Test func eyeSizeRendersBiggerEyes() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("LiquifyFace.photon", isDirectory: true))
        try package.ensureFolders()
        let renderer = DocumentRenderer(package: package)
        // grey face, black discs for eyes
        let img = TestImages.cgImage(600, 600) { x, y in
            let l = hypot(Double(x) - 250, Double(y) - 260) < 12, r = hypot(Double(x) - 350, Double(y) - 260) < 12
            return l || r ? (0, 0, 0) : (200, 200, 200)
        }
        let id = try package.addAsset(image: img, format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 600, pixelHeight: 600, transform: LayerTransform(x: 300, y: 300))), name: "Face")
        let d0 = PhotonDocument(canvas: DocCanvas(width: 600, height: 600), layers: [l])
        func dark(_ d: PhotonDocument) -> Int {
            let p = TestImages.srgb8(renderer.render(d, scale: 1))
            var n = 0
            for y in 230..<290 { for x in 200..<400 where p.p[(y * p.w + x) * 4] < 100 { n += 1 } }
            return n
        }
        let before = dark(d0)
        var f = SmartFilter(.liquify)
        f.liquify = mesh { $0.set(.eyeSize, 80) }
        l.filters = [f]
        let after = dark(PhotonDocument(canvas: d0.canvas, layers: [l]))
        #expect(Double(after) > Double(before) * 1.4, "\(before) → \(after) dark px")
    }

    // MARK: Load Mesh Options

    @Test func meshSaveLoadRoundTrips() throws {
        var m = mesh { $0.set(.smile, 50) }
        m.stroke(.forwardWarp, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 140, y: 120), brush: LiquifyBrush(size: 120))
        m.dab(.freezeMask, at: CGPoint(x: 500, y: 500), brush: LiquifyBrush(size: 80))
        let data = try LiquifyMeshFile.data(m)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["format"] as? String == "photon.liquify-mesh" && json["version"] as? Int == 1)
        let back = try LiquifyMeshFile.mesh(from: data)
        #expect(back.faces.isEmpty && !back.hasFreeze, "the file holds the distortion only")
        for p in [CGPoint(x: 120, y: 110), CGPoint(x: 265, y: 371), CGPoint(x: 335, y: 371)] {
            let a = m.displacement(at: p), b = back.displacement(at: p)
            #expect(hypot(a.dx - b.dx, a.dy - b.dy) < 0.05, "\(p): \(a) vs \(b)")
        }
        // loaded onto a layer twice the size: the distortion stretches with it
        let big = LiquifyMesh(width: 1200, height: 1200).loading(back)
        let a = back.displacement(at: CGPoint(x: 120, y: 110)), b = big.displacement(at: CGPoint(x: 240, y: 220))
        #expect(abs(b.dx - a.dx * 2) < 0.5 && abs(b.dy - a.dy * 2) < 0.5, "\(a) → \(b)")
        // the current mesh's freeze mask and faces stay when loading
        var cur = mesh { $0.set(.eyeSize, 40) }
        cur.freezeAll()
        let loaded = cur.loading(back)
        #expect(loaded.hasFreeze && loaded.faces.count == 1 && !loaded.hasFaceEdits)
        // a file round trip, and junk refused
        let url = TestImages.dir().appendingPathComponent("m.photonmesh")
        try LiquifyMeshFile.write(m, to: url)
        #expect(try LiquifyMeshFile.read(url) == back)
        #expect(throws: LiquifyMeshFile.Failure.notAMesh) { try LiquifyMeshFile.mesh(from: Data("{}".utf8)) }
        #expect(throws: LiquifyMeshFile.Failure.newerVersion(9)) {
            try LiquifyMeshFile.mesh(from: Data(#"{"format":"photon.liquify-mesh","version":9,"mesh":{"cols":2,"rows":2,"width":1,"height":1}}"#.utf8))
        }
    }

    // MARK: Mask Options

    @Test func maskOptionsCombine() {
        var m = LiquifyMesh(width: 10, height: 10, spacing: 10)          // 2 × 2 nodes
        #expect(m.nodeCount == 4)
        let src: [UInt8] = [255, 255, 0, 0]
        m.setFreeze([255, 0, 255, 0])
        var r = m; r.combineFreeze(src, .replace)
        #expect(r.freeze == [255, 255, 0, 0])
        var a = m; a.combineFreeze(src, .add)
        #expect(a.freeze == [255, 255, 255, 0])
        var s = m; s.combineFreeze(src, .subtract)
        #expect(s.freeze == [0, 0, 255, 0])
        var i = m; i.combineFreeze(src, .intersect)
        #expect(i.freeze == [255, 0, 0, 0])
        var v = m; v.combineFreeze(src, .invert)
        #expect(v.freeze == [0, 255, 255, 0], "inverts the frozen mask where the source is")
        var half = m; half.combineFreeze([128, 128, 128, 128], .add)
        #expect(half.freeze == [255, 128, 255, 128])
        #expect(LiquifyMaskOp.named("Add to Selection") == .add && LiquifyMaskSource.named("layer-mask") == .layerMask
            && LiquifyMaskSource.named("transparency") == .transparency)
    }

    @Test func maskSourcesSampleAtTheNodes() {
        // a canvas 200×100 whose left half is selected (grey, Core Image y-up), sampled at scale 0.5
        let ext = CGRect(x: 0, y: 0, width: 100, height: 50)
        let grey = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 50, height: 50))
            .composited(over: CIImage(color: .black).cropped(to: ext))
        let m = LiquifyMesh(width: 200, height: 100, spacing: 50)          // nodes every 50 px
        let v = LiquifyRender.nodeValues(grey, alpha: false, scale: 0.5, canvasHeight: 100, mesh: m, rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(v.count == m.nodeCount)
        for j in 0..<m.rows {
            #expect(v[j * m.cols] == 255 && v[j * m.cols + 1] == 255, "x 0, 50 selected")
            #expect(v[j * m.cols + 3] == 0 && v[j * m.cols + 4] == 0, "x 150, 200 not")
        }
        // transparency reads alpha
        let alpha = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 0.5)).cropped(to: ext)
        let t = LiquifyRender.nodeValues(alpha, alpha: true, scale: 0.5, canvasHeight: 100, mesh: m, rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(t.allSatisfy { abs(Int($0) - 128) <= 1 })
    }

    // MARK: Precision

    @Test func sixteenBitDocumentsKeepFullPrecision() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Liquify16.photon", isDirectory: true))
        try package.ensureFolders()
        let renderer = DocumentRenderer(package: package)
        // a 256 px ramp from 0.40 to 0.41 (about 2.5 8-bit steps; 650 16-bit ones), 16-bit ProPhoto
        let w = 256, h = 8
        let space = DocColorSpace.proPhotoRGB
        var px = [UInt16](repeating: 65535, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let v = UInt16((0.40 + 0.01 * Double(x) / Double(w - 1)) * 65535)
            let i = (y * w + x) * 4
            px[i] = v; px[i + 1] = v; px[i + 2] = v
        } }
        let provider = CGDataProvider(data: Data(bytes: px, count: px.count * 2) as CFData)!
        let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space.cgSpace,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let id = try package.addAsset(image: cg, format: DocPixelFormat(space: space, bits: 16))
        let canvas = DocCanvas(width: w, height: h, ppi: 72, colorSpace: space, bitDepth: 16)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: w, pixelHeight: h, transform: LayerTransform(x: Double(w) / 2, y: Double(h) / 2))))
        // a gentle forward warp over the middle: the ramp is resampled, not just passed through
        var m = LiquifyMesh(width: Double(w), height: Double(h))
        m.stroke(.forwardWarp, from: CGPoint(x: 128, y: 4), to: CGPoint(x: 135, y: 4), brush: LiquifyBrush(size: 200, density: 100, pressure: 50))
        #expect(!m.isIdentity)
        var f = SmartFilter(.liquify)
        f.liquify = m
        l.filters = [f]
        func row(_ d: PhotonDocument) -> [UInt16] {
            let img = renderer.render(d, scale: 1)
            var out = [UInt16](repeating: 0, count: w * 4)
            let r = CGRect(x: 0, y: 4, width: w, height: 1)
            DocumentRenderer.context.render(img.cropped(to: r), toBitmap: &out, rowBytes: w * 8, bounds: r, format: .RGBA16, colorSpace: space.cgSpace)
            return (0..<w).map { out[$0 * 4] }
        }
        let reds = row(PhotonDocument(canvas: canvas, layers: [l]))
        var plain = l
        plain.filters = []
        let plainRow = row(PhotonDocument(canvas: canvas, layers: [plain]))
        let distinct = Set(reds[60..<200]).count
        // 8-bit would give 3 levels here. Smart filters' results are kept as half floats (as 16-bit
        // documents' pixel layers are), ~20 levels near 0.4: Liquify keeps that precision.
        #expect(distinct > 12, "a 16-bit ramp through Liquify keeps its fine steps: \(distinct) levels (8-bit: 3)")
        // outside the brush the picture is unchanged to within a half float's step
        for x in [2, 5, 250, 253] {
            #expect(abs(Int(reds[x]) - Int(plainRow[x])) <= 24, "x \(x): \(reds[x]) vs \(plainRow[x])")
        }
        // and it's still a ramp: monotone, in range
        #expect(reds[60] < reds[199])
        let r10: Double = Double(reds[10]) / 65535
        let want: Double = 0.40 + 0.01 * 10.0 / 255.0
        #expect(abs(r10 - want) < 0.002, "\(r10)")
    }
}
