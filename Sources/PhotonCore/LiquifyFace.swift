import CoreGraphics
import Foundation

// Face-Aware Liquify (Photoshop's Properties ▸ Face-Aware Liquify and the Face tool, A).
//
// Liquify finds the faces in the layer (Apple Vision's face landmarks, `LiquifyFaceDetect`) and keeps,
// per face, its landmarks (mesh px, top-left origin, where they are in the unliquified content) and
// the slider values. The sliders don't paint into the brush mesh: each face's settings make a smooth
// forward deformation of the content (eyes scaled about their centres, mouth corners lifted…),
// turned into a backward displacement per mesh node (`LiquifyFaceWarp.field`), which the mesh adds
// under the brush work. So sliders can change at any time, brush strokes keep working on top
// (they drag the face-warped picture), and both are saved in the smart filter and reapplied when
// it's reopened.
//
// Directions follow Adobe's Face-Aware Liquify tutorial: Nose Height to the left elongates the nose
// (so + raises it), Nose Width to the left narrows it, Lower Lip to the left thickens it (+ moves
// its edge up), Smile, Mouth Width/Height, Forehead, Jawline and Face Width to the right grow.
// Where Adobe doesn't say (Eye Height, Eye Tilt, Upper Lip, Chin Height) + raises / tilts the outer
// corners up / thickens / lengthens. "Left" and "right" eye are as seen in the image.

/// One Face-Aware Liquify slider, in the Properties order, −100…100.
public enum LiquifyFaceSlider: String, CaseIterable, Codable, Sendable, CodingKeyRepresentable {
    case eyeSize, eyeHeight, eyeWidth, eyeTilt, eyeDistance
    case noseHeight, noseWidth
    case smile, upperLip, lowerLip, mouthWidth, mouthHeight
    case forehead, chinHeight, jawline, faceWidth

    public var label: String {
        switch self {
        case .eyeSize: "Eye Size"
        case .eyeHeight: "Eye Height"
        case .eyeWidth: "Eye Width"
        case .eyeTilt: "Eye Tilt"
        case .eyeDistance: "Eye Distance"
        case .noseHeight: "Nose Height"
        case .noseWidth: "Nose Width"
        case .smile: "Smile"
        case .upperLip: "Upper Lip"
        case .lowerLip: "Lower Lip"
        case .mouthWidth: "Mouth Width"
        case .mouthHeight: "Mouth Height"
        case .forehead: "Forehead"
        case .chinHeight: "Chin Height"
        case .jawline: "Jawline"
        case .faceWidth: "Face Width"
        }
    }

    /// The CLI's name: eye-size, smile, chin-height…
    public var cliName: String {
        rawValue.reduce(into: "") { s, c in
            if c.isUppercase { s += "-" + c.lowercased() } else { s.append(c) }
        }
    }

    /// Sliders with a value per eye and a link button (Eye Distance is one value).
    public var isPerEye: Bool { self == .eyeSize || self == .eyeHeight || self == .eyeWidth || self == .eyeTilt }

    public var group: LiquifyFaceGroup {
        switch self {
        case .eyeSize, .eyeHeight, .eyeWidth, .eyeTilt, .eyeDistance: .eyes
        case .noseHeight, .noseWidth: .nose
        case .smile, .upperLip, .lowerLip, .mouthWidth, .mouthHeight: .mouth
        case .forehead, .chinHeight, .jawline, .faceWidth: .faceShape
        }
    }

    public static let range: ClosedRange<Double> = -100...100

    static let index: [LiquifyFaceSlider: Int] = Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($1, $0) })

    /// By CLI name, raw value or label ("eye-size", "eyeSize", "Eye Size"; "forehead-height" too).
    public static func named(_ s: String) -> LiquifyFaceSlider? {
        let k = s.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        if k == "foreheadheight" { return .forehead }
        if k == "jaw" { return .jawline }
        return allCases.first { $0.rawValue.lowercased() == k }
    }
}

