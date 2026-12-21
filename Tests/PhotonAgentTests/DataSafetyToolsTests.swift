import CryptoKit
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photon-cli and photon-mcp: no command writes to an original, and nobody's edit is lost when
/// several programs work on one photo or document.
@Suite struct DataSafetyToolsTests {
    func hash(_ u: URL) -> String { ((try? Data(contentsOf: u)).map { SHA256.hash(data: $0).description }) ?? "gone" }

    // MARK: Originals

    /// Every command that takes a place to write, aimed at the photo itself.
    @Test func noOutputGoesOverAnOriginal() async throws {
        let dir = Sandbox.dir()
        let a = Sandbox.photo(dir), other = Sandbox.photo(dir, "other.jpg", tint: (30, 0, 0))
        _ = try await Sandbox.call("set_settings", ["photo": .string(other.path), "set": ["exposure": 0.4]])     // an edited photo
        let doc = dir.appendingPathComponent("d.photon")
        _ = try await Sandbox.call("photon_doc_new", ["doc": .string(doc.path), "from": .string(a.path)])
        let before = [hash(a), hash(other)]
        for target in [a, other] {
            let t = JSON.string(target.path)
            let calls: [(String, JSON)] = [
                ("render_preview", ["photo": .string(a.path), "out": t]),
                ("photon_doc_render", ["doc": .string(doc.path), "out": t]),
                ("photon_doc_export", ["doc": .string(doc.path), "out": t]),
                ("photon_doc_save_for_web", ["doc": .string(doc.path), "out": t, "slices": "none"]),
                ("subject_mask", ["photo": .string(a.path), "out": t]),
            ]
            for (tool, args) in calls {
                await #expect(throws: (any Error).self, "\(tool) wrote over \(target.lastPathComponent)") { _ = try await Sandbox.call(tool, args) }
                #expect([hash(a), hash(other)] == before, "\(tool) over \(target.lastPathComponent)")
            }
        }
        // the same name in another folder is fine
        _ = try await Sandbox.call("photon_doc_export", ["doc": .string(doc.path), "out": .string(dir.appendingPathComponent("out/a.jpg").path)])
    }

    /// A day's work through the commands: the originals' bytes never change.
    @Test func aRunThroughTheCommandsLeavesTheOriginalsAsTheyWere() async throws {
        let dir = Sandbox.dir()
        let photos = ["a.jpg", "b.png", "c.jpg"].map { Sandbox.photo(dir, $0) }
        let before = photos.map(hash)
        let p = JSON.string(photos[0].path), all = JSON.array(photos.map { .string($0.path) })
        let calls: [(String, JSON)] = [
            ("set_settings", ["photo": p, "set": ["exposure": 0.5, "contrast": 10]]), ("auto_tone", ["photo": p]), ("rotate", ["photo": p, "direction": "right"]),
            ("add_layer", ["photo": p, "kind": "curves"]), ("create_snapshot", ["photo": p, "name": "s"]), ("create_copy", ["photo": p]),
            ("remove_copy", ["photo": .string(photos[0].path + ".copy-1")]), ("photon_rate", ["photos": all, "rating": 4]),
            ("photon_flag", ["photos": all, "flag": "pick"]), ("photon_label", ["photos": all, "label": "red"]),
            ("photon_keywords", ["photos": all, "mode": "add", "keywords": "x"]), ("photon_stack", ["photos": all, "mode": "group"]),
            ("export", ["paths": all]), ("export", ["paths": all, "out": .string(dir.path)]), ("render_preview", ["photo": p, "out": .string(dir.appendingPathComponent("r.jpg").path)]),
            ("photon_import", ["source": .string(dir.path), "to": .string(dir.appendingPathComponent("imported").path)]),
            ("photon_doc_new", ["from": p]), ("photon_doc_add_layer", ["doc": .string(dir.appendingPathComponent("a.photon").path), "adjustment": "curves"]),
            ("photon_doc_export", ["doc": .string(dir.appendingPathComponent("a.photon").path), "format": "png"]),
            ("photon_doc_export_psd", ["doc": .string(dir.appendingPathComponent("a.photon").path)]),
            ("photon_doc_place_linked", ["doc": .string(dir.appendingPathComponent("a.photon").path), "file": .string(photos[1].path)]),
            ("photon_doc_embed", ["doc": .string(dir.appendingPathComponent("a.photon").path), "layer": "b"]), ("reset", ["photo": p]),
        ]
        var failed: [String] = []
        for (tool, args) in calls {
            do { _ = try await Sandbox.call(tool, args) } catch { failed.append("\(tool): \(error.localizedDescription)") }
            #expect(photos.map(hash) == before, "after \(tool)")
        }
        #expect(failed == [])
    }

