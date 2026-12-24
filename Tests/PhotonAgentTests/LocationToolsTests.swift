import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `location`, `tag-from-track` and `saved-locations`. The places are public landmarks.
@Suite(.serialized) struct LocationToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// A copy of the sandbox's photo with a capture time (and a location of its own).
    func photo(_ dir: URL, _ name: String, time: String = "2026:06:01 12:00:00", _ l: GPSLocation? = nil) throws -> URL {
        let plain = try Sandbox.photo(dir, "plain-" + name), u = dir.appendingPathComponent(name)
        let src = try #require(CGImageSourceCreateWithURL(plain as CFURL, nil))
        let dst = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil))
        var p: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: time, kCGImagePropertyExifOffsetTimeOriginal: "+02:00"]]
        if let l { p[kCGImagePropertyGPSDictionary] = l.properties }
        CGImageDestinationAddImageFromSource(dst, src, 0, p as CFDictionary)
        #expect(CGImageDestinationFinalize(dst))
        try FileManager.default.removeItem(at: plain)
        return u
    }

    @Test func locations() async throws {
        let dir = Sandbox.dir(), tower = try #require(GPSLocation(latitude: 48.8584, longitude: 2.2945, altitude: 35))
        let a = try photo(dir, "a.jpg", tower), b = try photo(dir, "b.jpg"), bytes = try Data(contentsOf: a)
        var r = try await cli(["location", "get", dir.path])
        #expect(r["count"] == 2 && r["tagged"] == 1 && r["photos"]?.array?.first?["from"] == "photo")
        r = try await cli(["location", "set", b.path, "--at", "-33.8568, 151.2153", "--direction", "90"])
        #expect(r["photos"]?.array?.first?["location"]?["latitude"] == -33.8568 && r["photos"]?.array?.first?["from"] == "photon")
        r = try await cli(["location", "near", dir.path, "--at", "48.8580, 2.2940", "--radius", "200"])
        #expect(r["count"] == 1 && r["total"] == 2 && (r["photos"]?.array?.first?["distance"]?.number ?? 0) > 30)
        r = try await Sandbox.call("photon_location", ["action": "copy", "from": .string(a.path), "photos": [.string(b.path)]])
        #expect(r["photos"]?.array?.first?["location"]?["altitude"] == 35)
        _ = try await cli(["location", "remove", a.path, b.path])
        r = try await cli(["location", "get", a.path, b.path])
        #expect(r["tagged"] == 0)
        _ = try await cli(["location", "reset", a.path, b.path])
        r = try await cli(["location", "get", a.path, b.path])
        #expect(r["tagged"] == 1)
        let after = try Data(contentsOf: a)
        #expect(after == bytes && Sidecar.metadata(for: a)?.location == nil)
        for bad in [["set", b.path], ["set", b.path, "--at", "91, 0"], ["set", b.path, "--at", "Nowhere"], ["copy", a.path], ["copy", a.path, "--from", b.path], ["fly", a.path], ["get", "/nope.jpg"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["location"] + bad) }
        }
    }

    /// A RAW's `.xmp` gets the location, and reset gives it the photo's own back.
    @Test func xmp() async throws {
        let dir = Sandbox.dir(), raw = dir.appendingPathComponent("r.dng")
        try FileManager.default.moveItem(at: photo(dir, "r.jpg", GPSLocation(latitude: 48.8584, longitude: 2.2945)), to: raw)
        let x = dir.appendingPathComponent("r.xmp")
        try Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/></rdf:RDF></x:xmpmeta>"#.utf8).write(to: x)
        var r = try await cli(["location", "set", raw.path, "--at", "40.6892, -74.0445"])
        #expect(r["photos"]?.array?.first?["xmp"]?.string == x.path)
        var text = try String(contentsOf: x, encoding: .utf8)
        #expect(text.contains("40,41.35") && text.contains("Rating"))
        r = try await cli(["location", "reset", raw.path])
        text = try String(contentsOf: x, encoding: .utf8)
        #expect(!text.contains("40,41.35") && text.contains("48,51.5"))
        #expect(r["photos"]?.array?.first?["location"]?["latitude"]?.number.map { abs($0 - 48.8584) < 1e-5 } == true)
    }

    @Test func tracklogs() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot")
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let a = try photo(shoot, "a.jpg", time: "2026:06:01 12:05:00"), b = try photo(shoot, "b.jpg", time: "2026:06:01 18:00:00")
        let gpx = dir.appendingPathComponent("walk.gpx")
        try Data(#"""
        <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1"><trk><name>Seine</name><trkseg>
        <trkpt lat="48.8584" lon="2.2945"><ele>30</ele><time>2026-06-01T10:00:00Z</time></trkpt>
        <trkpt lat="48.8604" lon="2.2965"><ele>40</ele><time>2026-06-01T10:10:00Z</time></trkpt></trkseg></trk></gpx>
        """#.utf8).write(to: gpx)
        var r = try await cli(["tag-from-track", gpx.path, shoot.path, "--dry-run"])
        #expect(r["tagged"] == 1 && r["notTagged"]?.array?.count == 1 && Sidecar.metadata(for: a) == nil)
        r = try await cli(["tag-from-track", gpx.path, shoot.path])
        let l = Sidecar.metadata(for: a)?.location?.location
        #expect(l.map { abs($0.latitude - 48.8594) < 1e-6 && abs(($0.altitude ?? 0) - 35) < 1e-6 } == true && r["tracks"]?.array?.first?["name"] == "Seine")
        // the camera's clock six hours on
        r = try await cli(["tag-from-track", gpx.path, shoot.path, "--offset", "5.9", "--keep", "--track-name", "seine"])
        #expect(r["tagged"] == 1 && Sidecar.metadata(for: b)?.location?.location != nil && Sidecar.metadata(for: a)?.location?.location == l)
        for bad in [[a.path, shoot.path], [gpx.path, shoot.path, "--offset", "30"], [gpx.path, shoot.path, "--track-name", "Rhine"], [gpx.path]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["tag-from-track"] + bad) }
        }
    }

    @Test func savedLocations() async throws {
        let name = "Tower \(UUID().uuidString)"
        var r = try await cli(["saved-locations", "add", name, "--at", "48.8584, 2.2945", "--radius", "300", "--private"])
        #expect(r["added"]?["private"] == true)
        r = try await cli(["saved-locations"])
        #expect(r["locations"]?.array?.contains { $0["name"]?.string == name } == true)
        let dir = Sandbox.dir(), a = try photo(dir, "a.jpg")
        r = try await cli(["location", "set", a.path, "--at", name])
        #expect(r["photos"]?.array?.first?["location"]?["longitude"] == 2.2945)
        r = try await cli(["location", "near", a.path, "--at", name])
        #expect(r["radius"] == 300 && r["count"] == 1)
        // a private place stays out of exports
        func exported() async throws -> Bool {
            let out = dir.appendingPathComponent(UUID().uuidString)
            _ = try await cli(["export", a.path, "--out", out.path])
            let file = try #require(try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first)
            return PhotoLocation.inFiles(file) != nil
        }
        var carried = try await exported()
        #expect(!carried)
        r = try await cli(["saved-locations", "edit", name, "--private", "false", "--new-name", name + "!"])
        #expect(r["edited"]?["private"] == false)
        carried = try await exported()
        #expect(carried)
        _ = try await cli(["saved-locations", "remove", name + "!"])
        for bad in [["add", name], ["add", "", "--at", "1,1"], ["edit", name], ["remove", name], ["add", name, "--at", "1,1", "--radius", "1"], ["x"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["saved-locations"] + bad) }
        }
    }
}