/// The Face-Aware Liquify groups (disclosure triangles in Properties).
public enum LiquifyFaceGroup: String, CaseIterable, Sendable {
    case eyes, nose, mouth, faceShape
    public var label: String {
        switch self {
        case .eyes: "Eyes"
        case .nose: "Nose"
        case .mouth: "Mouth"
        case .faceShape: "Face Shape"
        }
    }
    public var sliders: [LiquifyFaceSlider] { LiquifyFaceSlider.allCases.filter { $0.group == self } }
}

/// Which eye, as seen in the image.
public enum LiquifyEye: String, CaseIterable, Sendable { case left, right }

/// One face's slider values. Per-eye sliders keep a left and a right value and are linked by
/// default (Adobe: dragging out on an eye "enlarges both eyes"); unlinking lets them differ.
public struct LiquifyFaceSettings: Codable, Equatable, Hashable, Sendable {
    /// Every slider's value; the left eye's for per-eye sliders.
    public private(set) var values: [LiquifyFaceSlider: Double] = [:]
    /// The right eye's values for per-eye sliders.
    public private(set) var right: [LiquifyFaceSlider: Double] = [:]
    /// Per-eye sliders whose link button is off.
    public private(set) var unlinked: Set<LiquifyFaceSlider> = []

    public init() {}

    public func value(_ s: LiquifyFaceSlider, eye: LiquifyEye = .left) -> Double {
        (eye == .right && s.isPerEye ? right[s] : values[s]) ?? 0
    }

    public func isLinked(_ s: LiquifyFaceSlider) -> Bool { s.isPerEye && !unlinked.contains(s) }

    /// Sets a slider (clamped to −100…100). For a per-eye slider `eye` nil sets both; one eye
    /// sets both while the slider is linked.
    public mutating func set(_ s: LiquifyFaceSlider, _ v: Double, eye: LiquifyEye? = nil) {
        let x = min(max(v.isFinite ? v.rounded() : 0, Self.lo), Self.hi)
        func put(_ d: inout [LiquifyFaceSlider: Double]) { if x == 0 { d[s] = nil } else { d[s] = x } }
        guard s.isPerEye else { put(&values); return }
        let both = eye == nil || isLinked(s)
        if both || eye == .left { put(&values) }
        if both || eye == .right { put(&right) }
    }

    /// The link button: linking makes the right eye match the left.
    public mutating func setLinked(_ s: LiquifyFaceSlider, _ on: Bool) {
        guard s.isPerEye else { return }
        if on {
            unlinked.remove(s)
            right[s] = values[s]
        } else {
            unlinked.insert(s)
        }
    }

    /// Every slider at 0 (Select Face ▸ Reset); links as they were.
    public mutating func reset() { values = [:]; right = [:] }

    public var isNeutral: Bool { values.isEmpty && right.isEmpty }

    /// "Eye Size 30, Smile 40" for lists and the CLI.
    public var summary: String {
        LiquifyFaceSlider.allCases.compactMap { s -> String? in
            let l = value(s, eye: .left), r = value(s, eye: .right)
            if s.isPerEye, l != r { return "\(s.label) \(Int(l))/\(Int(r))" }
            return l == 0 ? nil : "\(s.label) \(Int(l))"
        }.joined(separator: ", ")
    }

    static let lo = LiquifyFaceSlider.range.lowerBound, hi = LiquifyFaceSlider.range.upperBound

    private enum Keys: String, CodingKey { case values, right, unlinked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func clean(_ d: [LiquifyFaceSlider: Double]?) -> [LiquifyFaceSlider: Double] {
            (d ?? [:]).compactMapValues { $0.isFinite && $0 != 0 ? min(max($0, Self.lo), Self.hi) : nil }
        }
        values = clean(try? c.decodeIfPresent([LiquifyFaceSlider: Double].self, forKey: .values))
        right = clean(try? c.decodeIfPresent([LiquifyFaceSlider: Double].self, forKey: .right))
        unlinked = Set(((try? c.decodeIfPresent([LiquifyFaceSlider].self, forKey: .unlinked)) ?? []).filter(\.isPerEye))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        if !values.isEmpty { try c.encode(values, forKey: .values) }
        if !right.isEmpty { try c.encode(right, forKey: .right) }
        if !unlinked.isEmpty { try c.encode(LiquifyFaceSlider.allCases.filter { unlinked.contains($0) }, forKey: .unlinked) }
    }
}

