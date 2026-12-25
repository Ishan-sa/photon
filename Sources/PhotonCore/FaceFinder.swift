import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

// Faces found on this Mac, who looks like whom, and the names Photon suggests. Nothing leaves the Mac, and nothing
// is looked for until somebody asks (People view, or photon-cli people find).

// MARK: Telling faces apart

/// Describes a face so that two of the same person come out alike. macOS has nothing public made for this; the one
/// that comes with Photon compares pictures in general; the one trained for faces is installed (FaceModel.swift).
public protocol FacePrintEngine: Sendable {
    var id: String { get }
    var name: String { get }
    /// Faces this alike (cosine, −1…1) go on one stack.
    var together: Float { get }
    /// And this alike, a name is suggested.
    var suggest: Float { get }
    /// How it wants to see a face.
    var view: FaceView { get }
    func print(_ face: CGImage) -> [Float]?
}
public enum FaceView: Sendable {
    /// 224 × 224 px, the face upright in the middle, 80 % of the width.
    case framed
    /// 112 × 112 px, with the eyes, the nose and the corners of the mouth where face models are trained to have them.
    case aligned
}
extension FacePrintEngine { public var view: FaceView { .framed } }

/// Vision's image feature print of the face. It goes by hair, light and clothes as much as by the face: good for
/// the same person on the same day, poor across years.
public struct VisionFacePrints: FacePrintEngine {
    public let id = "vision-2", name = "Apple Vision (feature print)"
    public let together: Float = 0.87, suggest: Float = 0.83
    public init() {}
    public func print(_ face: CGImage) -> [Float]? {
        let r = VNGenerateImageFeaturePrintRequest()
        r.revision = VNGenerateImageFeaturePrintRequestRevision2
        r.imageCropAndScaleOption = .scaleFill
        guard (try? VisionTurn.perform([r], on: VNImageRequestHandler(cgImage: face, options: [:]))) != nil, let o = r.results?.first, o.elementType == .float else { return nil }
        return o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

public enum FacePrints {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var chosen: FacePrintEngine?
    /// The installed face model, else Vision. With another one than before, photos are looked at again.
    public static var current: FacePrintEngine {
        if let e = lock.withLock({ chosen }) { return e }
        if let e = FaceModel.engine() { return e }
        return VisionFacePrints()
    }
    /// This one whatever is installed (nil: as before).
    public static func use(_ e: FacePrintEngine?) { lock.withLock { chosen = e } }
}

/// A print kept small: a byte for each number.
public struct FacePrint: Codable, Equatable, Sendable {
    var bytes: Data
    init(_ v: [Float]) {
        let top = v.map(abs).max() ?? 0
        bytes = Data(v.map { UInt8(bitPattern: Int8((top > 0 ? $0 / top * 127 : 0).rounded())) })
    }
    /// Its numbers, of length 1.
    var unit: [Float] {
        let v = bytes.map { Float(Int8(bitPattern: $0)) }, n = sqrt(vDSP.sumOfSquares(v))
        return n > 0 ? vDSP.divide(v, n) : v
    }
    public init(from decoder: Decoder) throws { bytes = try decoder.singleValueContainer().decode(Data.self) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(bytes) }
}

// MARK: Finding

public struct FoundFace: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// As `PhotoFace`: on the photo the way up its file says.
    public var rect: CGRect
    /// How good a picture of the face it is, 0–1.
    public var quality: Double
    public var print: FacePrint?
}

public enum FaceFinder {
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// The photo the way up it's shown, without its edits, no longer than `edge`: a RAW's own preview where it has one.
    static func picture(_ url: URL, edge: Int = 2560) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        func make(_ always: Bool) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge,
                                                         always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true] as CFDictionary)
        }
        if PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()), let small = make(false), max(small.width, small.height) >= 1000 { return small }
        return make(true)
    }

    /// Every face on a photo.
    public static func faces(on url: URL, engine: FacePrintEngine = FacePrints.current) -> [FoundFace]? { picture(url).map { faces(in: $0, engine: engine) } }

    static func faces(in cg: CGImage, engine: FacePrintEngine) -> [FoundFace] {
        let W = CGFloat(cg.width), H = CGFloat(cg.height), handler = VNImageRequestHandler(cgImage: cg, options: [:])
        let find = VNDetectFaceRectanglesRequest()
        guard (try? VisionTurn.perform([find], on: handler)) != nil, let seen = find.results, !seen.isEmpty else { return [] }
        let marks = VNDetectFaceLandmarksRequest(), good = VNDetectFaceCaptureQualityRequest()
        marks.inputFaceObservations = seen; good.inputFaceObservations = seen
        try? VisionTurn.perform([marks, good], on: handler)
        let whole = CIImage(cgImage: cg).clampedToExtent()
        return seen.enumerated().compactMap { i, f in
            let b = f.boundingBox, side = max(b.width * W, b.height * H)
            guard f.confidence > 0.5, side >= 32, side >= 0.012 * max(W, H) else { return nil }
            var turn = CGFloat(f.roll?.doubleValue ?? 0)
            func eye(_ p: VNFaceLandmarkRegion2D?) -> CGPoint? { p?.normalizedPoints.first.map { CGPoint(x: (b.minX + $0.x * b.width) * W, y: (b.minY + $0.y * b.height) * H) } }
            if let o = marks.results, o.indices.contains(i), let l = eye(o[i].landmarks?.leftPupil), let r = eye(o[i].landmarks?.rightPupil), hypot(r.x - l.x, r.y - l.y) > side * 0.12 { turn = atan2(r.y - l.y, r.x - l.x) }
            let quality = good.results.flatMap { $0.indices.contains(i) ? $0[i].faceCaptureQuality.map(Double.init) : nil } ?? 0
            let rect = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            if engine.view == .aligned {
                let face = aligned(whole, marks.results.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? f, W, H, turn: turn)
                return FoundFace(id: UUID(), rect: rect, quality: quality, print: face.flatMap(engine.print).map(FacePrint.init))
            }
            let k = 224 / (side * 1.25)
            let t = CGAffineTransform(translationX: 112, y: 112).scaledBy(x: k, y: k).rotated(by: -turn).translatedBy(x: -b.midX * W, y: -b.midY * H)
            let face = context.createCGImage(whole.transformed(by: t), from: CGRect(x: 0, y: 0, width: 224, height: 224))
            return FoundFace(id: UUID(), rect: rect, quality: quality, print: face.flatMap(engine.print).map(FacePrint.init))
        }
    }

    /// The points face models are trained with, for a 112 px picture, counted from its bottom left: the eyes, the tip of the nose, the corners of the mouth.
    static let trained = [CGPoint(x: 38.2946, y: 60.3037), CGPoint(x: 73.5318, y: 60.4986), CGPoint(x: 56.0252, y: 40.2634), CGPoint(x: 41.5493, y: 19.6345), CGPoint(x: 70.7299, y: 19.7959)]

    /// The same five points of a face on a W × H photo; nil when its landmarks aren't all there.
    static func points(_ f: VNFaceObservation, _ W: CGFloat, _ H: CGFloat) -> [CGPoint]? {
        let b = f.boundingBox
        func all(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] { (r?.normalizedPoints ?? []).map { CGPoint(x: (b.minX + $0.x * b.width) * W, y: (b.minY + $0.y * b.height) * H) } }
        guard let m = f.landmarks, let l = all(m.leftPupil).first, let r = all(m.rightPupil).first else { return nil }
        let lips = all(m.outerLips), crest = all(m.noseCrest), eyes = CGPoint(x: r.x - l.x, y: r.y - l.y), apart = hypot(eyes.x, eyes.y)
        guard lips.count > 3, !crest.isEmpty, apart > b.width * W * 0.12 else { return nil }
        func along(_ p: CGPoint) -> CGFloat { ((p.x - l.x) * eyes.x + (p.y - l.y) * eyes.y) / apart }
        func down(_ p: CGPoint) -> CGFloat { ((p.x - l.x) * eyes.y - (p.y - l.y) * eyes.x) / apart }
        return [l, r, crest.max { down($0) < down($1) }!, lips.min { along($0) < along($1) }!, lips.max { along($0) < along($1) }!]
    }

    /// The turn, size and shift that bring points closest to others.
    static func similarity(_ from: [CGPoint], _ to: [CGPoint]) -> CGAffineTransform? {
        let n = CGFloat(from.count)
        guard from.count == to.count, n > 1 else { return nil }
        func middle(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.reduce(0) { $0 + $1.x } / n, y: p.reduce(0) { $0 + $1.y } / n) }
        let p = middle(from), q = middle(to)
        var a: CGFloat = 0, b: CGFloat = 0, s: CGFloat = 0
        for (u, v) in zip(from, to) {
            let x = u.x - p.x, y = u.y - p.y, X = v.x - q.x, Y = v.y - q.y
            a += x * X + y * Y; b += x * Y - y * X; s += x * x + y * y
        }
        guard s > 0, a * a + b * b > 0 else { return nil }
        a /= s; b /= s
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: q.x - a * p.x + b * p.y, ty: q.y - b * p.x - a * p.y)
    }

    /// A face as `FaceView.aligned`: by its landmarks, or by its box where they can't be seen.
    static func aligned(_ whole: CIImage, _ f: VNFaceObservation, _ W: CGFloat, _ H: CGFloat, turn: CGFloat) -> CGImage? {
        let b = f.boundingBox, side = max(b.width * W, b.height * H)
        let byBox = CGAffineTransform(translationX: 56, y: 44).scaledBy(x: 88 / side, y: 88 / side).rotated(by: -turn).translatedBy(x: -b.midX * W, y: -b.midY * H)
        let t = points(f, W, H).flatMap { similarity($0, trained) } ?? byBox
        return context.createCGImage(whole.transformed(by: t, highQualityDownsample: true), from: CGRect(x: 0, y: 0, width: 112, height: 112))
    }

    /// A drawn face's print, so it can be suggested a name and suggest its own.
    public static func print(of rect: CGRect, on url: URL, engine: FacePrintEngine = FacePrints.current) -> FacePrint? {
        guard let cg = picture(url) else { return nil }
        let W = CGFloat(cg.width), H = CGFloat(cg.height), side = max(rect.width * W, rect.height * H)
        guard side > 8 else { return nil }
        if engine.view == .aligned {
            let seen = VNFaceObservation(boundingBox: CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)), marks = VNDetectFaceLandmarksRequest()
            marks.inputFaceObservations = [seen]
            try? VisionTurn.perform([marks], on: VNImageRequestHandler(cgImage: cg, options: [:]))
            return aligned(CIImage(cgImage: cg).clampedToExtent(), marks.results?.first ?? seen, W, H, turn: 0).flatMap(engine.print).map(FacePrint.init)
        }
        let k = 224 / (side * 1.25), t = CGAffineTransform(translationX: 112, y: 112).scaledBy(x: k, y: k).translatedBy(x: -rect.midX * W, y: -(1 - rect.midY) * H)
        return context.createCGImage(CIImage(cgImage: cg).clampedToExtent().transformed(by: t), from: CGRect(x: 0, y: 0, width: 224, height: 224)).flatMap(engine.print).map(FacePrint.init)
    }

    /// A face's picture, square, with some room round it.
    public static func portrait(_ rect: CGRect, on url: URL, size: Int) -> CGImage? {
        // small faces need more of the photo's own pixels
        let want = CGFloat(size) / max(0.01, max(rect.width, rect.height) * 1.6)
        guard let cg = picture(url, edge: Int(min(6000, max(1000, want)))) else { return nil }
        let W = CGFloat(cg.width), H = CGFloat(cg.height), side = min(max(rect.width * W, rect.height * H) * 1.6, min(W, H))
        let x = min(max(0, rect.midX * W - side / 2), W - side), y = min(max(0, rect.midY * H - side / 2), H - side)
        guard let crop = cg.cropping(to: CGRect(x: x, y: y, width: side, height: side).integral) else { return nil }
        let k = CGFloat(size) / CGFloat(crop.width)
        guard let g = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        g.interpolationQuality = k < 1 ? .high : .medium
        g.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
        return g.makeImage()
    }
}

