import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonAgent
@testable import PhotonCore

/// upright, sync and collection locate, as an agent calls them.
@Suite struct UprightSyncTests {
    /// A wall with three doors, the camera pitched up and rolled: its uprights lean and converge.
    static func doors(_ dir: URL, _ name: String, lean: Double = 1) -> URL {
        let w = 900, h = 600
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 0.85, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (i, x) in [120.0, 400, 700].enumerated() {
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x + (450 - x) * y / 600 * 0.12 * lean + y * 0.03 * lean, y: y) }
            c.setFillColor(gray: 0.3 + 0.1 * CGFloat(i), alpha: 1)
            c.addLines(between: [at(x, 60), at(x + 90, 60), at(x + 90, 520), at(x, 520)]); c.fillPath()
        }
        let u = dir.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
        return u
    }

    /// Nothing but a soft gradient.
    static func fog(_ dir: URL, _ name: String) -> URL {
        let c = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(gray: 0.7, alpha: 1), CGColor(gray: 0.5, alpha: 1)] as CFArray, locations: nil)!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 600, y: 400), options: [])
        let u = dir.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(d))
        return u
    }

    @Test func uprightStraightensEachPhotoByItsOwnLines() async throws {
        let d = Sandbox.dir()
        let a = Self.doors(d, "a.jpg"), b = Self.doors(d, "b.jpg", lean: -1), flat = Self.fog(d, "flat.jpg")
        let r = try await Sandbox.call("photon_upright", ["photos": [.string(a.path), .string(b.path), .string(flat.path)], "mode": "vertical"])
        let list = try #require(r["photos"]?.array)
        #expect(list[0]["noLines"] == .bool(false) && list[1]["noLines"] == .bool(false))
        let ra = try #require(list[0]["rotatedBy"]?.number), rb = try #require(list[1]["rotatedBy"]?.number)
        #expect(ra * rb < 0 && abs(ra) > 1, "each its own way: \(ra), \(rb)")
        #expect(list[2]["noLines"] == .bool(true), "fog has nothing to go by")
        #expect(Sidecar.peek(for: a)?.transform.upright.mode == .vertical)
        // the picture drawn has its doors upright: asked again, there's nothing left to turn
        let out = d.appendingPathComponent("out/a.jpg")
        _ = try await Sandbox.call("render_preview", ["photo": .string(a.path), "long_edge": 900, "out": .string(out.path)])
        let again = try await Sandbox.call("photon_upright", ["photos": [.string(out.path)], "mode": "vertical"])
        let left = again["photos"]?.array?[0]["rotatedBy"]?.number ?? 0
        #expect(abs(left) < 0.1, "still turned \(left)°")
        _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "off"])
        #expect(Sidecar.peek(for: a) == nil, "off: no edits left")
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "wonky"]) }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "guided"]) }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "update"]) }
    }

    @Test func keepCropAndConstrain() async throws {
        let d = Sandbox.dir(), a = Self.doors(d, "a.jpg")
        var e = EditSettings(); e.crop = CropRect(x: 0, y: 0, w: 0.5, h: 0.5); e.transform.aspect = 10
        try Sidecar.save(e, for: a)
        _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "auto", "keep_crop": true, "constrain_crop": false])
        var s = try #require(Sidecar.peek(for: a))
        #expect(s.crop == e.crop && s.transform.aspect == 10 && !s.transform.constrainCrop && s.transform.upright.mode == .auto)
        _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "level"])
        s = try #require(Sidecar.peek(for: a))
        #expect(s.crop.isFull && s.transform.aspect == 0 && !s.transform.constrainCrop)
    }

    @Test func syncSendsSettingsAndWorksUprightOut() async throws {
        let d = Sandbox.dir()
        let a = Self.doors(d, "a.jpg"), b = Self.doors(d, "b.jpg", lean: -1), c = Self.fog(d, "c.jpg")
        _ = try await Sandbox.call("photon_upright", ["photos": [.string(a.path)], "mode": "vertical"])
        _ = try await Sandbox.call("set_settings", ["photo": .string(a.path), "set": ["exposure=1.5", "contrast=20"]])
        _ = try await Sandbox.call("set_settings", ["photo": .string(b.path), "set": ["shadows=12"]])
        let r = try await Sandbox.call("photon_sync_settings", ["photos": [.string(a.path), .string(b.path), .string(c.path)], "from": .string(a.path)])
        #expect(r["changed"]?.number == 2)
        let sa = try #require(Sidecar.peek(for: a)), sb = try #require(Sidecar.peek(for: b)), sc = try #require(Sidecar.peek(for: c))
        #expect(sb.light == sa.light && sc.light == sa.light)
        #expect(sb.transform.upright.mode == .vertical && sb.transform.upright.matrix != nil && sb.transform.upright.matrix != sa.transform.upright.matrix)
        #expect(sc.transform.upright.noLines)
        // only some groups
        _ = try await Sandbox.call("set_settings", ["photo": .string(a.path), "set": ["contrast=-9", "exposure=0.2"]])
        _ = try await Sandbox.call("photon_sync_settings", ["photos": [.string(b.path)], "from": .string(a.path), "groups": "light"])
        #expect(Sidecar.peek(for: b)?.light.contrast == -9 && Sidecar.peek(for: b)?.light.exposure == 1.5)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_sync_settings", ["photos": [.string(b.path)], "from": .string(a.path), "groups": "nonsense"]) }
    }

    @Test func oneChangeOnAllAndNoneWhenItsWrong() async throws {
        let d = Sandbox.dir(), a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg")
        _ = try await Sandbox.call("set_settings", ["photo": .string(b.path), "set": ["contrast=33"]])
        _ = try await Sandbox.call("photon_sync_settings", ["photos": [.string(a.path), .string(b.path)], "set": ["exposure=0.4"]])
        #expect(Sidecar.peek(for: a)?.light.exposure == 0.4)
        #expect(Sidecar.peek(for: b)?.light.exposure == 0.4 && Sidecar.peek(for: b)?.light.contrast == 33)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_sync_settings", ["photos": [.string(a.path), .string(b.path)], "set": ["exposure=9"]]) }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_sync_settings", ["photos": [.string(a.path)]]) }
        #expect(Sidecar.peek(for: a)?.light.exposure == 0.4)
    }

    @Test func exposureFromAnHDRStopsAtFive() async throws {
        let d = Sandbox.dir(), a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg")
        var e = EditSettings(); e.light.exposure = 8          // as a merged HDR's slider can be
        try Sidecar.save(e, for: a)
        _ = try await Sandbox.call("photon_sync_settings", ["photos": [.string(b.path)], "from": .string(a.path)])
        #expect(Sidecar.peek(for: b)?.light.exposure == 5)
    }

    @Test func missingPhotosAreFoundAgain() async throws {
        let d = Sandbox.dir(), old = d.appendingPathComponent("Old"), new = d.appendingPathComponent("New")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let a = Sandbox.photo(old, "a.jpg"), b = Sandbox.photo(old, "b.jpg")
        let name = "Moved \(UUID().uuidString.prefix(6))"
        _ = try await Sandbox.call("photon_collection", ["action": "create", "name": .string(name), "photos": [.string(a.path), .string(b.path)]])
        try FileManager.default.moveItem(at: old, to: new)
        var r = try await Sandbox.call("photon_collection", ["action": "show", "name": .string(name)])
        #expect(r["missing"]?.number == 2 && r["count"]?.number == 0)
        r = try await Sandbox.call("photon_collection", ["action": "locate", "name": .string(name), "to": .string(new.path)])
        #expect(r["found"]?.number == 2 && r["count"]?.number == 2 && r["missing"] == nil)
        try FileManager.default.removeItem(at: new.appendingPathComponent("a.jpg"))
        r = try await Sandbox.call("photon_collection", ["action": "remove-missing", "name": .string(name)])
        #expect(r["removed"]?.number == 1 && r["count"]?.number == 1)
    }
}
