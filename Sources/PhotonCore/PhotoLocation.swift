import CoreGraphics
import Foundation
import ImageIO

/// Where a photo was taken: its GPS position, and which way the camera pointed.
public struct GPSLocation: Codable, Equatable, Hashable, Sendable {
    /// Signed degrees (north and east positive).
    public let latitude: Double
    public let longitude: Double
    /// Metres above sea level.
    public var altitude: Double?
    /// The way the camera pointed: degrees clockwise from north, 0…360.
    public var direction: Double?

    /// nil when the coordinates aren't a place on the globe. An altitude or a direction that can't
    /// be right is left out.
    public init?(latitude: Double, longitude: Double, altitude: Double? = nil, direction: Double? = nil) {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        self.latitude = latitude; self.longitude = longitude
        self.altitude = altitude.flatMap { $0.isFinite && abs($0) < 100_000 ? $0 : nil }
        self.direction = direction.flatMap { d in
            guard d.isFinite, abs(d) <= 100_000 else { return nil }
            let r = d.truncatingRemainder(dividingBy: 360)
            return r < 0 ? r + 360 : r
        }
    }

    private enum CodingKeys: String, CodingKey { case latitude, longitude, altitude, direction }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let l = GPSLocation(latitude: try c.decode(Double.self, forKey: .latitude), longitude: try c.decode(Double.self, forKey: .longitude),
                                  altitude: (try? c.decodeIfPresent(Double.self, forKey: .altitude)) ?? nil,
                                  direction: (try? c.decodeIfPresent(Double.self, forKey: .direction)) ?? nil) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a place on the globe."))
        }
        self = l
    }

    /// The same altitude and direction at another place (a pin dragged on the map).
    public func moved(latitude: Double, longitude: Double) -> GPSLocation? {
        GPSLocation(latitude: latitude, longitude: longitude, altitude: altitude, direction: direction)
    }

    /// Metres to another place along the ground.
    public func distance(to o: GPSLocation) -> Double { Self.distance(latitude, longitude, o.latitude, o.longitude) }

    public static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180, a = sin((lat2 - lat1) * r / 2), b = sin((lon2 - lon1) * r / 2)
        let h = a * a + cos(lat1 * r) * cos(lat2 * r) * b * b
        return 2 * 6_371_008.8 * asin(min(1, h.squareRoot()))
    }

    /// The same place to within what a file can hold (half a metre), altitude and direction too.
    public func isSame(as o: GPSLocation) -> Bool {
        func near(_ a: Double?, _ b: Double?, _ by: Double) -> Bool {
            switch (a, b) {
            case (nil, nil): true
            case let (a?, b?): abs(a - b) <= by
            default: false
            }
        }
        return distance(to: o) < 0.5 && near(altitude, o.altitude, 0.06) && near(direction, o.direction, 0.06)
    }
}

// MARK: - As text

extension GPSLocation {
    /// Lightroom's GPS field: `49°18'4" N 123°8'36" W`.
    public var text: String { "\(Self.degrees(latitude, "N", "S")) \(Self.degrees(longitude, "E", "W"))" }

    private static func degrees(_ v: Double, _ plus: String, _ minus: String) -> String {
        let s = Int((abs(v) * 3600).rounded())
        return "\(s / 3600)°\(s / 60 % 60)'\(s % 60)\" \(v < 0 ? minus : plus)"
    }