// MARK: What was found, kept

/// The faces found on each photo. It can all be found again, so nothing of the user's is only here.
public struct FaceIndex: Codable, Equatable, Sendable {
    public struct Photo: Codable, Equatable, Sendable {
        /// The file's size and date: a changed photo is looked at again.
        public var stamp: String, engine: String, faces: [FoundFace]
        /// Prints of faces drawn by hand or read from XMP, by the face's id.
        public var drawn: [String: FacePrint]?
    }
    public var version = 1
    public var photos: [String: Photo] = [:]
    public init() {}

    public static func key(_ url: URL) -> String { VirtualCopy.master(of: url).standardizedFileURL.path }
    public static func stamp(_ url: URL) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: VirtualCopy.master(of: url).path)
        return "\((a?[.size] as? NSNumber)?.int64Value ?? 0) \(Int((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0))"
    }

    public subscript(_ url: URL) -> Photo? { photos[Self.key(url)] }
    /// Whether the photo has been looked at as it is now, with this engine.
    public func has(_ url: URL, engine: String = FacePrints.current.id) -> Bool { self[url].map { $0.engine == engine && $0.stamp == Self.stamp(url) } ?? false }

    /// Looks at a photo. A face that's still where it was keeps its id.
    public mutating func set(_ url: URL, _ faces: [FoundFace], stamp: String, engine: String) {
        let old = self[url]
        var faces = faces
        for i in faces.indices { if let o = old?.faces.first(where: { FaceRects.overlap($0.rect, faces[i].rect) > 0.6 }) { faces[i].id = o.id } }
        photos[Self.key(url)] = Photo(stamp: stamp, engine: engine, faces: faces, drawn: old?.engine == engine ? old?.drawn : nil)
    }

    /// Prints of the faces drawn on a photo that has been looked at again with another engine than `before`.
    public mutating func printDrawn(_ url: URL, _ m: LibraryMetadata, before: Photo?, engine: FacePrintEngine) {
        guard let old = before?.drawn, before?.engine != engine.id, var p = self[url] else { return }
        p.drawn = Dictionary(uniqueKeysWithValues: m.faces.filter { !$0.removed && old[$0.id.uuidString] != nil }.compactMap { f in
            FaceFinder.print(of: f.rect, on: VirtualCopy.master(of: url), engine: engine).map { (f.id.uuidString, $0) }
        })
        photos[Self.key(url)] = p
    }
}

