import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// save-xmp and read-xmp: Lightroom's Save Metadata to File and Read Metadata from File.
@Suite struct MetadataFileToolTests {
    @Test func savedOnOneReadOverAnother() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("photon_rate", ["photos": [.string(p.path)], "rating": 4])
        _ = try await Sandbox.call("hdr", ["photo": .string(p.path), "limit": 3])
        let s = try await Sandbox.call("save_xmp", ["photos": [.string(p.path)]])
        #expect(s["count"]?.number == 1 && s["photos"]?.array?.first?["changed"]?.bool == true)
        _ = try await Sandbox.call("photon_rate", ["photos": [.string(p.path)], "rating": 1])
        _ = try await Sandbox.call("hdr", ["photo": .string(p.path), "limit": 1])
        let r = try #require(try await Sandbox.call("read_xmp", ["photos": [.string(p.path)]])["photos"]?.array?.first)
        #expect(r["rating"]?.number == 4 && r["develop"]?.string == "read")
        #expect(try Sidecar.load(for: p)?.hdr.limit == 3 && Sidecar.metadata(for: p)?.rating == 4)
        #expect(try await Sandbox.call("read_xmp", ["photos": [.string(p.path)]])["photos"]?.array?.first?["develop"]?.string == "the same")
    }

    @Test func oneWithNothingDoesntStopTheOthers() async throws {
        let d = Sandbox.dir(), a = Sandbox.photo(d), b = d.appendingPathComponent("plain.jpg")
        try FileManager.default.copyItem(at: a, to: b)
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("read_xmp", ["photos": [.string(b.path)]]) }
        _ = try await Sandbox.call("photon_rate", ["photos": [.string(a.path)], "rating": 2])
        _ = try await Sandbox.call("save_xmp", ["photos": [.string(a.path)]])
        let r = try await Sandbox.call("read_xmp", ["photos": [.string(b.path), .string(a.path)]])
        #expect(r["count"]?.number == 1 && r["photos"]?.array?.first?["problem"]?.string != nil)
    }
}
