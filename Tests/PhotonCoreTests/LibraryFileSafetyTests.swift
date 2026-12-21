import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The library files (collections, User Order, patterns, styles, gradients, shapes, actions,
/// preset groups): one that can't be read is kept, never replaced by an empty one; two programs
/// changing one at once both get their change in.
@Suite struct LibraryFileSafetyTests {
    let dir = TestImages.dir()

    /// Whether any file under the folder still holds `text`.
    func kept(_ text: String) -> Bool {
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL {
            if (try? String(contentsOf: u, encoding: .utf8))?.contains(text) ?? false { return true }
        }
        return false
    }
    func spoil(_ name: String) throws {
        let u = dir.appendingPathComponent(name)
        var d = try Data(contentsOf: u)
        d.removeLast(3)
        try d.write(to: u)
    }

    @Test func collections() throws {
        let s = CollectionStore(folder: dir)
        try s.update { lib in _ = try lib.create("Client wedding", kind: .collection) }
        try spoil("collections.json")
        try s.update { lib in _ = try lib.create("New", kind: .collection) }
        #expect(kept("Client wedding"))
    }

    @Test func collectionsThatCantBeOpened() throws {
        let s = CollectionStore(folder: dir)
        try s.update { lib in _ = try lib.create("Client wedding", kind: .collection) }
        chmod(s.file.path, 0)
        _ = s.load()
        #expect(throws: (any Error).self) { try s.update { lib in _ = try lib.create("New", kind: .collection) } }
        chmod(s.file.path, 0o644)
        #expect(kept("Client wedding"))
    }

    @Test func collectionsFromANewerPhoton() throws {
        let s = CollectionStore(folder: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"version":99,"collections":[],"somethingNew":["precious"]}"#.write(to: s.file, atomically: true, encoding: .utf8)
        try s.update { lib in _ = try lib.create("New", kind: .collection) }
        #expect(kept("precious"))
    }

    @Test func userOrder() throws {
        let s = LibraryOrderStore(folder: dir)
        try s.setOrder([URL(fileURLWithPath: "/photos/precious.jpg")], for: "folder:/photos")
        try spoil("user-order.json")
        try s.setOrder([URL(fileURLWithPath: "/other/b.jpg")], for: "folder:/other")
        #expect(kept("precious"))
    }

    @Test func patternsStylesGradientsShapesAndActions() throws {
        let img = TestImages.cgImage(8, 8) { _, _ in (1, 2, 3) }
        let p = PatternLibrary(folder: dir.appendingPathComponent("Patterns"))
        try p.add(name: "precious pattern", image: img)
        try spoil("Patterns/patterns.json")
        try p.add(name: "New", image: img)
        #expect(kept("precious pattern"))

        let st = StylePresetLibrary(file: dir.appendingPathComponent("Styles.json"))
        var preset = StylePreset.builtIn[0]
        preset.id = UUID().uuidString; preset.name = "precious style"
        try st.add(preset)
        try spoil("Styles.json")
        preset.id = UUID().uuidString; preset.name = "New"
        try st.add(preset)
        #expect(kept("precious style"))

        let sh = CustomShapeLibrary(folder: dir.appendingPathComponent("Shapes"))
        try sh.add(name: "precious shape", path: CustomShapes.builtIns[0].path)
        try spoil("Shapes/shapes.json")
        try sh.add(name: "New", path: CustomShapes.builtIns[0].path)
        #expect(kept("precious shape"))

        let a = dir.appendingPathComponent("Actions.json")
        try DocActionStore.save([DocAction(name: "precious action")], to: a)
        try spoil("Actions.json")
        try DocActionStore.save(DocActionStore.load(from: a) + [DocAction(name: "New")], to: a)
        #expect(kept("precious action"))
    }

    @Test func anActionStepFromANewerPhotonIsKept() throws {
        let a = dir.appendingPathComponent("Actions.json")
        try #"{"version":1,"actions":[{"name":"Mine","steps":[{"title":"Teleport","command":{"type":"teleport"}}]}]}"#
            .write(to: a, atomically: true, encoding: .utf8)
        try DocActionStore.save(DocActionStore.load(from: a), to: a)
        #expect(kept("Teleport"))
    }

    @Test func actionsChangedByPhotonCLIMeanwhileAreKept() {
        let a = DocAction(name: "A"), b = DocAction(name: "B"), c = DocAction(name: "C"), new = DocAction(name: "From the CLI")
        var mine = a; mine.name = "A, renamed here"
        var theirs = b; theirs.name = "B, renamed there"
        // since [A, B, C] was read: we renamed A; they renamed B, deleted C and added one
        let out = DocActionStore.merged(base: [a, b, c], ours: [mine, b, c], theirs: [a, theirs, new])
        #expect(out.map(\.name) == ["A, renamed here", "B, renamed there", "From the CLI"])
        // ours deleted here stays deleted
        #expect(DocActionStore.merged(base: [a, b], ours: [a], theirs: [a, b]).map(\.name) == ["A"])
    }

    @Test func twoWritersBothGetTheirCollectionsIn() async throws {
        let folder = dir
        _ = CollectionStore(folder: folder).load()
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<24 {
                g.addTask { try CollectionStore(folder: folder).update { lib in _ = try lib.create("c\(i)", kind: .collection) } }
                g.addTask { try LibraryOrderStore(folder: folder).setOrder([URL(fileURLWithPath: "/\(i).jpg")], for: "k\(i)") }
            }
            try await g.waitForAll()
        }
        let names = Set(CollectionStore(folder: folder).load().collections.map(\.name))
        #expect((0..<24).filter { !names.contains("c\($0)") } == [])
        #expect((0..<24).filter { LibraryOrderStore(folder: folder).order("k\($0)").isEmpty } == [])
    }
}