/// `faces.plist` in Photon's library folder, shared by the app, photon-cli and photon-mcp.
public struct FaceStore: Sendable {
    public let folder: URL
    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }
    public var file: URL { folder.appending(path: "faces.plist", directoryHint: .notDirectory) }

    public func load() -> FaceIndex {
        guard let i = (try? Data(contentsOf: file)).flatMap({ try? PropertyListDecoder().decode(FaceIndex.self, from: $0) }), i.version == 1 else { return FaceIndex() }
        return i
    }
    /// Adds what was found on some photos to what's there (another program may be finding faces too).
    @discardableResult
    public func add(_ photos: [String: FaceIndex.Photo]) throws -> FaceIndex {
        try FileLock.hold(file) {
            var i = load()
            for (k, p) in photos { i.photos[k] = p }
            let enc = PropertyListEncoder()
            enc.outputFormat = .binary
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileHygiene.write(try enc.encode(i), to: file)
            return i
        }
    }
    /// Forgets every face found. Names stay: they're with the photos.
    public func forget() throws { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }
}

// MARK: Who's who

/// A face as People shows it.
public struct PersonFace: Equatable, Sendable, Identifiable {
    public var id: UUID, photo: URL, rect: CGRect, name: String?, quality: Double, print: FacePrint?, drawn: Bool

