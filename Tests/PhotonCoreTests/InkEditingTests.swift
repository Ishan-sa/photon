import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Black type in a CMYK document is one ink after every command that rewrites pixels.
struct InkEditingTests {
    typealias T = InkDocumentTests

    /// "HHH" in 100% K, as pixels, over white paper.
    static func typed(_ bits: Int = 8) throws -> (PhotonDocument, DocumentPackage, UUID) {
        var (d, package) = try T.document(120, 80, bits: bits)
        let t = TextContent(runs: [{ var r = TextRun("HHH"); r.font = "Helvetica-Bold"; r.size = 50; r.color = T.black; return r }()], transform: LayerTransform(x: 60, y: 40))
        d.layers = [T.solid(.none), DocLayer(.text(t), name: "Type")]
        let id = d.layers[1].id
        try LayerRasterize.content(id, in: &d, renderer: DocumentRenderer(package: package))
        return (d, package, id)
    }

    static func most(_ d: PhotonDocument, _ package: DocumentPackage) -> [UInt16] {
        var most = [UInt16](repeating: 0, count: 5)
        for (i, v) in T.all(d, DocumentRenderer(package: package)).enumerated() { most[i % 5] = max(most[i % 5], v) }
        return most
    }

    @Test(arguments: T.formats) func blackStaysOneInk(_ bits: Int) throws {
        let commands: [(String, (inout PhotonDocument, DocumentPackage, UUID) throws -> Void)] = [
            ("nothing", { _, _, _ in }),
            ("rotate", { d, _, _ in d = DocumentOps.rotateCanvas(d, quarterTurns: 1) }),
            ("image size", { d, _, _ in d = DocumentOps.resizeImage(d, width: 90, height: 60) }),
            ("crop", { d, _, _ in d = DocumentOps.crop(d, to: CGRect(x: 10, y: 10, width: 100, height: 60), angle: 7) }),
            ("transform, rasterized", { d, p, id in
                d.update(id) { l in if case .paint(var c) = l.content { c.transform.scaleX = 1.3; c.transform.rotation = 20; l.content = .paint(c) } }
                _ = try DocumentLayerOps.mergeVisible(in: &d, renderer: DocumentRenderer(package: p))
            }),
            ("merge visible", { d, p, _ in _ = try DocumentLayerOps.mergeVisible(in: &d, renderer: DocumentRenderer(package: p)) }),
            ("flatten", { d, p, _ in _ = try DocumentLayerOps.flatten(in: &d, renderer: DocumentRenderer(package: p)) }),
            ("8 and 16 bits", { d, p, _ in
                try DocumentMode.setBitDepth(&d, to: d.canvas.bitDepth == 8 ? 16 : 8, dither: true, package: p)
            }),
            ("moved pixels", { d, p, id in
                let sel = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 60, height: 80), canvas: d.size), r = DocumentRenderer(package: p)
                let lift = try DocumentPixelMove.lift(id, selection: sel, rest: .cut, in: d, renderer: r, package: p)
                _ = try DocumentPixelMove.place(lift, target: id, offset: CGPoint(x: 3, y: 5), in: &d, package: p)
            }),
            ("Gaussian Blur", { d, _, id in d.update(id) { $0.filters = [SmartFilter(.gaussianBlur, ["radius": 0.4])] } }),
            ("drop shadow in black", { d, _, id in
                var s = StyleShadow(); s.color = T.black; s.blend = .multiply
                d.update(id) { $0.styles = [.dropShadow(s)] }
            }),
        ]
        for (name, run) in commands {
            var (d, package, id) = try Self.typed(bits)
            defer { try? FileManager.default.removeItem(at: package.directory) }
            try run(&d, package, id)
            try package.write(d)
            let again = DocumentPackage(directory: package.directory), m = Self.most(try again.read(), again)
            #expect(max(m[0], m[1], m[2]) <= (name == "Gaussian Blur" ? 40 : 1) && m[3] > (name == "Gaussian Blur" ? 60000 : 65400), "\(name): most C M Y K \(m)")
        }
    }

    /// Copy takes the inks along.
    @Test func copiesInks() throws {
        let (d, package, id) = try Self.typed()
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let sel = DocumentSelection.rect(CGRect(x: 20, y: 10, width: 80, height: 60), canvas: d.size)
        let p = try #require(DocumentClipboard.pixels(d, layer: id, selection: sel, renderer: DocumentRenderer(package: package)))
        #expect(p.rect == CGRect(x: 20, y: 10, width: 80, height: 60))
        let k = try #require(p.image.carriedInk).cmyk(bits: 8, alpha: true)!
        var m = [UInt16](repeating: 0, count: 5)
        for (i, v) in k.enumerated() { m[i % 5] = max(m[i % 5], v) }
        #expect(m[0] == 0 && m[1] == 0 && m[2] == 0 && m[3] == 65535 && m[4] == 65535, "\(m)")
    }

    // MARK: Info

    @Test func infoReadsTheInks() throws {
        var (d, package) = try T.document()
        d.layers = [T.solid(Ink(0.6, 0.4, 0.3, 1))]
        let s = try #require(DocInfo.sample(d, renderer: DocumentRenderer(package: package), at: CGPoint(x: 10, y: 10), size: 5)), i = try #require(s.ink)
        #expect(T.near(i.values.map { $0 * 100 }, [60, 40, 30, 100]) && s.r < 0.1, "\(s)")
        d.canvas.colorSpace = .sRGB
        d.layers = [DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))))]
        let red = try #require(DocInfo.sample(d, renderer: DocumentRenderer(package: package), at: CGPoint(x: 10, y: 10), size: 5))
        #expect(red.ink == nil && abs(red.r - 1) < 0.001)
    }

    // MARK: Channels

    /// Split Channels and Merge Channels give the document back.
    @Test(arguments: T.formats) func splitsAndMerges(_ bits: Int) throws {
        var (d, package) = try T.document(bits: bits)
        d.layers = [T.solid(Ink(0.2, 0.4, 0.6, 0.8))]
        _ = try DocumentLayerOps.flatten(in: &d, renderer: DocumentRenderer(package: package))
        let was = T.all(d, DocumentRenderer(package: package))
        let parts = try ChannelDocuments.split(d, renderer: DocumentRenderer(package: package)) { _ in try T.document().1 }
        #expect(ChannelDocuments.parts(of: d).map(\.name) == ["Cyan", "Magenta", "Yellow", "Black"] && parts.allSatisfy { $0.doc.canvas.isGray })
        let s: [ChannelDocuments.Source] = parts.map { ($0.doc, DocumentRenderer(package: $0.package), "part") }
        let to = try T.document().1
        let back = try ChannelDocuments.merge(cyan: s[0], magenta: s[1], yellow: s[2], black: s[3], into: to)
        let now = T.all(back, DocumentRenderer(package: to))
        #expect(back.canvas.isCMYK && zip(was, now).allSatisfy { abs(Int($0) - Int($1)) <= (bits == 8 ? 257 : 40) }, "\(was.prefix(5)) \(now.prefix(5))")
    }

    /// A layer limited to Black leaves the other inks as they are.
    @Test func oneChannelAlone() throws {
        var (d, package) = try T.document()
        var top = T.solid(Ink(1, 1, 1, 0.7))
        top.blend(only: .black, in: d.canvas.colorSpace)
        d.layers = [T.solid(Ink(0.2, 0.4, 0.6, 0.1)), top]
        let v = T.inks(d, DocumentRenderer(package: package), 5, 5)
        #expect(T.near(Array(v.prefix(4)), [20, 40, 60, 70]), "\(v)")
    }

    /// Auto Tone stretches each ink's own range.
    @Test func autoToneCountsTheInks() throws {
        var (d, package) = try T.document()
        var g = GradientFill()
        let p = InkProfile.generic
        g.stops = [GradientStop(0, p.color(Ink(0.2, 0.2, 0.2, 0.1))), GradientStop(1, p.color(Ink(0.6, 0.6, 0.6, 0.5)))]
        d.layers = [DocLayer(.fill(FillContent(.gradient(g))))]
        let h = try #require(PSAutoLevels.histograms(of: d, renderer: DocumentRenderer(package: package))), l = PSAutoLevels.levels(.tone, h), k = try #require(l.black)
        #expect(abs(k.inBlack - 127) < 6 && abs(k.inWhite - 230) < 6, "\(k)")
        #expect(abs(l.red.inBlack - 102) < 6 && abs(l.red.inWhite - 204) < 6, "\(l.red)")
    }

    // MARK: Gamut

    @Test func gamutWarningMarksWhatInksCantShow() throws {
        let p = InkProfile.generic
        #expect(p.holds(RGB(0.5, 0.5, 0.5)) && p.holds(.white) && !p.holds(RGB(0, 1, 0)) && !p.holds(RGB(0, 0, 1)))
        var (d, package) = try T.document()
        d.canvas.colorSpace = .sRGB
        var s = SoftProofSettings(); s.profile = .cmyk(id: p.id); s.gamutWarning = true; s.warnsOnly = true
        func shown(_ c: RGB) -> [Double] {
            d.layers = [DocLayer(.fill(FillContent(.solid(c))))]
            let img = SoftProof.apply(DocumentRenderer(package: package).render(d, scale: 1), s)
            var px = [Float](repeating: 0, count: 4)
            DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 5, y: 5, width: 1, height: 1), format: .RGBAf, colorSpace: DocColorSpace.sRGB.cgSpace)
            return px.prefix(3).map(Double.init)
        }
        #expect(T.near(shown(RGB(0.5, 0.5, 0.5)), [0.5, 0.5, 0.5], 0.01), "\(shown(RGB(0.5, 0.5, 0.5)))")
        let green = shown(RGB(0, 1, 0)), w = SoftProof.warningColor
        #expect(T.near(green, [w.r, w.g, w.b], 0.05), "\(green)")
    }

    /// Convert to Smart Object: the inks (black's file too) go with the layers, and come back as they were.
    @Test func smartObjectsKeepTheirInks() throws {
        for lab in [false, true] {
            var (d, package) = try InkDocumentTests.document(40, 30, bits: 8)
            defer { try? FileManager.default.removeItem(at: package.directory) }
            if lab { d.canvas.colorSpace = .lab }
            let c = lab ? InkProfile.lab(LabDocumentTests.vivid) : InkProfile.generic.color(Ink(0, 0, 0, 1))
            d.layers = [DocLayer(.fill(FillContent(.solid(c))))]
            let r = DocumentRenderer(package: package)
            let asset = try DocumentLayerOps.renderAsset(d, ids: nil, renderer: r)
            d.layers = [DocLayer(.paint(PaintContent(width: 20, height: 20, transform: LayerTransform(x: 20, y: 15), bitmapAssetID: asset)))]
            let before = r.render(d, scale: 1).carriedInk!
            let id = try #require(try LinkedAssets.convertToSmartObject([d.layers[0].id], in: &d, package: package))
            #expect(d.layer(id) != nil)
            let after = DocumentRenderer(package: package).render(d, scale: 1).carriedInk!
            for (a, b) in [(before.cmy, after.cmy), (before.k, after.k)] {
                let worst = zip(SpotChannelTests.all(a.cropped(to: d.canvasRect)), SpotChannelTests.all(b.cropped(to: d.canvasRect))).map { abs($0 - $1) }.max()!
                #expect(worst < 0.003, "lab \(lab): off by \(worst)")
            }
        }
    }
}
