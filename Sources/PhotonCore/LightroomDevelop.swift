import Foundation
import ImageIO

/// A catalog's develop settings (Lightroom's own table, `s = { Exposure2012 = 0.35, … }`) as Photon's. The sliders
/// both have go through `XMPDevelop`; on top come what only makes sense photo by photo: the crop with its
/// angle, Transform, curves, colour grading, masks and healing spots, turned the way the photo is.
/// What Photon has no match for is named, never dropped in silence.
public enum LightroomDevelop {
    /// What has to be known about the photo.
    public struct Photo: Sendable {
        public var isRAW: Bool
        /// The size before it's turned.
        public var width: Double, height: Double
        /// How Lightroom shows it, and how the file itself says to (EXIF 1…8).
        public var shown: Int, file: Int
        /// The finished size Lightroom worked out, when the catalog has it.
        public var cropped: (width: Double, height: Double)?
        public init(isRAW: Bool, width: Double, height: Double, shown: Int = 1, file: Int = 1, cropped: (width: Double, height: Double)? = nil) {
            self.isRAW = isRAW; self.width = width; self.height = height; self.shown = shown; self.file = file; self.cropped = cropped
        }
    }

    public struct Result: Sendable {
        public var settings = EditSettings()
        /// Settings Photon has no place for, each once.
        public var dropped: [String] = []
        /// What's there, but found or worked out again, so it can look a little different.
        public var approximate: [String] = []
        /// Nothing but the settings Lightroom gives every photo.
        public var isStarting = false
    }

    public static func convert(_ text: String, photo: Photo) -> Result? {
        var p = LuaParser(text)
        guard let t = try? p.document(), case .table(_, let f) = t else { return nil }
        return convert(f, photo: photo)
    }

    static func convert(_ f: [String: LuaValue], photo: Photo) -> Result? {
        guard !f.isEmpty else { return nil }
        var c = Converter(f: f, photo: photo)
        c.run()
        return c.out
    }

    /// Lightroom's two letters for how a photo is turned: where the top edge's ends (A, B) go, the corners
    /// lettered clockwise from the top left. EXIF's number for the same.
    public static func exif(_ letters: String?) -> Int? { letters.flatMap { ["AB": 1, "BA": 2, "CD": 3, "DC": 4, "AD": 5, "BC": 6, "CB": 7, "DA": 8][$0.uppercased()] } }

    /// A place on the stored picture (0…1) as it's shown.
    static func shown(_ x: Double, _ y: Double, _ exif: Int) -> (x: Double, y: Double) {
        switch exif {
        case 2: (1 - x, y)
        case 3: (1 - x, 1 - y)
        case 4: (x, 1 - y)
        case 5: (y, x)
        case 6: (1 - y, x)
        case 7: (1 - y, 1 - x)
        case 8: (y, 1 - x)
        default: (x, y)
        }
    }

    /// The clockwise quarter turns from how the file shows itself to how Lightroom does; nil when one is mirrored.
    static func turns(from file: Int, to shown: Int) -> Int? {
        let want = Self.shown(0.2, 0.3, shown)
        var p = Self.shown(0.2, 0.3, file)
        for k in 0..<4 {
            if abs(p.x - want.x) < 1e-9, abs(p.y - want.y) < 1e-9 { return k }
            p = (1 - p.y, p.x)
        }
        return nil
    }

    // MARK: Names of what doesn't come across

    /// Settings that aren't brought over: Lightroom's name, and whether the value does something.
    private static let unmatched: [(name: String, keys: [String], neutral: [Double])] = [
        ("Luminance noise reduction: Detail and Contrast", ["LuminanceNoiseReductionContrast"], [0]),
        ("Lens profile: Distortion amount", ["LensProfileDistortionScale"], [100]),
        ("Tone curve: Refine Saturation", ["CurveRefineSaturation"], [100]),
    ]
    private static let localUnmatched: [(name: String, key: String, neutral: Double)] = [
        ("Mask adjustment: Hue", "LocalHue", 0), ("Mask adjustment: Sharpness", "LocalSharpness", 0), ("Mask adjustment: Noise", "LocalLuminanceNoise", 0),
        ("Mask adjustment: Moiré", "LocalMoire", 0), ("Mask adjustment: Defringe", "LocalDefringe", 0), ("Mask adjustment: Grain", "LocalGrain", 0),
        ("Mask adjustment: Color", "LocalToningSaturation", 0), ("Mask adjustment: Refine Saturation", "LocalCurveRefineSaturation", 100),
        ("Mask adjustment: Exposure (before 2012)", "LocalExposure", 0), ("Mask adjustment: Brightness (before 2012)", "LocalBrightness", 0),
        ("Mask adjustment: Contrast (before 2012)", "LocalContrast", 0), ("Mask adjustment: Clarity (before 2012)", "LocalClarity", 0),
    ]