/// A face's landmarks, mesh px (top-left origin), where they sit in the unliquified content.
/// The point groups are Vision's (`VNFaceLandmarks2D`); any may be empty, the geometry falls
/// back on the face box.
public struct LiquifyFaceLandmarks: Codable, Equatable, Hashable, Sendable {
    public var box: CGRect
    /// The jaw line, ear to ear through the chin.
    public var contour: [CGPoint] = []
    public var leftEye: [CGPoint] = [], rightEye: [CGPoint] = []
    public var leftBrow: [CGPoint] = [], rightBrow: [CGPoint] = []
    public var nose: [CGPoint] = []
    public var outerLips: [CGPoint] = [], innerLips: [CGPoint] = []

    public init(box: CGRect, contour: [CGPoint] = [], leftEye: [CGPoint] = [], rightEye: [CGPoint] = [],
                leftBrow: [CGPoint] = [], rightBrow: [CGPoint] = [], nose: [CGPoint] = [],
                outerLips: [CGPoint] = [], innerLips: [CGPoint] = []) {
        self.box = box; self.contour = contour; self.leftEye = leftEye; self.rightEye = rightEye
        self.leftBrow = leftBrow; self.rightBrow = rightBrow; self.nose = nose; self.outerLips = outerLips; self.innerLips = innerLips
    }

    public func hash(into h: inout Hasher) {
        h.combine(box.minX); h.combine(box.minY); h.combine(box.width); h.combine(box.height)
        for g in [contour, leftEye, rightEye, leftBrow, rightBrow, nose, outerLips, innerLips] {
            h.combine(g.count)
            for p in g { h.combine(p.x); h.combine(p.y) }
        }
    }

    /// The same face in another mesh's px (scaled by sx, sy).
    public func scaled(_ sx: Double, _ sy: Double) -> LiquifyFaceLandmarks {
        func s(_ g: [CGPoint]) -> [CGPoint] { g.map { CGPoint(x: $0.x * sx, y: $0.y * sy) } }
        return LiquifyFaceLandmarks(box: CGRect(x: box.minX * sx, y: box.minY * sy, width: box.width * sx, height: box.height * sy),
                                    contour: s(contour), leftEye: s(leftEye), rightEye: s(rightEye), leftBrow: s(leftBrow),
                                    rightBrow: s(rightBrow), nose: s(nose), outerLips: s(outerLips), innerLips: s(innerLips))
    }

    // Codable: points as flat [x, y, x, y…] arrays (CGPoint's own coding is bulky)
    private enum Keys: String, CodingKey { case box, contour, leftEye, rightEye, leftBrow, rightBrow, nose, outerLips, innerLips }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let b = (try? c.decodeIfPresent([Double].self, forKey: .box)) ?? []
        box = b.count == 4 ? CGRect(x: b[0], y: b[1], width: b[2], height: b[3]) : .zero
        func g(_ k: Keys) -> [CGPoint] {
            let n = ((try? c.decodeIfPresent([Double].self, forKey: k)) ?? []).filter(\.isFinite)
            return stride(from: 0, to: n.count - 1, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        }
        contour = g(.contour); leftEye = g(.leftEye); rightEye = g(.rightEye); leftBrow = g(.leftBrow); rightBrow = g(.rightBrow)
        nose = g(.nose); outerLips = g(.outerLips); innerLips = g(.innerLips)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        func r(_ v: CGFloat) -> Double { Double(v) }
        try c.encode([r(box.minX), r(box.minY), r(box.width), r(box.height)], forKey: .box)
        for (k, g) in [(Keys.contour, contour), (.leftEye, leftEye), (.rightEye, rightEye), (.leftBrow, leftBrow), (.rightBrow, rightBrow),
                       (.nose, nose), (.outerLips, outerLips), (.innerLips, innerLips)] where !g.isEmpty {
            try c.encode(g.flatMap { [r($0.x), r($0.y)] }, forKey: k)
        }
    }
}

