import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Documents: a save that fails leaves what was there, and nothing a document (or its undo
/// history) still needs is thrown away.
@Suite struct DocumentSafetyTests {
    let dir = TestImages.dir()
    let canvas = DocCanvas(width: 40, height: 30)
    func grey(_ v: UInt8) -> CGImage { TestImages.cgImage(12, 8) { _, _ in (v, v, v) } }
    func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

    func package(_ name: String) throws -> DocumentPackage {
        let p = DocumentPackage(directory: dir.appendingPathComponent(name, isDirectory: true))
        try p.ensureFolders()
        return p
    }
    func layer(_ p: DocumentPackage, _ v: UInt8, name: String) throws -> DocLayer {
        let id = try p.addAsset(image: grey(v), format: canvas.pixelFormat)
        return DocLayer(.paint(PaintContent(width: 12, height: 8, transform: .centred(in: canvas), bitmapAssetID: id)), name: name)
    }

    @Test func aSmartFilterMaskIsNotGarbage() throws {
        let p = try package("a.photon")
        var l = try layer(p, 90, name: "Smart")
        let id = try p.addMask(grey(120))
        l.filters = [SmartFilter(.gaussianBlur)]
        l.filterMask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
        var doc = PhotonDocument(canvas: canvas, layers: [l])
        try p.write(doc)
        p.collectGarbage(keeping: try p.read())
        #expect(exists(p.maskURL(id)))
        // and it goes along into a nested document
        let so = try #require(try LinkedAssets.convertToSmartObject([l.id], in: &doc, package: p))
        guard case .image(let i)? = doc.layer(so)?.content else { Issue.record("no smart object"); return }
        #expect(exists(DocumentPackage(directory: p.assetURL(i.assetID)).maskURL(id)))
    }

    @Test func aSaveAsThatFailsKeepsTheFileItWasReplacing() throws {
        let old = try package("Old.photon")
        let kept = PhotonDocument(canvas: canvas, layers: [try layer(old, 10, name: "Precious")])
        try old.write(kept)
        let p = try package("New.photon")
        let l = try layer(p, 20, name: "New")
        let doc = PhotonDocument(canvas: canvas, layers: [l])
        try p.write(doc)
        guard case .paint(let c) = l.content else { return }
        chmod(p.assetURL(c.bitmapAssetID!).path, 0)          // the copy will fail part way
        #expect(throws: (any Error).self) { try p.saveAs(to: old.directory, doc) }
        chmod(p.assetURL(c.bitmapAssetID!).path, 0o644)
        #expect((try? old.read()) == kept)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() == ["New.photon", "Old.photon"])
    }

    @Test func saveAsOverItselfInAnotherSpellingKeepsTheDocument() throws {
        let p = try package("Poster.photon")
        let doc = PhotonDocument(canvas: canvas, layers: [try layer(p, 20, name: "Only copy")])
        try p.write(doc)
        let other = dir.appendingPathComponent("poster.photon")      // the same folder on a Mac's usual disk
        guard exists(other) else { return }
        let q = try p.saveAs(to: other, doc)
        #expect(try q.read() == doc)
        for f in doc.referencedFiles { #expect(exists(q.assetURL(f))) }
    }

    @Test func layersThisPhotonCantReadAreKept() throws {
        let p = try package("a.photon")
        let asset = try p.addAsset(image: grey(9), format: canvas.pixelFormat)
        try p.write(PhotonDocument(canvas: canvas, layers: [try layer(p, 20, name: "Plain")]))
        var s = try String(contentsOf: p.documentURL, encoding: .utf8)
        let at = try #require(s.range(of: "\"layers\" : ["))
        s.insert(contentsOf: "{\"name\":\"From the future\",\"content\":{\"hologram\":{\"assetID\":\"\(asset)\"}}},", at: at.upperBound)
        try s.write(to: p.documentURL, atomically: true, encoding: .utf8)
        let doc = try p.read()
        #expect(doc.layers.map(\.name) == ["Plain"])
        try p.write(doc)
        p.collectGarbage(keeping: doc)
        let texts = try FileManager.default.contentsOfDirectory(atPath: p.directory.path)
            .compactMap { try? String(contentsOf: p.directory.appendingPathComponent($0), encoding: .utf8) }
        #expect(texts.contains { $0.contains("From the future") })
        #expect(exists(p.assetURL(asset)), "the unread layer's pixels were collected")
    }

    @Test func aNewerPhotonsDocumentIsKeptOnce() throws {
        let p = try package("a.photon")
        try #"{"version":9,"canvas":{"width":10,"height":10},"layers":[],"aurora":1}"#.write(to: p.documentURL, atomically: true, encoding: .utf8)
        for _ in 0..<3 { let q = DocumentPackage(directory: p.directory); try q.write(try q.read()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: p.directory.path).filter { $0.contains(".bak") } == ["document.json.bak"])
    }

    @Test func savingADocumentWhosePackageIsGoneSaysSo() throws {
        let p = try package("a.photon")
        let doc = PhotonDocument(canvas: canvas, layers: [try layer(p, 20, name: "L")])
        try p.write(doc)
        try FileManager.default.moveItem(at: p.directory, to: dir.appendingPathComponent("moved.photon"))
        #expect(throws: (any Error).self) { try p.write(doc) }
        #expect(!exists(p.directory), "an empty shell was left where the document used to be")
    }

    @Test func aBatchKeepsAnOpenDocumentsUnsavedPixels() throws {
        let p = try package("a.photon")
        try p.write(PhotonDocument(canvas: canvas, layers: [try layer(p, 20, name: "L")]))
        // the app has it open and pasted a layer, not saved yet
        let pasted = try layer(p, 200, name: "Pasted")
        var o = DocActionBatch.Options()
        o.saveInputDocuments = true
        let r = DocActionBatch.run(DocAction(name: "Nothing"), inputs: [p.directory], options: o)
        #expect(r[0].error == nil)
        guard case .paint(let c) = pasted.content else { return }
        #expect(exists(p.assetURL(c.bitmapAssetID!)))
    }

    @Test func convertToLinkedThatFailsKeepsTheFileThere() throws {
        let p = try package("a.photon")
        let img = dir.appendingPathComponent("in.png")
        TestImages.write(grey(50), to: img)
        let l = try DocumentFactory.imageLayer(for: img, canvas: canvas, into: p)
        var doc = PhotonDocument(canvas: canvas, layers: [l])
        let there = dir.appendingPathComponent("there.png")
        TestImages.write(grey(1), to: there)
        let before = try Data(contentsOf: there)
        guard case .image(let i) = l.content else { return }
        chmod(p.assetURL(i.assetID).path, 0)
        #expect(throws: (any Error).self) { try LinkedAssets.convertToLinked(l.id, to: there, in: &doc, package: p) }
        #expect((try? Data(contentsOf: there)) == before)
    }

    @Test func saveAsKeepsWhatUndoNeeds() throws {
        let p = try package("a.photon")
        let gone = try layer(p, 77, name: "Deleted since")
        let now = PhotonDocument(canvas: canvas, layers: [try layer(p, 20, name: "L")])
        let before = PhotonDocument(canvas: canvas, layers: now.layers + [gone])
        let q = try p.saveAs(to: dir.appendingPathComponent("b.photon"), now, history: [before])
        for f in before.referencedFiles { #expect(exists(q.assetURL(f)), "undo would bring back a layer without its pixels") }
        q.collectGarbage(keeping: now, newerThan: 600)      // closing: files made moments ago may be another program's
        for f in before.referencedFiles { #expect(exists(q.assetURL(f))) }
        q.collectGarbage(keeping: now)
        #expect(try FileManager.default.contentsOfDirectory(atPath: q.assetsDirectory.path).count == 1)
    }

    // MARK: Recovery

    @Test func recoveryThrowsNothingAwayThatMayBeNeeded() throws {
        DocumentPackage.supportOverride = dir.appendingPathComponent("support")
        defer { DocumentPackage.supportOverride = nil }
        let doc = PhotonDocument(canvas: canvas)
        func entry(_ name: String, _ path: String, days: Double = 0, pid: Int32? = nil) throws {
            try FileManager.default.createDirectory(at: DocumentPackage.recoveryDirectory, withIntermediateDirectories: true)
            let e = RecoveryEntry(packagePath: path, document: doc, date: Date().addingTimeInterval(-days * 86400), pid: pid)
            try JSONEncoder().encode(e).write(to: DocumentPackage.recoveryDirectory.appendingPathComponent(name + ".json"))
        }
        let here = try package("here.photon")
        try entry("here", here.directory.path)
        try entry("unplugged", "/Volumes/Not there/x.photon", days: 3)
        try entry("long gone", "/Volumes/Not there/y.photon", days: 90)
        try entry("untitled gone", DocumentPackage.untitledDirectory.appendingPathComponent("z.photon").path)
        try Data(#"{"packagePath":"/newer.photon","document":7}"#.utf8).write(to: DocumentPackage.recoveryDirectory.appendingPathComponent("newer.json"))
        let r = DocumentPackage.findRecovery()
        #expect(r.offered.map(\.entry.packagePath) == [here.directory.path])
        #expect(Set(r.stale.map(\.lastPathComponent)) == ["long gone.json", "untitled gone.json"])
        #expect(r.needed == ["/newer.photon"])
        // written by this process: its own, so offered; by a number that isn't a running Photon (launchd): offered too
        #expect(!RecoveryEntry(packagePath: "", document: doc, date: Date(), pid: getpid()).isOpenElsewhere)
        #expect(!RecoveryEntry(packagePath: "", document: doc, date: Date(), pid: nil).isOpenElsewhere)
    }

    // MARK: Names that try to leave the package

    @Test(arguments: ["../../evil.png", "..", ".", "a/../../../evil.png", "sub/evil.png"])
    func fileNamesInADocumentStayInItsFolders(_ id: String) throws {
        let p = try package("a.photon")
        #expect(p.assetURL(id).standardizedFileURL.deletingLastPathComponent().path == p.assetsDirectory.standardizedFileURL.path)
        #expect(p.maskURL(id).standardizedFileURL.deletingLastPathComponent().path == p.masksDirectory.standardizedFileURL.path)
    }

    @Test func aSharedSidecarCantCopyFilesOutOfThePackage() throws {
        let photo = dir.appendingPathComponent("p.png")
        TestImages.write(grey(80), to: photo)
        // fills folder/../../x and package/assets/../../x: both beside the photo or above it
        try Data("secret".utf8).write(to: dir.appendingPathComponent("note.txt"))
        try FileHygiene.makeDirectory(FillStore.folder(for: photo))
        var e = EditSettings()
        var r = Retouch()
        r.fills = [FillPatch(file: "../note.txt", x: 0, y: 0, w: 1, h: 1, engine: "x")]
        e.layers = [Layer(.retouch(r))]
        let p = try package("a.photon")
        _ = try DocumentFactory.fromPhoto(photo, settings: e, into: p)
        #expect(!exists(p.directory.appendingPathComponent("note.txt")))
        FillStore.discard("../note.txt", for: photo)
        #expect(exists(dir.appendingPathComponent("note.txt")))
    }

    @Test func artboardsWhoseNamesDifferOnlyInCaseBothExport() throws {
        let p = try package("a.photon")
        var doc = PhotonDocument(canvas: canvas)
        for n in ["Cover", "cover"] {
            var g = DocLayer(.group(GroupContent(children: [])), name: n)
            g.artboard = Artboard(rect: CGRect(x: 0, y: 0, width: 10, height: 10))
            doc.layers.append(g)
        }
        let out = dir.appendingPathComponent("out")
        let files = try ArtboardOps.exportFiles(doc, renderer: DocumentRenderer(package: p), to: out)
        #expect(files.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).count == 2)
        doc.slices = ["Head", "head"].map { DocSlice(rect: CGRect(x: 0, y: 0, width: 5, height: 5), name: $0) }
        let web = dir.appendingPathComponent("web")
        let user = SliceOps.numbered(doc).filter { !$0.isAuto }
        _ = try SliceOps.export(user, of: grey(3), doc: doc, documentName: "d", format: .png, quality: 90, to: web)
        #expect(try FileManager.default.contentsOfDirectory(atPath: web.path).count == user.count)
    }
}
