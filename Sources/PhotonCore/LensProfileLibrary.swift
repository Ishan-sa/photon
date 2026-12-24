import CoreGraphics
import Foundation
import ImageIO

// The installed lens profiles: Adobe's (Camera Raw / Photoshop install about 3,600 under
// /Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0/<Brand>/*.lcp) and the user's own
// (~/Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0, Adobe Lens Profile Creator's
// output). They are read where they are installed, never copied. Photon works without them: the
// list is then empty ("No lens profiles found").
//
// The index (names only) is built on first use, off the main thread, from the start of each file
// (the names come before the models), and kept in the Caches folder keyed by each file's size and
// date, so later launches only list the folders. A profile's models are read when it is chosen.

/// What a photo says about its camera and lens (EXIF / TIFF), for matching a profile.
public struct LensShotInfo: Codable, Equatable, Hashable, Sendable {
    public var make: String?
    public var model: String?
    public var lens: String?
    public var lensMake: String?
    /// mm.
    public var focalLength: Double?
    public var fNumber: Double?
    /// m (SubjectDistance).
    public var focusDistance: Double?
    public var isRaw = false
    /// EXIF orientation (1…8).
    public var orientation = 1
    /// The file's pixel size, sensor orientation.
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// How much smaller the sensor is than 35 mm film (1.5 for APS-C), when the metadata says.
    public var cropFactor: Double?

    public init(make: String? = nil, model: String? = nil, lens: String? = nil, focalLength: Double? = nil, fNumber: Double? = nil,
                focusDistance: Double? = nil, isRaw: Bool = false, orientation: Int = 1) {
        self.make = make; self.model = model; self.lens = lens; self.focalLength = focalLength; self.fNumber = fNumber
        self.focusDistance = focusDistance; self.isRaw = isRaw; self.orientation = orientation
    }