    private struct Converter {
        let f: [String: LuaValue]
        let photo: Photo
        var out = Result()

        /// The photo as Photon shows it, and the way from there to the picture Transform makes.
        var W = 0.0, H = 0.0
        var matrix = Matrix3.identity
        var isWarped = false

        init(f: [String: LuaValue], photo: Photo) { self.f = f; self.photo = photo }

        func num(_ k: String) -> Double? { Self.number(f[k]) }
        static func number(_ v: LuaValue?) -> Double? {
            let n: Double? = switch v {
            case .number(let n): n
            case .string(let s): Double(s.hasPrefix("+") ? String(s.dropFirst()) : s)
            case .bool(let b): b ? 1 : 0
            default: nil
            }
            return n.flatMap { $0.isFinite ? $0 : nil }
        }
        mutating func drop(_ s: String) { if !out.dropped.contains(s) { out.dropped.append(s) } }
        mutating func roughly(_ s: String) { if !out.approximate.contains(s) { out.approximate.append(s) } }

        mutating func run() {
            // the crop and Transform have their own way; the rest of what XMP has too goes that way
            var v: [String: String] = [:]
            for (k, x) in f where !k.hasPrefix("Crop") && k != "HasCrop" { if let s = x.string { v[k] = s } }
            if !photo.isRAW {
                // (a photo that isn't a RAW has its white balance beside the RAW's, −100…100)
                v["WhiteBalance"] = "Custom"
                v["Temperature"] = f["IncrementalTemperature"]?.string ?? "0"
                v["Tint"] = f["IncrementalTint"]?.string ?? "0"
            }
            out.settings = XMPDevelop.settings(v, isRAW: photo.isRAW) ?? EditSettings()
            oldProcess()
            curves()
            colour()
            lens()
            let sideways = photo.shown >= 5
            W = max(sideways ? photo.height : photo.width, 1); H = max(sideways ? photo.width : photo.height, 1)
            if let k = LightroomDevelop.turns(from: photo.file, to: photo.shown) { out.settings.quarterTurns = k } else { drop("Flip") }
            geometry()
            retouch()
            masks()
            named()
            starting()
        }

        // MARK: Sliders

        mutating func oldProcess() {
            guard let pv = num("ProcessVersion"), pv < 6.7 else { return }
            if let e = num("Exposure") { out.settings.light.exposure = min(max(e, -5), 5) }
            if let c = num("Clarity") { out.settings.light.clarity = min(max(c, -100), 100) }
            for (k, n, neutral) in [("Contrast", "Contrast", [0, 25.0]), ("Brightness", "Brightness", [0, 50]), ("Shadows", "Blacks", [0, 5]), ("HighlightRecovery", "Recovery", [0]), ("FillLight", "Fill Light", [0])] {
                if let x = num(k), !neutral.contains(x) { drop("\(n) (process version from before 2012)") }
            }
            roughly("Process version from before 2012")
        }

        mutating func curves() {
            func points(_ k: String) -> [CurvePoint]? {
                let a = (f[k]?.array ?? []).compactMap { Self.number($0) }
                guard a.count >= 4, a.count % 2 == 0 else { return nil }
                var out: [CurvePoint] = []
                for i in stride(from: 0, to: a.count, by: 2) {
                    let p = CurvePoint(min(max(a[i], 0), 255), min(max(a[i + 1], 0), 255))
                    if let l = out.last, p.x <= l.x { continue }
                    out.append(p)
                }
                return out.count >= 2 ? out : nil
            }
            func set(_ k: String, _ path: WritableKeyPath<ToneCurveParams, Double>, _ r: ClosedRange<Double> = -100...100) {
                if let n = num(k) { out.settings.toneCurve[keyPath: path] = min(max(n, r.lowerBound), r.upperBound) }
            }
            set("ParametricShadows", \.shadows); set("ParametricDarks", \.darks); set("ParametricLights", \.lights); set("ParametricHighlights", \.highlights)
            set("ParametricShadowSplit", \.shadowSplit, 0...100); set("ParametricMidtoneSplit", \.midSplit, 0...100); set("ParametricHighlightSplit", \.highlightSplit, 0...100)
            let old = (num("ProcessVersion") ?? 15) < 6.7
            if let c = points(old ? "ToneCurve" : "ToneCurvePV2012") { out.settings.toneCurve.rgb = c }
            if let c = points("ToneCurvePV2012Red") { out.settings.toneCurve.red = c }
            if let c = points("ToneCurvePV2012Green") { out.settings.toneCurve.green = c }
            if let c = points("ToneCurvePV2012Blue") { out.settings.toneCurve.blue = c }
        }