    @Test func anExportDoesntPassOffUnreadableEditsAsNone() async throws {
        let dir = Sandbox.dir(), a = Sandbox.photo(dir)
        try Data("{ damaged".utf8).write(to: Sidecar.url(for: a))
        let r = try await Sandbox.call("export", ["paths": [.string(a.path)]])
        #expect(r["failed"]?.number == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("Exports/a.jpg").path))
    }

    // MARK: Several programs at once

    @Test func commandsOnOnePhotoTakeTurns() async throws {
        let dir = Sandbox.dir(), a = Sandbox.photo(dir)
        let keys = ["exposure", "contrast", "highlights", "shadows", "whites", "blacks", "clarity", "vibrance", "texture", "dehaze"]
        try await withThrowingTaskGroup(of: Void.self) { g in
            for k in keys { g.addTask { _ = try await Sandbox.call("set_settings", ["photo": .string(a.path), "set": .object([k: 3])]) } }
            for i in 0..<6 { g.addTask { _ = try await Sandbox.call("photon_keywords", ["photos": [.string(a.path)], "mode": "add", "keywords": .string("k\(i)")]) } }
            g.addTask { _ = try await Sandbox.call("photon_rate", ["photos": [.string(a.path)], "rating": 5]) }
            try await g.waitForAll()
        }
        let s = try #require(try Sidecar.load(for: a)).light
        #expect([s.exposure, s.contrast, s.highlights, s.shadows, s.whites, s.blacks, s.clarity, s.vibrance, s.texture, s.dehaze] == Array(repeating: 3, count: 10))
        #expect(Sidecar.metadata(for: a)?.rating == 5)
        #expect(Set(Sidecar.metadata(for: a)?.keywords ?? []) == Set((0..<6).map { "k\($0)" }))
    }

    @Test func commandsOnOneDocumentTakeTurns() async throws {
        let doc = Sandbox.dir().appendingPathComponent("d.photon")
        _ = try await Sandbox.call("photon_doc_new", ["doc": .string(doc.path), "width": 40, "height": 30])
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<8 { g.addTask { _ = try await Sandbox.call("photon_doc_add_layer", ["doc": .string(doc.path), "adjustment": "curves", "name": .string("L\(i)")]) } }
            try await g.waitForAll()
        }
        let names = Set(try DocumentPackage(directory: doc).read().layers.map(\.name))
        #expect((0..<8).filter { !names.contains("L\($0)") } == [])
    }

    @Test func editsTheAppSavedMeanwhileAreKept() throws {
        let dir = Sandbox.dir(), a = Sandbox.photo(dir)
        let ref = try PhotoRef.resolve(a.path)
        try Seen.$current.withValue(Seen()) {
            var mine = try ref.settings()
            var apps = mine; apps.light.exposure = 1; apps.layers = [Layer(.invert)]
            try Sidecar.save(apps, for: ref.id)                 // the app, while the command works
            mine.light.contrast = 20
            mine.layers = [Layer(.posterize(levels: 4))]
            try ref.save(mine)
            let now = try ref.settings()
            #expect(now.light.exposure == 1 && now.light.contrast == 20 && now.layers.count == 2)

            // the same slider moved in both: neither is thrown away quietly
            var again = now; again.light.exposure = 2
            var app2 = now; app2.light.exposure = -1
            try Sidecar.save(app2, for: ref.id)
            #expect(throws: AgentError.self) { try ref.save(again) }
            #expect(try Sidecar.load(for: ref.id)?.light.exposure == -1)
        }
    }

    @Test func aDocumentSavedMeanwhileIsntOverwritten() async throws {
        let url = Sandbox.dir().appendingPathComponent("d.photon")
        _ = try await Sandbox.call("photon_doc_new", ["doc": .string(url.path), "width": 40, "height": 30])
        try Seen.$current.withValue(Seen()) {
            var d = try DocOperations.open(try Arguments(["doc": .string(url.path)]))
            let p = DocumentPackage(directory: url)
            var apps = try p.read()
            apps.layers.append(DocLayer(.adjustment(.invert), name: "From the app"))
            try p.write(apps)
            d.doc.layers.append(DocLayer(.adjustment(.invert), name: "Mine"))
            #expect(throws: AgentError.self) { try DocOperations.save(d) }
            #expect(try p.read().layers.contains { $0.name == "From the app" })
        }
    }
}
