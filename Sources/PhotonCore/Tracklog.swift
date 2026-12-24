import Foundation
import ImageIO

/// A GPS tracklog (a .gpx file from a GPS receiver, a watch or a phone): where the photographer was,
/// and when, to put photos on the map by their capture time.
public struct Tracklog: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public var location: GPSLocation
        public var time: Date
        public init(_ location: GPSLocation, _ time: Date) { self.location = location; self.time = time }
    }

    public struct Track: Equatable, Sendable {
        public var name: String
        /// In order of time. A track's segments (the receiver lost its fix, or was switched off
        /// between them) stay apart: nothing is worked out across the gap.
        public var segments: [[Point]]
        public var points: Int { segments.reduce(0) { $0 + $1.count } }
        /// The first and last time in it.
        public var range: ClosedRange<Date>? {
            guard let a = segments.compactMap(\.first?.time).min(), let b = segments.compactMap(\.last?.time).max() else { return nil }
            return a...b
        }
    }

    public var name: String
    public var tracks: [Track]
    public var points: Int { tracks.reduce(0) { $0 + $1.points } }

    public enum Failure: Error, LocalizedError, Equatable {
        case unreadable(String), notGPX(String), noTimes(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let n): "“\(n)” can't be read."
            case .notGPX(let n): "“\(n)” isn't a GPX tracklog."
            case .noTimes(let n): "“\(n)” has no track with times in it, so photos can't be matched to it."
            }
        }
    }

    /// The most a file may hold (a receiver logging once a second for a month is about 300 MB).
    static let largest = 512 << 20

    public init(contentsOf url: URL) throws {
        let name = url.lastPathComponent
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= Self.largest, let d = try? Data(contentsOf: url) else { throw Failure.unreadable(name) }
        try self.init(gpx: d, name: name)
    }

    public init(gpx data: Data, name: String) throws {
        let p = GPXReader()
        let x = XMLParser(data: data)
        x.shouldResolveExternalEntities = false
        x.delegate = p
        _ = x.parse()                              // a file cut short (the battery went) still has the points before
        guard p.isGPX else { throw Failure.notGPX(name) }
        let tracks = p.tracks.filter { $0.points > 0 }
        guard !tracks.isEmpty else { throw Failure.noTimes(name) }
        self.name = name
        self.tracks = tracks.enumerated().map { i, t in t.name.isEmpty ? Track(name: "Track \(i + 1)", segments: t.segments) : t }
    }

    // MARK: Matching

    /// Where the track was at `time`. Between two points it's worked out from both, when they're
    /// close in time (`tolerance`) or the receiver hadn't moved; otherwise the nearest one no more
    /// than `tolerance` away. nil when the track wasn't running.
    public static func location(at time: Date, in segments: [[Point]], tolerance: TimeInterval = 300) -> GPSLocation? {
        var best: (GPSLocation, TimeInterval)?
        for s in segments {
            guard let first = s.first, let last = s.last else { continue }
            // the first point after `time`
            var lo = 0, hi = s.count
            while lo < hi { let m = (lo + hi) / 2; if s[m].time <= time { lo = m + 1 } else { hi = m } }
            if time >= first.time, time <= last.time {
                let a = s[max(lo - 1, 0)], b = s[min(lo, s.count - 1)], gap = b.time.timeIntervalSince(a.time)
                if a.time == time || gap <= 0 { return a.location }
                if gap <= tolerance * 2 || a.location.distance(to: b.location) < 200 {
                    return between(a.location, b.location, time.timeIntervalSince(a.time) / gap)
                }
            }
            for p in [lo - 1, lo] where s.indices.contains(p) {
                let d = abs(s[p].time.timeIntervalSince(time))
                if d <= tolerance, d < best?.1 ?? .infinity { best = (s[p].location, d) }
            }
        }
        return best?.0
    }

    static func between(_ a: GPSLocation, _ b: GPSLocation, _ t: Double) -> GPSLocation {
        // the short way round, also across the 180° line
        var d = b.longitude - a.longitude
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        var lon = a.longitude + d * t
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        let alt: Double? = if let x = a.altitude, let y = b.altitude { x + (y - x) * t } else { nil }
        return GPSLocation(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: lon, altitude: alt) ?? a
    }

    /// Lightroom's Set Time Zone Offset: hours the track's times are moved by before photos are
    /// matched, for a camera whose clock was on another time zone.
    public static let offsets = -24.0...24.0

    /// The location for a photo taken at `time`, with the track moved by `offset` hours.
    public func location(for time: Date, track: Int? = nil, offset: Double = 0, tolerance: TimeInterval = 300) -> GPSLocation? {
        let segments = track.map { tracks.indices.contains($0) ? tracks[$0].segments : [] } ?? tracks.flatMap(\.segments)
        return Self.location(at: time.addingTimeInterval(-offset * 3600), in: segments, tolerance: tolerance)
    }
}

