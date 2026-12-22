import CoreGraphics
import Foundation
import ImageIO

/// Which photos are one exposure bracket, from what the camera wrote in them (and, when asked,
/// whether two of them look at the same thing). Auto-Stack by exposure bracket and HDR Panorama
/// both group with this.
///
/// Time alone gets brackets wrong: two shot back to back run together, a long exposure or a
/// self-timer splits one, and a flash frame or a test shot joins the bracket beside it. So a
/// bracket is: one camera, one focal length, one way up, no exposure twice, steps of about the same
/// size in an order a camera shoots them in, no pause inside it that's out of line with its others.
/// Every way of cutting a run of photos into brackets gets a cost, and the cheapest is taken.
public enum ExposureBrackets {
    /// One photo, as far as grouping needs it.
    public struct Shot: Sendable, Equatable {
        public var id: URL
        /// The file to look at (a virtual copy's photo).
        public var file: URL
        /// Capture time, to the fraction of a second when the camera wrote one.
        public var time: Date?
        /// log2 of the light let in (shutter × ISO ÷ f-number²).
        public var exposureEV: Double?
        public var exposureTime: Double?
        public var fNumber: Double?
        /// The camera's exposure compensation: a bracket's −2, 0, +2.
        public var bias: Double?
        public var flash = false
        public var focalLength: Double?
        /// Make, model and serial number: two bodies shooting together aren't one bracket.
        public var camera = ""
        /// Upright size in pixels.
        public var size: CGSize = .zero
        public var isRAW = false

        public init(id: URL, file: URL? = nil, time: Date? = nil, exposureEV: Double? = nil, exposureTime: Double? = nil, fNumber: Double? = nil,
                    bias: Double? = nil, flash: Bool = false, focalLength: Double? = nil, camera: String = "", size: CGSize = .zero, isRAW: Bool = false) {
            self.id = id; self.file = file ?? id; self.time = time; self.exposureEV = exposureEV; self.exposureTime = exposureTime
            self.fNumber = fNumber; self.bias = bias; self.flash = flash; self.focalLength = focalLength; self.camera = camera
            self.size = size; self.isRAW = isRAW
        }

