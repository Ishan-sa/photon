import CoreGraphics
import CoreImage
import Foundation

/// Image ▸ Analysis ▸ Set Measurement Scale: so many pixels are so many of a unit ("100 pixels = 3 miles").
/// Saved with the document.
public struct MeasurementScale: Codable, Equatable, Hashable, Sendable {
    public var pixelLength: Double
    public var logicalLength: Double
    public var units: String

    public init(pixelLength: Double = 1, logicalLength: Double = 1, units: String = "pixels") {
        self.pixelLength = pixelLength; self.logicalLength = logicalLength; self.units = units
    }
    /// Set Measurement Scale ▸ Default: 1 pixel is 1 pixel.
    public static let standard = MeasurementScale()

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(pixelLength: try c.decode(Double.self, forKey: .pixelLength), logicalLength: try c.decode(Double.self, forKey: .logicalLength), units: try c.decode(String.self, forKey: .units))
        if problem != nil { throw DecodingError.dataCorruptedError(forKey: .pixelLength, in: c, debugDescription: "not a scale") }
    }

    public var problem: String? {
        func ok(_ v: Double) -> Bool { v.isFinite && v > 0 && v < 1e12 }
        if !ok(pixelLength) { return "The pixel length is a number over 0." }
        if !ok(logicalLength) { return "The logical length is a number over 0." }
        if units.trimmingCharacters(in: .whitespaces).isEmpty || units.count > 60 || units.contains(where: \.isNewline) { return "The logical units need a name (60 letters at most)." }
        return nil
    }

    /// Pixels in one unit.
    public var factor: Double { pixelLength / logicalLength }
    /// "100 pixels = 3.0000 miles", as the log has it.
    public var text: String { "\(Self.plain(pixelLength)) pixels = \(String(format: "%.4f", logicalLength)) \(units)" }
    static func plain(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(format: "%.2f", v) }
}

extension PhotonDocument {
    public var scale: MeasurementScale { measurementScale ?? .standard }
}

/// What a measurement can record: the log's columns, in their order.
public enum DataPoint: String, Codable, CaseIterable, Sendable {
    case dateTime, document, source, scale, scaleUnits, scaleFactor, count, length, angle
    case area, perimeter, circularity, height, width, grayMinimum, grayMaximum, grayMean, grayMedian, integratedDensity

    public var label: String {
        switch self {
        case .dateTime: "Date and Time"
        case .document: "Document"
        case .source: "Source"
        case .scale: "Scale"
        case .scaleUnits: "Scale Units"
        case .scaleFactor: "Scale Factor"
        case .count: "Count"
        case .length: "Length"
        case .angle: "Angle"
        case .area: "Area"
        case .perimeter: "Perimeter"
        case .circularity: "Circularity"
        case .height: "Height"
        case .width: "Width"
        case .grayMinimum: "Gray Value (Minimum)"
        case .grayMaximum: "Gray Value (Maximum)"
        case .grayMean: "Gray Value (Mean)"
        case .grayMedian: "Gray Value (Median)"
        case .integratedDensity: "Integrated Density"
        }
    }
    public var isText: Bool { [.dateTime, .document, .source, .scale, .scaleUnits].contains(self) }
}

/// Where a measurement comes from.
public enum MeasurementSource: String, Codable, CaseIterable, Sendable {
    case selection, ruler, count
    public var label: String { self == .selection ? "Selection" : self == .ruler ? "Ruler Tool" : "Count Tool" }

    public static let common: [DataPoint] = [.dateTime, .document, .source, .scale, .scaleUnits, .scaleFactor, .count]
    /// What only this one has.
    public var own: [DataPoint] {
        switch self {
        case .selection: [.area, .perimeter, .circularity, .height, .width, .grayMinimum, .grayMaximum, .grayMean, .grayMedian, .integratedDensity]
        case .ruler: [.length, .angle]
        case .count: []
        }
    }
    public var points: [DataPoint] { Self.common + own }
}