        mutating func colour() {
            func wheel(_ hue: String, _ sat: String, _ lum: String) -> GradeWheel {
                GradeWheel(hue: min(max(num(hue) ?? 0, 0), 360), saturation: min(max(num(sat) ?? 0, 0), 100), luminance: min(max(num(lum) ?? 0, -100), 100))
            }
            var g = ColorGradingParams()
            g.shadows = wheel("SplitToningShadowHue", "SplitToningShadowSaturation", "ColorGradeShadowLum")
            g.highlights = wheel("SplitToningHighlightHue", "SplitToningHighlightSaturation", "ColorGradeHighlightLum")
            g.midtones = wheel("ColorGradeMidtoneHue", "ColorGradeMidtoneSat", "ColorGradeMidtoneLum")
            g.global = wheel("ColorGradeGlobalHue", "ColorGradeGlobalSat", "ColorGradeGlobalLum")
            // (Split Toning, before Color Grading, was a full blend)
            g.blending = min(max(num("ColorGradeBlending") ?? 100, 0), 100)
            g.balance = min(max(num("SplitToningBalance") ?? 0, -100), 100)
            if !g.isNeutral { out.settings.colorGrading = g }

            func c(_ k: String) -> Double { min(max(num(k) ?? 0, -100), 100) }
            out.settings.calibration.shadowsTint = c("ShadowTint")
            out.settings.calibration.redHue = c("RedHue"); out.settings.calibration.redSaturation = c("RedSaturation")
            out.settings.calibration.greenHue = c("GreenHue"); out.settings.calibration.greenSaturation = c("GreenSaturation")
            out.settings.calibration.blueHue = c("BlueHue"); out.settings.calibration.blueSaturation = c("BlueSaturation")

            if out.settings.light.treatment.monochrome {
                out.settings.light.treatment = Treatment(monochrome: true, mix: ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"].map { num("GrayMixer" + $0) ?? 0 })
            }
            profile()
        }

        mutating func profile() {
            let looks = ["adobe color": "color", "adobe standard": "color", "adobe neutral": "neutral", "adobe vivid": "vivid", "adobe landscape": "landscape", "adobe portrait": "portrait",
                         "adobe monochrome": "monochrome"]
            if let n = f["Look"]?["Name"]?.string, !n.isEmpty {
                if let l = looks[n.lowercased()] {
                    out.settings.light.profile = ProfileSetting(name: l, amount: (Self.number(f["Look"]?["Amount"]) ?? 1) * 100)
                } else { drop("Profile “\(n)”") }
            } else if let n = f["CameraProfile"]?.string, !n.isEmpty, n.lowercased() != "embedded", n.lowercased() != "color", n.lowercased() != "adobe embedded" {
                if let l = looks[n.lowercased()] { out.settings.light.profile = ProfileSetting(name: l) } else { drop("Camera profile “\(n)”") }
            }
        }

        mutating func lens() {
            if num("LensProfileEnable") == 1 { out.settings.lens.profile = true }
            if let v = num("LensProfileVignettingScale") { out.settings.lens.profileVignetting = min(max(v, 0), 200) }
            func c(_ k: String) -> Double { min(max(num(k) ?? 0, -100), 100) }
            out.settings.lens.distortion = c("LensManualDistortionAmount")
            out.settings.lens.vignetting = c("VignetteAmount")
            if let m = num("VignetteMidpoint") { out.settings.lens.vignettingMidpoint = min(max(m, 0), 100) }
            if out.settings.lens.distortion != 0 { roughly("Lens: manual Distortion") }
        }

        // MARK: Crop and Transform

        mutating func geometry() {
            var t = TransformParams()
            t.constrainCrop = false
            func v(_ k: String, _ d: Double = 0) -> Double { num(k) ?? d }
            // Lightroom's strength, measured on a photo cropped to what its Vertical left: 0.43 of half the short side at
            // 100, the top widening as it goes down (Photon's goes the other way, and is 0.6 of half of each side)
            let short = min(W, H), k = 0.43 / 0.6
            t.vertical = min(max(-v("PerspectiveVertical") * k * H / short, -100), 100)
            t.horizontal = min(max(v("PerspectiveHorizontal") * k * W / short, -100), 100)
            t.rotate = v("PerspectiveRotate")
            t.aspect = min(max(v("PerspectiveAspect"), -50), 50)
            t.scale = min(max(v("PerspectiveScale", 100), 50), 150)
            t.offsetX = min(max(v("PerspectiveX"), -30), 30); t.offsetY = min(max(v("PerspectiveY"), -30), 30)
            let moved = t.vertical != 0 || t.horizontal != 0 || t.rotate != 0 || t.aspect != 0 || t.scale != 100 || t.offsetX != 0 || t.offsetY != 0
            if moved { roughly("Transform sliders") }
            let modes: [Int: UprightMode] = [1: .auto, 2: .full, 3: .level, 4: .vertical]
            let upright = Int(v("PerspectiveUpright").within(100))
            if let m = modes[upright] { t.upright = UprightCorrection(mode: m); roughly("Upright") } else if upright == 5 { drop("Upright: Guided") }

            // the crop: two opposite corners on the picture, and the angle its sides lie at
            let l = v("CropLeft"), top = v("CropTop"), r = v("CropRight", 1), b = v("CropBottom", 1)
            let isCrop = (l, top, r, b) != (0, 0, 1, 1) && r > l && b > top || v("CropAngle") != 0
            guard isCrop else {
                if moved || t.upright.mode != .off { out.settings.transform = t }
                finish(t)
                return
            }
            let a = LightroomDevelop.shown(l, top, photo.shown), c = LightroomDevelop.shown(r, b, photo.shown)
            var angle = v("CropAngle") * ([2, 4, 5, 7].contains(photo.shown) ? -1 : 1)
            func box(_ degrees: Double) -> CGRect {
                let q = degrees * .pi / 180
                func turn(_ p: (x: Double, y: Double)) -> CGPoint {
                    let x = (p.x - 0.5) * W, y = (p.y - 0.5) * H
                    return CGPoint(x: x * cos(q) + y * sin(q), y: -x * sin(q) + y * cos(q))
                }
                let p = turn(a), s = turn(c)
                return CGRect(x: min(p.x, s.x), y: min(p.y, s.y), width: abs(s.x - p.x), height: abs(s.y - p.y))
            }
            var rect = box(angle)
            // the size Lightroom worked out tells which way it's turned, should this photo be the other way
            if angle != 0, let want = photo.cropped {
                func off(_ g: CGRect) -> Double {
                    let w = Double(g.width), h = Double(g.height)
                    return min(abs(w - want.width) + abs(h - want.height), abs(w - want.height) + abs(h - want.width))
                }
                let other = box(-angle)
                if off(other) < off(rect) * 0.25, off(other) < 0.02 * (W + H) { rect = other; angle = -angle }
            }
            guard rect.width >= 1, rect.height >= 1 else { finish(t); return }
            // Photon straightens in Transform and crops what's then on the canvas: a crop that reaches past it is made to fit
            if angle != 0 {
                let ox = t.offsetX / 100 * W, oy = t.offsetY / 100 * H, q = -angle * .pi / 180
                t.offsetX = (ox * cos(q) - oy * sin(q)) / W * 100; t.offsetY = (ox * sin(q) + oy * cos(q)) / H * 100
                t.rotate -= angle
            }
            let reach = max(max(abs(rect.minX), abs(rect.maxX)) / (W / 2), max(abs(rect.minY), abs(rect.maxY)) / (H / 2))
            if reach > 1 {
                let s = max(1 / reach, 50 / t.scale)
                t.scale *= s; t.offsetX *= s; t.offsetY *= s
                rect = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)
            }
            var crop = CropRect(x: Double(rect.minX) / W + 0.5, y: Double(rect.minY) / H + 0.5, w: Double(rect.width) / W, h: Double(rect.height) / H)
            crop.x = min(max(crop.x, 0), 1); crop.y = min(max(crop.y, 0), 1)
            crop.w = min(crop.w, 1 - crop.x); crop.h = min(crop.h, 1 - crop.y)
            if t != { var d = TransformParams(); d.constrainCrop = false; return d }() { out.settings.transform = t }
            // Lightroom's perspective isn't quite Photon's: a corner that would be just off the picture is taken in
            if moved, t.upright.mode == .off {
                let m = Geometry.outputMatrix(t, width: W, height: H).inverse()
                func inside(_ c: CropRect) -> Bool {
                    [(c.x, c.y), (c.x + c.w, c.y), (c.x, c.y + c.h), (c.x + c.w, c.y + c.h)].allSatisfy { x, y in
                        let p = m.apply(x * W, y * H)
                        return p.w > 0 && p.x >= -1 && p.y >= -1 && p.x <= W + 1 && p.y <= H + 1
                    }
                }
                var k = 1.0
                let whole = crop
                while !inside(crop), k > 0.7 {
                    k -= 0.005
                    crop.w = whole.w * k; crop.h = whole.h * k
                    crop.x = whole.x + (whole.w - crop.w) / 2; crop.y = whole.y + (whole.h - crop.h) / 2
                }
            }
            if !crop.isFull { out.settings.crop = crop }
            finish(t)
        }