        /// From a photo's properties, as ImageIO gives them.
        public init(id: URL, file: URL? = nil, properties p: [CFString: Any]) {
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
            func number(_ k: CFString) -> Double? { (exif[k] as? NSNumber)?.doubleValue }
            self.init(id: id, file: file)
            time = Self.captureTime(exif: exif, tiff: tiff)
            exposureTime = number(kCGImagePropertyExifExposureTime)
            fNumber = number(kCGImagePropertyExifFNumber)
            let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue ?? 100
            if let t = exposureTime, t > 0, let n = fNumber, n > 0, iso > 0 { exposureEV = log2(t * iso / (n * n)) }
            bias = number(kCGImagePropertyExifExposureBiasValue)
            flash = ((exif[kCGImagePropertyExifFlash] as? NSNumber)?.intValue ?? 0) & 1 == 1
            focalLength = number(kCGImagePropertyExifFocalLength)
            let serial = (exif[kCGImagePropertyExifBodySerialNumber] as? String) ?? (aux[kCGImagePropertyExifAuxSerialNumber] as? String)
            camera = [tiff[kCGImagePropertyTIFFMake] as? String, tiff[kCGImagePropertyTIFFModel] as? String, serial].compactMap { $0 }.joined(separator: "|")
            if let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue {
                let turned = ((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
                size = turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
            }
            isRAW = PhotoScanner.rawExtensions.contains(self.file.pathExtension.lowercased())
        }

        /// DateTimeOriginal with its SubsecTimeOriginal ("07" is 0.07 s).
        static func captureTime(exif: [CFString: Any], tiff: [CFString: Any]) -> Date? {
            guard let s = (exif[kCGImagePropertyExifDateTimeOriginal] ?? tiff[kCGImagePropertyTIFFDateTime]) as? String,
                  let d = PhotoInfo.exifDate(s) else { return nil }
            let sub = ((exif[kCGImagePropertyExifSubsecTimeOriginal] ?? exif[kCGImagePropertyExifSubsecTime]) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !sub.isEmpty, sub.allSatisfy(\.isNumber), let f = Double("0." + sub) else { return d }
            return d.addingTimeInterval(f)
        }
    }

    /// The longest pause inside a bracket, after the exposure itself (and as long again for the
    /// camera's long-exposure noise reduction): longer than any self-timer.
    public static let longestPause = 30.0
    /// The most frames in one bracket (cameras go to 9).
    public static let mostFrames = 9

    /// Shots in capture order: by time, then name (whole-second times are often the same).
    static func order(_ shots: [Shot]) -> [Int] {
        shots.indices.sorted {
            let a = shots[$0], b = shots[$1]
            if let x = a.time, let y = b.time, x != y { return x < y }
            if (a.time == nil) != (b.time == nil) { return a.time != nil }
            return a.id.lastPathComponent.localizedStandardCompare(b.id.lastPathComponent) == .orderedAscending
        }
    }

    /// Every shot in exactly one group, groups in capture order; a photo that's in no bracket is a
    /// group of one. `sameFraming`: whether two shots look at the same thing (nil: can't tell).
    public static func groups(_ shots: [Shot], sameFraming: (Int, Int) -> Bool? = { _, _ in nil }) -> [[Int]] {
        let sorted = order(shots)
        var place = [Int](repeating: 0, count: shots.count)
        // the camera's own order, to tell when flash frames follow each other
        var perCamera: [String: Int] = [:]
        for i in sorted { let k = shots[i].camera; place[i] = perCamera[k, default: 0]; perCamera[k] = place[i] + 1 }
        // apart: cameras, RAWs and JPEGs, and flash frames (one in the middle of a bracket doesn't cut it)
        var parts: [String: [Int]] = [:]
        for i in sorted { parts["\(shots[i].camera)|\(shots[i].isRAW)|\(shots[i].flash)", default: []].append(i) }
        var runs: [[Int]] = []
        for part in parts.values {
            var run: [Int] = []
            for i in part {
                if let last = run.last, apart(shots[last], shots[i]) || (shots[i].flash && place[i] != place[last] + 1) { runs.append(run); run = [] }
                run.append(i)
            }
            if !run.isEmpty { runs.append(run) }
        }
        var known: [Int: Bool?] = [:]
        func framing(_ a: Int, _ b: Int) -> Bool? {
            let k = min(a, b) * shots.count + max(a, b)
            if let v = known[k] { return v }
            let v = sameFraming(a, b)
            known[k] = v
            return v
        }
        // once as they come, then again knowing how many frames this photographer's brackets have
        let first = runs.flatMap { cut($0, shots, usual: nil, framing) }
        var counts: [Int: Int] = [:]
        for g in first where g.count > 1 { counts[g.count, default: 0] += 1 }
        let usual = counts.max { ($0.value, $0.key) < ($1.value, $1.key) }.flatMap { $0.value > 1 ? $0.key : nil }
        let out = usual == nil ? first : runs.flatMap { cut($0, shots, usual: usual, framing) }
        var rank = [Int](repeating: 0, count: shots.count)
        for (n, i) in sorted.enumerated() { rank[i] = n }
        return out.sorted { rank[$0[0]] < rank[$1[0]] }
    }

    /// Two shots, one after the other, that can't be of one bracket.
    static func apart(_ a: Shot, _ b: Shot) -> Bool {
        if a.exposureEV == nil || b.exposureEV == nil { return true }
        if abs(a.size.width - b.size.width) > 2 || abs(a.size.height - b.size.height) > 2 { return true }
        if let x = a.focalLength, let y = b.focalLength, x > 0, abs(x - y) / x > 0.02 { return true }
        return (pause(a, b) ?? 0) > longestPause
    }

    /// Seconds from the end of `a`'s exposure to the start of `b`'s, nil without times.
    static func pause(_ a: Shot, _ b: Shot) -> Double? {
        guard let x = a.time, let y = b.time else { return nil }
        let t = a.exposureTime ?? 0
        return max(0, y.timeIntervalSince(x) - (t > 1 ? 2 * t : t))
    }

    /// The cheapest way to cut a run into brackets and single photos.
    private static func cut(_ run: [Int], _ shots: [Shot], usual: Int?, _ framing: (Int, Int) -> Bool?) -> [[Int]] {
        let n = run.count
        var best = [Double](repeating: .infinity, count: n + 1), from = [Int](repeating: 0, count: n + 1)
        best[0] = 0
        for end in 1...n {
            for start in max(0, end - mostFrames)..<end {
                let g = Array(run[start..<end])
                // no use looking at the pictures when it's dearer than what's there already
                guard let c = cost(g.map { shots[$0] }, usual: usual), best[start] + c < best[end] else { continue }
                if g.count > 1 {
                    let byLight = g.sorted { shots[$0].exposureEV! < shots[$1].exposureEV! }
                    if zip(byLight, byLight.dropFirst()).contains(where: { framing($0, $1) == false }) { continue }
                }
                best[end] = best[start] + c
                from[end] = start
            }
        }
        var out: [[Int]] = [], end = n
        while end > 0 { out.append(Array(run[from[end]..<end])); end = from[end] }
        return out.reversed()
    }

    /// What it costs to call these one bracket (a photo by itself is 1); nil when they can't be.
    static func cost(_ g: [Shot], usual: Int? = nil) -> Double? {
        guard g.count > 1 else { return 1 }
        let evs = g.compactMap(\.exposureEV)
        guard evs.count == g.count else { return nil }
        let s = evs.sorted(), steps = zip(s.dropFirst(), s).map { $0 - $1 }
        guard steps.min()! >= 0.15 else { return nil }                              // an exposure twice
        var c = 0.6
        // exposure compensation: a bracket has each value once, and it moves with the exposure
        let bias = g.compactMap(\.bias)
        if bias.count == g.count, bias.max()! - bias.min()! > 0.1 {
            let b = bias.sorted()
            if zip(b.dropFirst(), b).contains(where: { $0 - $1 < 0.1 }) { return nil }
            let off = zip(evs, bias).map { $0 - $1 }
            if off.max()! - off.min()! < 0.35 { c -= 0.3 }
        } else if s.last! - s[0] < 0.9 {
            c += Double(g.count)                                                    // the meter wandering, not a bracket
        }
        // even steps
        let mid = steps.sorted()[steps.count / 2]
        c += min(2, 0.8 * max(0, steps.map { abs($0 - mid) }.max()! - 0.2))
        // −2 0 +2, +2 0 −2 or 0 first
        let up = zip(evs.dropFirst(), evs).allSatisfy { $0 > $1 }, down = zip(evs.dropFirst(), evs).allSatisfy { $0 < $1 }
        if !up, !down, evs[0] != s[s.count / 2], evs[0] != s[(s.count - 1) / 2] { c += 0.5 }
        // cameras vary the shutter or the aperture, not both
        let f = g.compactMap(\.fNumber), t = g.compactMap(\.exposureTime)
        if let a = f.min(), let b = f.max(), let x = t.min(), let y = t.max(), a > 0, x > 0, b / a > 1.05, y / x > 1.1 { c += 0.5 }
        // pauses: short ones, and none much longer than the others (whole-second times wander by one)
        let pauses = zip(g, g.dropFirst()).compactMap { pause($0, $1) }
        if let long = pauses.max() {
            c += 0.6 * min(1, long / longestPause)
            if pauses.count > 1, long > 3 * pauses.sorted()[(pauses.count - 1) / 2] + 2 { c += 0.5 }
        }
        if g.count == 2 { c += 0.4 }
        if let usual, usual != g.count { c += 0.25 }
        return c
    }
}

/// Whether two photos of different exposure look at the same thing, from small grey pictures of
/// them: the detail of 8 × 8 blocks compared where neither is black or burnt out, the best match
/// within a handheld shift.
public struct FramingCheck: Sendable {
    public struct Picture: Sendable {
        let w: Int, h: Int, v: [Float]

        /// The photo's own thumbnail when it has one, `edge` px long.
        public init?(_ url: URL, edge: Int = 96) {
            guard let s = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, [
                    kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: edge * 2] as CFDictionary) else { return nil }
            let k = Double(edge) / Double(max(cg.width, cg.height))
            let w = max(16, Int((Double(cg.width) * k).rounded())), h = max(16, Int((Double(cg.height) * k).rounded()))
            var bytes = [UInt8](repeating: 0, count: w * h)
            let ok = bytes.withUnsafeMutableBytes { b -> Bool in
                guard let g = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                g.interpolationQuality = .high
                g.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            self.w = w; self.h = h
            v = bytes.map(Float.init)
        }
    }

    static let block = 8
    /// The furthest a handheld frame may have moved, as a share of the long edge.
    static let reach = 0.08

    /// The best match (−1…1) over the shifts, and how many blocks could be compared there.
    static func match(_ a: Picture, _ b: Picture) -> (score: Float, blocks: Int) {
        guard abs(a.w - b.w) <= 1, abs(a.h - b.h) <= 1 else { return (-1, .max) }
        let w = min(a.w, b.w), h = min(a.h, b.h), n = block, r = max(1, Int(Double(max(w, h)) * reach))
        // blocks with something in them that isn't clipped
        func stats(_ p: UnsafePointer<Float>, _ stride: Int, _ x: Int, _ y: Int) -> (mean: Float, dev: Float)? {
            var s: Float = 0, q: Float = 0
            for j in y..<(y + n) { for i in x..<(x + n) { let v = p[j * stride + i]; s += v; q += v * v } }
            let m = s / Float(n * n), d = max(0, q / Float(n * n) - m * m).squareRoot()
            return m > 6 && m < 246 && d > 2 ? (m, d) : nil
        }
        return a.v.withUnsafeBufferPointer { ab in b.v.withUnsafeBufferPointer { bb in
            let pa = ab.baseAddress!, pb = bb.baseAddress!
            var blocks: [(Int, Int, Float, Float)] = []
            for y in stride(from: r, through: h - n - r, by: n) {
                for x in stride(from: r, through: w - n - r, by: n) { if let s = stats(pa, a.w, x, y) { blocks.append((x, y, s.mean, s.dev)) } }
            }
            func at(_ dx: Int, _ dy: Int) -> (Float, Int) {
                var sum: Float = 0, count = 0
                for (x, y, ma, da) in blocks {
                    guard let s = stats(pb, b.w, x + dx, y + dy) else { continue }
                    var c: Float = 0
                    for j in 0..<n {
                        let p = pa + (y + j) * a.w + x, q = pb + (y + dy + j) * b.w + x + dx
                        for i in 0..<n { c += (p[i] - ma) * (q[i] - s.mean) }
                    }
                    sum += c / (Float(n * n) * da * s.dev)
                    count += 1
                }
                return count >= 8 ? (sum / Float(count), count) : (-1, 0)
            }
            // every second shift, then around the best few
            var tries: [(Int, Int, (Float, Int))] = []
            for dy in stride(from: -r, through: r, by: 2) { for dx in stride(from: -r, through: r, by: 2) { tries.append((dx, dy, at(dx, dy))) } }
            tries.sort { $0.2.0 > $1.2.0 }
            var best = tries.first?.2 ?? (-1, 0)
            for t in tries.prefix(3) {
                for dy in -1...1 { for dx in -1...1 where (dx, dy) != (0, 0) && abs(t.0 + dx) <= r && abs(t.1 + dy) <= r {
                    let m = at(t.0 + dx, t.1 + dy)
                    if m.0 > best.0 { best = m }
                } }
            }
            return best
        } }
    }

    /// True or false when it's clear, nil when too little can be compared (one of them nearly black).
    public static func same(_ a: Picture, _ b: Picture) -> Bool? {
        let m = match(a, b)
        if m.blocks < 8 { return nil }
        return m.score > 0.55 ? true : m.score < 0.35 ? false : nil
    }
}