    /// `49.301111, -123.143333`.
    public var decimalText: String { String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude) }

    /// "125.0 m".
    public var altitudeText: String? { altitude.map { String(format: "%.1f m", locale: Locale(identifier: "en_US_POSIX"), $0) } }

    /// "North East (45°)".
    public var directionText: String? {
        direction.map { d in
            let names = ["North", "North East", "East", "South East", "South", "South West", "West", "North West"]
            return "\(names[Int((d / 45).rounded()) % 8]) (\(Int(d.rounded()) % 360)°)"
        }
    }

    /// Coordinates as people type and paste them: `49.3011, -123.1433`, `49.3011 N, 123.1433 W`,
    /// `49°18'4" N 123°8'36" W`, `49 18 4 -123 8 36`. nil when they aren't coordinates.
    public init?(text: String) {
        var numbers: [(value: Double, negative: Bool)] = []
        // each half as it's closed by its letter (N, S, E or W): its numbers and the letter
        var halves: [(numbers: [(value: Double, negative: Bool)], letter: Character)] = []
        var leading: Character?             // "N 49.3 W 123.1": the letter comes first
        let c = Array(text.uppercased())
        var i = 0
        while i < c.count {
            let ch = c[i]
            if ch.isASCII, ch.isNumber || ((ch == "-" || ch == "+" || ch == ".") && i + 1 < c.count && c[i + 1].isASCII && (c[i + 1].isNumber || c[i + 1] == ".")) {
                var s = String(ch), j = i + 1
                while j < c.count, c[j].isASCII, c[j].isNumber || c[j] == "." { s.append(c[j]); j += 1 }
                guard let v = Double(s), v.isFinite else { return nil }
                numbers.append((abs(v), ch == "-"))
                i = j
                continue
            }
            if "NSEW".contains(ch) {
                if let l = leading {
                    guard !numbers.isEmpty else { return nil }
                    halves.append((numbers, l)); numbers = []; leading = ch
                } else if numbers.isEmpty, halves.isEmpty { leading = ch } else {
                    guard !numbers.isEmpty else { return nil }
                    halves.append((numbers, ch)); numbers = []
                }
            } else if !(ch.isWhitespace || "°º'’′\"”″,;:/".contains(ch)) { return nil }
            i += 1
        }
        if let l = leading, !numbers.isEmpty { halves.append((numbers, l)); numbers = [] }
        func value(_ n: ArraySlice<(value: Double, negative: Bool)>) -> Double? {
            guard let first = n.first, n.count <= 3, n.dropFirst().allSatisfy({ !$0.negative && $0.value < 60 }) else { return nil }
            var v = 0.0
            for (k, x) in n.enumerated() { v += x.value / pow(60, Double(k)) }
            return first.negative ? -v : v
        }
        if halves.isEmpty {
            // no letters: latitude first, as many numbers for each
            guard [2, 4, 6].contains(numbers.count), let lat = value(numbers.prefix(numbers.count / 2)), let lon = value(numbers.suffix(numbers.count / 2)) else { return nil }
            self.init(latitude: lat, longitude: lon)
            return
        }
        guard numbers.isEmpty, halves.count == 2 else { return nil }
        var lat: Double?, lon: Double?
        for h in halves {
            guard var v = value(h.numbers[...]) else { return nil }
            if h.letter == "S" || h.letter == "W" { v = -abs(v) }
            if h.letter == "N" || h.letter == "S" { lat = v } else { lon = v }
        }
        guard let lat, let lon else { return nil }
        self.init(latitude: lat, longitude: lon)
    }
}

// MARK: - In files

