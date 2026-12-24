import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// CMYK files brought into a CMYK document, and tools whose engine makes new pixels: inks nobody asked
/// to change stay as they are, to the last level.
struct InkPlacedTests {
    typealias T = InkDocumentTests

    /// Answers with red, whatever it is asked: a cloud model's or LaMa's place.
    struct RedEngine: InpaintEngine {
        let id = "red", name = "Red", acceptsPrompt = false, needsExactSize = false
        let workingSize = 512
        func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
            CAImage(width: image.width, height: image.height, rgb: (0..<(image.width * image.height)).flatMap { _ in [Float(0.9), 0.1, 0.1] }).cgImage()!
        }
    }

    /// Every pixel its own mix of inks (or L, a and b).
    static func busy(_ w: Int = 120, _ h: Int = 80, bits: Int, lab: Bool = false) throws -> (PhotonDocument, DocumentPackage) {
        var (d, package) = try T.document(w, h, bits: bits)
        if lab { d.canvas.colorSpace = .lab }
        func ink(_ i: Int, _ c: Int) -> Int {
            let x = i % w, y = i / w
            let v = switch c {
            case 0: (x * 7 + y * 3) % 90 + 40
            case 1: (x * 5 + y * 11) % 60 + 90
            case 2: (x * 3 + y * 5) % 50 + 100
            default: (x * 13 + y * 7) % 120
            }
            return v * 257
        }
        let made = InkBitmap.make(w, h, bits: bits, ink: ink, lab: lab)
        let b = try #require(made)
        d.layers = [DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: d.canvas), bitmapAssetID: try package.addAsset(ink: b))), name: "Busy")]
        return (d, package)
    }

    static func numbers(_ d: PhotonDocument, _ r: DocumentRenderer) throws -> [UInt16] {
        let b = try #require(r.ink(d).bitmap(bits: 16))
        return try #require(InkBitmap.words(b.cmy)) + (d.canvas.isLab ? [] : try #require(InkBitmap.words(b.k)))
    }

    /// The most any number outside `hole` moved, in levels of 255, and how many inside did.
    static func moved(_ a: [UInt16], _ b: [UInt16], w: Int, h: Int, hole: CGRect) -> (outside: Double, inside: Int) {
        var most = 0.0, n = 0
        for i in 0..<(a.count / 4) {
            let p = i % (w * h), off = (0..<4).map { abs(Double(a[i * 4 + $0]) - Double(b[i * 4 + $0])) / 257 }.max()!
            if hole.contains(CGPoint(x: Double(p % w) + 0.5, y: Double(p / w) + 0.5)) { if off > 2 { n += 1 } } else { most = max(most, off) }
        }
        return (most, n)
    }

    @Test(arguments: [(8, false), (16, false), (8, true)]) func newPixelsStayInTheHole(_ bits: Int, _ lab: Bool) async throws {
        let (d, package) = try Self.busy(bits: bits, lab: lab)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let r = DocumentRenderer(package: package), before = try Self.numbers(d, r), f = d.canvas.pixelFormat
        // an 8-bit document is put together in half floats, an eighth of a step apart in the lights
        let same = bits == 8 ? 0.2 : 0.02
        let hole = CGRect(x: 40, y: 25, width: 40, height: 30)
        // Remove, with an engine that draws
        var removed = d
        let stroke = BrushStroke(points: [CurvePoint(60.0 / 120, 40.0 / 80)], size: 24.0 / 120, hardness: 1)
        let fill = try await package.removeFill(engine: RedEngine(), composite: r.render(d, scale: 1), strokes: [stroke], prompt: nil, format: f)
        removed.layers.append(DocLayer(.adjustment(.retouch(Retouch(strokes: [], fills: [fill])))))
        let a = Self.moved(before, try Self.numbers(removed, r), w: 120, h: 80, hole: hole.insetBy(dx: -6, dy: -6))
        #expect(a.outside < same && a.inside > 300, "Remove: \(a)")
        // Content-Aware Fill with it, and the built-in one, into the layer and onto a new one
        let sel = DocumentSelection.rect(hole, canvas: d.size)
        let mask = ContentAwareDocument.selectionImage(sel, doc: d, package: package)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let plan = try ContentAwareFillOp.plan(selection: mask, canvas: d.size, settings: ContentAwareFillSettings(), maxEdge: 4096, composite: comp, format: f)
        for engine in [RedEngine(), nil] as [InpaintEngine?] {
            for out in [ContentAwareFillSettings.Output.currentLayer, .newLayer] {
                var x = d
                let patch = try await ContentAwareFillOp.fill(plan, composite: comp, settings: ContentAwareFillSettings(), engine: engine, format: f).patch
                _ = try ContentAwareDocument.applyFill(patch, selection: sel, output: out, active: d.layers[0].id, in: &x, renderer: r)
                let m = Self.moved(before, try Self.numbers(x, r), w: 120, h: 80, hole: hole)
                #expect(m.outside < same && m.inside > 300, "\(engine?.name ?? "Content-Aware") \(out): \(m)")
            }
        }
    }

    @Test func redEyeChangesThePupilAlone() throws {
        var (d, package) = try Self.busy(bits: 8)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let inks = [13 * 257, 65535, 230 * 257, 25 * 257]
        func round(_ i: Int) -> Int { hypot(Double(i % 16) - 7.5, Double(i / 16) - 7.5) < 7.5 ? 65535 : 0 }
        let made = InkBitmap.make(16, 16, bits: 8, ink: { inks[$1] }, alpha: round)
        let dot = try #require(made)
        let red = DocLayer(.paint(PaintContent(width: 16, height: 16, transform: LayerTransform(x: 60, y: 40), bitmapAssetID: try package.addAsset(ink: dot))), name: "Pupil")
        d.layers.append(red)
        let r = DocumentRenderer(package: package), before = try Self.numbers(d, r)
        let patch = try ContentAwareTools.redEye(at: CGPoint(x: 60, y: 40), pupilSize: 50, darken: 50, in: d, active: red.id, renderer: r)
        _ = try ContentAwareDocument.addRetouchPatch(patch, engine: "red-eye", active: red.id, in: &d, package: package)
        let m = Self.moved(before, try Self.numbers(d, r), w: 120, h: 80, hole: CGRect(x: 48, y: 28, width: 24, height: 24))
        #expect(m.outside < 0.2 && m.inside > 60, "\(m)")
    }

    // MARK: Placed files

    /// The black half of a picture, K alone; the other half paper.
    static func write(_ u: URL, _ space: CGColorSpace, orientation: Int = 1, jpeg: Bool = false) throws {
        let w = 60, h = 40
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<(w / 2) { px[(y * w + x) * 4 + 3] = 255 } }
        let cg = try #require(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!,
                                      decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let dst = try #require(CGImageDestinationCreateWithURL(u as CFURL, (jpeg ? UTType.jpeg : .tiff).identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, cg, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        try #require(CGImageDestinationFinalize(dst))
    }

    /// The Mac's profile under another name: another profile, with the same tables.
    static func otherProfile() throws -> InkProfile {
        var icc = try Data(contentsOf: InkProfile.systemURL)
        let at = try #require(icc.range(of: Data("CMYK Profile".utf8)))
        icc.replaceSubrange(at, with: Data("CMYK Another".utf8))
        return try #require(InkProfile.register(icc))
    }

    @Test func placedFilesKeepTheirInks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("placed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let other = try Self.otherProfile()
        #expect(other.id != InkProfile.generic.id)
        // black where the file's left half ends up, white across from it
        let files: [(String, CGColorSpace, Int, Bool, CGPoint, CGPoint, Bool)] = [
            ("same.tif", InkProfile.generic.cgSpace, 1, false, CGPoint(x: 40, y: 40), CGPoint(x: 80, y: 40), true),
            ("same.jpg", InkProfile.generic.cgSpace, 1, true, CGPoint(x: 40, y: 40), CGPoint(x: 80, y: 40), true),
            ("untagged.tif", CGColorSpaceCreateDeviceCMYK(), 1, false, CGPoint(x: 40, y: 40), CGPoint(x: 80, y: 40), true),
            ("turned.tif", InkProfile.generic.cgSpace, 6, false, CGPoint(x: 60, y: 25), CGPoint(x: 60, y: 55), true),
            ("other.tif", other.cgSpace, 1, false, CGPoint(x: 40, y: 40), CGPoint(x: 80, y: 40), false),
        ]
        for (name, space, turn, jpeg, dark, light, keeps) in files {
            let u = folder.appendingPathComponent(name)
            try Self.write(u, space, orientation: turn, jpeg: jpeg)
            for linked in [false, true] {
                var (d, package) = try T.document(120, 80)
                defer { try? FileManager.default.removeItem(at: package.directory) }
                d.layers = [T.solid(.none), linked ? try LinkedAssets.linkedLayer(for: u, canvas: d.canvas) : try DocumentFactory.imageLayer(for: u, canvas: d.canvas, into: package)]
                let r = DocumentRenderer(package: package)
                let a = T.inks(d, r, Int(dark.x), Int(dark.y)), b = T.inks(d, r, Int(light.x), Int(light.y))
                if keeps {
                    #expect(T.near(a, [0, 0, 0, 100, 100]) && T.near(b, [0, 0, 0, 0, 100]), "\(name) linked \(linked): \(a) \(b)")
                } else {
                    #expect(a[0] > 20 && a[3] > 30 && T.near(b, [0, 0, 0, 0, 100], 1), "\(name) linked \(linked), converted: \(a) \(b)")
                }
            }
        }
    }

    /// Unused files are cleared away; a K plane or a pattern's inks whose bitmap a kept copy of the
    /// document still names are not.
    @Test func clearingUpKeepsPlanesThatAreNeeded() throws {
        let (d, package) = try Self.busy(bits: 8)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        try package.write(d)
        let names = try FileManager.default.contentsOfDirectory(atPath: package.assetsDirectory.path)
        #expect(names.contains { $0.hasSuffix(".k.png") })
        try FileManager.default.copyItem(at: package.directory.appendingPathComponent("document.json"), to: package.directory.appendingPathComponent("document.json.bak1"))
        var empty = d
        empty.layers = []
        package.collectGarbage(keeping: empty)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: package.assetsDirectory.path)).isSuperset(of: names))
        try FileManager.default.removeItem(at: package.directory.appendingPathComponent("document.json.bak1"))
        package.collectGarbage(keeping: empty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: package.assetsDirectory.path).allSatisfy { !names.contains($0) || DocumentPackage.isProfileFile($0) })
    }

    @Test func aPatternKeepsItsInks() throws {
        var (d, package) = try T.document(120, 80)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let made = InkBitmap.make(10, 10, bits: 8, ink: { i, c in c == 3 && i % 10 < 5 ? 65535 : 0 })
        let tile = try #require(made)
        let name = try package.addPattern(tile: try #require(tile.look(.generic)), id: "ink-test")
        let p = PatternFill(patternID: "ink-test", name: "Ink", assetID: name)
        d.layers = [T.solid(.none), DocLayer(.fill(FillContent(.pattern(p))))]
        let v = T.all(d, DocumentRenderer(package: package))
        var most = [UInt16](repeating: 0, count: 5)
        for (i, x) in v.enumerated() { most[i % 5] = max(most[i % 5], x) }
        #expect(most[0] <= 1 && most[1] <= 1 && most[2] <= 1 && most[3] > 65000, "\(most)")
        #expect(DocumentPackage.companions(of: name).filter { FileManager.default.fileExists(atPath: package.assetURL($0).path) }.count == 2)
    }

    /// Modes a Lab document doesn't have, and filters that are about tone, there.
    @Test func labKeepsAAndB() throws {
        let w = 120, h = 80
        for kind in [SmartFilterKind.shadowsHighlights, .reduceNoise] {
            var (d, package) = try T.document(w, h)
            defer { try? FileManager.default.removeItem(at: package.directory) }
            d.canvas.colorSpace = .lab
            func ink(_ i: Int, _ c: Int) -> Int { 65535 - (c == 0 ? i % w * 2 : c == 1 ? 28 : 188) * 257 }
            let made = InkBitmap.make(w, h, bits: 8, ink: ink, lab: true)
            let b = try #require(made)
            d.layers = [DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: d.canvas), bitmapAssetID: try package.addAsset(ink: b))), name: "Ramp")]
            let r = DocumentRenderer(package: package), before = try Self.numbers(d, r)
            d.layers[0].filters = [SmartFilter(kind)]
            let after = try Self.numbers(d, r)
            var ab = 0.0, l = 0.0
            for i in 0..<(w * h) {
                l = max(l, abs(Double(before[i * 4]) - Double(after[i * 4])) / 257)
                for c in 1...2 { ab = max(ab, abs(Double(before[i * 4 + c]) - Double(after[i * 4 + c])) / 257) }
            }
            #expect(ab < 0.6 && l > (kind == .shadowsHighlights ? 5 : 0), "\(kind): a and b by \(ab), Lightness by \(l)")
        }
    }
}
