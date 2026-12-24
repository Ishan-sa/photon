import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

struct DocumentFactoryTests {
    let dir = TestImages.dir()

    /// A W×H photo on disk (JPEG unless asked otherwise).
    func photo(_ name: String, _ w: Int, _ h: Int, type: UTType = .jpeg) -> URL {
        let u = dir.appendingPathComponent(name)
        TestImages.write(TestImages.cgImage(w, h) { x, y in (UInt8(x % 256), UInt8(y % 256), 128) }, to: u, type: type)
        return u
    }

    func package(_ name: String = "Doc.photon") -> DocumentPackage { DocumentPackage(directory: dir.appendingPathComponent(name)) }

    // MARK: blank

    @Test func blankWhiteHasLockedBackgroundFill() {
        let doc = DocumentFactory.blank(width: 800, height: 600, ppi: 72, background: .white)
        #expect(doc.canvas == DocCanvas(width: 800, height: 600, ppi: 72))
        #expect(doc.layers.count == 1)
        let bg = doc.layers[0]
        #expect(bg.name == "Background")
        #expect(bg.isBackground)
        #expect(!bg.locks.canMove)
        #expect(bg.content == .fill(FillContent(.solid(RGB(1, 1, 1)))))
    }

    @Test func blankBlackAndColourFillTheBackground() {
        #expect(DocumentFactory.blank(width: 10, height: 10, background: .black).layers[0].content == .fill(FillContent(.solid(RGB(0, 0, 0)))))
        let c = RGB(0.2, 0.4, 0.6)
        let doc = DocumentFactory.blank(width: 10, height: 10, background: .color, color: c, colorSpace: .displayP3)
        #expect(doc.layers[0].content == .fill(FillContent(.solid(c))))
        #expect(doc.canvas.colorSpace == .displayP3)
    }

    @Test func blankTransparentStartsWithAnEmptyLayer() {
        let doc = DocumentFactory.blank(width: 300, height: 200, background: .transparent)
        #expect(doc.layers.count == 1)
        #expect(doc.layers[0].name == "Layer 1")
        #expect(!doc.layers[0].isBackground)
        guard case .paint(let p) = doc.layers[0].content else { Issue.record("not a pixel layer"); return }
        #expect(p.width == 300 && p.height == 200 && p.strokes.isEmpty)
    }

    // MARK: fromPhoto