        private mutating func finish(_ t: TransformParams) {
            guard !t.isIdentity else { return }
            isWarped = true
            matrix = Geometry.outputMatrix(t, width: W, height: H)
        }

        // MARK: Places on the photo

        /// A place on the stored picture (0…1) on the picture Transform makes.
        func place(_ x: Double, _ y: Double) -> CurvePoint {
            let p = LightroomDevelop.shown(x.within(100), y.within(100), photo.shown)
            guard isWarped else { return CurvePoint(p.x, p.y) }
            let q = matrix.apply(p.x * W, p.y * H)
            return CurvePoint((q.x / W).within(1e4), (q.y / H).within(1e4))
        }
        /// A radius (of the long side) as a stroke's size there.
        func size(_ radius: Double) -> Double { 2 * max(radius.within(10), 0) * max(W, H) / W * (isWarped ? out.settings.transform.scale / 100 : 1) }

        /// A brush's dabs as strokes: `r` changes the radius, `d` puts a dab down.
        func strokes(_ m: LuaValue) -> [BrushStroke] {
            var radius = Self.number(m["Radius"]) ?? 0.01
            let hard = min(max(Self.number(m["CenterWeight"]) ?? 0.5, 0), 1), flow = min(max(Self.number(m["Flow"]) ?? 1, 0.01), 1)
            var out: [BrushStroke] = [], points: [CurvePoint] = [], drawn = radius
            var last: (Double, Double)?
            func close() {
                if !points.isEmpty { out.append(BrushStroke(points: points, size: size(drawn), hardness: hard, flow: flow)) }
                points = []
            }
            let long = max(photo.width, photo.height, 1)
            for d in m["Dabs"]?.array ?? [] {
                guard let s = d.string else { continue }
                let w = s.split(separator: " ")
                if w.first == "r", w.count > 1, let r = Double(w[1]), r.isFinite { radius = r; continue }
                guard w.first == "d", w.count > 2, let x = Double(w[1]), let y = Double(w[2]), x.isFinite, y.isFinite else { continue }
                // a new stroke for another size, and where the brush was lifted
                let gap = last.map { hypot((x - $0.0) * photo.width, (y - $0.1) * photo.height) / long } ?? 0
                if !points.isEmpty, abs(radius - drawn) > drawn * 0.2 || gap > 3 * max(radius, 1e-4) { close() }
                if points.isEmpty { drawn = radius }
                points.append(place(x, y))
                last = (x, y)
            }
            close()
            return out
        }