    /// Reads a photo's metadata (no pixels decoded). nil when the file has no camera information.
    public static func read(_ url: URL) -> LensShotInfo? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        func str(_ v: Any?) -> String? {
            (v as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func num(_ v: Any?) -> Double? { ((v as? NSNumber)?.doubleValue ?? (v as? [NSNumber])?.first?.doubleValue).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        var s = LensShotInfo()
        s.make = str(tiff[kCGImagePropertyTIFFMake])
        s.model = str(tiff[kCGImagePropertyTIFFModel])
        s.lens = str(exif[kCGImagePropertyExifLensModel]) ?? str(aux[kCGImagePropertyExifAuxLensModel])
        s.lensMake = str(exif[kCGImagePropertyExifLensMake])
        s.focalLength = num(exif[kCGImagePropertyExifFocalLength])
        s.fNumber = num(exif[kCGImagePropertyExifFNumber])
        s.focusDistance = num(exif[kCGImagePropertyExifSubjectDistance])
        s.orientation = (p[kCGImagePropertyOrientation] as? Int) ?? 1
        s.pixelWidth = p[kCGImagePropertyPixelWidth] as? Int
        s.pixelHeight = p[kCGImagePropertyPixelHeight] as? Int
        // the 35 mm equivalent is a whole number of mm; the sensor's own size is better where it's written
        if let r = num(exif[kCGImagePropertyExifFocalPlaneXResolution]), let w = num(exif[kCGImagePropertyExifPixelXDimension]) ?? s.pixelWidth.map(Double.init),
           let h = num(exif[kCGImagePropertyExifPixelYDimension]) ?? s.pixelHeight.map(Double.init) {
            let unit = ((exif[kCGImagePropertyExifFocalPlaneResolutionUnit] as? Int).flatMap { [3: 10.0, 4: 1.0, 5: 0.001][$0] }) ?? 25.4
            let ry = num(exif[kCGImagePropertyExifFocalPlaneYResolution]) ?? r
            let across: Double = w / r * unit, down: Double = h / ry * unit, d = (across * across + down * down).squareRoot()
            if d > 3, d < 100 { s.cropFactor = (43.2666 / d * 100).rounded() / 100 }
        }
        if s.cropFactor == nil, let f = s.focalLength, let e = num(exif[kCGImagePropertyExifFocalLenIn35mmFilm]), e / f > 0.2, e / f < 12 { s.cropFactor = (e / f * 100).rounded() / 100 }
        s.isRaw = PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased())
        guard s.make != nil || s.model != nil || s.lens != nil else { return nil }
        return s
    }

    /// Clockwise quarter turns from the sensor to the displayed photo (EXIF orientation).
    public var turns: Int {
        switch orientation {
        case 3, 4: 2
        case 6, 7: 1
        case 5, 8: 3
        default: 0
        }
    }

    /// "Canon EOS R5", without a make the model repeats.
    public var camera: String? {
        let mk = make ?? "", md = model ?? ""
        if md.isEmpty { return mk.isEmpty ? nil : mk }
        if mk.isEmpty || md.lowercased().hasPrefix(LensProfileLibrary.brand(mk)) { return md }
        return "\(LensProfileLibrary.brandName(mk)) \(md)"
    }

    /// "Canon EOS R5, RF16mm F2.8 STM, 16 mm, f/8".
    public var summary: String {
        var parts: [String] = []
        if let c = camera { parts.append(c) }
        if let l = lens { parts.append(l) }
        if let f = focalLength { parts.append("\(Self.short(f)) mm") }
        if let n = fNumber { parts.append("f/\(Self.short(n))") }
        return parts.joined(separator: ", ")
    }

    static func short(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    /// 1.5 → "3:2", 1.333 → "4:3", 1 → "1:1".
    static func ratio(_ a: Double) -> String {
        for (w, h) in [(1, 1), (3, 2), (4, 3), (16, 9), (5, 4), (7, 5), (2, 1), (16, 10), (65, 24)] {
            let r = Double(w) / Double(h)
            if abs(a / r - 1) < 0.01 { return "\(w):\(h)" }
            if abs(a * r - 1) < 0.01 { return "\(h):\(w)" }
        }
        return String(format: "%.2f:1", a)
    }
}

/// A layer as the profile sees it: the photo's metadata, its crop and turns, and its size.
public struct LensProfileContext: Equatable, Sendable {
    public var shot: LensShotInfo?
    /// Camera Raw's crop of the photo (normalised, top-left origin); nil = the whole photo.
    public var crop: CropRect?
    /// Camera Raw's quarter turns (clockwise).
    public var quarterTurns = 0
    /// The layer's content size, px.
    public var layerSize: CGSize = .zero
    /// A raw photo whose decoder already applies the camera's own lens correction.
    public var rawDecoderCorrects = false

    public init(shot: LensShotInfo? = nil, crop: CropRect? = nil, quarterTurns: Int = 0, layerSize: CGSize = .zero) {
        self.shot = shot; self.crop = crop; self.quarterTurns = quarterTurns; self.layerSize = layerSize
    }

    /// The layer's photo: an image layer's file (embedded or linked); other layers have none.
    public static func layer(_ l: DocLayer, in doc: PhotonDocument, package: DocumentPackage) -> LensProfileContext {
        var c = LensProfileContext()
        c.layerSize = DocumentRenderer.bounds(of: l, in: doc)?.size ?? CGSize(width: doc.canvas.width, height: doc.canvas.height)
        guard case .image(let i) = l.content else { return c }
        guard !LinkedAssets.holdsDocument(i) else { return c }
        let url = LinkedAssets.url(i, package: package)
        c.shot = LensShotInfo.read(url)
        c.crop = i.settings.crop.isFull ? nil : i.settings.crop
        c.quarterTurns = i.settings.quarterTurns
        c.rawDecoderCorrects = (c.shot?.isRaw ?? false) && i.settings.lens.profile
        return c
    }

    /// Clockwise quarter turns from the profile's frame to the layer.
    func turns(profileAspect: Double) -> Int {
        // EXIF orientation and Camera Raw's turns, then a check against the photo's shape: a
        // portrait photo saved without an orientation (or with none known) from a landscape
        // profile is turned once more (clockwise, the usual way)
        var t = ((shot?.turns ?? 0) + quarterTurns) % 4
        var size = layerSize
        if let c = crop, c.w > 0, c.h > 0 { size = CGSize(width: size.width / c.w, height: size.height / c.h) }
        guard size.width > 0, size.height > 0, abs(profileAspect - 1) > 0.01, abs(size.width / size.height - 1) > 0.01 else { return t }
        let profilePortrait = t % 2 == 0 ? profileAspect < 1 : profileAspect > 1
        if profilePortrait != (size.width < size.height) { t = (t + 1) % 4 }
        return t
    }

    /// The full frame relative to the layer, from Camera Raw's crop.
    var frame: [Double]? {
        guard let c = crop, c.w > 0, c.h > 0 else { return nil }
        return [-c.x / c.w, -c.y / c.h, 1 / c.w, 1 / c.h]
    }
}

/// One installed profile, as the list shows it (no models).
public struct LensProfileSummary: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var path: String
    public var make: String
    public var model: String
    public var lens: String
    public var lensPrettyName: String
    public var cameraPrettyName: String
    public var profileName: String
    public var alternateLensNames: [String]
    public var rawProfile: Bool
    public var focalMin: Double?
    public var focalMax: Double?
    var size: Int = 0
    var modified: Double = 0

    public var id: String { path }

    /// The list's line: the lens, and the profile's name when it says more.
    public var displayName: String { [lensPrettyName, lens, profileName].first { !$0.isEmpty } ?? URL(fileURLWithPath: path).lastPathComponent }
    /// "Canon EOS R5".
    public var cameraName: String { cameraPrettyName.isEmpty ? model : cameraPrettyName }
    public var makeName: String { LensProfileLibrary.brandName(make) }

    init(_ p: LensProfile, path: String, size: Int, modified: Double) {
        self.path = path; make = p.make; model = p.model; lens = p.lens; lensPrettyName = p.lensPrettyName
        cameraPrettyName = p.cameraPrettyName; profileName = p.profileName; alternateLensNames = p.alternateLensNames
        rawProfile = p.rawProfile; focalMin = p.focalRange?.lowerBound; focalMax = p.focalRange?.upperBound
        self.size = size; self.modified = modified
    }
}

/// A profile matched to a photo, best first.
public struct LensProfileMatch: Equatable, Sendable {
    public var profile: LensProfileSummary
    public var score: Int
    /// "lens and camera", "lens", "camera (fixed lens)".
    public var reason: String
}

public final class LensProfileLibrary: @unchecked Sendable {
    /// The installed profiles (Adobe's and the user's), or the folders in PHOTON_LENS_PROFILES
    /// (colon-separated; set it to an empty folder to see Photon without profiles).
    public static var shared: LensProfileLibrary {
        lock.lock(); defer { lock.unlock() }
        let dirs = defaultDirectories
        if let l = libraries[dirs] { return l }
        let l = LensProfileLibrary(directories: dirs)
        libraries[dirs] = l
        return l
    }

