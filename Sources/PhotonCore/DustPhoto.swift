import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Dust on photos: looking one over as its Remove layer sees it, checking several against each other (a speck
// sits at the same place on the sensor in every frame), and turning what was found into Remove spots.

extension DustDetector {
    /// The name the layer dust is healed on gets.
    public static let layerName = "Dust"

    /// The photo dust is looked for on: developed, turned and straightened, with what was removed already,
    /// but uncropped and without grain, vignette, sharpening and the other layers.
    static func picture(_ src: SourceImage, _ e: EditSettings) -> CIImage {
        var e = e
        e.layers = e.layers.filter { $0.isRetouch && $0.visible }
        e.effects = EffectsParams(); e.detail = DetailParams()
        return Pipeline.render(src, e, maxDimension: max(workingEdge, 1), crop: false)
    }

    /// Looks a photo over. People are left out: a mole is a small, soft, round spot too.
    public static func look(at src: SourceImage, _ settings: EditSettings, sensitivity: Double = defaultSensitivity) -> Look {
        let e = settings.resolved(src), img = picture(src, e)
        return look(at: img, sensitivity: sensitivity, avoiding: people(in: img))
    }

    /// Where people are, normalised.
    static func people(in img: CIImage) -> [CGRect] {
        guard let scene = AIMasks.detectScene(img) else { return [] }
        let W = CGFloat(scene.w), H = CGFloat(scene.h)
        return PeopleCleanup.real(scene).map { CGRect(x: $0.bounds.minX / W, y: $0.bounds.minY / H, width: $0.bounds.width / W, height: $0.bounds.height / H) }
    }

    // MARK: Several photos

    /// One photo's findings, ready to be compared with others'.
    public struct Frame: Sendable {
        public var id: URL
        public var look: Look
        /// Where the photo's places are on the sensor.
        public var geometry: SensorGeometry
        public var fNumber: Double?
        public init(id: URL, look: Look, geometry: SensorGeometry, fNumber: Double?) { self.id = id; self.look = look; self.geometry = geometry; self.fNumber = fNumber }

        public init(id: URL, _ src: SourceImage, _ e: EditSettings, sensitivity: Double = defaultSensitivity) {
            let exif = src.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            self.init(id: id, look: DustDetector.look(at: src, e, sensitivity: sensitivity), geometry: SensorGeometry(src, e.resolved(src)),
                      fNumber: (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue)
        }
    }

    /// The dust on each of several photos, with what the others show taken into account:
    ///  - a faint spot counts when another picture has one at the same place on the sensor;
    ///  - a clear one doesn't when other pictures would have shown it there and don't: it's a thing.
    /// Exposures of the same view (a bracket, a burst) show the same things at the same places, so together
    /// they count as one picture.
    public static func confirm(_ frames: [Frame]) -> [[DustSpot]] {
        struct Mark { var spot: DustSpot, at: CGPoint, sure: Bool }
        let marks: [[Mark]] = frames.map { f in
            (f.look.sure.map { ($0, true) } + f.look.possible.map { ($0, false) }).map { Mark(spot: $0.0, at: f.geometry.sensor(CGPoint(x: $0.0.x, y: $0.0.y)), sure: $0.1) }
        }
        let views = views(frames), count = Set(views).count
        let needed = count <= 4 ? 1 : count <= 15 ? 2 : 3
        return frames.indices.map { i in
            marks[i].compactMap { m -> DustSpot? in
                var with = Set<Int>(), without = Set<Int>()
                for j in frames.indices where views[j] != views[i] {
                    let near = max(0.0025, m.spot.radius * 0.6)
                    if marks[j].contains(where: { hypot($0.at.x - m.at.x, ($0.at.y - m.at.y) * frames[i].geometry.aspect) < near && max($0.spot.radius, m.spot.radius) < 2.4 * min($0.spot.radius, m.spot.radius) }) {
                        with.insert(views[j]); continue
                    }
                    // a much wider aperture blurs the shadow away
                    if let a = frames[i].fNumber, let b = frames[j].fNumber, b < a * 0.7 { continue }
                    let p = frames[j].geometry.photo(m.at)
                    guard (0.01...0.99).contains(p.x), (0.01...0.99).contains(p.y) else { continue }
                    if frames[j].look.rough.round(p.x, p.y, cells: 1) * 12 < Float(m.spot.depth), frames[j].look.rough.at(p.x, p.y) * 12 < Float(m.spot.depth) { without.insert(views[j]) }
                }
                without.subtract(with)
                guard m.sure ? !(with.isEmpty && without.count >= 2) : with.count >= needed else { return nil }
                var s = m.spot
                s.frames = 1 + with.count
                if !with.isEmpty { s.confidence = min(1, s.confidence + 0.2 * Double(with.count)) }
                return s
            }.sorted { $0.confidence > $1.confidence }
        }
    }

    /// Which frames show the same view: one number for each view.
    static func views(_ frames: [Frame]) -> [Int] {
        var out: [Int] = [], first: [Grid] = []
        for f in frames {
            if let k = first.firstIndex(where: { same($0, f.look.view) }) { out.append(k) } else { out.append(first.count); first.append(f.look.view) }
        }
        return out
    }

    private static func same(_ a: Grid, _ b: Grid) -> Bool {
        guard a.w == b.w, a.h == b.h, !a.v.isEmpty else { return false }
        let n = Float(a.v.count), ma = a.v.reduce(0, +) / n, mb = b.v.reduce(0, +) / n
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for i in a.v.indices { let x = a.v[i] - ma, y = b.v[i] - mb; ab += x * y; aa += x * x; bb += y * y }
        return aa > 0 && bb > 0 && ab / (aa * bb).squareRoot() > 0.94
    }

    // MARK: Remove spots

    /// Remove spots for dust: small heal strokes that find their own source, as a click with the Healing Brush makes.
    public static func strokes(for spots: [DustSpot], on img: CIImage) -> [RetouchStroke] {
        guard !spots.isEmpty else { return [] }
        let dabs = spots.map { RetouchStroke(heal: true, stroke: BrushStroke(points: [CurvePoint($0.x, $0.y)], size: $0.radius * 2.7, hardness: 0.6), dx: 0, dy: 0, finds: true, pending: true) }
        return SpotHeal.found(dabs, on: img)
    }

    /// The same, on a photo.
    public static func strokes(for spots: [DustSpot], on src: SourceImage, _ settings: EditSettings) -> [RetouchStroke] {
        strokes(for: spots, on: picture(src, settings.resolved(src)))
    }

    /// The settings with the dust healed, on their Dust layer (made on top when there is none).
    public static func healing(_ strokes: [RetouchStroke], _ e: EditSettings, layer id: UUID = UUID()) -> EditSettings {
        guard !strokes.isEmpty else { return e }
        var e = e
        if let i = e.layers.lastIndex(where: { $0.name == layerName && $0.isRetouch }), case .retouch(var r) = e.layers[i].adjustment {
            r.strokes += strokes
            e.layers[i].adjustment = .retouch(r)
        } else {
            // under the layers that change the look: dust is part of the photo
            var l = Layer(.retouch(Retouch(strokes: strokes)), name: layerName)
            l.id = id
            let at = e.layers.firstIndex { !$0.isRetouch } ?? e.layers.count
            e.layers.insert(l, at: at)
        }
        return e
    }

    /// Finds the dust and heals it, on one photo. Nil when there's none.
    public static func healed(_ src: SourceImage, _ settings: EditSettings, spots: [DustSpot], layer id: UUID = UUID()) -> EditSettings? {
        guard !spots.isEmpty else { return nil }
        let e = settings.resolved(src)
        return healing(strokes(for: spots, on: picture(src, e)), settings, layer: id)
    }
}

/// How a photo's places (after turning, lens distortion and Transform, before the crop) map to the camera's sensor.
public struct SensorGeometry: Sendable {
    let turns: Int, orientation: Int
    let W: Double, H: Double
    let warp: Matrix3, back: Matrix3
    let k: Double, s: Double

    public init(_ src: SourceImage, _ e: EditSettings) {
        self.init(size: src.size, orientation: (src.properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, e)
    }

    public init(size: CGSize, orientation: Int, _ e: EditSettings) {
        let z = e.workingSize(size)
        turns = ((e.quarterTurns % 4) + 4) % 4; self.orientation = orientation
        W = Double(z.width); H = Double(z.height)
        warp = Geometry.outputMatrix(e.transform, width: W, height: H); back = warp.inverse()
        k = Lens.coefficient(e.lens.distortion)
        s = e.lens.distortion == 0 ? 1 : Lens.fillScale(k: k, width: W, height: H)
    }

    /// The photo's height over its width on the sensor's own way up.
    var aspect: Double { (turns % 2 == 1) != (orientation >= 5) ? W / H : H / W }

    /// A place in the photo (normalised) → on the sensor (normalised, the file's own way up).
    public func sensor(_ p: CGPoint) -> CGPoint {
        let a = back.apply(Double(p.x) * W, Double(p.y) * H)
        // the picture there was read from further in or out
        let dx = Double(a.x) - W / 2, dy = Double(a.y) - H / 2, f = s * (1 + k * (dx * dx + dy * dy) * 4 / (W * W + H * H))
        var q = CGPoint(x: (W / 2 + dx * f) / W, y: (H / 2 + dy * f) / H)
        for _ in 0..<turns { q = CGPoint(x: q.y, y: 1 - q.x) }           // one quarter anticlockwise
        return Self.unoriented(q, orientation)
    }

    /// A place on the sensor → in the photo.
    public func photo(_ p: CGPoint) -> CGPoint {
        var q = Self.oriented(p, orientation)
        for _ in 0..<turns { q = CGPoint(x: 1 - q.y, y: q.x) }
        let tx = Double(q.x) * W - W / 2, ty = Double(q.y) * H - H / 2
        var dx = tx, dy = ty
        for _ in 0..<12 { let f = s * (1 + k * (dx * dx + dy * dy) * 4 / (W * W + H * H)); dx = tx / f; dy = ty / f }
        let o = warp.apply(W / 2 + dx, H / 2 + dy)
        return CGPoint(x: Double(o.x) / W, y: Double(o.y) / H)
    }

    /// EXIF orientation: the file's pixels → the way up they're shown.
    static func oriented(_ p: CGPoint, _ o: Int) -> CGPoint {
        let x = p.x, y = p.y
        return switch o {
        case 2: CGPoint(x: 1 - x, y: y)
        case 3: CGPoint(x: 1 - x, y: 1 - y)
        case 4: CGPoint(x: x, y: 1 - y)
        case 5: CGPoint(x: y, y: x)
        case 6: CGPoint(x: 1 - y, y: x)
        case 7: CGPoint(x: 1 - y, y: 1 - x)
        case 8: CGPoint(x: y, y: 1 - x)
        default: p
        }
    }

    static func unoriented(_ p: CGPoint, _ o: Int) -> CGPoint {
        // 6 and 8 undo each other; every other one undoes itself
        oriented(p, o == 6 ? 8 : o == 8 ? 6 : o)
    }
}