/// A face Liquify found, with its sliders.
public struct LiquifyFace: Codable, Equatable, Hashable, Sendable {
    public var landmarks: LiquifyFaceLandmarks
    public var settings = LiquifyFaceSettings()
    public init(landmarks: LiquifyFaceLandmarks, settings: LiquifyFaceSettings = LiquifyFaceSettings()) {
        self.landmarks = landmarks; self.settings = settings
    }

    public var geometry: LiquifyFaceGeometry { LiquifyFaceGeometry(landmarks) }
}

// MARK: - Geometry

/// What the warp and the Face tool's handles need from the landmarks: the face's axes (u along the
/// eyes, left to right in the image; v down the face), its scale (the distance between the eyes)
/// and each feature's centre and extent. Mesh px.
public struct LiquifyFaceGeometry: Sendable {
    public struct Eye: Sendable {
        public var centre: CGPoint
        /// Half the eye's width (along u) and height (along v).
        public var halfWidth: Double, halfHeight: Double
        /// −1 for the left eye (its outer corner is toward −u), +1 for the right.
        public var outward: Double
        /// The corners: outer, inner.
        public var outer: CGPoint { CGPoint(x: centre.x + u.dx * halfWidth * outward, y: centre.y + u.dy * halfWidth * outward) }
        let u: CGVector
    }

    public var u: CGVector
    public var v: CGVector
    /// Between the eyes' centres.
    public var eyeDistance: Double
    public var leftEye: Eye, rightEye: Eye
    public var noseCentre: CGPoint, noseHalfWidth: Double, noseHalfHeight: Double
    public var mouthCentre: CGPoint, mouthHalfWidth: Double, mouthHalfHeight: Double
    public var mouthLeft: CGPoint, mouthRight: CGPoint
    /// The top of the upper lip and the bottom of the lower lip, on the mouth's centre line.
    public var upperLipTop: CGPoint, lowerLipBottom: CGPoint
    /// The lips' thickness (upper, lower).
    public var upperLipThickness: Double, lowerLipThickness: Double
    public var chin: CGPoint
    /// The brows' top (along v) and the forehead's centre (above the brows).
    public var browLine: CGPoint
    public var foreheadCentre: CGPoint
    /// Jaw corners and cheeks (at the nose's level) on the face's outline: left, right.
    public var jaw: (CGPoint, CGPoint)
    public var cheek: (CGPoint, CGPoint)
    public var box: CGRect

    /// Along-u, along-v coordinates of `p` relative to `c`.
    @inline(__always) public func local(_ p: CGPoint, _ c: CGPoint) -> (Double, Double) {
        let dx = p.x - c.x, dy = p.y - c.y
        return (dx * u.dx + dy * u.dy, dx * v.dx + dy * v.dy)
    }

    @inline(__always) func at(_ c: CGPoint, _ du: Double, _ dv: Double) -> CGPoint {
        CGPoint(x: c.x + u.dx * du + v.dx * dv, y: c.y + u.dy * du + v.dy * dv)
    }