    /// The faces on a photo: what was found, and what its metadata says about them.
    /// Prints another engine than `engine` made are left out: they can't be compared with its own, nor by its limits.
    public static func on(_ photo: URL, _ m: LibraryMetadata, _ found: FaceIndex.Photo?, engine: String = FacePrints.current.id) -> [PersonFace] {
        let mine = found?.engine == engine
        var left = found?.faces ?? [], out: [PersonFace] = []
        for f in m.faces {
            let i = left.firstIndex { $0.id == f.id } ?? left.indices.max { FaceRects.overlap(left[$0].rect, f.rect) < FaceRects.overlap(left[$1].rect, f.rect) }.flatMap { FaceRects.overlap(left[$0].rect, f.rect) > 0.35 ? $0 : nil }
            let same = i.map { left.remove(at: $0) }
            if f.removed { continue }
            out.append(PersonFace(id: f.id, photo: photo, rect: f.rect, name: m.name(of: f), quality: same?.quality ?? 0.5, print: mine ? same?.print ?? found?.drawn?[f.id.uuidString] : nil, drawn: f.drawn))
        }
        out += left.map { PersonFace(id: $0.id, photo: photo, rect: $0.rect, name: nil, quality: $0.quality, print: mine ? $0.print : nil, drawn: false) }
        return out.sorted { $0.rect.midX < $1.rect.midX }
    }
}

/// Unnamed faces that look like one person, and who it might be.
public struct FaceStack: Equatable, Sendable, Identifiable {
    /// The best pictures first.
    public var faces: [PersonFace]
    public var suggestion: String?
    public var id: UUID { faces[0].id }
    public init(faces: [PersonFace], suggestion: String? = nil) { self.faces = faces; self.suggestion = suggestion }
}