/// One line of the Measurement Log.
public struct MeasurementRow: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// "Measurement 3", "Measurement 3 - Feature 1".
    public var label: String
    public var texts: [String: String] = [:]
    public var numbers: [String: Double] = [:]
    public var date: Date?

    public init(label: String) { self.label = label }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        label = try c.decode(String.self, forKey: .label)
        texts = (try? c.decodeIfPresent([String: String].self, forKey: .texts)) ?? [:]
        numbers = ((try? c.decodeIfPresent([String: Double].self, forKey: .numbers)) ?? [:]).filter { $0.value.isFinite }
        date = (try? c.decodeIfPresent(Date.self, forKey: .date)) ?? nil
    }

    public func has(_ p: DataPoint) -> Bool { p == .dateTime ? date != nil : p.isText ? texts[p.rawValue] != nil : numbers[p.rawValue] != nil }

    static let clock: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()
    /// As the log shows and exports it; nothing where this measurement hasn't it.
    public func text(_ p: DataPoint) -> String {
        if p == .dateTime { return date.map(Self.clock.string) ?? "" }
        if p.isText { return texts[p.rawValue] ?? "" }
        guard let v = numbers[p.rawValue] else { return "" }
        return p == .count ? String(Int(v)) : String(format: "%.6f", v)
    }

    /// Before `other` when sorted by `p` (nil: by label). What has no value comes last either way.
    static func before(_ a: MeasurementRow, _ b: MeasurementRow, _ p: DataPoint?, ascending: Bool) -> Bool {
        guard let p else { return a.label.compare(b.label, options: .numeric) == (ascending ? .orderedAscending : .orderedDescending) }
        if a.has(p) != b.has(p) { return a.has(p) }
        if p == .dateTime { return ascending ? a.date! < b.date! : a.date! > b.date! }
        if p.isText { return a.text(p).compare(b.text(p), options: [.numeric, .caseInsensitive]) == (ascending ? .orderedAscending : .orderedDescending) }
        let x = a.numbers[p.rawValue] ?? 0, y = b.numbers[p.rawValue] ?? 0
        return ascending ? x < y : x > y
    }
}

/// Measures a document: Image ▸ Analysis ▸ Record Measurements.
public enum Measuring {
    /// The most separate areas one measurement lists.
    public static let mostAreas = 5000

    /// A separate area of a selection, canvas px.
    public struct Area: Equatable, Sendable {
        public var pixels = 0
        public var box = CGRect.null
        public var perimeter = 0.0
        public var circularity: Double { perimeter > 0 ? 4 * .pi * Double(pixels) / (perimeter * perimeter) : 0 }
        /// The grey values in it: 0…255, 0…32768 at 16 bits, light itself at 32.
        public var minimum = 0.0, maximum = 0.0, mean = 0.0, median = 0.0, sum = 0.0
    }

