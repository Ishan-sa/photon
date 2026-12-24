import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `photon-cli distractions` / remove_distractions, and visualize-spots.
@Suite("Distraction Removal tools")
struct CleanupToolsTests {
    static let specks: [CleanupScenes.Speck] = [.init(x: 0.3, y: 0.45, radius: 0.0035, blur: 0.004, depth: 0.25), .init(x: 0.6, y: 0.4, radius: 0.004, blur: 0.004, depth: 0.2)]

    /// A plain picture with a slight gradient, and two specks.
    static func photo(_ dir: URL, _ name: String, tone: Float = 0.7) throws -> URL {
        let w = 2000, h = 1334
        var s = CleanupScenes.Scene(kind: .office, width: w, height: h, pixels: [Float](repeating: 1, count: w * h * 4), things: [], plain: [])
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { s.pixels[(y * w + x) * 4 + c] = tone + 0.1 * Float(x) / Float(w) - 0.05 * Float(y) / Float(h) } } }
        s.add(specks)
        let u = dir.appendingPathComponent(name)
        try s.write(to: u, fNumber: 11)
        return u
    }

    @Test("lists dust without touching the photo, then heals what's asked for")
    func dust() async throws {
        let dir = Sandbox.dir(), p = try Self.photo(dir, "a.jpg")
        let found = try await Sandbox.call("remove_distractions", ["kind": "dust", "photos": .string(p.path), "find_only": true])
        let spots = try #require(found["photos"]?.array?.first?["spots"]?.array)
        #expect(spots.count == 2)
        for d in Self.specks { #expect(spots.contains { abs(($0["x"]?.number ?? 0) - d.x) < 0.003 && abs(($0["y"]?.number ?? 0) - d.y) < 0.003 }) }
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: p).path))

        let one = try await Sandbox.call("remove_distractions", ["kind": "dust", "photos": .string(p.path), "skip": [1]])
        #expect(one["removed"]?.number == 1)
        func strokes() throws -> Int { try PhotoRef.resolve(p.path).settings().layers.reduce(0) { n, l in if case .retouch(let r) = l.adjustment { n + r.strokes.count } else { n } } }
        #expect(try strokes() == 1)
        // the healed one isn't found again; the other is, and joins it on the Dust layer
        let two = try await Sandbox.call("remove_distractions", ["kind": "dust", "photos": .string(p.path)])
        #expect(two["photos"]?.array?.first?["spots"]?.array?.count == 1 && two["removed"]?.number == 1)
        #expect(try strokes() == 2)
        #expect(try PhotoRef.resolve(p.path).settings().layers.map(\.name) == ["Dust"])
    }

    @Test("a crop moves the numbers it gives, not the dust")
    func cropped() async throws {
        let dir = Sandbox.dir(), p = try Self.photo(dir, "a.jpg"), ref = try PhotoRef.resolve(p.path)
        var e = EditSettings()
        e.crop = CropRect(x: 0.2, y: 0.2, w: 0.3, h: 0.6)
        try ref.save(e)
        let r = try await Sandbox.call("remove_distractions", ["kind": "dust", "photos": .string(p.path), "find_only": true])
        let spots = try #require(r["photos"]?.array?.first?["spots"]?.array)
        #expect(spots.count == 2)
        #expect(spots.contains { abs(($0["x"]?.number ?? 0) - 1.0 / 3) < 0.01 && $0["outsideCrop"] == nil })
        #expect(spots.contains { $0["outsideCrop"]?.bool == true })
    }

    @Test("says what's wrong")
    func errors() async throws {
        let dir = Sandbox.dir(), p = Sandbox.photo(dir), q = Sandbox.photo(dir, "b.jpg")
        for args: JSON in [["kind": "wires", "photos": .string(p.path)], ["kind": "dust", "photos": [.string(p.path), .string(q.path)], "only": [1]],
                           ["kind": "dust", "photos": .string(p.path), "only": [4]], ["kind": "dust", "photos": .string(p.path), "sensitivity": 200],
                           ["kind": "dust", "photos": .string(p.path), "only": [1], "skip": [2]], ["kind": "reflections", "photos": .string(p.path)]] {
            await #expect(throws: (any Error).self) { try await Sandbox.call("remove_distractions", args) }
        }
        let nobody = try await Sandbox.call("remove_distractions", ["kind": "people", "photos": .string(p.path)])
        #expect(nobody["photos"]?.array?.first?["people"]?.array?.isEmpty == true && nobody["removed"]?.number == 0)
    }

    @Test("visualize-spots gives a picture and saves it")
    func visualize() async throws {
        let dir = Sandbox.dir(), p = try Self.photo(dir, "a.jpg"), out = dir.appendingPathComponent("v.png")
        let r = try await Tools.call("visualize_spots", ["photo": .string(p.path), "long_edge": 600, "out": .string(out.path)])
        #expect(r.json["width"]?.number == 600 && r.image != nil && FileManager.default.fileExists(atPath: out.path))
    }

    @Test("sync-settings finds each photo's own sources for healed dust")
    func sync() async throws {
        let dir = Sandbox.dir(), a = try Self.photo(dir, "a.jpg"), b = try Self.photo(dir, "b.jpg", tone: 0.4)
        _ = try await Sandbox.call("remove_distractions", ["kind": "dust", "photos": .string(a.path)])
        _ = try await Sandbox.call("sync_settings", ["from": .string(a.path), "to": .string(b.path)])
        let e = try PhotoRef.resolve(b.path).settings()
        guard case .retouch(let r)? = e.layers.first?.adjustment else { Issue.record("nothing synced"); return }
        #expect(r.strokes.count == 2 && r.strokes.allSatisfy { $0.finds && !$0.pending })
    }
}