        // MARK: Healing

        mutating func retouch() {
            var strokes: [RetouchStroke] = []
            func add(_ kind: String, _ drawn: [BrushStroke], from: CurvePoint, to: CurvePoint, opacity: Double) {
                for var s in drawn {
                    s.opacity = min(max(opacity, 0), 1)
                    strokes.append(RetouchStroke(heal: kind != "clone", stroke: s, dx: from.x - to.x, dy: from.y - to.y))
                }
            }
            for a in f["RetouchAreas"]?.array ?? [] {
                let kind = a["SpotType"]?.string ?? "heal"
                guard kind == "heal" || kind == "clone" else { drop("Remove tool areas (Content-Aware and Generative)"); continue }
                let list = (a["Masks"]?.array ?? []).filter { Self.number($0["MaskActive"]) != 0 && Self.number($0["MaskValue"]) != 0 }
                func at(_ m: LuaValue) -> (Double, Double)? {
                    if let x = Self.number(m["X"]), let y = Self.number(m["Y"]) { return (x, y) }
                    for d in m["Dabs"]?.array ?? [] {
                        let w = (d.string ?? "").split(separator: " ")
                        if w.first == "d", w.count > 2, let x = Double(w[1]), let y = Double(w[2]) { return (x, y) }
                    }
                    return nil
                }
                guard let first = list.first.flatMap(at), let sx = Self.number(a["SourceX"]), let sy = Self.number(a["OffsetY"]) ?? Self.number(a["SourceY"]) else {
                    drop("Healing spots without a source"); continue
                }
                let from = place(sx, sy), to = place(first.0, first.1)
                let hard = 1 - min(max(Self.number(a["Feather"]) ?? 0, 0), 1)
                for m in list {
                    if m["What"]?.string == "Mask/Ellipse", let c = at(m) {
                        add(kind, [BrushStroke(points: [place(c.0, c.1)], size: size(Self.number(m["SizeX"]) ?? 0.01), hardness: hard)], from: from, to: to, opacity: Self.number(a["Opacity"]) ?? 1)
                    } else { add(kind, self.strokes(m), from: from, to: to, opacity: Self.number(a["Opacity"]) ?? 1) }
                }
            }
            // before Lightroom 5: "centerX = 0.4, centerY = …, radius = …, sourceX = …, spotType = clone"
            if f["RetouchAreas"] == nil {
                for s in (f["RetouchInfo"]?.array ?? []).compactMap(\.string) {
                    var v: [String: String] = [:]
                    for part in s.split(separator: ",") {
                        let kv = part.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
                        if kv.count == 2 { v[kv[0]] = kv[1] }
                    }
                    func n(_ k: String) -> Double? { v[k].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
                    guard let x = n("centerX"), let y = n("centerY"), let r = n("radius"), let sx = n("sourceX"), let sy = n("sourceY") else { continue }
                    let to = place(x, y)
                    add(v["spotType"] ?? "heal", [BrushStroke(points: [to], size: size(r), hardness: 0.5)], from: place(sx, sy), to: to, opacity: 1)
                }
            }
            guard !strokes.isEmpty else { return }
            if out.settings.transform.upright.mode != .off { drop("Healing spots on a photo with Upright"); return }
            out.settings.layers.append(Layer(.retouch(Retouch(strokes: strokes)), name: "Healing"))
            roughly("Healing and cloning")
        }

        // MARK: Masks

        mutating func masks() {
            let lists = ["MaskGroupBasedCorrections", "GradientBasedCorrections", "CircularGradientBasedCorrections", "PaintBasedCorrections"]
            for c in lists.flatMap({ f[$0]?.array ?? [] }) {
                var light = LightParams()
                let amount = min(max(Self.number(c["CorrectionAmount"]) ?? 1, 0), 2)
                func set(_ k: String, _ path: WritableKeyPath<LightParams, Double>, scale: Double = 100, limit: Double = 100) {
                    if let n = Self.number(c[k]) { light[keyPath: path] = min(max(n * scale * amount, -limit), limit) }
                }
                set("LocalExposure2012", \.exposure, scale: 4, limit: 5)
                set("LocalContrast2012", \.contrast); set("LocalHighlights2012", \.highlights); set("LocalShadows2012", \.shadows)
                set("LocalWhites2012", \.whites); set("LocalBlacks2012", \.blacks); set("LocalClarity2012", \.clarity)
                set("LocalDehaze", \.dehaze); set("LocalTexture", \.texture); set("LocalSaturation", \.saturation)
                set("LocalTemperature", \.temperature); set("LocalTint", \.tint)
                for u in LightroomDevelop.localUnmatched { if let n = Self.number(c[u.key]), abs(n - u.neutral) > 1e-6 { drop(u.name) } }
                for k in ["MainCurve", "RedCurve", "GreenCurve", "BlueCurve"] {
                    let a = (c[k]?.array ?? []).compactMap { $0.string }
                    if a.count > 2 { drop("Mask adjustment: Curve") }
                }
                if !(c["LocalPointColors"]?.array ?? []).isEmpty { drop("Mask adjustment: Point Color") }
                guard !light.isDefault else { continue }

                var items: [MaskItem] = []
                var isWhole = true
                for m in c["CorrectionMasks"]?.array ?? [] where Self.number(m["MaskActive"]) != 0 {
                    let parts = part(m)
                    if parts.isEmpty { isWhole = false }
                    items += parts
                }
                if let r = c["CorrectionRangeMask"], Self.number(r["Type"]) ?? 0 != 0 {
                    if let s = range(r) { items.append(MaskItem(.subtract, s, inverted: Self.number(r["Invert"]) != 1)) } else { isWhole = false }
                }
                guard !items.isEmpty else { drop("Masks of a kind Photon doesn't have"); continue }
                if !isWhole { roughly("Masks with a part Photon doesn't have") }
                if out.settings.transform.upright.mode != .off, items.contains(where: { switch $0.shape { case .stroke, .linear, .radial: true; default: false } }) {
                    roughly("Drawn masks on a photo with Upright")
                }
                var l = Layer(.develop({ var d = LocalDevelop(); d.light = light; return d }()), name: c["CorrectionName"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "Mask \(out.settings.layers.count + 1)")
                l.mask = Mask(items)
                l.visible = Self.number(c["CorrectionActive"]) != 0
                out.settings.layers.append(l)
            }
        }

        /// One component of a mask, as Photon's (a brush is one item per stroke); empty for one Photon doesn't have.
        /// `brush`: the container a component lies in (its own Invert and Intersect go for all it holds).
        private mutating func part(_ m: LuaValue, in brush: (inverted: Bool, joins: Bool, value: Double)? = nil) -> [MaskItem] {
            let isInverted = (Self.number(m["MaskInverted"]) == 1) != (brush?.inverted ?? false)
            // 0 adds; 1 keeps what's in both, so with the shape inverted it takes the shape away
            let joins = brush?.joins ?? ((Self.number(m["MaskBlendMode"]) ?? 0) == 1)
            func item(_ s: MaskShape, flip: Bool = false) -> MaskItem {
                let inv = isInverted != flip
                return joins ? MaskItem(.subtract, s, inverted: !inv) : MaskItem(.add, s, inverted: inv)
            }
            switch m["What"]?.string ?? "" {
            case "Mask/Aggregate":
                // one brush: its strokes are a list inside it (Lightroom Classic 13 and later)
                let held = (m["Masks"]?.array ?? []).filter { Self.number($0["MaskActive"]) != 0 }
                let isWhole = isInverted || joins
                if isWhole, held.count > 1, held.contains(where: { $0["What"]?.string != "Mask/Paint" }) { roughly("Inverted or intersected masks made of several shapes") }
                return held.flatMap { part($0, in: (isInverted, joins, min(max(Self.number(m["MaskValue"]) ?? 1, 0), 1) * (brush?.value ?? 1))) }
            case "Mask/Paint":
                // (a stroke of value 0 is the eraser's)
                let value = min(max(Self.number(m["MaskValue"]) ?? 1, 0), 1)
                return strokes(m).map { s in
                    var s = s
                    if value > 0 { s.opacity = value * (brush?.value ?? 1) }
                    var i = item(.stroke(s))
                    if value == 0 { if i.inverted { i.erases = true } else { i.op = .subtract } }
                    return i
                }
            case "Mask/Gradient":
                guard let zx = Self.number(m["ZeroX"]), let zy = Self.number(m["ZeroY"]), let fx = Self.number(m["FullX"]), let fy = Self.number(m["FullY"]) else { return [] }
                let a = place(fx, fy), b = place(zx, zy)
                return [item(.linear(x1: a.x, y1: a.y, x2: b.x, y2: b.y))]
            case "Mask/CircularGradient":
                guard let t = Self.number(m["Top"]), let l = Self.number(m["Left"]), let b = Self.number(m["Bottom"]), let r = Self.number(m["Right"]) else { return [] }
                return [item(ellipse(l, t, r, b, angle: Self.number(m["Angle"]) ?? 0, feather: (Self.number(m["Feather"]) ?? 50) / 100), flip: Self.number(m["Flipped"]) != 1)]
            case "Mask/RangeMask":
                guard let r = m["CorrectionRangeMask"], let s = range(r) else { return [] }
                return [item(s, flip: Self.number(r["Invert"]) == 1)]
            case "Mask/Image":
                let part: MaskShape? = switch Int((Self.number(m["MaskSubType"]) ?? -1).within(1e6)) {
                case 1: .subject
                case 2: .sky
                case 3: person(Int((Self.number(m["MaskSubCategoryID"]) ?? 0).within(1e6)))
                case 0: Self.number(m["MaskSubCategoryID"]) == 50006 ? .sky : nil
                default: nil
                }
                guard let part else { drop("AI masks: objects and landscape parts"); return [] }
                roughly("AI masks (found again by Photon)")
                return [item(part)]
            default:
                return []
            }
        }

        private func person(_ id: Int) -> MaskShape {
            let parts: [Int: PersonPart] = [2: .face, 3: .eyes, 4: .skin, 5: .hair, 6: .lips, 8: .eyes, 9: .eyebrows, 11: .clothes, 12: .teeth]
            return .people(PeopleSelection(parts: [parts[id] ?? .body]))
        }

        private mutating func range(_ r: LuaValue) -> MaskShape? {
            guard Self.number(r["Type"]) == 2 else {
                drop(Self.number(r["Type"]) == 1 ? "Masks: Color Range" : "Masks: Depth Range")
                return nil
            }
            var v = (r["LumRange"]?.string ?? "").split(separator: " ").compactMap { Double($0) }.filter(\.isFinite)
            if v.count != 4, let lo = Self.number(r["LumMin"]), let hi = Self.number(r["LumMax"]) { let f = Self.number(r["LumFeather"]) ?? 0; v = [lo - f, lo, hi, hi + f] }
            guard v.count == 4 else { drop("Masks: Luminance Range"); return nil }
            return .luminance(lo: min(max(v[1], 0), 1), hi: min(max(v[2], 0), 1), feather: min(max(v[1] - v[0], v[3] - v[2], 0), 1))
        }

        private mutating func ellipse(_ l: Double, _ t: Double, _ r: Double, _ b: Double, angle: Double, feather: Double) -> MaskShape {
            let c = place((l + r) / 2, (t + b) / 2)
            // the half-axes in pixels, turned with the photo; Photon's ellipse lies straight
            let scale = isWarped ? out.settings.transform.scale / 100 : 1
            var rx = abs(r - l) / 2 * photo.width * scale, ry = abs(b - t) / 2 * photo.height * scale
            if photo.shown >= 5 { swap(&rx, &ry) }
            let q = ((angle + (isWarped ? out.settings.transform.rotate : 0)).truncatingRemainder(dividingBy: 180) + 180).truncatingRemainder(dividingBy: 180)
            if q > 45, q < 135 { swap(&rx, &ry) }
            let tilt = min(q.truncatingRemainder(dividingBy: 90), 90 - q.truncatingRemainder(dividingBy: 90))
            if tilt > 2, abs(rx - ry) > 0.05 * max(rx, ry) { roughly("Tilted radial gradients (drawn straight)") }
            return .radial(cx: c.x, cy: c.y, rx: rx / W, ry: ry / H, feather: min(max(feather, 0), 1))
        }

        // MARK: What's left

        mutating func named() {
            for u in LightroomDevelop.unmatched where u.keys.contains(where: { k in num(k).map { n in !u.neutral.contains { abs($0 - n) < 1e-6 } } ?? false }) { drop(u.name) }
            // (a profile's own amounts say nothing while it's off)
            if num("LensProfileEnable") != 1 { out.dropped.removeAll { $0.hasPrefix("Lens profile:") } }
            // (Detail at 50 is where it starts)
            if let d = num("LuminanceNoiseReductionDetail"), d != 50, (num("LuminanceSmoothing") ?? 0) > 0 { drop("Luminance noise reduction: Detail and Contrast") }
            if (num("ColorNoiseReduction") ?? 0) > 0, (num("ColorNoiseReductionDetail") ?? 50) != 50 || (num("ColorNoiseReductionSmoothness") ?? 50) != 50 { drop("Color noise reduction: Detail and Smoothness") }
            if !(f["PointColors"]?.array ?? []).isEmpty { drop("Point Color") }
            if !(f["RedEyeInfo"]?.array ?? []).isEmpty { drop("Red eye corrections") }
            lensBlur()
            if !(f["FilterList"]?.array ?? []).isEmpty { drop("Enhance (Denoise, Super Resolution)") }
            if let s = num("PostCropVignetteStyle"), s > 1, (num("PostCropVignetteAmount") ?? 0) != 0 { drop("Post-crop vignette: Color Priority and Paint Overlay") }
        }

        /// Lens Blur's settings. The depth map Lightroom made is in its own files: Photon works its own out,
        /// and what was painted with Refine stays behind.
        mutating func lensBlur() {
            guard case .table(_, let l)? = f["LensBlur"], let p = XMPLensBlurHDR.lensBlur(l.compactMapValues(\.string)) else { return }
            out.settings.lensBlur = p
            guard p.active else { return }
            roughly("Lens Blur (Photon works out the depth itself)")
        }

        mutating func starting() {
            var e = out.settings
            let d = e.detail
            if [0, 40].contains(d.sharpenAmount), d.sharpenRadius == 1, d.sharpenDetail == 25, d.sharpenMasking == 0, d.noiseLuminance == 0, [0, 25].contains(d.noiseColor) { e.detail = DetailParams() }
            e.quarterTurns = 0
            let l = LensParams()
            e.lens.profile = l.profile            // (off is where Lightroom starts)
            if e.lens.purpleAmount == 0, e.lens.greenAmount == 0 { (e.lens.purpleHueLow, e.lens.purpleHueHigh, e.lens.greenHueLow, e.lens.greenHueHigh) = (l.purpleHueLow, l.purpleHueHigh, l.greenHueLow, l.greenHueHigh) }
            out.isStarting = e.isDefault && out.dropped.isEmpty
        }
    }
}

extension LightroomDevelop.Photo {
    /// What a photo's file says about it; `shown` is how the XMP turns it (nil: as the file does). nil when it can't be read.
    init?(_ url: URL, isRAW: Bool, shown: Int?) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { return nil }
        let file = p[kCGImagePropertyOrientation] as? Int ?? 1
        self.init(isRAW: isRAW, width: w, height: h, shown: shown ?? file, file: file)
    }
}