public enum FaceGroups {
    /// People view's two halves: the named, by name, and stacks of the unnamed, the biggest first.
    public static func people(_ all: [PersonFace], engine: FacePrintEngine = FacePrints.current) -> (named: [(name: String, faces: [PersonFace])], unnamed: [FaceStack]) {
        var by: [String: (String, [PersonFace])] = [:]
        for f in all { if let n = f.name { by[KeywordList.key(n), default: (n, [])].1.append(f) } }
        let named = by.values.map { (name: $0.0, faces: $0.1.sorted { $0.quality > $1.quality }) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let known = named.map { p in (p.name, p.faces.compactMap { $0.print?.unit }) }
        let on = Dictionary(uniqueKeysWithValues: named.map { ($0.name, Set($0.faces.map(\.photo))) })
        let rest = all.filter { $0.name == nil }
        // somebody who looks like Ana isn't stacked with somebody standing next to her
        let maybe = known.isEmpty ? [] : rest.map { suggestion([$0], known, on, at: engine.suggest) }
        var groups = stacks(rest, together: engine.together, maybe: maybe, on: on)
        for i in groups.indices { groups[i].suggestion = suggestion(groups[i].faces, known, on, at: engine.suggest) }
        return (named, groups)
    }

    /// Whose faces these look most like. Nobody is on one photo twice, so not somebody already named beside them.
    static func suggestion(_ faces: [PersonFace], _ known: [(String, [[Float]])], _ on: [String: Set<URL>], at limit: Float) -> String? {
        let mine = faces.prefix(12).compactMap { $0.print?.unit }, photos = Set(faces.map(\.photo))
        guard !mine.isEmpty else { return nil }
        var best: (String, Float)?
        for (name, prints) in known where !prints.isEmpty {
            // how alike the closest ones are, for the middling face of the stack
            let each = mine.map { m in
                let s = prints.lazy.filter { $0.count == m.count }.map { vDSP.dot($0, m) }.sorted(by: >).prefix(3)
                return s.isEmpty ? -1 : s.reduce(0, +) / Float(s.count)
            }.sorted()
            let v = each[each.count / 2]
            if v >= limit, v > best?.1 ?? -1, on[name]?.isDisjoint(with: photos) ?? true { best = (name, v) }
        }
        return best?.0
    }

    /// Faces that look alike, together: the closest pairs first, joining two stacks when their faces are that alike
    /// on the whole and no photo has one of each. `maybe`: who each face looks like by itself; `on`: the photos each name is on.
    static func stacks(_ faces: [PersonFace], together: Float, maybe: [String?] = [], on: [String: Set<URL>] = [:]) -> [FaceStack] {
        let units = faces.map { $0.print?.unit ?? [] }, d = units.first { !$0.isEmpty }?.count ?? 0
        let with = units.indices.filter { d > 0 && units[$0].count == d }, n = with.count
        var parent = Array(faces.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        if n > 1 {
            var A = [Float](); A.reserveCapacity(n * d)
            for i in with { A += units[i] }
            var pairs: [(Float, Int32, Int32)] = []
            let rows = 256
            var B = [Float](repeating: 0, count: d * n)
            vDSP_mtrans(A, 1, &B, 1, vDSP_Length(d), vDSP_Length(n))
            for r in stride(from: 0, to: n, by: rows) {
                let m = min(rows, n - r)
                var S = [Float](repeating: 0, count: m * n)
                A.withUnsafeBufferPointer { vDSP_mmul($0.baseAddress! + r * d, 1, B, 1, &S, 1, vDSP_Length(m), vDSP_Length(n), vDSP_Length(d)) }
                for i in 0..<m { for j in (r + i + 1)..<max(n, r + i + 1) where S[i * n + j] >= together { pairs.append((S[i * n + j], Int32(r + i), Int32(j))) } }
            }
            var sums = units, counts = [Int](repeating: 1, count: faces.count), photos = faces.map { Set([$0.photo]) }
            var names = faces.indices.map { i in maybe.isEmpty ? [] : Set([maybe[i]].compactMap { $0 }) }
            func barred(_ i: Int, _ j: Int) -> Bool { names[i].contains { !(on[$0]?.isDisjoint(with: photos[j]) ?? true) } }
            for (_, a, b) in pairs.sorted(by: { $0.0 > $1.0 }) {
                let i = root(with[Int(a)]), j = root(with[Int(b)])
                guard i != j, photos[i].isDisjoint(with: photos[j]), !barred(i, j), !barred(j, i), vDSP.dot(sums[i], sums[j]) / Float(counts[i] * counts[j]) >= together else { continue }
                parent[j] = i
                sums[i] = vDSP.add(sums[i], sums[j]); sums[j] = []; counts[i] += counts[j]; photos[i].formUnion(photos[j]); photos[j] = []; names[i].formUnion(names[j])
            }
        }
        return Dictionary(grouping: faces.indices, by: root).values
            .map { FaceStack(faces: $0.map { faces[$0] }.sorted { ($0.quality, $1.id.uuidString) > ($1.quality, $0.id.uuidString) }) }
            .sorted { ($0.faces.count, $0.faces[0].quality, $0.id.uuidString) > ($1.faces.count, $1.faces[0].quality, $1.id.uuidString) }
    }
}