    nonisolated(unsafe) private static var libraries: [[URL]: LensProfileLibrary] = [:]
    private static let lock = NSLock()

    public static var defaultDirectories: [URL] {
        if let env = ProcessInfo.processInfo.environment["PHOTON_LENS_PROFILES"] {
            return env.split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0", isDirectory: true)]
    }

    /// A library of other folders (tests, `profile-dir=`).
    public static func at(_ dirs: [URL]) -> LensProfileLibrary {
        lock.lock(); defer { lock.unlock() }
        if let l = libraries[dirs] { return l }
        let l = LensProfileLibrary(directories: dirs, cache: false)
        libraries[dirs] = l
        return l
    }

    public let directories: [URL]
    private let useCache: Bool
    private let stateLock = NSLock()
    private var built: [LensProfileSummary]?
    private var profiles: [String: LensProfile] = [:]

    init(directories: [URL], cache: Bool = true) {
        self.directories = directories
        self.useCache = cache
    }

    /// The index has been built (the UI shows a spinner until then).
    public var isIndexed: Bool { stateLock.lock(); defer { stateLock.unlock() }; return built != nil }

    /// Every profile's names, building the index on first use (call it off the main thread).
    public func index() -> [LensProfileSummary] {
        stateLock.lock()
        if let b = built { stateLock.unlock(); return b }
        stateLock.unlock()
        let list = buildIndex()
        stateLock.lock(); defer { stateLock.unlock() }
        if built == nil { built = list }
        return built!
    }

    /// Builds the index in the background; `done` runs on the main queue.
    public func prepare(_ done: @escaping @Sendable ([LensProfileSummary]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let l = self.index()
            DispatchQueue.main.async { done(l) }
        }
    }

    /// A profile with its models (read on first use).
    public func profile(_ s: LensProfileSummary) throws -> LensProfile { try profile(at: s.path) }

    public func profile(at path: String) throws -> LensProfile {
        stateLock.lock()
        if let p = profiles[path] { stateLock.unlock(); return p }
        stateLock.unlock()
        let p = try LensProfile.read(URL(fileURLWithPath: path))
        stateLock.lock(); profiles[path] = p; stateLock.unlock()
        return p
    }

    // MARK: Index

    private var cacheURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Photon", isDirectory: true).appendingPathComponent("LensProfileIndex-v1.json")
    }

    private struct CacheFile: Codable { var profiles: [LensProfileSummary] }