    /// Everything a selection has: all of it, and its separate areas from the top down (one: only itself).
    public static func areas(of m: Mask, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> (all: Area, each: [Area]) {
        let w = doc.canvas.width, h = doc.canvas.height
        let bmp = DocumentSelection.bitmap(m, width: w, height: h, rasters: DocumentSelection.rasters(renderer.package))
        let s = try separate(bmp)
        let grey = greys(doc, renderer: renderer, s.box)
        return measured(s, grey)
    }

    /// The composite's grey numbers in `box`, rows top first.
    static func greys(_ doc: PhotonDocument, renderer: DocumentRenderer, _ box: CGRect) -> [Float] {
        let c = doc.canvas, full = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        let look = renderer.render(doc, scale: 1).composited(over: CIImage(color: .white).cropped(to: full)).cropped(to: full)
        let profile = c.isFloat ? GrayProfile.linear : c.colorSpace.gray ?? DocColorSpace.workingGray.gray!
        let w = Int(box.width), h = Int(box.height)
        var out = [Float](repeating: 0, count: w * h)
        DocumentRenderer.context.render(profile.encode(look), toBitmap: &out, rowBytes: w * 4, bounds: CGRect(x: box.minX, y: CGFloat(c.height) - box.maxY, width: box.width, height: box.height), format: .Rf, colorSpace: nil)
        let most: Float = c.isFloat ? 0 : c.bitDepth == 16 ? 32768 : 255
        if most > 0 { for i in out.indices { out[i] = (min(max(out[i], 0), 1) * most).rounded() } }
        return out
    }

    /// A selection taken apart: which area each pixel of `box` is in (0: none), and the areas.
    struct Separate { var box: CGRect; var label: [Int32]; var areas: [Area] }

    static func separate(_ bmp: SelectionBitmap) throws -> Separate {
        let W = bmp.width
        var x0 = W, x1 = -1, y0 = bmp.height, y1 = -1
        bmp.pixels.withUnsafeBufferPointer { p in
            for y in 0..<bmp.height {
                guard let a = (0..<W).first(where: { p[y * W + $0] >= 128 }), let b = (0..<W).last(where: { p[y * W + $0] >= 128 }) else { continue }
                x0 = min(x0, a); x1 = max(x1, b); y0 = min(y0, y); y1 = y
            }
        }
        guard x1 >= 0 else { throw DocExporter.Failure("Nothing is selected.") }
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && bmp.pixels[(y + y0) * W + x + x0] >= 128 }
        // touching pixels are one area, at a corner too
        var label = [Int32](repeating: 0, count: w * h), parent: [Int32] = [0]
        func root(_ i: Int32) -> Int32 { var i = i; while parent[Int(i)] != i { parent[Int(i)] = parent[Int(parent[Int(i)])]; i = parent[Int(i)] }; return i }
        for y in 0..<h {
            for x in 0..<w where on(x, y) {
                var best: Int32 = 0
                for (dx, dy) in [(-1, 0), (-1, -1), (0, -1), (1, -1)] where x + dx >= 0 && x + dx < w && y + dy >= 0 {
                    let l = label[(y + dy) * w + x + dx]
                    guard l > 0 else { continue }
                    let r = root(l)
                    if best == 0 { best = r } else if r != best { let lo = min(r, best), hi = max(r, best); parent[Int(hi)] = lo; best = lo }
                }
                if best == 0 { best = Int32(parent.count); parent.append(best) }
                label[y * w + x] = best
            }
        }
        var number: [Int32: Int32] = [:], areas: [Area] = []
        for i in label.indices where label[i] > 0 {
            let r = root(label[i])
            let n = number[r] ?? { areas.append(Area()); let n = Int32(areas.count); number[r] = n; return n }()
            label[i] = n
            let x = i % w, y = i / w
            areas[Int(n) - 1].pixels += 1
            areas[Int(n) - 1].box = areas[Int(n) - 1].box.union(CGRect(x: x + x0, y: y + y0, width: 1, height: 1))
        }
        guard areas.count <= mostAreas else { throw DocExporter.Failure("The selection has \(areas.count) separate areas; a measurement lists \(mostAreas) at most. Select ▸ Modify ▸ Smooth joins the small ones.") }
        // the outlines, holes too: along the pixels' edges with the area on the right
        var seen = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w where on(x, y) && !on(x, y - 1) && !seen[y * w + x] {
                var line: [CGPoint] = [], px = x, py = y, dx = 1, dy = 0
                repeat {
                    if dx == 1 { seen[py * w + px] = true }
                    px += dx; py += dy
                    // the pixels ahead, on the left and on the right
                    let l = ahead(px, py, dx, dy, left: true), r = ahead(px, py, dx, dy, left: false)
                    if on(l.0, l.1) { line.append(CGPoint(x: px, y: py)); (dx, dy) = (dy, -dx) }
                    else if !on(r.0, r.1) { line.append(CGPoint(x: px, y: py)); (dx, dy) = (-dy, dx) }
                } while !(px == x && py == y && dx == 1 && dy == 0)
                areas[Int(label[y * w + x]) - 1].perimeter += length(line)
            }
        }
        return Separate(box: CGRect(x: x0, y: y0, width: w, height: h), label: label, areas: areas)
    }

    /// At the corner (x, y), going (dx, dy) with y down: the pixel in front on that side.
    private static func ahead(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, left: Bool) -> (Int, Int) {
        switch (dx, dy) {
        case (1, 0): left ? (x, y - 1) : (x, y)
        case (-1, 0): left ? (x - 1, y) : (x - 1, y - 1)
        case (0, 1): left ? (x, y) : (x - 1, y)
        default: left ? (x - 1, y - 1) : (x, y - 1)
        }
    }

    /// Round a closed line of pixel edges, its steps smoothed to the slope they stand for.
    private static func length(_ line: [CGPoint]) -> Double {
        var l = line
        // from a corner that stands out, so the smoothing has a true point to start at
        if let k = l.indices.min(by: { (l[$0].x + l[$0].y, l[$0].x) < (l[$1].x + l[$1].y, l[$1].x) }) { l = Array(l[k...] + l[..<k]) }
        l = DocumentSelection.simplify(l, tolerance: 1)
        return l.indices.reduce(0) { let a = l[$1], b = l[($1 + 1) % l.count]; return $0 + Double(hypot(a.x - b.x, a.y - b.y)) }
    }

    static func measured(_ s: Separate, _ grey: [Float]) -> (all: Area, each: [Area]) {
        var each = s.areas, values = s.areas.map { a -> [Float] in var v: [Float] = []; v.reserveCapacity(a.pixels); return v }
        for (i, l) in s.label.enumerated() where l > 0 { values[Int(l) - 1].append(grey[i]) }
        func fill(_ a: inout Area, _ v: [Float]) {
            let v = v.sorted()
            guard let lo = v.first, let hi = v.last else { return }
            a.minimum = Double(lo); a.maximum = Double(hi)
            a.sum = v.reduce(0) { $0 + Double($1) }
            a.mean = a.sum / Double(v.count)
            a.median = v.count % 2 == 1 ? Double(v[v.count / 2]) : (Double(v[v.count / 2 - 1]) + Double(v[v.count / 2])) / 2
        }
        for i in each.indices { fill(&each[i], values[i]) }
        if each.count == 1 { return (each[0], each) }
        var all = Area()
        for a in each { all.pixels += a.pixels; all.box = all.box.union(a.box); all.perimeter += a.perimeter }
        fill(&all, values.flatMap { $0 })
        return (all, each)
    }

    // MARK: Rows

    /// What Record Measurements adds to the log: one row, or for a selection in several areas a row for all
    /// of it and one for each. `number`: this measurement's. `points`: the data points chosen.
    public static func rows(_ what: What, number: Int, document name: String, scale: MeasurementScale, points: Set<DataPoint>, date: Date = Date()) -> [MeasurementRow] {
        let f = scale.factor
        func row(_ label: String, _ count: Int, _ more: [DataPoint: Double]) -> MeasurementRow {
            var r = MeasurementRow(label: label)
            if points.contains(.dateTime) { r.date = date }
            for (p, t) in [(DataPoint.document, name), (.source, what.source.label), (.scale, scale.text), (.scaleUnits, scale.units)] where points.contains(p) { r.texts[p.rawValue] = t }
            for (p, v) in more.merging([.scaleFactor: f, .count: Double(count)], uniquingKeysWith: { a, _ in a }) where points.contains(p) { r.numbers[p.rawValue] = v }
            return r
        }
        func numbers(_ a: Area) -> [DataPoint: Double] {
            [.area: Double(a.pixels) / (f * f), .perimeter: a.perimeter / f, .circularity: a.circularity, .height: a.box.height / f, .width: a.box.width / f,
             .grayMinimum: a.minimum, .grayMaximum: a.maximum, .grayMean: a.mean, .grayMedian: a.median, .integratedDensity: a.sum]
        }
        let label = "Measurement \(number)"
        switch what {
        case .ruler(let r): return [row(label, r.arm == nil ? 1 : 2, [.length: r.length / f, .angle: r.angle])]
        case .count(let n): return [row(label, n, [:])]
        case .areas(let all, let each):
            return [row(label, each.count, numbers(all))] + (each.count > 1 ? each.enumerated().map { row("\(label) - Feature \($0 + 1)", 1, numbers($1)) } : [])
        }
    }

    public enum What: Sendable {
        case areas(Area, [Area]), ruler(RulerMeasure), count(Int)
        public var source: MeasurementSource { switch self { case .areas: .selection; case .ruler: .ruler; case .count: .count } }
    }
}