    public init(_ l: LiquifyFaceLandmarks) {
        let b = l.box.standardized
        func mean(_ g: [CGPoint]) -> CGPoint? {
            guard !g.isEmpty else { return nil }
            return CGPoint(x: g.map(\.x).reduce(0, +) / CGFloat(g.count), y: g.map(\.y).reduce(0, +) / CGFloat(g.count))
        }
        // the eyes, left and right as seen (sorted by x, whatever the detector called them)
        var e1 = mean(l.leftEye) ?? CGPoint(x: b.minX + b.width * 0.3, y: b.minY + b.height * 0.38)
        var e2 = mean(l.rightEye) ?? CGPoint(x: b.minX + b.width * 0.7, y: b.minY + b.height * 0.38)
        var g1 = l.leftEye, g2 = l.rightEye
        if e1.x > e2.x { swap(&e1, &e2); swap(&g1, &g2) }
        var ux = Double(e2.x - e1.x), uy = Double(e2.y - e1.y)
        var D = (ux * ux + uy * uy).squareRoot()
        if D < 1 { ux = 1; uy = 0; D = max(Double(b.width) * 0.4, 1) } else { ux /= D; uy /= D }
        u = CGVector(dx: ux, dy: uy)
        v = CGVector(dx: -uy, dy: ux)
        eyeDistance = D
        box = b
        let u = self.u, v = self.v
        func loc(_ p: CGPoint, _ c: CGPoint) -> (Double, Double) {
            let dx = Double(p.x - c.x), dy = Double(p.y - c.y)
            return (dx * u.dx + dy * u.dy, dx * v.dx + dy * v.dy)
        }
        func proj(_ g: [CGPoint], _ c: CGPoint) -> (u0: Double, u1: Double, v0: Double, v1: Double)? {
            guard !g.isEmpty else { return nil }
            var r = (u0: Double.infinity, u1: -Double.infinity, v0: Double.infinity, v1: -Double.infinity)
            for p in g {
                let a = Double(p.x - c.x) * u.dx + Double(p.y - c.y) * u.dy, bb = Double(p.x - c.x) * v.dx + Double(p.y - c.y) * v.dy
                r.u0 = min(r.u0, a); r.u1 = max(r.u1, a); r.v0 = min(r.v0, bb); r.v1 = max(r.v1, bb)
            }
            return r
        }
        func eye(_ g: [CGPoint], _ c: CGPoint, _ o: Double) -> Eye {
            let r = proj(g, c)
            let hw = max(r.map { ($0.u1 - $0.u0) / 2 } ?? D * 0.22, D * 0.08)
            let hh = max(r.map { ($0.v1 - $0.v0) / 2 } ?? hw * 0.4, hw * 0.25)
            return Eye(centre: c, halfWidth: hw, halfHeight: hh, outward: o, u: u)
        }
        leftEye = eye(g1, e1, -1)
        rightEye = eye(g2, e2, 1)
        let mid = CGPoint(x: (e1.x + e2.x) / 2, y: (e1.y + e2.y) / 2)
        func along(_ c: CGPoint, _ du: Double, _ dv: Double) -> CGPoint {
            CGPoint(x: c.x + u.dx * du + v.dx * dv, y: c.y + u.dy * du + v.dy * dv)
        }
        // nose
        let nc = mean(l.nose) ?? along(mid, 0, D * 0.6)
        let nr = proj(l.nose, nc)
        noseCentre = nc
        noseHalfWidth = max(nr.map { ($0.u1 - $0.u0) / 2 } ?? D * 0.3, D * 0.12)
        noseHalfHeight = max(nr.map { ($0.v1 - $0.v0) / 2 } ?? D * 0.3, D * 0.12)
        // mouth
        let lips = l.outerLips.isEmpty ? l.innerLips : l.outerLips
        let mc = mean(l.innerLips.isEmpty ? lips : l.innerLips) ?? along(mid, 0, D * 1.05)
        let mr = proj(lips, mc)
        mouthCentre = mc
        mouthHalfWidth = max(mr.map { ($0.u1 - $0.u0) / 2 } ?? D * 0.42, D * 0.15)
        mouthHalfHeight = max(mr.map { ($0.v1 - $0.v0) / 2 } ?? D * 0.18, D * 0.05)
        let corner0 = lips.min { Double($0.x - mc.x) * u.dx + Double($0.y - mc.y) * u.dy < Double($1.x - mc.x) * u.dx + Double($1.y - mc.y) * u.dy }
        let corner1 = lips.max { Double($0.x - mc.x) * u.dx + Double($0.y - mc.y) * u.dy < Double($1.x - mc.x) * u.dx + Double($1.y - mc.y) * u.dy }
        mouthLeft = corner0 ?? along(mc, -mouthHalfWidth, 0)
        mouthRight = corner1 ?? along(mc, mouthHalfWidth, 0)
        let top = mr.map { $0.v0 } ?? -mouthHalfHeight, bottom = mr.map { $0.v1 } ?? mouthHalfHeight
        upperLipTop = along(mc, 0, top)
        lowerLipBottom = along(mc, 0, bottom)
        upperLipThickness = max(-top, D * 0.04)
        lowerLipThickness = max(bottom, D * 0.04)
        // outline
        let cr = proj(l.contour, mid)
        if let i = l.contour.indices.max(by: { loc(l.contour[$0], mid).1 < loc(l.contour[$1], mid).1 }) {
            chin = l.contour[i]
        } else {
            chin = along(mid, 0, max(Double(b.maxY - mid.y), D * 1.6))
        }
        let halfFace = max(cr.map { max(-$0.u0, $0.u1) } ?? Double(b.width) / 2, D * 0.8)
        func side(_ o: Double, level: Double) -> CGPoint {
            let g = l.contour.filter { loc($0, mid).0 * o > 0 }
            if let p = g.min(by: { abs(loc($0, mid).1 - level) < abs(loc($1, mid).1 - level) }) { return p }
            return along(mid, o * halfFace * (level > D ? 0.85 : 1), level)
        }
        let mouthLevel = loc(mc, mid).1
        jaw = (side(-1, level: mouthLevel + D * 0.15), side(1, level: mouthLevel + D * 0.15))
        cheek = (side(-1, level: loc(nc, mid).1), side(1, level: loc(nc, mid).1))
        let brows = l.leftBrow + l.rightBrow
        let browTop = brows.isEmpty ? -D * 0.3 : brows.map { loc($0, mid).1 }.min()!
        browLine = along(mid, 0, browTop)
        foreheadCentre = along(mid, 0, browTop - D * 0.55)
    }

