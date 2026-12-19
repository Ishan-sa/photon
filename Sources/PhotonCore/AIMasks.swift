import CoreImage
import Foundation
import Vision

/// Parts of a person that Select People can mask (Lightroom's list).
public enum PersonPart: String, Codable, CaseIterable, Sendable {
    case body, face, skin, hair, eyebrows, eyes, lips, teeth, clothes

    /// Lightroom's name for the part.
    public var label: String {
        switch self {
        case .body: "Entire Person"
        case .face: "Face Skin"
        case .skin: "Body Skin"
        case .hair: "Hair"
        case .eyebrows: "Eyebrows"
        case .eyes: "Eyes"
        case .lips: "Lips"
        case .teeth: "Teeth"
        case .clothes: "Clothes"
        }
    }
}

/// Select People: which people (nil = everyone) and which parts.
public struct PeopleSelection: Codable, Equatable, Hashable, Sendable {
    /// Indices into the people detected on the photo, left to right; nil = all people.
    public var people: [Int]?
    public var parts: [PersonPart] = [.body]
    public init(people: [Int]? = nil, parts: [PersonPart] = [.body]) { self.people = people; self.parts = parts }
}

/// A person found on the photo, for the Select People sheet.
public struct DetectedPerson: Sendable, Hashable, Identifiable {
    /// Position left to right: the index `PeopleSelection.people` uses.
    public let index: Int
    /// Bounds on the photo, normalised with a top-left origin.
    public let bounds: CGRect
    public let hasFace: Bool
    public var id: Int { index }
}

/// Renders the AI mask shapes (sky, background, people, object). Masks are greyscale images
/// (white = selected) with the extent of `base`, the developed photo. `key` identifies the photo
/// and its geometry: Vision runs once per key (and selection), so slider drags reuse the result.
///
/// The work happens at an analysis size (about 1–1.5k px); the result is scaled back onto the
/// photo with an edge-preserving upsample guided by the photo itself, so it lines up at every
/// preview and export size.
public enum AIMasks {
    nonisolated(unsafe) static let ctx = CIContext(options: [.cacheIntermediates: false])

