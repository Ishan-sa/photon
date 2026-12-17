import CoreGraphics
import Foundation

/// The lens profile chosen in Lens Correction's Auto Correction tab, as stored on the smart
/// filter: which profile (its names, for the UI and for re-matching) and its coefficients resolved
/// for the photo's focal length, aperture and focus distance, turned to the layer's orientation.
/// A document carries everything it needs: it renders the same in the CLI and on a Mac without
/// the profiles installed.
public struct LensProfileCorrection: Codable, Equatable, Hashable, Sendable {
    // MARK: Identity
    public var profileName = ""
    public var make = ""
    public var model = ""
    public var lens = ""
    public var lensPrettyName = ""
    public var cameraPrettyName = ""
    /// Made from raw data (Camera Raw's own profiles) rather than rendered JPEG/TIFF files.
    public var rawProfile = false
    /// The .lcp file's name.
    public var file: String?
    /// Matched from the photo's metadata (Auto); false when picked from the list or loaded.
    public var automatic = false

    // MARK: The shot it was resolved for
    public var focalLength: Double?
    public var fNumber: Double?
    public var focusDistance: Double?

    // MARK: Auto Correction's checkboxes
    public var geometric = true
    public var chromatic = true
    public var vignette = true
    /// Scale the corrected image so its edges stay filled (Auto Scale Image).
    public var autoScale = true