    @Test func fromPhotoEmbedsThePhotoAsLockedBackground() throws {
        let src = photo("IMG_1.jpg", 120, 80)
        var s = EditSettings()
        s.light.exposure = 0.5
        let p = package()
        let doc = try DocumentFactory.fromPhoto(src, settings: s, into: p)
        #expect(doc.canvas.width == 120 && doc.canvas.height == 80)
        #expect(doc.canvas.colorSpace == .sRGB)            // an sRGB JPEG stays sRGB; RAWs get Display P3
        #expect(doc.source == src.path)
        #expect(doc.layers.count == 1)
        let l = doc.layers[0]
        #expect(l.name == "Background" && l.isBackground && !l.locks.canMove)
        guard case .image(let img) = l.content else { Issue.record("not an image layer"); return }
        #expect(img.settings == s)
        #expect(img.pixelWidth == 120 && img.pixelHeight == 80)
        #expect(img.transform == LayerTransform(x: 60, y: 40))
        #expect(img.originalName == "IMG_1.jpg")
        #expect(img.assetID.hasSuffix(".jpg"))
        // a copy, byte for byte; the photo itself is untouched
        #expect(try Data(contentsOf: p.assetURL(img.assetID)) == Data(contentsOf: src))
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    /// File ▸ Open keeps a file's own profile, mode and depth, as Photoshop does; Edit in Compose
    /// makes what Settings ▸ External Editing says, as Lightroom does.
    @Test func openedFilesKeepTheirProfileModeAndDepth() throws {
        func write(_ name: String, _ space: CGColorSpace, _ bits: Int, _ info: UInt32) throws -> URL {
            let u = dir.appendingPathComponent(name)
            let c = try #require(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info))
            try DocumentPackage.writePNG(try #require(c.makeImage()), to: u)
            return u
        }
        let none = CGImageAlphaInfo.none.rawValue, skip = CGImageAlphaInfo.noneSkipLast.rawValue, little = CGBitmapInfo.byteOrder16Little.rawValue
        let files = try [
            (photo("plain.jpg", 20, 10), "RGB/8", DocColorSpace.sRGB),
            (write("adobe16.png", DocColorSpace.adobeRGB.cgSpace, 16, skip | little), "RGB/16", .adobeRGB),
            (write("grey8.png", DocColorSpace.grayGamma22.fileSpace, 8, none), "Gray/8", .grayGamma22),
            (write("grey16.png", DocColorSpace.grayGamma22.fileSpace, 16, none | little), "Gray/16", .grayGamma22),
        ]
        for (i, (url, mode, space)) in files.enumerated() {
            let own = try DocumentFactory.fromPhoto(url, settings: EditSettings(), into: package("o\(i).photon"), editing: .lightroomDefault, opened: true).canvas
            #expect(own.modeLabel == mode && own.colorSpace == space, "\(url.lastPathComponent): \(own.modeLabel), \(own.colorSpace)")
            let edited = try DocumentFactory.fromPhoto(url, settings: EditSettings(), into: package("e\(i).photon"), editing: .lightroomDefault).canvas
            #expect(edited.modeLabel == "RGB/16" && edited.colorSpace == .proPhotoRGB)
        }
    }

    @Test func fromPhotoIsTheCroppedOutputSize() throws {
        let src = photo("IMG_2.jpg", 200, 100)
        var s = EditSettings()
        s.crop.x = 0.25; s.crop.w = 0.5; s.crop.h = 0.5
        let doc = try DocumentFactory.fromPhoto(src, settings: s, into: package())
        #expect(doc.canvas.width == 100 && doc.canvas.height == 50)
        guard case .image(let img) = doc.layers[0].content else { Issue.record("not an image layer"); return }
        #expect(img.pixelWidth == 100 && img.pixelHeight == 50)
    }

    @Test func fromPhotoCopiesItsRemoveFills() throws {
        let src = photo("IMG_3.jpg", 64, 64)
        let fillFolder = FillStore.folder(for: src)
        try FileManager.default.createDirectory(at: fillFolder, withIntermediateDirectories: true)
        TestImages.write(TestImages.cgImage(8, 8) { _, _ in (255, 0, 0) }, to: fillFolder.appendingPathComponent("FILL-A.png"))
        var s = EditSettings()
        s.layers = [Layer(.retouch(Retouch(strokes: [], fills: [
            FillPatch(file: "FILL-A.png", x: 0.1, y: 0.1, w: 0.2, h: 0.2, engine: "content-aware"),
            FillPatch(file: "MISSING.png", x: 0.5, y: 0.5, w: 0.1, h: 0.1, engine: "content-aware"),
        ])))]
        let p = package()
        let doc = try DocumentFactory.fromPhoto(src, settings: s, into: p)
        #expect(FileManager.default.fileExists(atPath: p.assetURL("FILL-A.png").path))
        #expect(!FileManager.default.fileExists(atPath: p.assetURL("MISSING.png").path))
        // the package keeps them on save (garbage collection sees them as used)
        #expect(doc.referencedFiles.contains("FILL-A.png"))
        try p.write(doc)
        p.collectGarbage(keeping: doc)
        #expect(FileManager.default.fileExists(atPath: p.assetURL("FILL-A.png").path))
    }

    @Test func fromPhotoRejectsNonPhotos() {
        let txt = dir.appendingPathComponent("notes.txt")
        try? Data("hi".utf8).write(to: txt)
        #expect(throws: DocumentError.self) { try DocumentFactory.fromPhoto(txt, settings: EditSettings(), into: package()) }
    }

    // MARK: image layers

    @Test func placedFileFitsInsideTheCanvasCentred() throws {
        let canvas = DocCanvas(width: 100, height: 100)
        let big = photo("wide.png", 400, 200, type: .png)
        let l = try DocumentFactory.imageLayer(for: big, canvas: canvas, into: package())
        #expect(l.name == "wide")
        guard case .image(let img) = l.content else { Issue.record("not an image layer"); return }
        #expect(img.pixelWidth == 400 && img.pixelHeight == 200)
        #expect(img.transform == LayerTransform(x: 50, y: 50, scaleX: 0.25, scaleY: 0.25))
        let b = img.transform.bounds(content: img.contentSize)
        #expect(abs(b.minX) < 1e-9 && abs(b.maxX - 100) < 1e-9 && abs(b.minY - 25) < 1e-9 && abs(b.maxY - 75) < 1e-9)
    }

    @Test func smallPlacedFileIsNotEnlarged() throws {
        let canvas = DocCanvas(width: 1000, height: 800)
        let small = photo("small.jpg", 50, 40)
        let l = try DocumentFactory.imageLayer(for: small, canvas: canvas, into: package())
        guard case .image(let img) = l.content else { Issue.record("not an image layer"); return }
        #expect(img.transform == LayerTransform(x: 500, y: 400))
    }

    @Test func pastedBitmapIsAnEmbeddedPNGAtTheCentre() throws {
        let p = package()
        let cg = TestImages.cgImage(30, 20) { _, _ in (0, 255, 0) }
        let canvas = DocCanvas(width: 200, height: 100)
        let l = try DocumentFactory.imageLayer(for: cg, name: "Layer 1", canvas: canvas, into: p)
        #expect(l.name == "Layer 1")
        guard case .image(let img) = l.content else { Issue.record("not an image layer"); return }
        #expect(img.assetID.hasSuffix(".png"))
        #expect(img.pixelWidth == 30 && img.pixelHeight == 20)
        #expect(img.transform == LayerTransform(x: 100, y: 50))
        #expect(FileManager.default.fileExists(atPath: p.assetURL(img.assetID).path))
        let at = try DocumentFactory.imageLayer(for: cg, name: "Layer 2", canvas: canvas, into: p, center: CGPoint(x: 10, y: 20))
        #expect(at.content.transform == LayerTransform(x: 10, y: 20))
    }

    // MARK: where documents go

    @Test func documentURLBesideThePhotoNeverTakesAnExistingName() throws {
        let src = photo("IMG_9.jpg", 10, 10)
        let first = DocumentFactory.documentURL(besides: src)
        #expect(first.lastPathComponent == "IMG_9.photon")
        #expect(first.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        #expect(DocumentFactory.documentURL(besides: src).lastPathComponent == "IMG_9-2.photon")
        // a virtual copy's document goes beside its master photo
        #expect(DocumentFactory.documentURL(besides: VirtualCopy.id(for: src, index: 1)).lastPathComponent == "IMG_9-2.photon")
    }

    // MARK: save and reopen

    @Test func savedDocumentReopensTheSame() throws {
        let src = photo("IMG_5.jpg", 90, 60)
        let p = package("IMG_5.photon")
        var doc = try DocumentFactory.fromPhoto(src, settings: EditSettings(), into: p)
        let placed = try DocumentFactory.imageLayer(for: photo("logo.png", 20, 20, type: .png), canvas: doc.canvas, into: p)
        doc.insert(placed, above: doc.layers[0].id)
        let preview = TestImages.cgImage(9, 6) { _, _ in (10, 20, 30) }
        try p.write(doc, preview: preview)
        #expect(FileManager.default.fileExists(atPath: p.previewURL.path))

        let back = try DocumentPackage.open(p.directory).read()
        #expect(back == doc)
        #expect(back.layers.map(\.name) == ["Background", "logo"])
        #expect(DocumentPackage.isDocument(p.directory))

        // Save As copies every asset and leaves a working document there
        let copyURL = dir.appendingPathComponent("Copy.photon")
        let copy = try p.saveAs(to: copyURL, doc)
        #expect(try copy.read() == doc)
        for f in doc.referencedFiles { #expect(FileManager.default.fileExists(atPath: copy.assetURL(f).path)) }
    }

    @Test func savingDropsAssetsNothingUses() throws {
        let p = package()
        let canvas = DocCanvas(width: 50, height: 50)
        let keep = try DocumentFactory.imageLayer(for: photo("a.png", 10, 10, type: .png), canvas: canvas, into: p)
        let drop = try DocumentFactory.imageLayer(for: photo("b.png", 10, 10, type: .png), canvas: canvas, into: p)
        let doc = PhotonDocument(canvas: canvas, layers: [keep])
        let copy = try p.saveAs(to: dir.appendingPathComponent("Clean.photon"), doc)
        guard case .image(let k) = keep.content, case .image(let d) = drop.content else { Issue.record("not image layers"); return }
        #expect(FileManager.default.fileExists(atPath: copy.assetURL(k.assetID).path))
        #expect(!FileManager.default.fileExists(atPath: copy.assetURL(d.assetID).path))
    }
}

struct DocumentScanTests {
    @Test func scannerSkipsDocumentsAndNeverListsTheirAssets() throws {
        let dir = TestImages.dir()
        let src = dir.appendingPathComponent("IMG_1.jpg")
        TestImages.write(TestImages.cgImage(16, 16) { _, _ in (1, 2, 3) }, to: src, type: .jpeg)
        let p = DocumentPackage(directory: DocumentFactory.documentURL(besides: src))
        let doc = try DocumentFactory.fromPhoto(src, settings: EditSettings(), into: p)
        try p.write(doc)
        // a `.photon` that only looks like a photo by name must be skipped too
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("odd.jpg.photon"), withIntermediateDirectories: true)

        let items = try PhotoScanner.scan(dir, virtualCopies: true)
        #expect(items.map(\.master.lastPathComponent) == ["IMG_1.jpg"])
        // nothing inside a package is ever a photo, even when its folders are scanned directly
        #expect(try PhotoScanner.scan(p.assetsDirectory).isEmpty)
        #expect(PhotoScanner.isInsidePackage(p.assetsDirectory))
        #expect(!PhotoScanner.isInsidePackage(dir))

        // the filmstrip's list: real documents only (with a document.json), and where they came from
        let docs = PhotoScanner.documents(in: dir)
        #expect(docs.map(\.lastPathComponent) == ["IMG_1.photon"])
        #expect(PhotoScanner.documentSource(docs[0]) == src.path)
    }
}
