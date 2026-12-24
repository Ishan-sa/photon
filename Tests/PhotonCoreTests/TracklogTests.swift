import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// GPX files and matching photos to them by time. The places are public landmarks.
@Suite struct TracklogTests {
    func gpx(_ body: String) -> Data { Data(#"<?xml version="1.0"?><gpx version="1.1" creator="t" xmlns="http://www.topografix.com/GPX/1/1">\#(body)</gpx>"#.utf8) }
    func point(_ lat: Double, _ lon: Double, _ time: String?, ele: Double? = nil) -> String {
        "<trkpt lat=\"\(lat)\" lon=\"\(lon)\">" + (ele.map { "<ele>\($0)</ele>" } ?? "") + (time.map { "<time>\($0)</time>" } ?? "") + "</trkpt>"
    }
    func at(_ s: String) -> Date { try! Date(s, strategy: .iso8601) }

    @Test func reads() throws {
        let t = try Tracklog(gpx: gpx("""
        <metadata><name>Not a track</name><time>2020-01-01T00:00:00Z</time></metadata>
        <wpt lat="1" lon="1"><name>w</name></wpt>
        <trk><name> Seine &amp; tower </name><trkseg>\(point(48.8584, 2.2945, "2026-06-01T10:00:00Z", ele: 30))\(point(48.8604, 2.2965, "2026-06-01T12:10:00.500+02:00"))\(point(48.9, 2.3, nil))\(point(99, 2, "2026-06-01T10:11:00Z"))</trkseg><trkseg></trkseg></trk>
        <trk><trkseg>\(point(1, 1, "2026-06-02T10:00:00Z"))</trkseg></trk>
        """), name: "walk.gpx")
        #expect(t.tracks.map(\.name) == ["Seine & tower", "Track 2"] && t.points == 3 && t.tracks[0].segments.count == 1)
        #expect(t.tracks[0].segments[0][0].location.altitude == 30 && t.tracks[0].segments[0][0].time == at("2026-06-01T10:00:00Z"))
        #expect(abs(t.tracks[0].segments[0][1].time.timeIntervalSince(at("2026-06-01T10:10:00Z")) - 0.5) < 1e-6)
        // cut short: what came before it counts
        let whole = gpx("<trk><trkseg>\(point(1, 1, "2026-06-02T10:00:00Z"))\(point(1, 1, "2026-06-02T10:00:09Z"))")
        #expect(try Tracklog(gpx: Data(whole.dropLast(6)), name: "x").points == 2)
        #expect(try Tracklog(gpx: Data(whole.dropLast(20)), name: "x").points == 1)
    }

    @Test func refuses() throws {
        #expect(throws: Tracklog.Failure.notGPX("x")) { try Tracklog(gpx: Data("<kml/>".utf8), name: "x") }
        #expect(throws: Tracklog.Failure.notGPX("x")) { try Tracklog(gpx: Data([0xff, 0xd8, 0]), name: "x") }
        #expect(throws: Tracklog.Failure.noTimes("x")) { try Tracklog(gpx: gpx("<trk><trkseg>\(point(1, 1, nil))</trkseg></trk>"), name: "x") }
        #expect(throws: Tracklog.Failure.unreadable("none.gpx")) { try Tracklog(contentsOf: URL(fileURLWithPath: "/none.gpx")) }
    }

    @Test func dates() {
        for (s, want) in [("2026-02-28T23:59:59Z", "2026-02-28T23:59:59Z"), ("2024-02-29T00:00:00", "2024-02-29T00:00:00Z"), ("1999-12-31T20:00:00-04:00", "2000-01-01T00:00:00Z")] {
            #expect(GPXReader.date(s) == at(want), "\(s)")
        }
        for s in ["", "2026", "2026-13-01T00:00:00Z", "yesterday, or thereabouts"] { #expect(GPXReader.date(s) == nil, "\(s)") }
    }

    @Test func matches() throws {
        let t = try Tracklog(gpx: gpx("""
        <trk><name>a</name><trkseg>\(point(10, 20, "2026-06-01T10:00:00Z", ele: 100))\(point(10.01, 20.02, "2026-06-01T10:08:00Z", ele: 200))\(point(11, 21, "2026-06-01T12:00:00Z"))\(point(11, 21, "2026-06-01T15:00:00Z"))</trkseg></trk>
        <trk><name>b</name><trkseg>\(point(0, 179.9, "2026-06-03T10:00:00Z"))\(point(0, -179.9, "2026-06-03T10:04:00Z"))</trkseg></trk>
        """), name: "x")
        let half = try #require(t.location(for: at("2026-06-01T10:04:00Z")))
        #expect(abs(half.latitude - 10.005) < 1e-9 && abs(half.longitude - 20.01) < 1e-9 && half.altitude == 150)
        #expect(t.location(for: at("2026-06-01T10:00:00Z"))?.latitude == 10)
        // before the start, by no more than five minutes
        #expect(t.location(for: at("2026-06-01T09:56:00Z"))?.latitude == 10 && t.location(for: at("2026-06-01T09:54:00Z")) == nil)
        // a long gap: the nearer end, or nothing; but standing still all through it is known
        #expect(t.location(for: at("2026-06-01T10:10:00Z"))?.latitude == 10.01 && t.location(for: at("2026-06-01T11:00:00Z")) == nil)
        #expect(t.location(for: at("2026-06-01T13:30:00Z"))?.latitude == 11)
        // the camera two hours ahead
        #expect(t.location(for: at("2026-06-01T12:04:00Z"), track: 0, offset: 2)?.altitude == 150)
        #expect(t.location(for: at("2026-06-01T10:04:00Z"), track: 1) == nil && t.location(for: at("2026-06-01T10:04:00Z"), track: 7) == nil)
        // the short way over the 180° line
        #expect(t.location(for: at("2026-06-03T10:02:00Z")).map { abs(abs($0.longitude) - 180) < 1e-9 } == true)
    }

    @Test func captureTimes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("track-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func photo(_ offset: String?) throws -> URL {
            let u = dir.appendingPathComponent(UUID().uuidString + ".jpg")
            let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil))
            var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2026:06:01 12:00:00"]
            if let offset { exif[kCGImagePropertyExifOffsetTimeOriginal] = offset }
            CGImageDestinationAddImage(d, c.makeImage()!, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
            #expect(CGImageDestinationFinalize(d))
            return u
        }
        var u = try photo("+04:00")
        #expect(PhotoLocation.captureTime(u) == at("2026-06-01T08:00:00Z"))
        u = try photo("-07:00")
        #expect(PhotoLocation.captureTime(u) == at("2026-06-01T19:00:00Z"))
        u = try photo(nil)
        #expect(PhotoLocation.captureTime(u) == PhotoInfo.exifDate("2026:06:01 12:00:00"))
        #expect(PhotoLocation.captureTime(dir) == nil)
    }
}
