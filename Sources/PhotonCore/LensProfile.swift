import Foundation

// Lens profiles for Filter ▸ Lens Correction's Auto Correction tab: Adobe's Lens Correction
// Profiles (.lcp, as Camera Raw and Photoshop install them), parsed, and the Adobe Camera Model
// they describe.
//
// An .lcp file is XMP/RDF: `photoshop:CameraProfiles` holds a `rdf:Seq` of `rdf:li`, one per
// calibrated shot (a focal length, focus distance and aperture), each with the camera and lens
// (stCamera: Make, Model, Lens, LensPrettyName, CameraPrettyName, ProfileName,
// AlternateLensNames, CameraRawProfile, SensorFormatFactor, ImageWidth / ImageLength,
// FocalLength, FocusDistance, ApertureValue) and a `PerspectiveModel` (rectilinear lenses) with
// optional nested `ChromaticRedGreenModel`, `ChromaticGreenModel`, `ChromaticBlueGreenModel` and
// `VignetteModel`. XMP writes each property either as an attribute or as a child element (inside
// `rdf:Description` or `rdf:parseType="Resource"`); both are read.
//
// The Adobe Camera Model (rectilinear), as implemented here:
//
// - Positions are measured from the optical centre (ImageXCenter, ImageYCenter: fractions of the
//   frame's width and height from its top-left corner) and divided by the focal length
//   (FocalLengthX / FocalLengthY, in units of the frame's longer side, max(width, height)), so
//   (x, y) = ((px − cx·W) / (fx·D), (py − cy·H) / (fy·D)) with y down and D = max(W, H). When the
//   focal length is missing it is FocalLength × SensorFormatFactor / 36 (a 36 mm frame).
// - Geometric distortion maps an ideal (corrected) point to where the lens put it:
//     L = 1 + k1·r² + k2·r⁴ + k3·r⁶ + 2·(p1·y + p2·x)
//     x_d = x·L + p2·r²,  y_d = y·L + p1·r²
//   with k1…k3 = RadialDistortParam1–3 and p1, p2 = TangentialDistortParam1–2. Reading the photo at
//   the distorted point for every output pixel removes the distortion (no inversion needed).
// - Chromatic aberration: green is distorted with the green model (ChromaticGreenModel, else the
//   main model); red and blue are then placed relative to green's distorted point (x_g, y_g):
//     x_c = s·(x_g·L_c + p2_c·r_g²), y_c = s·(y_g·L_c + p1_c·r_g²)
//   with the channel's own radial / tangential terms and its ScaleFactor s.
// - Vignetting: the lens darkens a point at radius r (at its position on the sensor) by the gain
//   g = 1 + a1·r² + a2·r⁴ + a3·r⁶ (VignetteModelParam1–3, negative = darker); the correction divides
//   it out, in linear light.
//
// A profile's entries are interpolated as Camera Raw does: linearly between the two nearest focal
// lengths, and within each focal length by focus distance (log scale) for distortion and
// chromatic aberration, or by aperture (APEX ApertureValue = 2·log2(f-number)) for vignetting.

/// One channel's (or the lens's) radial model: centre, focal length and the polynomial terms.
public struct LensRadialModel: Codable, Equatable, Hashable, Sendable {
    /// Optical centre, as a fraction of the frame's width and height from its top-left.
    public var cx = 0.5, cy = 0.5
    /// Focal length in units of the frame's longer side.
    public var fx = 1.0, fy = 1.0
    /// Radial terms (RadialDistortParam1–3).
    public var k1 = 0.0, k2 = 0.0, k3 = 0.0
    /// Tangential terms (TangentialDistortParam1–2).
    public var p1 = 0.0, p2 = 0.0
    /// Red and blue: the channel's size relative to green (ScaleFactor).
    public var scale = 1.0