    public func eye(_ e: LiquifyEye) -> Eye { e == .left ? leftEye : rightEye }
}

// MARK: - The warp

public enum LiquifyFaceWarp {
    /// (1 − x)² for x = squared normalised distance < 1: a smooth bump, 1 at the centre, 0 at the edge.
    @inline(__always) static func bump(_ x: Double) -> Double { x >= 1 ? 0 : (1 - x) * (1 - x) }
    @inline(__always) static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// One face's slider values read once (−1…1), so the per-node loop does no dictionary lookups.
    struct Values {
        var eye: [(size: Double, height: Double, width: Double, tilt: Double)]
        var all: [Double]
        init(_ s: LiquifyFaceSettings) {
            eye = LiquifyEye.allCases.map { e in
                (s.value(.eyeSize, eye: e) / 100, s.value(.eyeHeight, eye: e) / 100, s.value(.eyeWidth, eye: e) / 100, s.value(.eyeTilt, eye: e) / 100)
            }
            all = LiquifyFaceSlider.allCases.map { s.value($0) / 100 }
        }
        @inline(__always) func value(_ s: LiquifyFaceSlider) -> Double {
            all[LiquifyFaceSlider.index[s]!]
        }
    }

    public static func forward(_ p: CGPoint, _ g: LiquifyFaceGeometry, _ s: LiquifyFaceSettings) -> CGVector {
        forward(p, g, Values(s))
    }