    private func buildIndex() -> [LensProfileSummary] {
        let fm = FileManager.default
        var files: [(String, Int, Double)] = []
        for dir in directories {
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in e where u.pathExtension.lowercased() == "lcp" {
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                files.append((u.path, v?.fileSize ?? 0, v?.contentModificationDate?.timeIntervalSince1970 ?? 0))
            }
        }
        var cached: [String: LensProfileSummary] = [:]
        if useCache, let d = try? Data(contentsOf: cacheURL), let c = try? JSONDecoder().decode(CacheFile.self, from: d) {
            for s in c.profiles { cached[s.path] = s }
        }
        var out: [LensProfileSummary] = []
        var fresh = 0
        let results = UnsafeMutableBufferPointer<LensProfileSummary?>.allocate(capacity: files.count)
        results.initialize(repeating: nil)
        defer { results.deallocate() }
        var todo: [Int] = []
        for (i, f) in files.enumerated() {
            if let s = cached[f.0], s.size == f.1, s.modified == f.2 { results[i] = s } else { todo.append(i) }
        }
        let base = results.baseAddress!
        DispatchQueue.concurrentPerform(iterations: todo.count) { j in
            let i = todo[j]
            let f = files[i]
            if let p = Self.header(URL(fileURLWithPath: f.0)) { base[i] = LensProfileSummary(p, path: f.0, size: f.1, modified: f.2) }
        }
        fresh = todo.count
        for r in results { if let s = r { out.append(s) } }
        out.sort { ($0.makeName, $0.cameraName, $0.displayName, $0.rawProfile ? 1 : 0) < ($1.makeName, $1.cameraName, $1.displayName, $1.rawProfile ? 1 : 0) }
        if useCache && fresh > 0 {
            try? fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(CacheFile(profiles: out)) { try? d.write(to: cacheURL, options: .atomic) }
        }
        return out
    }

    /// A profile's names from the start of its file (up to its first model).
    static func header(_ url: URL) -> LensProfile? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard var data = try? h.read(upToCount: 48 * 1024), !data.isEmpty else { return nil }
        for marker in ["<stCamera:PerspectiveModel", "<stCamera:FisheyeModel"] {
            if let r = data.range(of: Data(marker.utf8)) { data = data.subdata(in: 0..<r.lowerBound); break }
        }
        let root = LCPXML.tree(data)
        guard let li = root.first(named: "CameraProfiles")?.first(named: "li") else { return nil }
        var p = LensProfile()
        p.identity(LCPXML.resource(li))
        guard !(p.make.isEmpty && p.model.isEmpty && p.lens.isEmpty && p.lensPrettyName.isEmpty && p.profileName.isEmpty) else { return nil }
        return p
    }

    // MARK: Matching

    /// "NIKON CORPORATION" → "nikon", "OLYMPUS IMAGING CORP." → "olympus", "SONY" → "sony".
    public static func brand(_ make: String) -> String {
        let m = make.lowercased().trimmingCharacters(in: .whitespaces)
        for (k, v) in [("nikon", "nikon"), ("olympus", "olympus"), ("om digital", "olympus"), ("ricoh", "ricoh"), ("pentax", "pentax"),
                       ("fujifilm", "fujifilm"), ("leica", "leica"), ("panasonic", "panasonic"), ("hasselblad", "hasselblad"),
                       ("eastman kodak", "kodak"), ("samsung", "samsung"), ("sigma", "sigma")] where m.hasPrefix(k) {
            return v
        }
        return m.split(separator: " ").first.map(String.init) ?? m
    }

    /// The make as the popup shows it ("Nikon", "Sony", "Fujifilm").
    public static func brandName(_ make: String) -> String {
        let b = brand(make)
        let fixed = ["dji": "DJI", "lge": "LGE", "hmd": "HMD Global", "gopro": "GoPro", "oneplus": "OnePlus", "oppo": "OPPO", "irix": "IRIX",
                     "kmz": "KMZ", "fed": "FED", "slr": "SLR Magic", "ms": "MS Optical", "reeflex": "REEFLEX"]
        if let f = fixed[b] { return f }
        let known: Set<String> = ["nikon", "olympus", "ricoh", "pentax", "fujifilm", "leica", "panasonic", "hasselblad", "kodak", "samsung", "sigma",
                                  "sony", "canon", "huawei", "apple", "google", "motorola", "tamron", "tokina", "samyang", "rokinon", "zeiss", "minolta"]
        if known.contains(b) || (make.uppercased() == make && !make.isEmpty) { return b.prefix(1).uppercased() + b.dropFirst() }
        return make
    }