    public init(cx: Double = 0.5, cy: Double = 0.5, fx: Double = 1, fy: Double = 1, k1: Double = 0, k2: Double = 0, k3: Double = 0,
                p1: Double = 0, p2: Double = 0, scale: Double = 1) {
        self.cx = cx; self.cy = cy; self.fx = fx; self.fy = fy; self.k1 = k1; self.k2 = k2; self.k3 = k3
        self.p1 = p1; self.p2 = p2; self.scale = scale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ def: Double) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil).flatMap { $0.isFinite ? $0 : nil } ?? def }
        cx = d(.cx, 0.5); cy = d(.cy, 0.5); fx = max(d(.fx, 1), 1e-3); fy = max(d(.fy, 1), 1e-3)
        k1 = d(.k1, 0); k2 = d(.k2, 0); k3 = d(.k3, 0); p1 = d(.p1, 0); p2 = d(.p2, 0); scale = d(.scale, 1)
    }

    /// Ideal → distorted, in this model's normalised coordinates (y down).
    public func distort(_ x: Double, _ y: Double) -> (Double, Double) {
        let r2 = x * x + y * y
        let l = 1 + r2 * (k1 + r2 * (k2 + r2 * k3)) + 2 * (p1 * y + p2 * x)
        return (x * l + p2 * r2, y * l + p1 * r2)
    }

    /// Linear mix (t = 0: self, 1: other).
    func mixed(_ o: LensRadialModel, _ t: Double) -> LensRadialModel {
        func m(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return LensRadialModel(cx: m(cx, o.cx), cy: m(cy, o.cy), fx: m(fx, o.fx), fy: m(fy, o.fy), k1: m(k1, o.k1), k2: m(k2, o.k2),
                               k3: m(k3, o.k3), p1: m(p1, o.p1), p2: m(p2, o.p2), scale: m(scale, o.scale))
    }

    /// The same lens seen in a frame turned `turns` quarter-turns clockwise (a portrait photo from
    /// a profile calibrated in landscape): the centre and focal lengths move with the frame and the
    /// tangential vector (p2, p1) turns with it.
    public func turned(_ turns: Int) -> LensRadialModel {
        var m = self
        for _ in 0..<((turns % 4 + 4) % 4) {
            // a point (x, y) of the old frame (y down) lands at (−y, x); the centre at (1 − cy, cx)
            m = LensRadialModel(cx: 1 - m.cy, cy: m.cx, fx: m.fy, fy: m.fx, k1: m.k1, k2: m.k2, k3: m.k3,
                                p1: m.p2, p2: -m.p1, scale: m.scale)
        }
        return m
    }

    public var isIdentity: Bool { k1 == 0 && k2 == 0 && k3 == 0 && p1 == 0 && p2 == 0 && scale == 1 }
}

/// The lens's vignetting: centre, focal length and the gain polynomial.
public struct LensVignetteModel: Codable, Equatable, Hashable, Sendable {
    public var cx = 0.5, cy = 0.5
    public var fx = 1.0, fy = 1.0
    /// VignetteModelParam1–3.
    public var a1 = 0.0, a2 = 0.0, a3 = 0.0

    public init(cx: Double = 0.5, cy: Double = 0.5, fx: Double = 1, fy: Double = 1, a1: Double = 0, a2: Double = 0, a3: Double = 0) {
        self.cx = cx; self.cy = cy; self.fx = fx; self.fy = fy; self.a1 = a1; self.a2 = a2; self.a3 = a3
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ def: Double) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil).flatMap { $0.isFinite ? $0 : nil } ?? def }
        cx = d(.cx, 0.5); cy = d(.cy, 0.5); fx = max(d(.fx, 1), 1e-3); fy = max(d(.fy, 1), 1e-3)
        a1 = d(.a1, 0); a2 = d(.a2, 0); a3 = d(.a3, 0)
    }

    /// How much the lens let through at normalised radius² r2 (1 at the centre).
    public func gain(r2: Double) -> Double { 1 + r2 * (a1 + r2 * (a2 + r2 * a3)) }

    func mixed(_ o: LensVignetteModel, _ t: Double) -> LensVignetteModel {
        func m(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return LensVignetteModel(cx: m(cx, o.cx), cy: m(cy, o.cy), fx: m(fx, o.fx), fy: m(fy, o.fy), a1: m(a1, o.a1), a2: m(a2, o.a2), a3: m(a3, o.a3))
    }

    public func turned(_ turns: Int) -> LensVignetteModel {
        var m = self
        for _ in 0..<((turns % 4 + 4) % 4) { m = LensVignetteModel(cx: 1 - m.cy, cy: m.cx, fx: m.fy, fy: m.fx, a1: m.a1, a2: m.a2, a3: m.a3) }
        return m
    }
}