    /// The forward displacement of the content at `p` (mesh px) for one face: where the face's
    /// sliders move what's at `p`.
    static func forward(_ p: CGPoint, _ g: LiquifyFaceGeometry, _ s: Values) -> CGVector {
        var dx = 0.0, dy = 0.0
        let u = g.u, v = g.v, D = g.eyeDistance
        @inline(__always) func add(_ du: Double, _ dv: Double) { dx += u.dx * du + v.dx * dv; dy += u.dy * du + v.dy * dv }

        // eyes
        let dist = s.all[4]
        for which in LiquifyEye.allCases {
            let e = g.eye(which)
            let ev = s.eye[which == .left ? 0 : 1]
            let size = ev.size, hgt = ev.height, wid = ev.width, tilt = ev.tilt
            guard size != 0 || hgt != 0 || wid != 0 || tilt != 0 || dist != 0 else { continue }
            let (a, b) = g.local(p, e.centre)
            let Ru = e.halfWidth * 2.0, Rv = max(e.halfHeight * 2.4, e.halfWidth * 1.3)
            let w = bump((a / Ru) * (a / Ru) + (b / Rv) * (b / Rv))
            guard w > 0 else { continue }
            if size != 0 { add(a * 0.5 * size * w, b * 0.5 * size * w) }
            if wid != 0 { add(a * 0.4 * wid * w, 0) }
            if hgt != 0 { add(0, -e.halfWidth * 0.45 * hgt * w) }
            if tilt != 0 {
                let phi = -e.outward * tilt * 0.22 * w
                add(a * (cos(phi) - 1) - b * sin(phi), a * sin(phi) + b * (cos(phi) - 1))
            }
            if dist != 0 { add(e.outward * e.halfWidth * 0.4 * dist * w, 0) }
        }

        // nose
        let nh = s.all[5], nw = s.all[6]
        if nh != 0 || nw != 0 {
            let (a, b) = g.local(p, g.noseCentre)
            let Ru = g.noseHalfWidth * 2.2, Rv = g.noseHalfHeight * 2.0
            let w = bump((a / Ru) * (a / Ru) + (b / Rv) * (b / Rv))
            if w > 0 {
                if nh != 0 { add(0, -g.noseHalfHeight * 0.4 * nh * w) }
                if nw != 0 { add(a * 0.45 * nw * w, 0) }
            }
        }

        // mouth
        let smile = s.all[7], ul = s.all[8], ll = s.all[9]
        let mw = s.all[10], mh = s.all[11]
        let am = g.mouthHalfWidth, bm = g.mouthHalfHeight
        if smile != 0 {
            for (c, o) in [(g.mouthLeft, -1.0), (g.mouthRight, 1.0)] {
                let (a, b) = g.local(p, c)
                let R = am * 0.6
                let w = bump((a * a + b * b) / (R * R))
                if w > 0 { add(o * am * 0.06 * smile * w, -am * 0.22 * smile * w) }
            }
        }
        if ul != 0 {
            let (a, b) = g.local(p, g.upperLipTop)
            let w = bump((a / (am * 0.95)) * (a / (am * 0.95)) + (b / (g.upperLipThickness * 1.4)) * (b / (g.upperLipThickness * 1.4)))
            if w > 0 { add(0, -g.upperLipThickness * 0.4 * ul * w) }
        }
        if ll != 0 {
            let (a, b) = g.local(p, g.lowerLipBottom)
            let w = bump((a / (am * 0.95)) * (a / (am * 0.95)) + (b / (g.lowerLipThickness * 1.4)) * (b / (g.lowerLipThickness * 1.4)))
            if w > 0 { add(0, -g.lowerLipThickness * 0.4 * ll * w) }
        }
        if mw != 0 || mh != 0 {
            let (a, b) = g.local(p, g.mouthCentre)
            let Ru = am * 1.6, Rv = max(bm * 2.6, am * 0.7)
            let w = bump((a / Ru) * (a / Ru) + (b / Rv) * (b / Rv))
            if w > 0 {
                if mw != 0 { add(a * 0.4 * mw * w, 0) }
                if mh != 0 { add(0, b * 0.45 * mh * w) }
            }
        }

        // face shape
        let fh = s.all[12], ch = s.all[13], jl = s.all[14], fw = s.all[15]
        if fh != 0 {
            let (a, b) = g.local(p, g.foreheadCentre)
            let w = bump((a / (D * 1.25)) * (a / (D * 1.25)) + (b / (D * 0.95)) * (b / (D * 0.95)))
            let above = -g.local(p, g.browLine).1                          // px above the brows
            let gate = smoothstep(0, D * 0.45, above)
            if w > 0, gate > 0 { add(0, -D * 0.16 * fh * w * gate) }
        }
        if ch != 0 {
            let (a, b) = g.local(p, g.chin)
            let w = bump((a / (D * 0.95)) * (a / (D * 0.95)) + (b / (D * 0.75)) * (b / (D * 0.75)))
            let below = g.local(p, g.lowerLipBottom).1
            let gate = smoothstep(0, D * 0.35, below)
            if w > 0, gate > 0 { add(0, D * 0.14 * ch * w * gate) }
        }
        if jl != 0 {
            for (c, o) in [(g.jaw.0, -1.0), (g.jaw.1, 1.0)] {
                let (a, b) = g.local(p, c)
                let R = D * 0.62
                let w = bump((a * a + b * b) / (R * R))
                if w > 0 { add(o * D * 0.11 * jl * w, 0) }
            }
        }
        if fw != 0 {
            for (c, o) in [(g.cheek.0, -1.0), (g.cheek.1, 1.0)] {
                let (a, b) = g.local(p, c)
                let w = bump((a / (D * 0.6)) * (a / (D * 0.6)) + (b / (D * 1.05)) * (b / (D * 1.05)))
                if w > 0 { add(o * D * 0.13 * fw * w, 0) }
            }
        }
        return CGVector(dx: dx, dy: dy)
    }