    // MARK: Coefficients (in the layer's orientation)
    public var distortion: LensRadialModel?
    public var red: LensRadialModel?
    public var green: LensRadialModel?
    public var blue: LensRadialModel?
    public var vignetteModel: LensVignetteModel?
    /// The calibration frame's width / height, in the layer's orientation.
    public var frameAspect = 1.5
    /// The whole frame relative to the layer (x, y, w, h; the layer is 0, 0, 1, 1; top-left
    /// origin) when the photo's crop is known; nil = a frame of `frameAspect` centred on the layer.
    public var frame: [Double]?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func s(_ k: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: k)) ?? nil) ?? "" }
        func b(_ k: CodingKeys, _ d: Bool) -> Bool { ((try? c.decodeIfPresent(Bool.self, forKey: k)) ?? nil) ?? d }
        func n(_ k: CodingKeys) -> Double? { ((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil).flatMap { $0.isFinite ? $0 : nil } }
        profileName = s(.profileName); make = s(.make); model = s(.model); lens = s(.lens)
        lensPrettyName = s(.lensPrettyName); cameraPrettyName = s(.cameraPrettyName)
        rawProfile = b(.rawProfile, false)
        file = (try? c.decodeIfPresent(String.self, forKey: .file)) ?? nil
        automatic = b(.automatic, false)
        focalLength = n(.focalLength); fNumber = n(.fNumber); focusDistance = n(.focusDistance)
        geometric = b(.geometric, true); chromatic = b(.chromatic, true); vignette = b(.vignette, true); autoScale = b(.autoScale, true)
        distortion = (try? c.decodeIfPresent(LensRadialModel.self, forKey: .distortion)) ?? nil
        red = (try? c.decodeIfPresent(LensRadialModel.self, forKey: .red)) ?? nil
        green = (try? c.decodeIfPresent(LensRadialModel.self, forKey: .green)) ?? nil
        blue = (try? c.decodeIfPresent(LensRadialModel.self, forKey: .blue)) ?? nil
        vignetteModel = (try? c.decodeIfPresent(LensVignetteModel.self, forKey: .vignetteModel)) ?? nil
        let a = n(.frameAspect) ?? 1.5
        frameAspect = a > 0.05 && a < 20 ? a : 1.5
        let f = (try? c.decodeIfPresent([Double].self, forKey: .frame)) ?? nil
        frame = f.flatMap { $0.count == 4 && $0.allSatisfy(\.isFinite) && $0[2] > 0 && $0[3] > 0 ? $0 : nil }
    }

    /// The list's name for it.
    public var displayName: String { [lensPrettyName, lens, profileName].first { !$0.isEmpty } ?? "Lens profile" }

    /// "Canon EOS R5 · Canon RF 16mm F2.8 STM (Adobe (Canon RF 16mm F2.8 STM)) at 16 mm, f/8".
    public var summary: String {
        var s = [cameraPrettyName.isEmpty ? model : cameraPrettyName, displayName].filter { !$0.isEmpty }.joined(separator: " · ")
        if !profileName.isEmpty && profileName != displayName { s += " (\(profileName))" }
        var shot: [String] = []
        if let f = focalLength { shot.append("\(LensShotInfo.short(f)) mm") }
        if let n = fNumber { shot.append("f/\(LensShotInfo.short(n))") }
        if !shot.isEmpty { s += " at " + shot.joined(separator: ", ") }
        return s
    }

    /// What it corrects with its checkboxes as they are.
    public var activeParts: [String] {
        var p: [String] = []
        if geometric, distortion.map({ !$0.isIdentity }) ?? false { p.append("geometric distortion") }
        if chromatic, red != nil, blue != nil { p.append("chromatic aberration") }
        if vignette, vignetteModel != nil { p.append("vignette") }
        return p
    }

    public var isActive: Bool { !activeParts.isEmpty }

    // MARK: Resolving

    /// A profile's coefficients for a layer: interpolated for the shot and turned to the layer's
    /// orientation (`turns`: clockwise quarter turns from the sensor to the layer).
    public static func resolve(_ p: LensProfile, context: LensProfileContext, automatic: Bool) -> LensProfileCorrection {
        var c = LensProfileCorrection()
        c.profileName = p.profileName; c.make = p.make; c.model = p.model; c.lens = p.lens
        c.lensPrettyName = p.lensPrettyName; c.cameraPrettyName = p.cameraPrettyName; c.rawProfile = p.rawProfile
        c.file = p.path.map { URL(fileURLWithPath: $0).lastPathComponent }
        c.automatic = automatic
        let shot = context.shot
        c.focalLength = shot?.focalLength; c.fNumber = shot?.fNumber; c.focusDistance = shot?.focusDistance
        let m = p.models(focalLength: shot?.focalLength, fNumber: shot?.fNumber, focusDistance: shot?.focusDistance)
        if shot?.focalLength == nil, let f = p.entries.map(\.focalLength).filter({ $0 > 0 }).min() { c.focalLength = f }
        let turns = context.turns(profileAspect: p.frameAspect)
        c.distortion = m.distortion?.turned(turns)
        c.red = m.red?.turned(turns); c.green = m.green?.turned(turns); c.blue = m.blue?.turned(turns)
        c.vignetteModel = m.vignette?.turned(turns)
        c.frameAspect = turns % 2 == 0 ? p.frameAspect : 1 / p.frameAspect
        c.frame = context.frame
        return c
    }

    /// Keeps the checkboxes (and Auto) of `old` on a newly resolved profile.
    public func keepingSwitches(of old: LensProfileCorrection?) -> LensProfileCorrection {
        guard let old else { return self }
        var c = self
        c.geometric = old.geometric; c.chromatic = old.chromatic; c.vignette = old.vignette; c.autoScale = old.autoScale
        return c
    }

    // MARK: Geometry on the canvas

    /// The calibration frame on the canvas (CI, y up) for a layer occupying `layer`.
    public func frameRect(in layer: CGRect) -> CGRect {
        if let f = frame {
            let w = layer.width * f[2], h = layer.height * f[3]
            return CGRect(x: layer.minX + layer.width * f[0], y: layer.maxY - layer.height * f[1] - h, width: w, height: h)
        }
        let a = layer.width / max(layer.height, 1e-6)
        guard abs(a / frameAspect - 1) > 0.01 else { return layer }
        // a different shape: the layer is a centred crop of the frame
        if a > frameAspect {
            let h = layer.width / frameAspect
            return CGRect(x: layer.minX, y: layer.midY - h / 2, width: layer.width, height: h)
        }
        let w = layer.height * frameAspect
        return CGRect(x: layer.midX - w / 2, y: layer.minY, width: w, height: layer.height)
    }

    /// The layer's shape differs from the profile's frame (a crop): how it is placed.
    public func cropNote(layerSize: CGSize) -> String? {
        if let f = frame, !(abs(f[0]) < 1e-3 && abs(f[1]) < 1e-3 && abs(f[2] - 1) < 1e-3 && abs(f[3] - 1) < 1e-3) {
            return "The photo is cropped: the profile is placed on its full frame."
        }
        guard frame == nil, layerSize.width > 0, layerSize.height > 0 else { return nil }
        let a = layerSize.width / layerSize.height
        guard abs(a / frameAspect - 1) > 0.01 else { return nil }
        return "The layer’s shape (\(LensShotInfo.ratio(a))) differs from the profile’s frame (\(LensShotInfo.ratio(frameAspect))): assuming a centred crop."
    }

    /// Everything the kernel needs for a layer at `layer` (canvas px, CI y up).
    func geometry(in layer: CGRect) -> LensProfileGeometry? {
        guard isActive else { return nil }
        let fr = frameRect(in: layer)
        guard fr.width >= 1, fr.height >= 1 else { return nil }
        var g = LensProfileGeometry()
        let D = Double(max(fr.width, fr.height))
        func cf(_ cx: Double, _ cy: Double, _ fx: Double, _ fy: Double) -> SIMD4<Double> {
            SIMD4(Double(fr.minX) + cx * Double(fr.width), Double(fr.maxY) - cy * Double(fr.height), fx * D, fy * D)
        }
        let main = distortion ?? green ?? LensRadialModel()
        g.main = cf(main.cx, main.cy, main.fx, main.fy)
        g.geo = geometric && distortion != nil
        g.lens = distortion ?? LensRadialModel()
        if chromatic, let r = red, let b = blue {
            let gr = green ?? distortion ?? LensRadialModel(cx: r.cx, cy: r.cy, fx: r.fx, fy: r.fy)
            g.ca = true
            g.caCF = cf(gr.cx, gr.cy, gr.fx, gr.fy)
            g.green = gr; g.red = r; g.blue = b
        }
        if vignette, let v = vignetteModel {
            g.vig = true
            g.vigCF = cf(v.cx, v.cy, v.fx, v.fy)
            g.vignette = v
        }
        g.autoScale = 1
        if autoScale && (g.geo || g.ca) { g.autoScale = g.fillScale(layer) }
        return g
    }
}