/// One calibrated shot of a profile.
public struct LensProfileEntry: Equatable, Sendable {
    /// mm.
    public var focalLength: Double
    /// m (0 = not given).
    public var focusDistance: Double
    /// APEX aperture value, 2·log2(f-number) (0 = not given).
    public var aperture: Double
    public var distortion: LensRadialModel?
    public var red: LensRadialModel?
    public var green: LensRadialModel?
    public var blue: LensRadialModel?
    public var vignette: LensVignetteModel?

    public init(focalLength: Double, focusDistance: Double = 0, aperture: Double = 0, distortion: LensRadialModel? = nil,
                red: LensRadialModel? = nil, green: LensRadialModel? = nil, blue: LensRadialModel? = nil, vignette: LensVignetteModel? = nil) {
        self.focalLength = focalLength; self.focusDistance = focusDistance; self.aperture = aperture
        self.distortion = distortion; self.red = red; self.green = green; self.blue = blue; self.vignette = vignette
    }
}

/// A camera + lens profile (one .lcp file).
public struct LensProfile: Equatable, Sendable {
    public var make = ""
    public var model = ""
    public var lens = ""
    public var lensPrettyName = ""
    public var cameraPrettyName = ""
    public var profileName = ""
    public var author = ""
    public var alternateLensNames: [String] = []
    /// Made from raw data (True) or from rendered JPEG/TIFF files (False).
    public var rawProfile = false
    public var sensorFormatFactor = 1.0
    /// The calibration frame, px (sensor orientation).
    public var imageWidth = 0
    public var imageLength = 0
    /// LensInfo's focal range, mm.
    public var focalRange: ClosedRange<Double>?
    public var entries: [LensProfileEntry] = []
    /// The file it was read from.
    public var path: String?

    public init() {}