extension PhotoLocation {
    /// When a photo was taken, as a moment: EXIF's time in the time zone EXIF names (newer cameras
    /// and phones), else in this Mac's.
    public static func captureTime(_ url: URL) -> Date? {
        if PhotoScanner.isVideo(url) { return VideoInfo.read(url).captureDate }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        guard let s = (exif[kCGImagePropertyExifDateTimeOriginal] ?? tiff[kCGImagePropertyTIFFDateTime]) as? String, let d = PhotoInfo.exifDate(s) else { return nil }
        guard let z = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String).flatMap(zone) else { return d }
        return d.addingTimeInterval(Double(TimeZone.current.secondsFromGMT(for: d)) - z)
    }

    /// "+04:00" or "Z" in seconds.
    static func zone(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == "Z" { return 0 }
        guard let sign = t.first, sign == "+" || sign == "-" else { return nil }
        let p = t.dropFirst().split(separator: ":").map { Int($0) }
        guard p.count == 2, let h = p[0], let m = p[1], (0...14).contains(h), (0..<60).contains(m) else { return nil }
        return Double(h * 3600 + m * 60) * (sign == "-" ? -1 : 1)
    }
}

/// Reads `<trk>`, `<trkseg>` and `<trkpt>` (with `<ele>` and `<time>`); everything else is passed over.
final class GPXReader: NSObject, XMLParserDelegate {
    var isGPX = false
    var tracks: [Tracklog.Track] = []
    private var path: [String] = []
    private var text = ""
    private var point: (lat: Double, lon: Double)?
    private var elevation: Double?
    private var time: Date?
    private var ordered = true

    private func local(_ n: String) -> String { n.split(separator: ":").last.map(String.init) ?? n }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let n = local(name)
        if path.isEmpty { isGPX = n == "gpx"; if !isGPX { parser.abortParsing(); return } }
        path.append(n)
        text = ""
        switch n {
        case "trk": tracks.append(.init(name: "", segments: []))
        case "trkseg": if !tracks.isEmpty { tracks[tracks.count - 1].segments.append([]); ordered = true }
        case "trkpt":
            point = a["lat"].flatMap(Double.init).flatMap { lat in a["lon"].flatMap(Double.init).map { (lat, $0) } }
            elevation = nil; time = nil
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) { if text.utf8.count < 4096 { text += s } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let n = local(name), parent = path.dropLast().last, t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.last == n { path.removeLast() }
        text = ""
        switch (n, parent) {
        case ("name", "trk"): if !tracks.isEmpty { tracks[tracks.count - 1].name = t }
        case ("ele", "trkpt"): elevation = Double(t)
        case ("time", "trkpt"): time = Self.date(t)
        case ("trkpt", _):
            if !tracks.isEmpty, let s = tracks[tracks.count - 1].segments.indices.last, let p = point, let time,
               let l = GPSLocation(latitude: p.lat, longitude: p.lon, altitude: elevation) {
                if let last = tracks[tracks.count - 1].segments[s].last, last.time > time { ordered = false }
                tracks[tracks.count - 1].segments[s].append(.init(l, time))
            }
            point = nil
        case ("trkseg", _):
            if !tracks.isEmpty, let s = tracks[tracks.count - 1].segments.indices.last {
                if tracks[tracks.count - 1].segments[s].isEmpty { tracks[tracks.count - 1].segments.remove(at: s) }
                else if !ordered { tracks[tracks.count - 1].segments[s].sort { $0.time < $1.time } }
            }
        default: break
        }
    }

    /// `2026-06-01T10:00:00Z`, with fractions of a second or a time zone (`+02:00`); GPX times
    /// without either are UTC.
    static func date(_ s: String) -> Date? {
        let c = Array(s.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            guard from + count <= c.count else { return nil }
            var v = 0
            for i in from..<(from + count) { guard (48...57).contains(c[i]) else { return nil }; v = v * 10 + Int(c[i] - 48) }
            return v
        }
        guard c.count >= 19, let y = number(0, 4), let mo = number(5, 2), let d = number(8, 2), let h = number(11, 2), let mi = number(14, 2), let sec = number(17, 2),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, sec <= 60 else { return nil }
        // days from 1970 (a calendar per point is far too slow for a long log)
        let yy = mo <= 2 ? y - 1 : y, era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1, doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        var i = 19, fraction = 0.0, scale = 0.1
        if i < c.count, c[i] == UInt8(ascii: ".") || c[i] == UInt8(ascii: ",") {
            i += 1
            while i < c.count, (48...57).contains(c[i]) { fraction += Double(c[i] - 48) * scale; scale /= 10; i += 1 }
        }
        var zone = 0.0
        if i < c.count, let z = PhotoLocation.zone(String(decoding: c[i...], as: UTF8.self)) { zone = z }
        return Date(timeIntervalSince1970: Double(days * 86_400 + h * 3600 + mi * 60 + sec) + fraction - zone)
    }
}
