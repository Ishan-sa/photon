import Foundation
import Testing
@testable import PhotonCore

/// Auto Import: files that finish arriving in a watched folder are moved and imported.
@Suite struct WatchedFolderTests {
    private let root = TetherShots.folder()
    private var hot: URL { root.appendingPathComponent("Hot", isDirectory: true) }
    private var out: URL { root.appendingPathComponent("Out/Auto", isDirectory: true) }
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func watch(_ pattern: String = "{name}", _ recipe: ArrivalRecipe = ArrivalRecipe()) throws -> FolderWatch {
        try FileManager.default.createDirectory(at: hot, withIntermediateDirectories: true)
        var o = ArrivalOptions(destination: root.appendingPathComponent("Out"), session: "Auto")
        o.naming = FileNameTemplate(pattern)
        return try FolderWatch(folder: hot, options: o, recipe: recipe)
    }
    private func put(_ name: String, _ d: Data? = nil) throws { try (d ?? TetherShots.picture(name)).write(to: hot.appendingPathComponent(name)) }

    @Test func aFileIsTakenOnceItHasSettled() async throws {
        let w = try watch()
        let whole = TetherShots.picture("a.jpg", w: 300, h: 200)
        try put("a.jpg", whole.prefix(400))
        #expect(await w.scan(now: t0).arrived.isEmpty)
        try put("a.jpg", whole)
        #expect(await w.scan(now: t0 + 1).arrived.isEmpty, "it was still growing")
        #expect(await w.scan(now: t0 + 2).arrived.isEmpty, "not settled for long enough")
        let r = await w.scan(now: t0 + 4)
        #expect(r.arrived.map(\.url.lastPathComponent) == ["a.jpg"])
        #expect(try Data(contentsOf: out.appendingPathComponent("a.jpg")) == whole)
        #expect(TetherShots.names(hot).isEmpty, "moved, not copied")
    }

    @Test func halfAFileStaysWhereItIsAndIsReportedOnce() async throws {
        let w = try watch()
        try put("a.jpg", TetherShots.picture("a.jpg", w: 300, h: 200).prefix(700))
        for s in 0..<20 { #expect(await w.scan(now: t0 + Double(s)).arrived.isEmpty) }
        let late = await w.scan(now: t0 + 60), later = await w.scan(now: t0 + 61)
        #expect(late.problems.count == 1 && late.problems[0].words.contains("a.jpg"))
        #expect(later.problems.isEmpty)
        #expect(TetherShots.names(hot) == ["a.jpg"])
        try put("a.jpg")
        _ = await w.scan(now: t0 + 62)
        #expect(await w.scan(now: t0 + 66).arrived.count == 1, "and taken once it's whole")
    }

    @Test func aPairWaitsForBothAndGoesTogether() async throws {
        let w = try watch("Shoot-{seq:2}")
        try put("a.arw"); _ = await w.scan(now: t0)
        try put("a.jpg"); _ = await w.scan(now: t0 + 2.5)
        #expect(TetherShots.names(out).isEmpty, "its JPEG has only just come")
        let r = await w.scan(now: t0 + 5)
        #expect(TetherShots.names(out) == ["Shoot-01.arw", "Shoot-01.jpg"])
        #expect(r.arrived.count == 2 && r.arrived.first?.url.pathExtension == "arw")
    }

    @Test func nothingInTheDestinationIsReplaced() async throws {
        let w = try watch()
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: out.appendingPathComponent("a.jpg"))
        try put("a.jpg"); _ = await w.scan(now: t0); _ = await w.scan(now: t0 + 3)
        #expect(TetherShots.names(out) == ["a-2.jpg", "a.jpg"])
        #expect(try Data(contentsOf: out.appendingPathComponent("a.jpg")) == Data("mine".utf8))
    }

    @Test func subfoldersAndOtherFilesAreLeft() async throws {
        let w = try watch()
        try FileManager.default.createDirectory(at: hot.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try TetherShots.picture("b.jpg").write(to: hot.appendingPathComponent("Sub/b.jpg"))
        try put("notes.txt", Data("hi".utf8)); try put(".hidden.jpg")
        _ = await w.scan(now: t0)
        #expect(await w.scan(now: t0 + 5).arrived.isEmpty)
        #expect(TetherShots.names(hot) == ["Sub", "notes.txt"])
    }

    @Test func itsXmpComesAlongAndTheOptionsGoOnTop() async throws {
        var r = ArrivalRecipe(); r.keywords = ["auto"]
        let w = try watch("New-{seq}", r)
        try put("a.jpg")
        let xmp = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/></rdf:RDF></x:xmpmeta>"#
        try put("a.xmp", Data(xmp.utf8))
        _ = await w.scan(now: t0); _ = await w.scan(now: t0 + 3)
        #expect(TetherShots.names(out) == ["New-1.jpg", "New-1.xmp"])
        let m = Sidecar.metadata(for: out.appendingPathComponent("New-1.jpg"))
        #expect(m?.keywords == ["auto"] && m?.rating == 3)
        #expect(TetherShots.names(hot).isEmpty)
    }

    @Test func whereItWontWatch() throws {
        try FileManager.default.createDirectory(at: hot, withIntermediateDirectories: true)
        #expect(throws: FolderWatch.Refusal.self) { _ = try FolderWatch(folder: hot, options: ArrivalOptions(destination: hot), recipe: ArrivalRecipe()) }
        #expect(throws: FolderWatch.Refusal.self) { _ = try FolderWatch(folder: hot, options: ArrivalOptions(destination: root, session: "Hot"), recipe: ArrivalRecipe()) }
        #expect(throws: FolderWatch.Refusal.self) { _ = try FolderWatch(folder: root.appendingPathComponent("None"), options: ArrivalOptions(destination: root), recipe: ArrivalRecipe()) }
        let card = root.appendingPathComponent("DCIM/100MSDCF", isDirectory: true)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        #expect(throws: FolderWatch.Refusal.self) { _ = try FolderWatch(folder: card, options: ArrivalOptions(destination: root, session: "S"), recipe: ArrivalRecipe()) }
    }

    @Test func theSettingsAreKeptAndOldOnesStillRead() throws {
        let file = root.appendingPathComponent("Tether.json")
        var s = TetherPreferences()
        s.tether = ArrivalOptions(destination: root, session: "One")
        s.tether?.keywords = ["k"]
        s.autoImport.enabled = true
        s.autoImport.folder = hot
        try s.save(to: file)
        #expect(TetherPreferences.load(from: file) == s)
        try Data(#"{"autoImport":{"enabled":true}}"#.utf8).write(to: file)
        #expect(TetherPreferences.load(from: file).autoImport.enabled)
        #expect(TetherPreferences.load(from: file).tether == nil)
    }
}