    /// Every face's forward displacement at `p`.
    static func forward(_ p: CGPoint, _ faces: [(LiquifyFaceGeometry, Values)]) -> CGVector {
        var d = CGVector.zero
        for (g, s) in faces {
            let f = forward(p, g, s)
            d.dx += f.dx; d.dy += f.dy
        }
        return d
    }

    /// The backward map per node (dx, dy, row by row; empty when no face has a slider moved): the
    /// content shown at node q comes from s, where s + forward(s) = q; solved by a damped
    /// fixed-point iteration (the deformations are gentle, so it converges in a few steps).
    public static func field(_ faces: [LiquifyFace], cols: Int, rows: Int, cellWidth: Double, cellHeight: Double) -> [Float] {
        let active = faces.filter { !$0.settings.isNeutral }.map { ($0.geometry, Values($0.settings)) }
        guard !active.isEmpty else { return [] }
        var out = [Float](repeating: 0, count: cols * rows * 2)
        // only nodes near a face can move: each face's box, grown by its eye distance
        var area = CGRect.null
        for (g, _) in active {
            let r = g.box.union(CGRect(origin: g.chin, size: .zero)).union(CGRect(origin: g.foreheadCentre, size: .zero))
            area = area.union(r.insetBy(dx: -g.eyeDistance * 1.3, dy: -g.eyeDistance * 1.3))
        }
        let i0 = max(0, Int(area.minX / cellWidth)), i1 = min(cols - 1, Int((area.maxX / cellWidth).rounded(.up)))
        let j0 = max(0, Int(area.minY / cellHeight)), j1 = min(rows - 1, Int((area.maxY / cellHeight).rounded(.up)))
        guard i0 <= i1, j0 <= j1 else { return out }
        for j in j0...j1 {
            for i in i0...i1 {
                let q = CGPoint(x: Double(i) * cellWidth, y: Double(j) * cellHeight)
                var s = q
                for n in 0..<12 {
                    let f = forward(s, active)
                    if n == 0, f.dx == 0, f.dy == 0 { break }                  // outside every feature
                    let nx = q.x - f.dx, ny = q.y - f.dy
                    let ex = nx - s.x, ey = ny - s.y
                    s = CGPoint(x: s.x + ex * 0.9, y: s.y + ey * 0.9)
                    if ex * ex + ey * ey < 1e-4 { break }
                }
                let k = (j * cols + i) * 2
                out[k] = Float(s.x - q.x); out[k + 1] = Float(s.y - q.y)
            }
        }
        return out
    }
}