/// A profile correction placed on the canvas: centres and focal lengths in canvas px (CI, y up).
/// The same maths as the kernel (`LensCorrection.source`), for its region of interest, Auto Scale
/// and the tests.
struct LensProfileGeometry {
    /// (centre x, centre y, focal x, focal y), canvas px.
    var main = SIMD4<Double>(0, 0, 1, 1)
    var caCF = SIMD4<Double>(0, 0, 1, 1)
    var vigCF = SIMD4<Double>(0, 0, 1, 1)
    var geo = false, ca = false, vig = false
    var lens = LensRadialModel()
    var green = LensRadialModel(), red = LensRadialModel(), blue = LensRadialModel()
    var vignette = LensVignetteModel()
    var autoScale = 1.0

    static func norm(_ p: SIMD2<Double>, _ cf: SIMD4<Double>) -> SIMD2<Double> { SIMD2((p.x - cf.x) / cf.z, (cf.y - p.y) / cf.w) }
    static func denorm(_ d: SIMD2<Double>, _ cf: SIMD4<Double>) -> SIMD2<Double> { SIMD2(cf.x + d.x * cf.z, cf.y - d.y * cf.w) }
    static func warp(_ d: SIMD2<Double>, _ m: LensRadialModel) -> SIMD2<Double> { let (x, y) = m.distort(d.x, d.y); return SIMD2(x, y) }

    /// Where the lens put the corrected point `p` (canvas px) for a channel (0 red, 1 green, 2 blue).
    func source(_ p: SIMD2<Double>, channel: Int, scale s: Double? = nil) -> SIMD2<Double> {
        let k = s ?? autoScale
        if ca {
            var d = Self.norm(p, caCF) / k
            if geo { d = Self.warp(d, green) }
            if channel == 1 { return Self.denorm(d, caCF) }
            let m = channel == 0 ? red : blue
            return Self.denorm(Self.warp(d, m) * m.scale, caCF)
        }
        let d = Self.norm(p, main) / k
        return Self.denorm(geo ? Self.warp(d, lens) : d, main)
    }

    /// The light the lens let through at a source point (1 = none lost).
    func gain(at q: SIMD2<Double>) -> Double {
        guard vig else { return 1 }
        let d = Self.norm(q, vigCF)
        return max(vignette.gain(r2: d.x * d.x + d.y * d.y), 0.05)
    }

    /// Auto Scale Image: the smallest scale (about the optical centre) at which every point of the
    /// layer's border reads from inside the layer, so the corrected image has no empty edges.
    func fillScale(_ b: CGRect) -> Double {
        guard b.width > 2, b.height > 2 else { return 1 }
        var pts: [SIMD2<Double>] = []
        let n = 24
        for i in 0...n {
            let t = Double(i) / Double(n)
            let x = Double(b.minX) + Double(b.width) * t, y = Double(b.minY) + Double(b.height) * t
            pts += [SIMD2(x, Double(b.minY)), SIMD2(x, Double(b.maxY)), SIMD2(Double(b.minX), y), SIMD2(Double(b.maxX), y)]
        }
        let lo = SIMD2(Double(b.minX) - 0.5, Double(b.minY) - 0.5), hi = SIMD2(Double(b.maxX) + 0.5, Double(b.maxY) + 0.5)
        func fits(_ s: Double) -> Bool {
            pts.allSatisfy { p in
                (0...2).allSatisfy { c in
                    let q = source(p, channel: c, scale: s)
                    return q.x >= lo.x && q.y >= lo.y && q.x <= hi.x && q.y <= hi.y
                }
            }
        }
        var a = 0.5, z = 3.0
        if fits(a) { return a }
        if !fits(z) { return 1 }
        for _ in 0..<32 {
            let m = (a + z) / 2
            if fits(m) { z = m } else { a = m }
        }
        return z
    }
}