extension GPSLocation {
    /// From a photo's properties as ImageIO reads them.
    public init?(properties p: [CFString: Any]) {
        guard let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] else { return nil }
        func number(_ k: CFString) -> Double? { (g[k] as? NSNumber)?.doubleValue }
        func degrees(_ k: CFString, _ ref: CFString, _ minus: String) -> Double? {
            number(k).map { (g[ref] as? String)?.uppercased().hasPrefix(minus) == true ? -abs($0) : $0 }
        }
        guard let lat = degrees(kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, "S"),
              let lon = degrees(kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef, "W") else { return nil }
        // a camera that had no fix: "void" at 0, 0
        if lat == 0, lon == 0, (g[kCGImagePropertyGPSStatus] as? String)?.uppercased() == "V" { return nil }
        let below = (g[kCGImagePropertyGPSAltitudeRef] as? NSNumber)?.intValue == 1
        self.init(latitude: lat, longitude: lon, altitude: number(kCGImagePropertyGPSAltitude).map { below ? -abs($0) : $0 },
                  direction: number(kCGImagePropertyGPSImgDirection))
    }

    /// The GPS dictionary ImageIO writes: this place and nothing else (no time stamps or satellites
    /// left from another one).
    public var properties: [CFString: Any] {
        var g: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(latitude), kCGImagePropertyGPSLatitudeRef: latitude < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude: abs(longitude), kCGImagePropertyGPSLongitudeRef: longitude < 0 ? "W" : "E",
        ]
        if let altitude { g[kCGImagePropertyGPSAltitude] = abs(altitude); g[kCGImagePropertyGPSAltitudeRef] = altitude < 0 ? 1 : 0 }
        if let direction { g[kCGImagePropertyGPSImgDirection] = direction; g[kCGImagePropertyGPSImgDirectionRef] = "T" }
        return g
    }

    /// From XMP's `exif:GPSLatitude="49,18.0667N"` and the others, as Lightroom writes them.
    init?(xmp meta: CGImageMetadata) {
        func string(_ name: String) -> String? { CGImageMetadataCopyStringValueWithPath(meta, nil, "exif:\(name)" as CFString) as String? }
        func number(_ s: String?) -> Double? {
            guard let s = s?.trimmingCharacters(in: .whitespaces) else { return nil }
            let p = s.split(separator: "/")
            if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), b != 0 { return a / b }
            return Double(s)
        }
        guard let lat = Self.xmpDegrees(string("GPSLatitude"), "N", "S"), let lon = Self.xmpDegrees(string("GPSLongitude"), "E", "W") else { return nil }
        let below = string("GPSAltitudeRef") == "1"
        self.init(latitude: lat, longitude: lon, altitude: number(string("GPSAltitude")).map { below ? -abs($0) : $0 }, direction: number(string("GPSImgDirection")))
    }

    /// `DDD,MM.mmmmK` or `DDD,MM,SSK`.
    static func xmpDegrees(_ s: String?, _ plus: Character, _ minus: Character) -> Double? {
        guard let s = s?.trimmingCharacters(in: .whitespaces).uppercased(), let k = s.last, k == plus || k == minus else { return nil }
        let n = s.dropLast().split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        guard (1...3).contains(n.count), n.allSatisfy({ $0.map { $0.isFinite && $0 >= 0 } ?? false }) else { return nil }
        let v = zip(n.compactMap { $0 }, [1.0, 60, 3600]).map { $0 / $1 }.reduce(0, +)
        return k == minus ? -v : v
    }

    /// XMP's GPS properties for this place, by name.
    var xmp: [(name: String, value: String?)] {
        let posix = Locale(identifier: "en_US_POSIX")
        func dm(_ v: Double, _ plus: String, _ minus: String) -> String {
            // in millionths of a minute, so 59.9999999' never comes out as 60'
            let m = Int((abs(v) * 60_000_000).rounded()), d = m / 60_000_000
            return String(format: "%d,%d.%06d%@", locale: posix, d, (m - d * 60_000_000) / 1_000_000, m % 1_000_000, v < 0 ? minus : plus)
        }
        return [
            ("exif:GPSVersionID", "2.3.0.0"),
            ("exif:GPSLatitude", dm(latitude, "N", "S")), ("exif:GPSLongitude", dm(longitude, "E", "W")),
            ("exif:GPSAltitude", altitude.map { "\(Int((abs($0) * 100).rounded()))/100" }), ("exif:GPSAltitudeRef", altitude.map { $0 < 0 ? "1" : "0" }),
            ("exif:GPSImgDirection", direction.map { "\(Int(($0 * 100).rounded()))/100" }), ("exif:GPSImgDirectionRef", direction.map { _ in "T" }),
        ]
    }

    /// Everything XMP can say about a position: what's taken out with it.
    static let xmpNames = ["GPSVersionID", "GPSLatitude", "GPSLongitude", "GPSAltitudeRef", "GPSAltitude", "GPSTimeStamp", "GPSSatellites", "GPSStatus", "GPSMeasureMode",
                           "GPSDOP", "GPSSpeedRef", "GPSSpeed", "GPSTrackRef", "GPSTrack", "GPSImgDirectionRef", "GPSImgDirection", "GPSMapDatum", "GPSDestLatitude",
                           "GPSDestLongitude", "GPSDestBearingRef", "GPSDestBearing", "GPSDestDistanceRef", "GPSDestDistance", "GPSProcessingMethod",
                           "GPSAreaInformation", "GPSDifferential", "GPSHPositioningError"].map { "exif:" + $0 }
}

// MARK: - The library's

/// A location set in Photon over the one in the photo. Kept in the photo's sidecar: `location` with
/// the coordinates, or `{"removed": true}`. The photo itself is never written to.
public enum LocationOverride: Codable, Equatable, Hashable, Sendable {
    case set(GPSLocation)
    /// Taken away: the photo has no location whatever its file says.
    case removed

    public var location: GPSLocation? { if case .set(let l) = self { return l }; return nil }

    /// This location, or none.
    public init(_ l: GPSLocation?) { self = l.map { .set($0) } ?? .removed }

    private enum CodingKeys: String, CodingKey { case removed }

    public init(from decoder: Decoder) throws {
        if (try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Bool.self, forKey: .removed)) == true { self = .removed; return }
        self = .set(try GPSLocation(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .set(let l): try l.encode(to: encoder)
        case .removed:
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(true, forKey: .removed)
        }
    }
}

/// Reads photos' locations.
public enum PhotoLocation {
    /// Where a location was found.
    public enum Source: String, Sendable {
        /// Set in Photon.
        case photon
        /// A `.xmp` file beside the photo (Lightroom's).
        case xmp
        /// The photo's own EXIF or XMP.
        case photo
        /// The JPEG taken with a RAW.
        case partner
    }