    /// Lowercased letters and digits only ("RF16mm F2.8 STM" → "rf16mmf28stm").
    static func key(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Profiles that fit the photo, best first: the lens by name (its Lens, LensPrettyName or one
    /// of its AlternateLensNames), then the same camera body, then a profile of the right kind
    /// (made from rendered images for a JPEG/TIFF, from raw data for a raw file).
    public func matches(for shot: LensShotInfo?, in list: [LensProfileSummary]? = nil) -> [LensProfileMatch] {
        guard let shot else { return [] }
        let all = list ?? index()
        let mk = shot.make.map(Self.brand) ?? ""
        let md = Self.key(shot.model ?? "")
        let ln = Self.key(shot.lens ?? "")
        var out: [LensProfileMatch] = []
        for p in all {
            let pmk = Self.brand(p.make)
            let lensKeys = ([p.lens, p.lensPrettyName] + p.alternateLensNames).map(Self.key).filter { !$0.isEmpty }
            let bodyMatch = !md.isEmpty && (Self.key(p.model) == md || Self.key(p.cameraPrettyName) == md
                || (!mk.isEmpty && Self.key(p.cameraPrettyName) == Self.key(mk) + md))
            var score = 0, reason = ""
            if !ln.isEmpty, lensKeys.contains(ln) {
                score = 100; reason = "lens"
            } else if !ln.isEmpty, ln.count >= 6, lensKeys.contains(where: { $0.count >= 6 && ($0.hasSuffix(ln) || ln.hasSuffix($0)) }) {
                score = 70; reason = "lens (similar name)"
            } else if bodyMatch && p.lens.isEmpty {
                // a fixed-lens camera (compacts, older phones): the profile names no lens, the body is it
                score = 60; reason = "camera (fixed lens)"
            } else { continue }
            if !mk.isEmpty && !pmk.isEmpty && pmk != mk && Self.brand(shot.lensMake ?? "") != pmk && score < 100 { continue }
            if bodyMatch { score += 20; reason += reason.hasPrefix("camera") ? "" : " and camera" }
            if !mk.isEmpty && pmk == mk { score += 5 }
            if p.rawProfile == shot.isRaw { score += 10 }
            if let f = shot.focalLength, let a = p.focalMin, let b = p.focalMax, a > 0, f < a - 0.5 || f > b + 0.5 { score -= 30 }
            out.append(LensProfileMatch(profile: p, score: score, reason: reason))
        }
        return out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.profile.displayName < $1.profile.displayName }
    }

    /// The profile Auto picks for a photo.
    public func best(for shot: LensShotInfo?) -> LensProfileMatch? { matches(for: shot).first }

    /// Profiles by name: a ProfileName / LensPrettyName / Lens / file name equal to `name`
    /// (ignoring case and punctuation) first, then names containing it; ties go to the photo's
    /// camera and the right kind (rendered vs raw).
    public func named(_ name: String, shot: LensShotInfo?) -> LensProfileSummary? {
        let k = Self.key(name)
        guard !k.isEmpty else { return nil }
        let all = index()
        func names(_ p: LensProfileSummary) -> [String] {
            [p.profileName, p.lensPrettyName, p.lens, URL(fileURLWithPath: p.path).deletingPathExtension().lastPathComponent].map(Self.key)
        }
        var hits = all.filter { names($0).contains(k) }
        if hits.isEmpty { hits = all.filter { names($0).contains { $0.contains(k) } } }
        let md = Self.key(shot?.model ?? "")
        let raw = shot?.isRaw ?? false
        return hits.max { a, b in
            func s(_ p: LensProfileSummary) -> Int { (Self.key(p.model) == md && !md.isEmpty ? 2 : 0) + (p.rawProfile == raw ? 1 : 0) }
            return s(a) < s(b)
        }
    }

    /// Search Criteria: profiles of a make / model / lens ("" = all), and free text.
    public func search(make: String = "", model: String = "", lens: String = "", text: String = "", in list: [LensProfileSummary]? = nil) -> [LensProfileSummary] {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        return (list ?? index()).filter { p in
            (make.isEmpty || p.makeName == make || Self.brand(p.make) == Self.brand(make))
                && (model.isEmpty || p.cameraName == model || p.model == model)
                && (lens.isEmpty || p.displayName == lens)
                && (t.isEmpty || [p.make, p.model, p.cameraPrettyName, p.lens, p.lensPrettyName, p.profileName].contains { $0.lowercased().contains(t) })
        }
    }
}