    /// LensPrettyName, else the profile's name.
    public var displayName: String {
        for s in [lensPrettyName, lens, profileName] where !s.isEmpty { return s }
        return path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "Lens profile"
    }

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func read(_ url: URL) throws -> LensProfile {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ParseError(description: "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)") }
        var p = try parse(data)
        p.path = url.path
        return p
    }

    /// Parses an .lcp's XML (attribute and element forms).
    public static func parse(_ data: Data) throws -> LensProfile {
        let root = LCPXML.tree(data)
        guard let seq = root.first(named: "CameraProfiles")?.first(named: "Seq") ?? root.first(named: "CameraProfiles") else {
            throw ParseError(description: "Not a lens profile (no CameraProfiles)")
        }
        let items = seq.children.filter { $0.name == "li" }.map(LCPXML.resource)
        guard let first = items.first else { throw ParseError(description: "The lens profile has no entries") }
        var p = LensProfile()
        p.identity(first)
        for it in items {
            let fl = it.number("FocalLength") ?? 0
            var e = LensProfileEntry(focalLength: fl, focusDistance: it.number("FocusDistance") ?? 0, aperture: it.number("ApertureValue") ?? 0)
            let fallbackF = fl > 0 ? fl * (it.number("SensorFormatFactor") ?? p.sensorFormatFactor) / 36 : 1
            if let pm = it.nested["PerspectiveModel"] {
                e.distortion = radial(pm, fallbackF: fallbackF)
                e.red = pm.nested["ChromaticRedGreenModel"].map { radial($0, fallbackF: fallbackF) }
                e.green = pm.nested["ChromaticGreenModel"].map { radial($0, fallbackF: fallbackF) }
                e.blue = pm.nested["ChromaticBlueGreenModel"].map { radial($0, fallbackF: fallbackF) }
            }
            // the vignette (and fringes) may also sit beside the model, or in a fisheye model
            let holders = [it.nested["PerspectiveModel"], it, it.nested["FisheyeModel"]].compactMap { $0 }
            if e.red == nil, let r = holders.lazy.compactMap({ $0.nested["ChromaticRedGreenModel"] }).first { e.red = radial(r, fallbackF: fallbackF) }
            if e.blue == nil, let b = holders.lazy.compactMap({ $0.nested["ChromaticBlueGreenModel"] }).first { e.blue = radial(b, fallbackF: fallbackF) }
            if let v = holders.lazy.compactMap({ $0.nested["VignetteModel"] }).first {
                let base = e.distortion
                e.vignette = LensVignetteModel(cx: v.number("ImageXCenter") ?? base?.cx ?? 0.5, cy: v.number("ImageYCenter") ?? base?.cy ?? 0.5,
                                               fx: v.number("FocalLengthX") ?? base?.fx ?? fallbackF,
                                               fy: v.number("FocalLengthY") ?? v.number("FocalLengthX") ?? base?.fy ?? fallbackF,
                                               a1: v.number("VignetteModelParam1") ?? 0, a2: v.number("VignetteModelParam2") ?? 0,
                                               a3: v.number("VignetteModelParam3") ?? 0)
            }
            p.entries.append(e)
        }
        return p
    }

    private static func radial(_ m: LCPXML.Resource, fallbackF: Double) -> LensRadialModel {
        let fx = m.number("FocalLengthX") ?? fallbackF
        return LensRadialModel(cx: m.number("ImageXCenter") ?? 0.5, cy: m.number("ImageYCenter") ?? 0.5,
                               fx: max(fx, 1e-3), fy: max(m.number("FocalLengthY") ?? fx, 1e-3),
                               k1: m.number("RadialDistortParam1") ?? 0, k2: m.number("RadialDistortParam2") ?? 0,
                               k3: m.number("RadialDistortParam3") ?? 0,
                               p1: m.number("TangentialDistortParam1") ?? 0, p2: m.number("TangentialDistortParam2") ?? 0,
                               scale: m.number("ScaleFactor") ?? 1)
    }

    /// The camera and lens names from a profile's first entry.
    mutating func identity(_ r: LCPXML.Resource) {
        make = r.string("Make"); model = r.string("Model"); lens = r.string("Lens")
        lensPrettyName = r.string("LensPrettyName"); cameraPrettyName = r.string("CameraPrettyName")
        profileName = r.string("ProfileName"); author = r.string("Author")
        alternateLensNames = r.lists["AlternateLensNames"] ?? []
        rawProfile = r.string("CameraRawProfile").lowercased() == "true"
        sensorFormatFactor = r.number("SensorFormatFactor") ?? 1
        imageWidth = Int(r.number("ImageWidth") ?? 0); imageLength = Int(r.number("ImageLength") ?? 0)
        let info = r.string("LensInfo").split(separator: " ").map { s -> Double? in
            let q = s.split(separator: "/").compactMap { Double($0) }
            return q.count == 2 && q[1] != 0 && (q[0] / q[1]).isFinite ? q[0] / q[1] : nil
        }
        if info.count >= 2, let a = info[0], let b = info[1], a > 0, b >= a { focalRange = a...b }
    }

    /// The calibration frame's width / height (sensor orientation); 3:2 when not given.
    public var frameAspect: Double { imageWidth > 0 && imageLength > 0 ? Double(imageWidth) / Double(imageLength) : 1.5 }

    /// The focal lengths it covers, mm.
    public var focalLengths: ClosedRange<Double>? {
        let f = entries.map(\.focalLength).filter { $0 > 0 }
        guard let lo = f.min(), let hi = f.max() else { return focalRange }
        return lo...hi
    }

    // MARK: Interpolation

    /// The models for a shot, interpolated between the profile's entries (see the file comment).
    /// nil values for a shot that isn't known: the shortest focal length, the farthest focus and
    /// the aperture nearest f/5.6.
    public func models(focalLength: Double?, fNumber: Double?, focusDistance: Double?)
        -> (distortion: LensRadialModel?, red: LensRadialModel?, green: LensRadialModel?, blue: LensRadialModel?, vignette: LensVignetteModel?) {
        let av = fNumber.flatMap { $0 > 0 ? 2 * log2($0) : nil }
        func pick<M>(_ get: (LensProfileEntry) -> M?, byAperture: Bool, mix: (M, M, Double) -> M) -> M? {
            let es = entries.filter { get($0) != nil }
            guard !es.isEmpty else { return nil }
            let fls = Array(Set(es.map(\.focalLength))).sorted()
            let F = focalLength ?? fls[0]
            let lo = fls.last { $0 <= F } ?? fls[0]
            let hi = fls.first { $0 >= F } ?? fls[fls.count - 1]
            func group(_ f: Double) -> M {
                // within one focal length: by aperture (vignette) or focus distance (log scale)
                let g = es.filter { $0.focalLength == f }
                let key: (LensProfileEntry) -> Double = byAperture ? { $0.aperture } : { $0.focusDistance > 0 ? log($0.focusDistance) : 0 }
                var byKey: [Double: LensProfileEntry] = [:]
                for e in g {
                    let k = key(e)
                    // several entries at one key: the farthest focus (aperture) / widest aperture (focus)
                    if let o = byKey[k] {
                        let better = byAperture ? e.focusDistance > o.focusDistance : e.aperture < o.aperture
                        if better { byKey[k] = e }
                    } else { byKey[k] = e }
                }
                let keys = byKey.keys.sorted()
                let want: Double
                if byAperture { want = av ?? keys.min(by: { abs($0 - 5) < abs($1 - 5) })! }
                else { want = focusDistance.flatMap { $0 > 0 ? log($0) : nil } ?? keys[keys.count - 1] }
                let a = keys.last { $0 <= want } ?? keys[0], b = keys.first { $0 >= want } ?? keys[keys.count - 1]
                let ma = get(byKey[a]!)!, mb = get(byKey[b]!)!
                return a == b ? ma : mix(ma, mb, (want - a) / (b - a))
            }
            let ml = group(lo), mh = group(hi)
            return lo == hi ? ml : mix(ml, mh, min(max((F - lo) / (hi - lo), 0), 1))
        }
        let mixR: (LensRadialModel, LensRadialModel, Double) -> LensRadialModel = { $0.mixed($1, $2) }
        let d = pick({ $0.distortion }, byAperture: false, mix: mixR)
        // the fringe models are used as a set: entries with red and blue
        let hasCA: (LensProfileEntry) -> Bool = { $0.red != nil && $0.blue != nil }
        let r = pick({ hasCA($0) ? $0.red : nil }, byAperture: false, mix: mixR)
        let gr = pick({ hasCA($0) ? ($0.green ?? $0.distortion) : nil }, byAperture: false, mix: mixR)
        let b = pick({ hasCA($0) ? $0.blue : nil }, byAperture: false, mix: mixR)
        let v = pick({ $0.vignette }, byAperture: true, mix: { $0.mixed($1, $2) })
        return (d, r, gr, b, v)
    }
}