    /// The location in a photo's files: its `.xmp` sidecar, then the photo, then the JPEG taken with it.
    public static func inFiles(_ photo: URL, companion: URL? = nil) -> (location: GPSLocation, source: Source)? {
        if let l = inSidecar(photo) { return (l, .xmp) }
        if let l = embedded(photo) { return (l, .photo) }
        if let c = companion, let l = embedded(c) { return (l, .partner) }
        return nil
    }

    /// The location the library shows for a photo: what was set in Photon (`own`), else what its files say.
    public static func shown(_ item: PhotoItem, own: LocationOverride?) -> (location: GPSLocation, source: Source)? {
        if let own { return own.location.map { ($0, .photon) } }
        return inFiles(item.master, companion: item.companion)
    }

    /// What the photo itself says (its EXIF, else the JPEG's taken with it), whatever a `.xmp` has.
    public static func inPhoto(_ item: PhotoItem) -> GPSLocation? { embedded(item.master) ?? item.companion.flatMap(embedded) }

    static func inSidecar(_ photo: URL) -> GPSLocation? {
        guard let s = LibraryMetadataXMP.sidecar(for: photo), let d = try? Data(contentsOf: s),
              let meta = CGImageMetadataCreateFromXMPData(d as CFData) else { return nil }
        return GPSLocation(xmp: meta)
    }

    static func embedded(_ url: URL) -> GPSLocation? {
        if PhotoScanner.isVideo(url) { return VideoInfo.read(url).location }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return embedded(src, CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:])
    }

    /// EXIF's position, else the one in XMP inside the file.
    static func embedded(_ src: CGImageSource, _ properties: [CFString: Any]) -> GPSLocation? {
        if (properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] != nil { return GPSLocation(properties: properties) }
        return CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap { GPSLocation(xmp: $0) }
    }

    /// A photo's properties with the location the library shows: for the files Photon makes from it.
    /// One the photo has itself stays as it is, with all the camera wrote about it.
    static func applied(_ item: PhotoItem, own: LocationOverride?, to props: [CFString: Any]) -> [CFString: Any] {
        guard let l = shown(item, own: own) else {
            var p = props
            p[kCGImagePropertyGPSDictionary] = nil
            return p
        }
        if l.source == .photo, GPSLocation(properties: props) != nil { return props }
        var p = props
        p[kCGImagePropertyGPSDictionary] = l.location.properties
        return p
    }

    /// The same for the photo at `url` (a new photo made from it by Enhance or Photo Merge).
    static func applied(photo url: URL, to props: [CFString: Any]) -> [CFString: Any] {
        applied(PhotoItem(master: url), own: Sidecar.metadata(for: url)?.location, to: props)
    }
}

// MARK: - Pins

/// Puts photos that are close together on the map under one pin.
public enum MapPins {
    /// One pin: the photos under it, and where it stands (the middle of them).
    public struct Group<ID: Hashable>: Equatable { public var ids: [ID]; public var point: CGPoint }

    private struct Cell: Hashable { var x: Int, y: Int }

    /// Groups points nearer than `distance` to a pin already placed. `points` are on the whole map
    /// at the zoom shown (not in the window), so scrolling never regroups them.
    public static func group<ID: Hashable>(_ points: [(id: ID, point: CGPoint)], distance: Double) -> [Group<ID>] {
        let size = max(distance, 1e-9)
        var groups: [(ids: [ID], first: CGPoint, sum: CGPoint)] = [], cells: [Cell: [Int]] = [:]
        for (id, p) in points where p.x.isFinite && p.y.isFinite {
            let c = Cell(x: Int((p.x / size).rounded(.down).within(1e15)), y: Int((p.y / size).rounded(.down).within(1e15)))
            var best: Int?, bestD = distance * distance
            for dx in -1...1 { for dy in -1...1 {
                for g in cells[Cell(x: c.x + dx, y: c.y + dy)] ?? [] {
                    let ox = Double(groups[g].first.x - p.x), oy = Double(groups[g].first.y - p.y)
                    let d: Double = ox * ox + oy * oy
                    if d < bestD || (best == nil && d == 0) { best = g; bestD = d }
                }
            } }
            if let best {
                groups[best].ids.append(id)
                groups[best].sum.x += p.x; groups[best].sum.y += p.y
            } else {
                groups.append(([id], p, p))
                cells[c, default: []].append(groups.count - 1)
            }
        }
        return groups.map { g in
            // photos at one place stand exactly there
            let n = Double(g.ids.count)
            let x: Double = g.first.x + (g.sum.x - g.first.x * n) / n, y: Double = g.first.y + (g.sum.y - g.first.y * n) / n
            return Group(ids: g.ids, point: CGPoint(x: x, y: y))
        }
    }
}
