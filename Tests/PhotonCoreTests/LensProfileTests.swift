import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Lens Correction's Auto Correction tab: .lcp parsing (both XMP forms), the Adobe Camera Model's
/// directions, interpolation, matching, the stored correction and its rendering.
struct LensProfileTests {
    // MARK: Synthetic profiles

    /// One calibrated shot, written in the attribute form (Camera Raw 7+).
    static func attributeEntry(focal: Double, focus: Double = 10, av: Double = 4, k1: Double, vig: Double = -0.3, raw: Bool = false,
                               lens: String = "TL 16-35mm F4", model: String = "Testcam X1", ca: Bool = true) -> String {
        let caXML = !ca ? "" : #"""
               <stCamera:ChromaticRedGreenModel stCamera:FocalLengthX="0.8" stCamera:FocalLengthY="0.8" stCamera:ImageXCenter="0.5"
                stCamera:ImageYCenter="0.5" stCamera:ScaleFactor="1.002" stCamera:RadialDistortParam1="0.001"/>
               <stCamera:ChromaticBlueGreenModel stCamera:FocalLengthX="0.8" stCamera:FocalLengthY="0.8" stCamera:ImageXCenter="0.5"
                stCamera:ImageYCenter="0.5" stCamera:ScaleFactor="0.998"/>
        """#
        return """
             <rdf:li>
              <rdf:Description
               stCamera:Author="Photon tests"
               stCamera:Make="TESTCO"
               stCamera:Model="\(model)"
               stCamera:CameraRawProfile="\(raw ? "True" : "False")"
               stCamera:Lens="\(lens)"
               stCamera:LensInfo="16/1 35/1 4/1 4/1"
               stCamera:CameraPrettyName="Testco \(model)"
               stCamera:LensPrettyName="Testco \(lens)"
               stCamera:ProfileName="Photon (Testco \(lens))\(raw ? " - RAW" : "")"
               stCamera:SensorFormatFactor="1"
               stCamera:ImageWidth="6000"
               stCamera:ImageLength="4000"
               stCamera:FocalLength="\(focal)"
               stCamera:FocusDistance="\(focus)"
               stCamera:ApertureValue="\(av)">
              <stCamera:AlternateLensNames>
               <rdf:Seq>
                <rdf:li>TESTCO \(lens) Mark II</rdf:li>
               </rdf:Seq>
              </stCamera:AlternateLensNames>
              <stCamera:PerspectiveModel>
               <rdf:Description
                stCamera:Version="2"
                stCamera:FocalLengthX="0.8"
                stCamera:FocalLengthY="0.8"
                stCamera:ImageXCenter="0.5"
                stCamera:ImageYCenter="0.5"
                stCamera:RadialDistortParam1="\(k1)"
                stCamera:RadialDistortParam2="0.01"
                stCamera:TangentialDistortParam1="0.001"
                stCamera:TangentialDistortParam2="-0.002">
        \(caXML)
               <stCamera:VignetteModel
                stCamera:FocalLengthX="0.8"
                stCamera:FocalLengthY="0.8"
                stCamera:VignetteModelParam1="\(vig)"
                stCamera:VignetteModelParam2="0.05"/>
               </rdf:Description>
              </stCamera:PerspectiveModel>
              </rdf:Description>
             </rdf:li>
        """
    }

    static func lcp(_ entries: [String]) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
            xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
           <photoshop:CameraProfiles>
            <rdf:Seq>
        \(entries.joined(separator: "\n"))
            </rdf:Seq>
           </photoshop:CameraProfiles>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    /// The older element form (rdf:parseType="Resource"), with fringes and a vignette.
    static let elementForm = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
        xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
       <photoshop:CameraProfiles>
        <rdf:Seq>
         <rdf:li rdf:parseType="Resource">
          <stCamera:Author>Photon tests</stCamera:Author>
          <stCamera:Make>Phonemaker</stCamera:Make>
          <stCamera:Model>Pocket 4</stCamera:Model>
          <stCamera:CameraRawProfile>False</stCamera:CameraRawProfile>
          <stCamera:CameraPrettyName>Phonemaker Pocket 4</stCamera:CameraPrettyName>
          <stCamera:LensPrettyName>Phonemaker Pocket 4, Back Camera</stCamera:LensPrettyName>
          <stCamera:ProfileName>Photon (Phonemaker Pocket 4, Back Camera)</stCamera:ProfileName>
          <stCamera:ImageWidth>4000</stCamera:ImageWidth>
          <stCamera:ImageLength>3000</stCamera:ImageLength>
          <stCamera:FocalLength>4.2</stCamera:FocalLength>
          <stCamera:FocusDistance>1.3</stCamera:FocusDistance>
          <stCamera:ApertureValue>2.5</stCamera:ApertureValue>
          <stCamera:PerspectiveModel rdf:parseType="Resource">
           <stCamera:Version>2</stCamera:Version>
           <stCamera:FocalLengthX>0.96</stCamera:FocalLengthX>
           <stCamera:FocalLengthY>0.96</stCamera:FocalLengthY>
           <stCamera:ImageXCenter>0.49</stCamera:ImageXCenter>
           <stCamera:ImageYCenter>0.51</stCamera:ImageYCenter>
           <stCamera:RadialDistortParam1>0.2</stCamera:RadialDistortParam1>
           <stCamera:RadialDistortParam2>-1.0</stCamera:RadialDistortParam2>
           <stCamera:RadialDistortParam3>1.3</stCamera:RadialDistortParam3>
           <stCamera:ChromaticRedGreenModel rdf:parseType="Resource">
            <stCamera:FocalLengthX>0.96</stCamera:FocalLengthX>
            <stCamera:ScaleFactor>1.0003</stCamera:ScaleFactor>
            <stCamera:RadialDistortParam1>-0.002</stCamera:RadialDistortParam1>
           </stCamera:ChromaticRedGreenModel>
           <stCamera:ChromaticGreenModel rdf:parseType="Resource">
            <stCamera:FocalLengthX>0.96</stCamera:FocalLengthX>
            <stCamera:RadialDistortParam1>0.21</stCamera:RadialDistortParam1>
           </stCamera:ChromaticGreenModel>
           <stCamera:ChromaticBlueGreenModel rdf:parseType="Resource">
            <stCamera:FocalLengthX>0.96</stCamera:FocalLengthX>
            <stCamera:ScaleFactor>0.9997</stCamera:ScaleFactor>
           </stCamera:ChromaticBlueGreenModel>
           <stCamera:VignetteModel rdf:parseType="Resource">
            <stCamera:FocalLengthX>0.96</stCamera:FocalLengthX>
            <stCamera:VignetteModelParam1>-0.4</stCamera:VignetteModelParam1>
           </stCamera:VignetteModel>
          </stCamera:PerspectiveModel>
         </rdf:li>
        </rdf:Seq>
       </photoshop:CameraProfiles>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    /// A zoom with two focal lengths and two apertures at the wide end.
    static var zoom: String {
        lcp([attributeEntry(focal: 16, av: 2, k1: -0.2, vig: -0.6),
             attributeEntry(focal: 16, av: 6, k1: -0.2, vig: -0.2),
             attributeEntry(focal: 35, av: 4, k1: 0.1, vig: -0.1)])
    }

    static func folder() throws -> URL {
        let d = TestImages.dir().appendingPathComponent("lcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d.appendingPathComponent("Testco"), withIntermediateDirectories: true)
        try zoom.write(to: d.appendingPathComponent("Testco/Testco (TL 16-35mm F4).lcp"), atomically: true, encoding: .utf8)
        try lcp([attributeEntry(focal: 16, k1: -0.25, raw: true), attributeEntry(focal: 35, k1: 0.12, raw: true)])
            .write(to: d.appendingPathComponent("Testco/Testco (TL 16-35mm F4) - RAW.lcp"), atomically: true, encoding: .utf8)
        try lcp([attributeEntry(focal: 50, k1: 0.02, lens: "TL 50mm F1.8")])
            .write(to: d.appendingPathComponent("Testco/Testco (TL 50mm F1.8).lcp"), atomically: true, encoding: .utf8)
        try elementForm.write(to: d.appendingPathComponent("phone.lcp"), atomically: true, encoding: .utf8)
        try "not a profile".write(to: d.appendingPathComponent("broken.lcp"), atomically: true, encoding: .utf8)
        return d
    }

    // MARK: Parsing

    @Test func parsesTheAttributeForm() throws {
        let p = try LensProfile.parse(Data(Self.zoom.utf8))
        #expect(p.make == "TESTCO" && p.model == "Testcam X1" && p.lens == "TL 16-35mm F4")
        #expect(p.lensPrettyName == "Testco TL 16-35mm F4" && p.cameraPrettyName == "Testco Testcam X1")
        #expect(p.profileName == "Photon (Testco TL 16-35mm F4)" && !p.rawProfile)
        #expect(p.alternateLensNames == ["TESTCO TL 16-35mm F4 Mark II"])
        #expect(p.imageWidth == 6000 && p.imageLength == 4000 && p.focalRange == 16...35)
        #expect(p.entries.count == 3)
        let e = p.entries[0]
        #expect(e.focalLength == 16 && e.focusDistance == 10 && e.aperture == 2)
        let d = try #require(e.distortion)
        #expect(d.k1 == -0.2 && d.k2 == 0.01 && d.k3 == 0 && d.p1 == 0.001 && d.p2 == -0.002 && d.fx == 0.8)
        #expect(e.red?.scale == 1.002 && e.red?.k1 == 0.001 && e.blue?.scale == 0.998)
        #expect(e.vignette?.a1 == -0.6 && e.vignette?.a2 == 0.05)
    }

    @Test func parsesTheElementForm() throws {
        let p = try LensProfile.parse(Data(Self.elementForm.utf8))
        #expect(p.make == "Phonemaker" && p.model == "Pocket 4" && p.lens.isEmpty)
        #expect(p.displayName == "Phonemaker Pocket 4, Back Camera" && !p.rawProfile)
        let e = try #require(p.entries.first)
        #expect(e.focalLength == 4.2 && e.aperture == 2.5)
        let d = try #require(e.distortion)
        #expect(d.k1 == 0.2 && d.k2 == -1.0 && d.k3 == 1.3 && d.cx == 0.49 && d.cy == 0.51 && d.fx == 0.96 && d.fy == 0.96)
        #expect(e.green?.k1 == 0.21 && e.red?.scale == 1.0003 && e.red?.k1 == -0.002 && e.blue?.scale == 0.9997)
        // a channel model without its own centre uses the frame's middle; FocalLengthY defaults to X
        #expect(e.red?.cx == 0.5 && e.red?.fy == 0.96)
        #expect(e.vignette?.a1 == -0.4 && e.vignette?.cx == 0.49)
        #expect(throws: (any Error).self) { try LensProfile.parse(Data("<x/>".utf8)) }
    }

    @Test func missingFocalLengthComesFromTheSensor() throws {
        let s = Self.lcp([Self.attributeEntry(focal: 36, k1: 0.1)]).replacingOccurrences(of: "stCamera:FocalLengthX=\"0.8\"", with: "")
            .replacingOccurrences(of: "stCamera:FocalLengthY=\"0.8\"", with: "")
        let p = try LensProfile.parse(Data(s.utf8))
        #expect(abs((p.entries[0].distortion?.fx ?? 0) - 1) < 1e-9, "36 mm on a 36 mm frame: one frame width")
    }

    // MARK: Interpolation

    @Test func interpolatesByFocalLengthAndAperture() throws {
        let p = try LensProfile.parse(Data(Self.zoom.utf8))
        // halfway in focal length between 16 (k1 −0.2) and 35 (k1 0.1)
        let m = p.models(focalLength: 25.5, fNumber: 4, focusDistance: nil)
        #expect(abs((m.distortion?.k1 ?? 9) - (-0.05)) < 1e-9)
        // at 16 mm the vignette goes by aperture: f/4 is APEX 4, halfway between APEX 2 and 6
        let v = p.models(focalLength: 16, fNumber: 4, focusDistance: nil).vignette
        #expect(abs((v?.a1 ?? 9) - (-0.4)) < 1e-9)
        #expect(abs((p.models(focalLength: 16, fNumber: 2, focusDistance: nil).vignette?.a1 ?? 9) - (-0.6)) < 1e-9)
        // outside the calibrated range: the nearest end
        #expect(p.models(focalLength: 70, fNumber: nil, focusDistance: nil).distortion?.k1 == 0.1)
        #expect(p.models(focalLength: 10, fNumber: nil, focusDistance: nil).distortion?.k1 == -0.2)
        // CA as a set
        #expect(p.models(focalLength: 20, fNumber: nil, focusDistance: nil).red?.scale == 1.002)
    }

    // MARK: The camera model's directions

    @Test func distortionAndTangentialDirections() {
        // barrel lens (k1 < 0): the lens put a point nearer the centre than it belongs
        let barrel = LensRadialModel(k1: -0.2)
        let (x, y) = barrel.distort(0.6, 0.3)
        #expect(hypot(x, y) < hypot(0.6, 0.3) && abs(y / x - 0.5) < 1e-12)
        let pin = LensRadialModel(k1: 0.2)
        #expect(hypot(pin.distort(0.6, 0.3).0, pin.distort(0.6, 0.3).1) > hypot(0.6, 0.3))
        // tangential: p1 moves points down (y) by p1·r² on the x axis, p2 moves them along x
        let t = LensRadialModel(p1: 0.01)
        #expect(abs(t.distort(0.5, 0).1 - 0.01 * 0.25) < 1e-12)
        let t2 = LensRadialModel(p2: 0.01)
        #expect(abs(t2.distort(0, 0.5).0 - 0.01 * 0.25) < 1e-12)
    }

    @Test func turningAProfileMatchesTurningThePhoto() {
        let m = LensRadialModel(cx: 0.6, cy: 0.45, fx: 0.8, fy: 0.82, k1: -0.1, k2: 0.02, p1: 0.003, p2: -0.004)
        let t = m.turned(1)
        #expect(abs(t.cx - 0.55) < 1e-12 && t.cy == 0.6 && t.fx == 0.82 && t.fy == 0.8)
        for back in [m.turned(4), m.turned(2).turned(2), m.turned(1).turned(3)] {
            #expect(abs(back.cx - m.cx) < 1e-12 && abs(back.cy - m.cy) < 1e-12 && back.fx == m.fx && back.p1 == m.p1 && back.p2 == m.p2)
        }
        // a point turned clockwise with the photo, (x, y) → (−y, x), distorts to the turned result
        let (x, y) = (0.3, -0.2)
        let a = m.distort(x, y)
        let b = t.distort(-y, x)
        #expect(abs(b.0 - (-a.1)) < 1e-12 && abs(b.1 - a.0) < 1e-12)
    }

    @Test func geometryOnTheCanvas() throws {
        var c = LensProfileCorrection()
        c.distortion = LensRadialModel(fx: 0.8, fy: 0.8, k1: -0.2)
        c.frameAspect = 1.5
        c.autoScale = false
        let layer = CGRect(x: 0, y: 0, width: 300, height: 200)
        let g = try #require(c.geometry(in: layer))
        // the optical centre (frame middle) stays put; a corner reads nearer the centre (barrel removed)
        let mid = g.source(SIMD2(150, 100), channel: 1)
        #expect(abs(mid.x - 150) < 1e-9 && abs(mid.y - 100) < 1e-9)
        let q = g.source(SIMD2(290, 190), channel: 1)
        #expect(hypot(q.x - 150, q.y - 100) < hypot(140, 90))
        // y up on the canvas, y down in the model: a tangential p1 > 0 moves points down the photo
        c.distortion = LensRadialModel(fx: 0.8, fy: 0.8, p1: 0.02)
        let gt = try #require(c.geometry(in: layer))
        #expect(gt.source(SIMD2(250, 100), channel: 1).y < 100)
        // Auto Scale: a pincushion correction needs scaling up, a barrel one fits by scaling down
        c.distortion = LensRadialModel(fx: 0.8, fy: 0.8, k1: 0.15)
        c.autoScale = true
        let up = try #require(c.geometry(in: layer))
        #expect(up.autoScale > 1)
        c.distortion = LensRadialModel(fx: 0.8, fy: 0.8, k1: -0.15)
        let down = try #require(c.geometry(in: layer))
        #expect(down.autoScale < 1)
        for p in [SIMD2(0.0, 0.0), SIMD2(300.0, 200.0), SIMD2(150.0, 0.0), SIMD2(0.0, 100.0)] {
            for s in [up, down] {
                let q = s.source(p, channel: 1)
                #expect(q.x >= -0.6 && q.y >= -0.6 && q.x <= 300.6 && q.y <= 200.6, "Auto Scale keeps the edges filled")
            }
        }
        // fringes: red read further out than green when its scale is above 1
        c.distortion = nil
        c.red = LensRadialModel(fx: 0.8, fy: 0.8, scale: 1.01); c.blue = LensRadialModel(fx: 0.8, fy: 0.8, scale: 0.99)
        c.autoScale = false
        let ca = try #require(c.geometry(in: layer))
        let r = ca.source(SIMD2(280, 150), channel: 0), gr = ca.source(SIMD2(280, 150), channel: 1), b = ca.source(SIMD2(280, 150), channel: 2)
        #expect(r.x > gr.x && b.x < gr.x)
        // vignette gain below 1 away from the centre (divided out: brighter corners)
        c.vignetteModel = LensVignetteModel(fx: 0.8, fy: 0.8, a1: -0.4)
        let v = try #require(c.geometry(in: layer))
        #expect(v.gain(at: SIMD2(150, 100)) == 1 && v.gain(at: SIMD2(300, 200)) < 0.8)
    }

    @Test func frameForCropsAndOtherShapes() {
        var c = LensProfileCorrection()
        c.frameAspect = 1.5
        let square = CGRect(x: 0, y: 0, width: 200, height: 200)
        #expect(c.frameRect(in: square) == CGRect(x: -50, y: 0, width: 300, height: 200))
        #expect(c.cropNote(layerSize: CGSize(width: 200, height: 200))?.contains("centred crop") == true)
        #expect(c.cropNote(layerSize: CGSize(width: 300, height: 200)) == nil)
        // Camera Raw's crop: the right half of the photo, full height
        c.frame = [-1, 0, 2, 1]
        #expect(c.frameRect(in: CGRect(x: 100, y: 0, width: 150, height: 200)) == CGRect(x: -50, y: 0, width: 300, height: 200))
        let ctx = LensProfileContext(shot: nil, crop: CropRect(x: 0.5, y: 0, w: 0.5, h: 1), layerSize: CGSize(width: 150, height: 200))
        #expect(ctx.frame == [-1, 0, 2, 1])
        // a portrait photo from a landscape profile is turned once
        #expect(LensProfileContext(layerSize: CGSize(width: 200, height: 300)).turns(profileAspect: 1.5) == 1)
        #expect(LensProfileContext(layerSize: CGSize(width: 300, height: 200)).turns(profileAspect: 1.5) == 0)
        var shot = LensShotInfo(make: "X"); shot.orientation = 6
        #expect(LensProfileContext(shot: shot, layerSize: CGSize(width: 200, height: 300)).turns(profileAspect: 1.5) == 1)
    }

    @Test func straightenLevelsOrPlumbs() {
        // a line falling 10° to the right: the photo turns 10° anticlockwise (Angle is clockwise-positive)
        let dy = tan(10 * Double.pi / 180) * 100
        #expect(abs(LensCorrection.straightened(0, dx: 100, dy: dy) - 350) < 0.01)
        #expect(abs(LensCorrection.straightened(0, dx: -100, dy: -dy) - 350) < 0.01, "the direction drawn doesn't matter")
        // nearly vertical (−dy is up): plumb. Leaning right at the top it was turned clockwise, so
        // it turns back anticlockwise; leaning left, clockwise
        #expect(abs(LensCorrection.straightened(0, dx: dy, dy: -100) - 350) < 0.01)
        #expect(abs(LensCorrection.straightened(0, dx: -dy, dy: -100) - 10) < 0.01)
        #expect(abs(LensCorrection.straightened(5, dx: 100, dy: 0) - 5) < 0.01)
    }

    // MARK: Library and matching

    @Test func indexesAndMatches() throws {
        let lib = LensProfileLibrary.at([try Self.folder()])
        let all = lib.index()
        #expect(all.count == 4, "the broken file is skipped")
        // a JPEG from the zoom: the rendered-image profile first, then the raw one
        let jpeg = LensShotInfo(make: "TESTCO CORPORATION", model: "Testcam X1", lens: "TL 16-35mm F4", focalLength: 24, fNumber: 5.6)
        let m = lib.matches(for: jpeg)
        #expect(m.count == 2 && m[0].profile.profileName == "Photon (Testco TL 16-35mm F4)" && !m[0].profile.rawProfile)
        #expect(m[0].reason == "lens and camera")
        var raw = jpeg; raw.isRaw = true
        #expect(lib.best(for: raw)?.profile.rawProfile == true)
        // by an alternate lens name, on another body
        let alt = LensShotInfo(make: "Testco", model: "Other Body", lens: "TESTCO TL 16-35mm F4 Mark II")
        #expect(lib.best(for: alt)?.profile.lens == "TL 16-35mm F4")
        // a fixed-lens camera: the profile names no lens
        let phone = LensShotInfo(make: "Phonemaker", model: "Pocket 4", lens: "Pocket 4 back camera 4.2mm f/2.4")
        #expect(lib.best(for: phone)?.profile.cameraPrettyName == "Phonemaker Pocket 4")
        #expect(lib.best(for: LensShotInfo(make: "Nobody", model: "Z", lens: "Q 85mm")) == nil)
        #expect(lib.matches(for: nil).isEmpty)
        // by name, and Search Criteria
        #expect(lib.named("Photon (Testco TL 50mm F1.8)", shot: nil)?.lens == "TL 50mm F1.8")
        #expect(lib.named("tl 50mm", shot: nil)?.lens == "TL 50mm F1.8")
        #expect(lib.search(make: "Testco").count == 3 && lib.search(text: "pocket").count == 1)
        #expect(LensProfileLibrary.brandName("NIKON CORPORATION") == "Nikon" && LensProfileLibrary.brandName("Canon") == "Canon")
    }

    @Test func noProfilesInstalled() throws {
        let empty = TestImages.dir().appendingPathComponent("no-lcp-\(UUID().uuidString)", isDirectory: true)
        let lib = LensProfileLibrary.at([empty])
        #expect(lib.index().isEmpty && lib.best(for: LensShotInfo(make: "Canon", lens: "x")) == nil)
        let f = SmartFilter(.lensCorrection)
        #expect(throws: SmartFilterParams.BadValue.self) {
            try LensProfileOptions.apply([("profile", "auto")], to: f, context: LensProfileContext(shot: LensShotInfo(make: "Canon")), library: lib)
        }
    }

    @Test func headerIndexReadsOnlyTheNames() throws {
        let d = try Self.folder()
        let p = try #require(LensProfileLibrary.header(d.appendingPathComponent("phone.lcp")))
        #expect(p.profileName == "Photon (Phonemaker Pocket 4, Back Camera)" && p.entries.isEmpty)
        let z = try #require(LensProfileLibrary.header(d.appendingPathComponent("Testco/Testco (TL 16-35mm F4).lcp")))
        #expect(z.alternateLensNames == ["TESTCO TL 16-35mm F4 Mark II"] && z.focalRange == 16...35)
    }

    // MARK: Options, storage

    @Test func optionsKeepProfileNamesWhole() throws {
        let (p, rest) = LensProfileOptions.extract(["profile=Adobe (Apple iPhone 4, Back Camera) geometric=off", "ca=on"])
        #expect(p == "Adobe (Apple iPhone 4, Back Camera)" && rest == ["geometric=off", "ca=on"])
        let (q, r2) = LensProfileOptions.extract(["distortion=5 profile=\"Photon (Testco, x) y\" auto-scale=off"])
        #expect(q == "Photon (Testco, x) y" && r2 == ["distortion=5", "auto-scale=off"])
        #expect(LensProfileOptions.extract(["profile-dir=/x"]).profile == nil)
        let (o, rest2) = LensProfileOptions.split([("geometric", "on"), ("distortion", "3"), ("vignette-profile", "off"), ("vignette", "20")])
        #expect(o.map(\.0) == ["geometric", "vignette-profile"] && rest2.map(\.0) == ["distortion", "vignette"])
    }

    @Test func applyingOptionsResolvesForTheShot() throws {
        let lib = LensProfileLibrary.at([try Self.folder()])
        let shot = LensShotInfo(make: "Testco", model: "Testcam X1", lens: "TL 16-35mm F4", focalLength: 25.5, fNumber: 4)
        let ctx = LensProfileContext(shot: shot, layerSize: CGSize(width: 600, height: 400))
        var f = try LensProfileOptions.apply([("profile", "auto"), ("ca", "off")], to: SmartFilter(.lensCorrection), context: ctx, library: lib)
        let p = try #require(f.lensProfile)
        #expect(p.automatic && p.profileName == "Photon (Testco TL 16-35mm F4)" && !p.chromatic && p.geometric)
        #expect(abs((p.distortion?.k1 ?? 9) - (-0.05)) < 1e-9 && p.focalLength == 25.5)
        #expect(p.activeParts == ["geometric distortion", "vignette"])
        // switching profile keeps the checkboxes; none removes it
        f = try LensProfileOptions.apply([("profile", "Photon (Testco TL 50mm F1.8)")], to: f, context: ctx, library: lib)
        #expect(f.lensProfile?.lens == "TL 50mm F1.8" && f.lensProfile?.chromatic == false && f.lensProfile?.automatic == false)
        f = try LensProfileOptions.apply([("profile", "none")], to: f, context: ctx, library: lib)
        #expect(f.lensProfile == nil)
        #expect(throws: SmartFilterParams.BadValue.self) { try LensProfileOptions.apply([("geometric", "on")], to: f, context: ctx, library: lib) }
        #expect(throws: SmartFilterParams.BadValue.self) { try LensProfileOptions.apply([("profile", "auto")], to: SmartFilter(.gaussianBlur), context: ctx, library: lib) }
        #expect(throws: SmartFilterParams.BadValue.self) { try LensProfileOptions.apply([("profile", "No Such Lens")], to: f, context: ctx, library: lib) }
    }

    @Test func lastFilterResolvesAgainForAnotherPhoto() throws {
        let lib = LensProfileLibrary.at([try Self.folder()])
        let wide = LensProfileContext(shot: LensShotInfo(make: "Testco", model: "Testcam X1", lens: "TL 16-35mm F4", focalLength: 16))
        let auto = try #require(try LensProfileOptions.apply([("profile", "auto"), ("ca", "off")], to: SmartFilter(.lensCorrection),
                                                             context: wide, library: lib).lensProfile)
        // Auto on a photo from the 50 mm picks the 50 mm; on one with no match, no profile
        let fifty = LensProfileContext(shot: LensShotInfo(make: "Testco", model: "Testcam X1", lens: "TL 50mm F1.8", focalLength: 50))
        #expect(LensProfileOptions.reresolved(auto, context: fifty, library: lib)?.lens == "TL 50mm F1.8")
        #expect(LensProfileOptions.reresolved(auto, context: fifty, library: lib)?.chromatic == false)
        #expect(LensProfileOptions.reresolved(auto, context: LensProfileContext(), library: lib) == nil)
        // a chosen profile follows the new photo's focal length
        var chosen = auto; chosen.automatic = false
        let tele = LensProfileContext(shot: LensShotInfo(make: "Testco", lens: "TL 16-35mm F4", focalLength: 35))
        #expect(LensProfileOptions.reresolved(chosen, context: tele, library: lib)?.distortion?.k1 == 0.1)
        // …and stays as it was where the profile isn't installed
        #expect(LensProfileOptions.reresolved(chosen, context: tele, library: .at([TestImages.dir().appendingPathComponent("none")])) == chosen)
    }

    @Test func storedCorrectionRoundTripsAndDecodesLeniently() throws {
        let lib = LensProfileLibrary.at([try Self.folder()])
        let shot = LensShotInfo(make: "Testco", model: "Testcam X1", lens: "TL 16-35mm F4", focalLength: 16, fNumber: 8)
        var f = try LensProfileOptions.apply([("profile", "auto")], to: SmartFilter(.lensCorrection, ["distortion": 5]),
                                             context: LensProfileContext(shot: shot, crop: CropRect(x: 0.1, y: 0, w: 0.8, h: 1)), library: lib)
        f.lensProfile?.autoScale = false
        let data = try JSONEncoder().encode(f)
        let back = try JSONDecoder().decode(SmartFilter.self, from: data)
        #expect(back == f && back.lensProfile?.frame?.count == 4 && back.value("distortion") == 5)
        // damaged or unknown fields fall back to defaults; a profile on another kind is dropped
        let json = """
        {"kind":"lensCorrection","values":{},"lensProfile":{"profileName":"X","geometric":"maybe","frameAspect":-3,
         "frame":[1,2],"distortion":{"k1":"bad","k2":0.5},"red":7,"future":{"a":1}}}
        """
        let g = try JSONDecoder().decode(SmartFilter.self, from: Data(json.utf8))
        let p = try #require(g.lensProfile)
        #expect(p.profileName == "X" && p.geometric && p.frameAspect == 1.5 && p.frame == nil && p.red == nil)
        #expect(p.distortion?.k1 == 0 && p.distortion?.k2 == 0.5)
        let blur = try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"kind":"gaussianBlur","lensProfile":{"profileName":"X"}}"#.utf8))
        #expect(blur.lensProfile == nil)
        let old = try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"kind":"lensCorrection","values":{"angle":2}}"#.utf8))
        #expect(old.lensProfile == nil && old.value("angle") == 2)
    }

    @Test func readsTheShotFromAPhoto() throws {
        let url = TestImages.dir().appendingPathComponent("shot-\(UUID().uuidString).jpg")
        TestImages.write(TestImages.cgImage(40, 30) { _, _ in (90, 90, 90) }, to: url, type: .jpeg, props: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TESTCO", kCGImagePropertyTIFFModel: "Testcam X1"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "TL 16-35mm F4", kCGImagePropertyExifFocalLength: 24.0,
                                             kCGImagePropertyExifFNumber: 5.6, kCGImagePropertyExifSubjectDistance: 3.0],
            kCGImagePropertyOrientation: 6,
        ])
        let s = try #require(LensShotInfo.read(url))
        #expect(s.make == "TESTCO" && s.model == "Testcam X1" && s.lens == "TL 16-35mm F4" && s.focalLength == 24 && s.fNumber == 5.6)
        #expect(s.focusDistance == 3 && !s.isRaw && s.turns == 1 && s.summary == "Testco Testcam X1, TL 16-35mm F4, 24 mm, f/5.6")
        let plain = TestImages.dir().appendingPathComponent("plain-\(UUID().uuidString).png")
        TestImages.write(TestImages.cgImage(8, 8) { _, _ in (0, 0, 0) }, to: plain)
        #expect(LensShotInfo.read(plain) == nil)
    }

    // MARK: Rendering

    @Test func rendersTheProfileThroughTheCompositor() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("LensProfile-\(UUID().uuidString).photon", isDirectory: true))
        try package.ensureFolders()
        let renderer = DocumentRenderer(package: package)
        let id = try package.addAsset(image: TestImages.cgImage(300, 200) { _, _ in (128, 128, 128) }, format: .legacy)
        func doc(_ f: SmartFilter) -> PhotonDocument {
            var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 300, pixelHeight: 200, transform: LayerTransform(x: 150, y: 100))))
            l.filters = [f]
            return PhotonDocument(canvas: DocCanvas(width: 300, height: 200), layers: [l])
        }
        func px(_ img: CIImage, _ x: Int, _ y: Int) -> Float {
            let p = TestImages.pixels(img)
            return p.p[(y * p.w + x) * 4]
        }
        var f = SmartFilter(.lensCorrection)
        var c = LensProfileCorrection()
        c.profileName = "Test"
        c.vignetteModel = LensVignetteModel(fx: 0.8, fy: 0.8, a1: -0.5)
        c.frameAspect = 1.5
        f.lensProfile = c
        let out = renderer.render(doc(f), scale: 1)
        let plain = renderer.render(doc(SmartFilter(.lensCorrection)), scale: 1)
        #expect(abs(px(out, 150, 100) - px(plain, 150, 100)) < 0.01, "the centre keeps its brightness")
        #expect(px(out, 4, 4) > px(plain, 4, 4) + 0.05, "the corners are brightened (vignette divided out)")
        // switching the vignette off renders as without the profile
        f.lensProfile?.vignette = false
        #expect(abs(px(renderer.render(doc(f), scale: 1), 4, 4) - px(plain, 4, 4)) < 0.01)
        // distortion with Transparency edges and no Auto Scale: a pincushion fix leaves the corners empty
        var g = SmartFilter(.lensCorrection)
        var d = LensProfileCorrection()
        d.distortion = LensRadialModel(fx: 0.8, fy: 0.8, k1: 0.3)
        d.autoScale = false
        d.frameAspect = 1.5
        g.lensProfile = d
        let warped = TestImages.pixels(renderer.render(doc(g), scale: 1))
        #expect(warped.p[(2 * warped.w + 2) * 4 + 3] < 0.05 && warped.p[(100 * warped.w + 150) * 4 + 3] > 0.99)
        g.lensProfile?.autoScale = true
        let filled = TestImages.pixels(renderer.render(doc(g), scale: 1))
        #expect(filled.p[(2 * filled.w + 2) * 4 + 3] > 0.95, "Auto Scale fills the corners")
    }
}