// MARK: - XML (RDF in both forms)

enum LCPXML {
    final class Node {
        let name: String
        var attributes: [String: String]
        var children: [Node] = []
        var text = ""
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }

        func first(named n: String) -> Node? {
            if name == n { return self }
            for c in children { if let f = c.first(named: n) { return f } }
            return nil
        }
    }

    /// An RDF resource's properties, whichever way they were written.
    struct Resource {
        var values: [String: String] = [:]
        var nested: [String: Resource] = [:]
        var lists: [String: [String]] = [:]

        func string(_ k: String) -> String { values[k]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func number(_ k: String) -> Double? { values[k].flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.flatMap { $0.isFinite && abs($0) <= 1e9 ? $0 : nil } }
    }

    static func local(_ q: String) -> String { q.split(separator: ":").last.map(String.init) ?? q }

    static func resource(_ n: Node) -> Resource {
        var r = Resource()
        for (k, v) in n.attributes { r.values[k] = v }
        for c in n.children {
            if c.name == "Description" {
                let d = resource(c)
                r.values.merge(d.values) { a, _ in a }
                r.nested.merge(d.nested) { a, _ in a }
                r.lists.merge(d.lists) { a, _ in a }
            } else if let list = c.children.first(where: { ["Seq", "Bag", "Alt"].contains($0.name) }) {
                r.lists[c.name] = list.children.filter { $0.name == "li" }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else if c.children.isEmpty && c.attributes.isEmpty {
                r.values[c.name] = c.text
            } else {
                r.nested[c.name] = resource(c)
            }
        }
        return r
    }

    /// The element tree. A truncated or broken file keeps what was read before the error (the
    /// index reads only the start of each file).
    static func tree(_ data: Data) -> Node {
        let b = Builder()
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = false
        p.delegate = b
        _ = p.parse()
        return b.root
    }

    final class Builder: NSObject, XMLParserDelegate {
        let root = Node("#root", [:])
        var stack: [Node] = []
        override init() { super.init(); stack = [root] }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            var attrs: [String: String] = [:]
            for (k, v) in attributeDict where !k.hasPrefix("xmlns") && !k.hasPrefix("rdf:") && !k.hasPrefix("x:") { attrs[local(k)] = v }
            let n = Node(local(elementName), attrs)
            stack.last?.children.append(n)
            stack.append(n)
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    }
}
