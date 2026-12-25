import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `photon-cli faces` / photon_faces.
@Suite("People tools")
struct PeopleToolsTests {
    @Test("a face is drawn, named, renamed and removed, and the photo itself isn't touched")
    func draw() async throws {
        let dir = Sandbox.dir(), p = Sandbox.photo(dir), before = try Data(contentsOf: p)
        let d = try await Sandbox.call("photon_faces", ["action": "draw", "photos": .string(p.path), "rect": [0.2, 0.2, 0.2, 0.3], "name": "Ben Okafor"])
        let id = try #require(d["id"]?.string)
        var m = try #require(Sidecar.metadata(for: p))
        #expect(m.people == ["Ben Okafor"] && m.keywords == ["Ben Okafor"] && m.faces.count == 1 && m.faces[0].drawn)
        #expect(KeywordStore().load()["Ben Okafor"]?.person == true)
        let l = try await Sandbox.call("photon_faces", ["action": "list", "photos": .string(dir.path)])
        #expect(l["named"]?.array?.first?["name"]?.string == "Ben Okafor" && l["named"]?.array?.first?["count"]?.number == 1 && l["unnamed"]?.array?.isEmpty == true)

        _ = try await Sandbox.call("photon_faces", ["action": "name", "photos": .string(p.path), "faces": [.string(String(id.prefix(6)))], "name": "Cleo Marsh"])
        m = try #require(Sidecar.metadata(for: p))
        #expect(m.people == ["Cleo Marsh"] && m.keywords == ["Cleo Marsh"])
        _ = try await Sandbox.call("photon_faces", ["action": "unname", "photos": .string(p.path)])                     // the only face there
        #expect(Sidecar.metadata(for: p)?.people == [])
        _ = try await Sandbox.call("photon_faces", ["action": "remove", "photos": .string(p.path)])
        let end = try await Sandbox.call("photon_faces", ["action": "list", "photos": .string(p.path)])
        #expect(end["named"]?.array?.isEmpty == true && end["unnamed"]?.array?.isEmpty == true)
        #expect(try Data(contentsOf: p) == before)
    }

    @Test("find looks once, and forget throws it away")
    func find() async throws {
        let dir = Sandbox.dir()
        Sandbox.photo(dir); Sandbox.photo(dir, "b.jpg")
        #expect(try await Sandbox.call("photon_faces", ["action": "list", "photos": .string(dir.path)])["notLookedAt"]?.number == 2)
        #expect(try await Sandbox.call("photon_faces", ["action": "find", "photos": .string(dir.path)])["looked"]?.number == 2)
        #expect(try await Sandbox.call("photon_faces", ["action": "find", "photos": .string(dir.path)])["looked"]?.number == 0)
        #expect(try await Sandbox.call("photon_faces", ["action": "find", "photos": .string(dir.path), "again": true])["looked"]?.number == 2)
        #expect(try await Sandbox.call("photon_faces", ["action": "list", "photos": .string(dir.path)])["notLookedAt"] == nil)
    }

    @Test("the face model: says how to get it, and what isn't there isn't installed")
    func model() async throws {
        let r = try await Sandbox.call("photon_install_face_model", [:])
        #expect(r["installed"]?.bool == false && r["howToInstall"]?.string?.contains("scripts/face-model/install.sh") == true && r["engine"]?.string?.contains("Vision") == true)
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_install_face_model", ["path": .string(Sandbox.dir().appendingPathComponent("none.mlpackage").path)]) }
    }

    @Test("says what's wrong")
    func errors() async throws {
        let dir = Sandbox.dir(), p = Sandbox.photo(dir), q = Sandbox.photo(dir, "b.jpg")
        for args: JSON in [["action": "dance", "photos": .string(p.path)], ["action": "name", "photos": .string(p.path), "name": "Ben"], ["action": "find"],
                           ["action": "draw", "photos": .string(p.path), "rect": [0.9, 0.2, 0.2, 0.3]], ["action": "draw", "photos": [.string(p.path), .string(q.path)], "rect": [0.1, 0.2, 0.2, 0.3]],
                           ["action": "confirm", "photos": .string(p.path)]] {
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_faces", args) }
        }
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: p).path))
    }
}
