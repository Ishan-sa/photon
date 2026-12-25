import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photon-cli edit-in and external-editors: files are made, and nothing starts unless asked to.
@Suite(.serialized) struct ExternalEditToolsTests {
    static func app(_ dir: URL, _ name: String) throws -> URL {
        let u = dir.appendingPathComponent("\(name).app")
        try FileManager.default.createDirectory(at: u.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": name, "CFBundleIdentifier": "test.\(name)"], format: .xml, options: 0)
            .write(to: u.appendingPathComponent("Contents/Info.plist"))
        return u
    }

    @Test func editIn() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir), stub = StubLauncher()
        let was = ExternalEditing.launcher
        ExternalEditing.launcher = stub
        defer { ExternalEditing.launcher = was; try? FileManager.default.removeItem(at: dir) }
        let r = try await Sandbox.call("photon_edit_in", ["photo": .string(photo.path), "format": "psd", "bits": 8])
        #expect(r["file"]?.string?.hasSuffix("a-Edit.psd") == true && r["opened"]?.bool == false && r["stacked"]?.bool == true)
        #expect(stub.opened.isEmpty)
        #expect(Sidecar.metadata(for: photo)?.stack?.top == false)
        // open needs a program, and says so before it writes anything
        let n = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
        _ = try await Sandbox.call("photon_external_editors", ["action": "additional", "clear": true])
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_edit_in", ["photo": .string(photo.path), "open": true]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == n)
        let paint = try Self.app(dir, "Paint")
        let o = try await Sandbox.call("photon_edit_in", ["photo": .string(photo.path), "what": "original", "app": .string(paint.path), "open": true])
        #expect(o["opened"]?.bool == true && stub.opened.count == 1 && stub.opened[0].app.name == "Paint" && stub.opened[0].files.map(\.lastPathComponent) == ["a.jpg"])
    }

    @Test func editors() async throws {
        let dir = Sandbox.dir(), paint = try Self.app(dir, "Paint")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await Sandbox.call("photon_external_editors", ["action": "save", "name": "Paint 8", "app": .string(paint.path), "bits": 8, "format": "tiff", "compression": "zip"])
        #expect(s["presets"]?.array?.first?["options"]?["bits"]?.number == 8)
        let p = try await Sandbox.call("photon_external_editors", ["action": "primary", "preset": "paint 8"])
        #expect(p["primary"]?["app"]?.string == paint.path)
        let c = try await Sandbox.call("photon_external_editors", ["action": "primary", "clear": true])
        #expect(c["primary"]?.string == "Compose")
        #expect(try await Sandbox.call("photon_external_editors", ["action": "delete", "name": "Paint 8"])["presets"]?.array?.isEmpty == true)
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_external_editors", ["action": "delete", "name": "Paint 8"]) }
    }
}
