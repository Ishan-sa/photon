import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// File ▸ File Info, Layer ▸ Quick Export and Export As, File ▸ Open as Smart Object.
struct FileInfoTests {
    let folder: URL
    let package: DocumentPackage
    var renderer: DocumentRenderer { DocumentRenderer(package: package) }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("photon-fileinfo-\(UUID().uuidString)")
        package = DocumentPackage(directory: folder.appendingPathComponent("d.photon"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try package.ensureFolders()
    }

    static var full: FileInfo {
        var i = FileInfo()
        for f in FileInfo.Field.allCases { i[f] = "\(f.rawValue) <1> & “é”" }
        i[.dateCreated] = "2026-03-04"
        i.keywords = ["kitchen", "sea view"]; i.rating = 4; i.copyrightStatus = .copyrighted
        return i
    }

    private func box(_ r: CGRect, _ name: String, _ c: RGB = RGB(0.8, 0.2, 0.2)) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(c)), transform: LayerTransform(x: r.midX, y: r.midY))), name: name)
    }
    private func file(_ u: URL) throws -> (info: FileInfo, props: [CFString: Any], size: CGSize) {
        let s = try #require(CGImageSourceCreateWithURL(u as CFURL, nil))
        let p = try #require(CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])
        let m = CGImageSourceCopyMetadataAtIndex(s, 0, nil)
        return (m.map(FileInfo.init(xmp:)) ?? FileInfo(), p, CGSize(width: p[kCGImagePropertyPixelWidth] as? Int ?? 0, height: p[kCGImagePropertyPixelHeight] as? Int ?? 0))
    }

    @Test func packetHoldsAllOfIt() throws {
        #expect(FileInfo(packet: Self.full.packet()) == Self.full)
        #expect(FileInfo(packet: FileInfo().packet())?.isEmpty != false)
        var pd = FileInfo(); pd.copyrightStatus = .publicDomain; pd[.title] = "a\u{1}b"
        let back = try #require(FileInfo(packet: pd.packet()))
        #expect(back.copyrightStatus == .publicDomain && back[.title] == "ab")
    }

    @Test func staysInTheDocument() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 20, height: 20), layers: [box(CGRect(x: 2, y: 2, width: 9, height: 9), "A")])
        d.fileInfo = Self.full
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d)).fileInfo == Self.full)
    }

    @Test(arguments: [ExportOptions.Format.jpeg, .png, .tiff, .heic]) func goesIntoExports(_ f: ExportOptions.Format) throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 64, height: 48), layers: [box(CGRect(x: 0, y: 0, width: 64, height: 48), "A")])
        d.fileInfo = Self.full
        var o = ExportOptions(); o.format = f
        let u = folder.appendingPathComponent("a." + f.fileExtension)
        try DocExporter.write(d, renderer: renderer, options: o, to: u)
        let got = try file(u)
        for x in FileInfo.Field.allCases where x != .dateCreated { #expect(got.info[x] == Self.full[x], "\(f) \(x)") }
        #expect(got.info.keywords == Self.full.keywords && got.info.rating == 4 && got.info.copyrightStatus == .copyrighted, "\(f)")
        #expect(got.info[.dateCreated].hasPrefix("2026-03-04"), "\(got.info[.dateCreated])")
        d.fileInfo = nil
        try DocExporter.write(d, renderer: renderer, options: o, to: u)
        #expect(try file(u).info.isEmpty)
    }

    @Test func goesThroughAPSD() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 40, height: 30), layers: [box(CGRect(x: 4, y: 4, width: 20, height: 20), "A")])
        d.fileInfo = Self.full
        let u = folder.appendingPathComponent("a.psd")
        _ = try PSDExport.write(d, renderer: renderer, to: u)
        let p = DocumentPackage(directory: folder.appendingPathComponent("back.photon"))
        try p.ensureFolders()
        #expect(try PSDImport.read(u, into: p).document.fileInfo == Self.full)
    }

    @Test func startsWithThePhotos() throws {
        let u = folder.appendingPathComponent("photo.jpg")
        var d = PhotonDocument(canvas: DocCanvas(width: 64, height: 48), layers: [box(CGRect(x: 0, y: 0, width: 64, height: 48), "A")])
        d.fileInfo = Self.full
        var o = ExportOptions(); o.format = .jpeg
        try DocExporter.write(d, renderer: renderer, options: o, to: u)
        let made = try DocumentFactory.fromPhoto(u, settings: EditSettings(), into: package)
        #expect(made.fileInfo?[.title] == Self.full[.title] && made.fileInfo?[.email] == Self.full[.email] && made.fileInfo?.rating == 4)
    }

    // MARK: layers as files

    @Test func layersAreCutToWhatShows() throws {
        var a = box(CGRect(x: 10, y: 20, width: 30, height: 16), "Logo / 1")
        a.visible = false; a.blend = .multiply
        let over = box(CGRect(x: 80, y: 40, width: 50, height: 30), "Over")                     // hangs over the canvas
        let twin = box(CGRect(x: 0, y: 0, width: 12, height: 12), "Over")
        let empty = DocLayer(.paint(PaintContent(width: 100, height: 60, transform: LayerTransform(x: 50, y: 30))), name: "Empty")
        let d = PhotonDocument(canvas: DocCanvas(width: 100, height: 60), layers: [box(CGRect(x: 0, y: 0, width: 100, height: 60), "Back"), a, over, twin, empty])
        #expect(!LayerExport.can(empty.id, in: d) && LayerExport.can(a.id, in: d))
        var o = ExportOptions(); o.format = .png
        let out = folder.appendingPathComponent("out")
        let made = try LayerExport.files([a.id, over.id, empty.id, twin.id], of: d, renderer: renderer, options: o, to: out)
        #expect(made.map(\.size) == [CGSize(width: 30, height: 16), CGSize(width: 50, height: 30), CGSize(width: 12, height: 12)])
        #expect(made[0].url.lastPathComponent == "Logo - 1.png" && Set(made.map(\.url)).count == 3)
        let again = try LayerExport.files([a.id], of: d, renderer: renderer, options: o, to: out)
        #expect(again[0].url.lastPathComponent == "Logo - 1 2.png")                              // the first is kept
        #expect(throws: (any Error).self) { try LayerExport.files([empty.id], of: d, renderer: renderer, options: o, to: out) }
        #expect(FileManager.default.fileExists(atPath: made[0].url.path))
    }

    @Test func effectsAndMasksCome() throws {
        var a = box(CGRect(x: 30, y: 20, width: 40, height: 20), "A")
        var st = StyleStroke(); st.width = 5
        a.styles = [.stroke(st)]
        let d = PhotonDocument(canvas: DocCanvas(width: 100, height: 60), layers: [a])
        let alone = try #require(LayerExport.document(for: a.id, in: d, renderer: renderer))
        #expect(alone.size == CGSize(width: 50, height: 30), "\(alone.size)")
    }

    // MARK: smart objects

    @Test func opensAsASmartObject() throws {
        let u = folder.appendingPathComponent("Plan.jpg")
        var o = ExportOptions(); o.format = .jpeg
        try DocExporter.write(PhotonDocument(canvas: DocCanvas(width: 64, height: 48), layers: [box(CGRect(x: 0, y: 0, width: 64, height: 48), "A")]), renderer: renderer, options: o, to: u)
        let d = try DocumentFactory.openedAsSmartObject(u, settings: EditSettings(), into: package)
        #expect(d.size == CGSize(width: 64, height: 48) && d.layers.count == 1 && d.source == nil)
        #expect(d.layers[0].name == "Plan" && !d.layers[0].isBackground && d.layers[0].locks == LayerLocks() && d.layers[0].kindLabel == "Smart Object")

        let psd = folder.appendingPathComponent("Card.psd")
        _ = try PSDExport.write(PhotonDocument(canvas: DocCanvas(width: 90, height: 50, ppi: 144), layers: [box(CGRect(x: 0, y: 0, width: 9, height: 9), "A")]), renderer: renderer, to: psd)
        let c = try DocumentFactory.openedAsSmartObject(psd, settings: EditSettings(), into: package)
        #expect(c.size == CGSize(width: 90, height: 50) && abs(c.canvas.ppi - 144) < 0.01 && c.layers.count == 1 && c.layers[0].name == "Card")
        guard case .image(let i) = c.layers[0].content else { Issue.record("not a smart object"); return }
        #expect(i.transform.scaleX == 1 && i.transform.x == 45 && i.transform.y == 25)
    }
}
