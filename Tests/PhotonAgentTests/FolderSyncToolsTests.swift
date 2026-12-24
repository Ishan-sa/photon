import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// folder-sync, playing two Macs in turn.
@Suite(.serialized) @MainActor struct FolderSyncToolsTests {
    struct Mac { let name: String, library: URL, photos: URL }

    private func on<T>(_ m: Mac, _ body: () async throws -> T) async throws -> T {
        let was = FolderSyncTools.environment
        FolderSyncTools.environment = { FolderSyncEnvironment(library: m.library, folders: [m.photos], macName: m.name, hardware: m.name) }
        defer { FolderSyncTools.environment = was }
        return try await body()
    }
    private func sync(_ args: JSON = .object([:])) async throws -> JSON { try await Sandbox.call("photon_folder_sync", args) }

    private func two() throws -> (Mac, Mac, URL) {
        let d = Sandbox.dir(), fm = FileManager.default
        func mac(_ n: String) throws -> Mac {
            let m = Mac(name: n, library: d.appendingPathComponent(n + "/Library"), photos: d.appendingPathComponent(n + "/Photos"))
            for u in [m.library, m.photos] { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            return m
        }
        let a = try mac("Studio"), b = try mac("Laptop"), f = d.appendingPathComponent("Shared")
        try fm.createDirectory(at: f, withIntermediateDirectories: true)
        let p = Sandbox.photo(a.photos)
        try fm.copyItem(at: p, to: b.photos.appendingPathComponent("a.jpg"))
        return (a, b, f)
    }

    @Test func theWholeWayFromOnToStop() async throws {
        let (a, b, f) = try two()
        let pa = a.photos.appendingPathComponent("a.jpg"), pb = b.photos.appendingPathComponent("a.jpg")
        _ = try await Sandbox.call("set_settings", ["photo": .string(pa.path), "set": ["light.exposure": 1]])
        try await on(a) {
            #expect(try await sync()["state"]?.string == "off")
            await #expect(throws: AgentError.self) { try await sync(["action": "now"]) }
            await #expect(throws: AgentError.self) { try await sync(["action": "on"]) }
            await #expect(throws: AgentError.self) { try await sync(["action": "on", "folder": "/nowhere/at/all"]) }
            await #expect(throws: AgentError.self) { try await sync(["action": "erase"]) }
            #expect(try await sync(["action": "on", "folder": .string(f.path)])["folder"]?.string == f.path)
            let r = try await sync(["action": "now"])
            #expect(r["state"]?.string == "upToDate" && r["filesSent"]?.number ?? 0 > 0, "\(r)")
        }
        try await on(b) {
            _ = try await sync(["action": "on", "folder": .string(f.path)])
            let r = try await sync(["action": "now"])
            #expect(r["filesReceived"]?.number ?? 0 > 0 && r["macs"]?.array?.first?["name"]?.string == "Studio")
            #expect(Sidecar.peek(for: pb)?.light.exposure == 1)
        }
        // both change it
        var e = EditSettings(); e.light.exposure = 2; try Sidecar.save(e, for: pa)
        e.light.exposure = 3; try Sidecar.save(e, for: pb)
        _ = try await on(a) { try await sync(["action": "now"]) }
        try await on(b) {
            #expect(try await sync(["action": "now"])["conflicts"]?.number == 1)
            let c = try #require(try await sync(["action": "conflicts"])["conflicts"]?.array?.first)
            #expect(c["photo"]?.string == pb.path && c["versions"]?.array?.count == 2 && c["otherIsASnapshot"]?.bool == true)
            let id = try #require(c["id"]?.string)
            await #expect(throws: AgentError.self) { try await sync(["action": "settle", "id": .string(id), "mac": "Nobody"]) }
            #expect(try await sync(["action": "settle", "id": .string(id), "mac": "studio"])["conflicts"]?.number == 0)
            _ = try await sync(["action": "now"])
            #expect(Sidecar.peek(for: pb)?.light.exposure == 2)
            let earlier = try #require(try await sync(["action": "earlier"])["earlier"]?.array)
            #expect(earlier.allSatisfy { $0["file"]?.string?.hasSuffix(".photon.json") == true } && !earlier.isEmpty)
            #expect(try await sync(["action": "pause"])["state"]?.string == "paused")
            #expect(try await sync(["action": "resume"])["state"]?.string != "paused")
            #expect(try await sync(["action": "people", "enabled": true])["people"]?.bool == true)
            #expect(try await sync(["action": "stop"])["state"]?.string == "off")
            #expect(Sidecar.peek(for: pb)?.light.exposure == 2)
        }
    }

    @Test func aQuestionSaysWhatToType() async throws {
        let (a, _, f) = try two()
        try Sidecar.save({ var e = EditSettings(); e.light.exposure = 1; return e }(), for: a.photos.appendingPathComponent("a.jpg"))
        try await on(a) {
            _ = try await sync(["action": "on", "folder": .string(f.path)]); _ = try await sync(["action": "now"])
            try FileManager.default.removeItem(at: f.appendingPathComponent("Photon Sync"))
            let r = try await sync(["action": "now"])
            #expect(r["state"]?.string == "needsYou" && r["question"]?.string?.contains("--refill") == true)
            #expect(try await sync(["action": "now", "refill": true])["state"]?.string == "upToDate")
        }
    }
}