    private final class Box: NSObject, @unchecked Sendable { let value: Any?; init(_ v: Any?) { value = v } }
    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 48; return c }()

    /// Runs `make` once per cache key; an empty photo key never caches (nothing identifies the photo).
    static func cached<T>(_ key: String, _ what: String, _ make: () -> T?) -> T? {
        guard !key.isEmpty else { return make() }
        let k = "\(key)|\(what)" as NSString
        if let hit = cache.object(forKey: k) { return hit.value as? T }
        let v = make()
        cache.setObject(Box(v), forKey: k)
        return v
    }

    /// The cache entry of an Object Selection box.
    static func objectWhat(_ box: CGRect) -> String {
        String(format: "object|%.4f,%.4f,%.4f,%.4f", box.minX, box.minY, box.width, box.height)
    }

    /// Puts `value` in the cache (an engine's result replacing Apple Vision's); nil drops the entry.
    static func setCached(_ key: String, _ what: String, _ value: Any?) {
        guard !key.isEmpty else { return }
        let k = "\(key)|\(what)" as NSString
        if let value { cache.setObject(Box(value), forKey: k) } else { cache.removeObject(forKey: k) }
    }

    /// For tests: whether a result is cached.
    static func isCached(_ key: String, _ what: String) -> Bool { cache.object(forKey: "\(key)|\(what)" as NSString) != nil }
    static func clearCache() { cache.removeAllObjects() }

    public static func render(_ shape: MaskShape, base: CIImage, key: String) -> CIImage {
        let ext = base.extent
        guard !ext.isEmpty, !ext.isInfinite else { return black(ext) }
        switch shape {
        case .sky:
            guard let m: CIImage = cached(key, "sky", { skyMask(base, key: key)?.ciImage() }) else { return black(ext) }
            return place(m, on: base)
        case .background:
            return background(base, key: key)
        case .people(let sel):
            let what = "people|\(sel.people.map { $0.map(String.init).joined(separator: ",") } ?? "all")|\(sel.parts.map(\.rawValue).joined(separator: "+"))"
            guard let m: CIImage = cached(key, what, { peopleMask(base, key: key, selection: sel)?.ciImage() }) else { return black(ext) }
            return place(m, on: base)
        case .object(let x, let y, let w, let h):
            let box = CGRect(x: x, y: y, width: w, height: h)
            // a BiRefNet engine's result for this photo and box (ObjectSelection), else Apple Vision
            guard let piece: ObjectPiece = cached(key, objectWhat(box), {
                ObjectMaskStore.piece(key, box: box, aspect: ext.size) ?? objectMask(base, box: box)
            }) else { return black(ext) }
            return place(piece, on: base)
        default:
            return black(ext)
        }
    }

    /// The people on the photo, left to right (runs Vision once per key; the same detection the
    /// mask uses, so indices match).
    public static func detectPeople(in base: CIImage, key: String) -> [DetectedPerson] {
        guard let scene = peopleScene(base, key: key) else { return [] }
        return scene.persons.enumerated().map { i, p in
            DetectedPerson(index: i, bounds: CGRect(x: p.bounds.minX / CGFloat(scene.w), y: p.bounds.minY / CGFloat(scene.h),
                                                    width: p.bounds.width / CGFloat(scene.w), height: p.bounds.height / CGFloat(scene.h)),
                           hasFace: !p.faces.isEmpty)
        }
    }

    // MARK: Background

    /// Everything except Select Subject's subject (the same mask, inverted).
    static func background(_ base: CIImage, key: String) -> CIImage {
        guard let s = SubjectMasker.mask(for: base, key: key) else { return white(base.extent) }
        return s.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: -1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: -1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1),
        ]).cropped(to: base.extent)
    }

    // MARK: Placing a mask on the photo

    static func black(_ ext: CGRect) -> CIImage { CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: ext) }
    static func white(_ ext: CGRect) -> CIImage { CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: ext) }

    /// Scales a small mask (extent at the origin) over the whole photo.
    static func place(_ m: CIImage, on base: CIImage) -> CIImage {
        place(ObjectPiece(mask: m, rect: CGRect(x: 0, y: 0, width: 1, height: 1)), on: base)
    }

    /// Scales a small mask onto `rect` (normalised, top-left origin) of the photo; black elsewhere.
    static func place(_ p: ObjectPiece, on base: CIImage) -> CIImage {
        let ext = base.extent, m = p.mask
        let target = CGRect(x: ext.minX + p.rect.minX * ext.width, y: ext.minY + (1 - p.rect.maxY) * ext.height,
                            width: p.rect.width * ext.width, height: p.rect.height * ext.height)
        let sx = target.width / m.extent.width, sy = target.height / m.extent.height
        var placed: CIImage
        if max(sx, sy) > 1.5 {
            // scaling up a lot: let the photo's own edges guide the upsample
            let guide = base.cropped(to: target).transformed(by: CGAffineTransform(translationX: -target.minX, y: -target.minY))
            placed = guide.applyingFilter("CIEdgePreserveUpsampleFilter", parameters: [
                "inputSmallImage": m, "inputSpatialSigma": 3.0, "inputLumaSigma": 0.15,
            ]).transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
        } else {
            placed = m.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
        }
        placed = placed.cropped(to: target)
        return placed.composited(over: black(ext)).cropped(to: ext)
    }

    // MARK: Vision helpers

    /// The foreground instance mask for an analysis image: each instance as a plane, plus all of them.
    static func foregroundInstances(_ cg: CGImage, w: Int, h: Int) -> [MaskPlane] {
        let req = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([req])) != nil, let obs = req.results?.first else { return [] }
        return obs.allInstances.compactMap { i in
            (try? obs.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: handler)).map { MaskPlane.from($0, w: w, h: h) }
        }
    }
}

/// A mask covering part of the photo: `rect` is normalised with a top-left origin.
struct ObjectPiece {
    let mask: CIImage
    let rect: CGRect
}
