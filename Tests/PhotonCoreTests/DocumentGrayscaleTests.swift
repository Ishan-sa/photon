import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Image ▸ Mode ▸ Grayscale: grey numbers, converting both ways, and one-channel files.
struct DocumentGrayscaleTests {
    static let grays = [DocPixelFormat(space: .grayGamma22, bits: 8), DocPixelFormat(space: .grayGamma22, bits: 16)]

    /// The document's numbers as stored: 16-bit RGBA in its profile.
    static func stored(_ d: PhotonDocument, _ r: DocumentRenderer) -> [UInt16] {
        let cg = DocumentPixels.cgImage(r.render(d, scale: 1), DocPixelFormat(space: d.canvas.colorSpace, bits: 16))!
        let data = cg.dataProvider!.data! as Data
        return data.withUnsafeBytes { raw in (0..<cg.height).flatMap { y in (0..<(cg.width * 4)).map { raw.loadUnaligned(fromByteOffset: y * cg.bytesPerRow + $0 * 2, as: UInt16.self) } } }
    }

    /// The widest gap between a pixel's channels, 0…1 on the compositor's output.
    static func colour(_ d: PhotonDocument, _ r: DocumentRenderer) -> Double {
        let f = ZooPixels.floats(d, r)
        var most: Float = 0
        for i in stride(from: 0, to: f.count, by: 4) { most = max(most, abs(f[i] - f[i + 1]), abs(f[i + 1] - f[i + 2])) }
        return Double(most)
    }

    // MARK: The profile

    @Test func profilesAreGreyAndKnown() throws {
        for p in DocColorSpace.grays {
            #expect(p.isGray && p.cgSpace.model == .rgb && p.fileSpace.model == .monochrome)
            #expect(DocColorSpace.matching(p.cgSpace) == p)
            #expect(DocColorSpace.matching(icc: p.fileSpace.copyICCData()! as Data) == p)
            #expect(DocColorSpace.parse(p.profileName) == p && DocColorSpace.parse(p.rawValue) == p)
        }
        #expect(DocColorSpace.allCases.allSatisfy { !$0.isGray && CFEqual($0.fileSpace, $0.cgSpace) })
        #expect(DocCanvas(width: 1, height: 1, colorSpace: .grayGamma22).modeLabel == "Gray/8")
        #expect(DocCanvas(width: 1, height: 1, colorSpace: .grayGamma18, bitDepth: 16).modeLabel == "Gray/16")
        #expect(DocCanvas(width: 1, height: 1).modeLabel == "RGB/8")
        let old = try JSONDecoder().decode(DocCanvas.self, from: Data(#"{"width":10,"height":10}"#.utf8))
        #expect(old.colorSpace == .sRGB && !old.isGray)
        let kept = try JSONDecoder().decode(DocCanvas.self, from: JSONEncoder().encode(DocCanvas(width: 3, height: 3, colorSpace: .grayGamma22)))
        #expect(kept.isGray)
    }

    /// The numbers are Core Graphics' own for the same profile, and go both ways.
    @Test func numbersMatchColorSyncs() throws {
        for p in DocColorSpace.grays {
            for c in [RGB(1, 0, 0), RGB(0, 1, 0), RGB(0, 0, 1), RGB(0.5, 0.25, 0.75), .white, .black, RGB(0.2, 0.2, 0.2)] {
                let n = DocumentPixels.documentNumbers(c, in: p)
                #expect(n.r == n.g && n.g == n.b)
                let cg = try #require(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [c.r, c.g, c.b, 1])?
                    .converted(to: p.fileSpace, intent: .relativeColorimetric, options: nil)?.components?.first)
                #expect(abs(n.r - Double(cg)) < 0.004, "\(c) in \(p): \(n.r), \(cg)")
                let back = DocumentPixels.documentNumbers(DocumentPixels.compositorColor(n, from: p), in: p)
                #expect(abs(back.r - n.r) < 1e-6)
            }
        }
        #expect(DocumentPixels.ink(.black, in: .grayGamma22) == 1 && abs(DocumentPixels.ink(.white, in: .grayGamma22)) < 1e-6)
        #expect(DocumentPixels.inkPercent(number: 0.5) == 50 && DocumentPixels.inkPercent(number: 1) == 0)
    }

    // MARK: Drawing

    /// Whatever is drawn in a Grayscale document comes out grey, colour and all in its layers.
    @Test(arguments: grays) func everythingDrawnIsGrey(_ f: DocPixelFormat) throws {
        let zoo = try ComposeZoo(f)
        var bad: [String] = []
        for c in try zoo.all() {
            let r = DocumentRenderer(package: zoo.package)
            let v = Self.colour(c.doc, r)
            if v > 0.0005 { bad.append("\(c.name): \(v)") }
            let px = Self.stored(c.doc, r)
            var uneven: Int?
            for i in stride(from: 0, to: px.count, by: 4) where uneven == nil && (px[i] != px[i + 1] || px[i + 1] != px[i + 2]) { uneven = i }
            if let i = uneven {
                bad.append("\(c.name): stored \(px[i]), \(px[i + 1]), \(px[i + 2])")
            }
        }
        #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
    }

    // MARK: Converting

    /// Every kind of layer to Grayscale and back: grey there, grey after, nothing lost but the
    /// adjustments that need colour.
    @Test(arguments: [DocPixelFormat(space: .sRGB, bits: 8), DocPixelFormat(space: .proPhotoRGB, bits: 16)])
    func convertsEveryLayerBothWays(_ f: DocPixelFormat) throws {
        let zoo = try ComposeZoo(f)
        var bad: [String] = []
        for c in try zoo.all() {
            let r = DocumentRenderer(package: zoo.package)
            var d = c.doc
            let gone = DocumentMode.colorAdjustments(in: d).count
            try DocumentMode.setColorMode(&d, gray: true, renderer: r)
            #expect(d.canvas.isGray && d.canvas.bitDepth == f.bits)
            if d.allLayers.count != c.doc.allLayers.count - gone { bad.append("\(c.name): \(c.doc.allLayers.count) layers became \(d.allLayers.count)") }
            if !DocumentMode.colorAdjustments(in: d).isEmpty { bad.append("\(c.name): an adjustment that needs colour stayed") }
            if Self.colour(d, r) > 0.0005 { bad.append("\(c.name): colour in Grayscale") }
            let grey = ZooPixels.floats(d, r)
            try DocumentMode.setColorMode(&d, gray: false, renderer: r)
            #expect(d.canvas.colorSpace == .sRGB)
            let v = Self.colour(d, r)
            if v > 0.012 { bad.append("\(c.name): colour \(v) back in RGB") }
            // plain layers look the same back in RGB; blending works on other numbers there
            if ["photo", "pixels", "solid", "type", "shape", "paragraph type"].contains(c.name) {
                let w = ZooPixels.mean(grey, ZooPixels.floats(d, r))
                if w > 1.5 { bad.append("\(c.name): off by \(w) back in RGB") }
            }
        }
        #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
    }

    @Test func aColourBecomesItsLuminance() throws {
        let zoo = try ComposeZoo(.legacy)
        let r = DocumentRenderer(package: zoo.package)
        var d = PhotonDocument(canvas: zoo.canvas, layers: [DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")])
        try DocumentMode.setColorMode(&d, gray: true, renderer: r)
        guard case .fill(let f) = d.layers[0].content, case .solid(let c) = f.kind else { Issue.record("fill"); return }
        #expect(c.r == c.g && c.g == c.b)
        // red's light is 0.2225 of white's: 0.505 in Gray Gamma 2.2
        let want = pow(0.2225, 1 / 2.19921875)
        #expect(abs(Double(Self.stored(d, r)[0]) / 65535 - want) < 0.001)
        #expect(DocumentPixels.inkPercent(number: want) == 50)
    }

    @Test func pixelLayersAreRewrittenAndPhotosKeepTheirFiles() throws {
        let zoo = try ComposeZoo(.legacy)
        let r = DocumentRenderer(package: zoo.package)
        var d = zoo.document([try zoo.pixels(), try zoo.photo()])
        guard case .paint(let p0) = d.layers[1].content, case .image(let i0) = d.layers[2].content else { return }
        try DocumentMode.setColorMode(&d, gray: true, renderer: r)
        guard case .paint(let p) = d.layers[1].content, case .image(let i) = d.layers[2].content else { Issue.record("kinds"); return }
        #expect(p.bitmapAssetID != p0.bitmapAssetID && i.assetID == i0.assetID)
        let cg = try #require(zoo.package.bitmap(p.bitmapAssetID!)), data = cg.dataProvider!.data! as Data
        #expect(cg.bitsPerComponent == 8 && DocColorSpace.matching(cg.colorSpace) == .grayGamma22)
        let n = cg.bitsPerPixel / 8
        for i in 0..<(n == 1 ? 0 : cg.width * cg.height) where data[i * n] != data[i * n + 1] || data[i * n] != data[i * n + 2] { Issue.record("pixel \(i) has colour"); break }
        // back in RGB the photo is still grey, and stays so through another round trip
        for _ in 0..<2 {
            try DocumentMode.setColorMode(&d, gray: false, renderer: r)
            #expect(Self.colour(d, r) < 0.006)
            try DocumentMode.setColorMode(&d, gray: true, renderer: r)
        }
        guard case .image(let again) = d.layers[2].content else { return }
        #expect((again.reinterpret ?? []).filter { $0.gray == true }.count == 1)
    }

    /// An 8-bit conversion's dither moves the three channels together.
    @Test func ditherStaysGrey() throws {
        let zoo = try ComposeZoo(DocPixelFormat(space: .sRGB, bits: 16))
        let r = DocumentRenderer(package: zoo.package)
        var d = zoo.document([try zoo.pixels()])
        try DocumentMode.setColorMode(&d, gray: true, renderer: r)
        try DocumentMode.setBitDepth(&d, to: 8, package: zoo.package)
        #expect(d.canvas.modeLabel == "Gray/8" && Self.colour(d, r) < 0.0005)
        try DocumentMode.setColorMode(&d, gray: false, renderer: r)
        #expect(d.canvas.modeLabel == "RGB/8" && Self.colour(d, r) < 0.0005)
    }

    @Test func colourAdjustmentsGoAndTheirLayersAreReleased() throws {
        let zoo = try ComposeZoo(.legacy)
        let r = DocumentRenderer(package: zoo.package)
        let hue = DocLayer(.adjustment(Adjustment.Kind.hueSaturation.defaultAdjustment), name: "Hue")
        var clip = try zoo.pixels(name: "Clipped"); clip.clipped = true
        var lv = Levels(); lv.rgb.gamma = 1.5; lv.red.inBlack = 60
        let group = DocLayer(.group(GroupContent(children: [try zoo.pixels(name: "In"), DocLayer(.adjustment(.blackWhite(BlackWhite())), name: "BW")])), name: "G")
        var d = zoo.document([hue, clip, DocLayer(.adjustment(.levels(lv)), name: "Levels"), DocLayer(.adjustment(.gradientMap(GradientMap())), name: "GM"), group])
        #expect(DocumentMode.colorAdjustments(in: d).map(\.name).sorted() == ["BW", "Hue"])
        var flat = d
        try DocumentMode.setColorMode(&d, gray: true, renderer: r)
        #expect(d.allLayers.map(\.name).sorted() == ["Backdrop", "Clipped", "G", "GM", "In", "Levels"])
        #expect(d.layers.first { $0.name == "Clipped" }?.clipped == false)
        guard case .adjustment(.levels(let now))? = d.layers.first(where: { $0.name == "Levels" })?.content else { Issue.record("levels"); return }
        #expect(now.rgb.gamma == 1.5 && now.red == LevelsChannel())
        try DocumentMode.setColorMode(&flat, gray: true, flatten: true, renderer: r)
        #expect(flat.layers.count == 1 && flat.canvas.isGray)
        // only one, and it needs colour: a layer has to stay
        var lone = PhotonDocument(canvas: zoo.canvas, layers: [hue])
        try DocumentMode.setColorMode(&lone, gray: true, renderer: r)
        #expect(lone.layers.count == 1 && lone.layers[0].name == "Layer 1")
    }

    @Test func patternsStylesAndCompsAreGreyBackInRGB() throws {
        let zoo = try ComposeZoo(.legacy)
        let r = DocumentRenderer(package: zoo.package)
        var l = try zoo.pixels()
        var po = StylePatternOverlay(); po.pattern = try zoo.embeddedPattern()
        l.styles = [.patternOverlay(po), .colorOverlay(StyleColorOverlay(color: zoo.vivid))]
        var ab = AdvancedBlending(); ab.red = false; l.advancedBlending = ab
        var bi = BlendIf(); bi.red.this = BlendIfRange(10, 20, 255, 255); bi.gray.this = BlendIfRange(5, 5, 255, 255); l.blendIf = bi
        var d = zoo.document([l, DocLayer(.fill(FillContent(.pattern(PatternFill(.checker)))), name: "Fill")])
        d.comps = [LayerComp(name: "Look", of: d)]
        try DocumentMode.setColorMode(&d, gray: true, renderer: r)
        #expect(d.layers[1].advancedBlending == nil && d.layers[1].blendIf?.red.isDefault == true && d.layers[1].blendIf?.gray.isDefault == false)
        #expect(d.patterns.allSatisfy { $0.patternID.hasPrefix("gray.") && $0.assetID != nil })
        try DocumentMode.setColorMode(&d, gray: false, renderer: r)
        #expect(Self.colour(d, r) < 0.006)
        #expect(Self.colour(d.showing(d.comps[0]), r) < 0.006)
    }

    @Test func profilesOfTheOtherModeCantBeAssigned() throws {
        let zoo = try ComposeZoo(.legacy)
        var d = zoo.document([try zoo.pixels()])
        #expect(throws: DocumentColorProfile.WrongMode.self) { try DocumentColorProfile.assign(&d, to: .grayGamma22, package: zoo.package) }
        try DocumentMode.setColorMode(&d, gray: true, renderer: DocumentRenderer(package: zoo.package))
        #expect(throws: DocumentColorProfile.WrongMode.self) { try DocumentColorProfile.assign(&d, to: .sRGB, package: zoo.package) }
        let r = DocumentRenderer(package: zoo.package), before = Self.stored(d, r)
        try DocumentColorProfile.assign(&d, to: .grayGamma18, package: zoo.package)
        let after = Self.stored(d, DocumentRenderer(package: zoo.package))
        var off = 0
        for i in before.indices { off = max(off, abs(Int(before[i]) - Int(after[i]))) }
        #expect(off <= 300, "the numbers stay: \(off)")
    }

    @Test func whatNeedsColourIsRefused() throws {
        let zoo = try ComposeZoo(Self.grays[0])
        let r = DocumentRenderer(package: zoo.package)
        var d = zoo.document([try zoo.pixels()])
        #expect(!Adjustment.Kind.vibrance.available(in: d.canvas) && Adjustment.Kind.levels.available(in: d.canvas) && Adjustment.Kind.gradientMap.available(in: d.canvas))
        #expect(throws: NeedsColor.self) { try PixelAdjust.apply(.replaceColor(ReplaceColor()), to: d.layers[1].id, in: &d, renderer: r) }
        try PixelAdjust.apply(.equalize(.entireImage), to: d.layers[1].id, in: &d, renderer: r)
        #expect(ApplyImage.channels(of: nil, in: d) == [.rgb] && ApplyImage.label(.rgb, in: d) == "Gray")
        let sponge = DodgeBurn.makeLayer(sponge: true, in: d)
        #expect(DodgeBurn.isOwnLayer(sponge, sponge: true))
        if case .adjustment(let a) = sponge.content { #expect(a.kind == .brightnessContrast) }
        let h = PSAutoLevels.Histograms(red: (0..<256).map { $0 > 50 && $0 < 200 ? 10 : 0 }, green: (0..<256).map { $0 > 50 && $0 < 200 ? 10 : 0 },
                                        blue: (0..<256).map { $0 > 50 && $0 < 200 ? 10 : 0 })
        #expect(PSAutoLevels.levels(.tone, h, gray: true).rgb.inBlack == 51)
    }

    // MARK: Files

    @Test(arguments: grays) func exportsHaveOneChannel(_ f: DocPixelFormat) throws {
        let zoo = try ComposeZoo(f)
        let r = DocumentRenderer(package: zoo.package)
        let opaque = zoo.document([try zoo.pixels()]), clear = PhotonDocument(canvas: zoo.canvas, layers: [try zoo.pixels()])
        func read(_ d: Data) throws -> CGImage { try #require(CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }) }
        for (doc, channels) in [(opaque, 1), (clear, 2)] {
            for format in [ExportOptions.Format.png, .tiff, .jpeg] {
                var o = ExportOptions(); o.format = format; o.bitDepth = f.bits; o.quality = 100
                let cg = try read(try DocExporter.encoded(doc, renderer: r, options: o).data)
                #expect(cg.colorSpace?.model == .monochrome, "\(format)")
                #expect(cg.bitsPerPixel == cg.bitsPerComponent * (format == .jpeg ? 1 : channels), "\(format): \(cg.bitsPerPixel)")
                #expect(cg.bitsPerComponent == (format == .jpeg ? 8 : f.bits))
                #expect(DocColorSpace.matching(cg.colorSpace) == .grayGamma22, "\(format)")
                if channels == 1, format != .jpeg {
                    let want = Self.stored(doc, r), data = cg.dataProvider!.data! as Data
                    let i = cg.width * (cg.height / 2) + cg.width / 2, at = cg.bytesPerRow * (cg.height / 2) + cg.width / 2 * cg.bitsPerPixel / 8
                    let got = f.bits == 8 ? Int(data[at]) * 257 : Int(data[at]) | Int(data[at + 1]) << 8
                    let big = f.bits == 8 ? got : Int(data[at]) << 8 | Int(data[at + 1])
                    #expect(min(abs(got - Int(want[i * 4])), abs(big - Int(want[i * 4]))) <= 257, "\(format): \(got) \(want[i * 4])")
                }
            }
            // Save for Web
            let cg = r.cgImage(r.render(doc, scale: 1), colorSpace: .sRGB)!
            let png = try WebOptimize.encode(cg, WebSettings(format: .png24), gray: true).data
            #expect(png[25] == (channels == 1 ? 0 : 4))
            let jpg = try WebOptimize.encode(cg, WebSettings(format: .jpeg), gray: true)
            #expect(try read(jpg.data).bitsPerPixel == 8)
            var gif = WebSettings(format: .gif); gif.matte = RGB(1, 0, 0)
            #expect(try WebOptimize.encode(cg, gif, gray: true).palette.allSatisfy { $0.r == $0.g && $0.g == $0.b })
        }
    }

    @Test func aGreyPhotoOpensAsGrayscale() throws {
        let dir = TestImages.dir()
        let url = dir.appendingPathComponent("grey.png")
        let ctx = CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: DocColorSpace.grayGamma22.fileSpace,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        try DocumentPackage.writePNG(ctx.makeImage()!, to: url)
        let p = DocumentPackage(directory: dir.appendingPathComponent("g.photon")); try p.ensureFolders()
        let d = try DocumentFactory.fromPhoto(url, settings: EditSettings(), into: p)
        #expect(d.canvas.modeLabel == "Gray/8")
        let file = try #require(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let was = Int((file.dataProvider!.data! as Data)[0])
        let now = Int(Self.stored(d, DocumentRenderer(package: p))[0]) / 257
        #expect(file.bitsPerPixel == 8 && abs(now - was) <= 1, "\(was) became \(now)")
        var s = EditSettings(); s.light.exposure = 1
        #expect(try DocumentFactory.fromPhoto(url, settings: s, into: p).canvas.modeLabel == "RGB/8")
    }

    // MARK: PSD

    @Test(arguments: grays) func psdIsARealGreyscaleFile(_ f: DocPixelFormat) throws {
        let zoo = try ComposeZoo(f)
        let r = DocumentRenderer(package: zoo.package)
        var l = try zoo.pixels(); l.styles = [.colorOverlay(StyleColorOverlay(color: RGB(0.4, 0.4, 0.4)))]
        for large in [false, true] {
            let d = zoo.document([l, DocLayer(.fill(FillContent(.solid(RGB(0.7, 0.7, 0.7)))), name: "Solid")])
            let (data, _) = try PSDExport.data(d, renderer: r, large: large)
            #expect(Array(data[24..<26]) == [0, 1], "colour mode 1")
            let file = try PSDFile.parse(data)
            #expect(file.colorMode == 1 && file.channels == 1 && file.depth == f.bits && file.large == large)
            #expect(file.layers.allSatisfy { $0.channels.allSatisfy { [-2, -1, 0].contains($0.id) } })
            #expect(file.layers.first { $0.name == "Pixels" }?.blendingRanges?.count == 16)
            let icc = try #require(file.resource(0x040F))
            #expect(CGColorSpace(iccData: icc as CFData)?.model == .monochrome && DocColorSpace.matching(icc: icc) == .grayGamma22)
            // macOS reads it as a grey picture too
            let cg = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            #expect(cg.colorSpace?.model == .monochrome && cg.width == zoo.W)
            // its colours are grey ones
            let rec = try #require(file.layers.first { $0.name == "Solid" })
            let c = try #require(try PSDDescriptor.read(block: rec.block("SoCo")!).object("Clr "))
            let k = try #require(c.number("Gry "))
            #expect(c.classID == "Grsc" && abs(k - DocumentPixels.ink(RGB(0.7, 0.7, 0.7), in: .grayGamma22) * 100) < 0.01)
            let back = try PSDImport.read(data: data, into: zoo.package).document
            #expect(back.canvas == d.canvas && back.layers.map(\.name) == d.layers.map(\.name))
        }
        // transparency: one more channel
        let clear = try PSDFile.parse(try PSDExport.data(PhotonDocument(canvas: zoo.canvas, layers: [l]), renderer: r).0)
        #expect(clear.channels == 2 && clear.mergedTransparency)
    }

    /// A file with a grey profile Photon hasn't got: its numbers are converted, so it looks the same.
    @Test(arguments: [8, 16]) func anUnknownGreyProfileIsConverted(_ bits: Int) throws {
        let zoo = try ComposeZoo(DocPixelFormat(space: .grayGamma22, bits: bits))
        let d = PhotonDocument(canvas: zoo.canvas, layers: [{ var b = DocLayer(.fill(FillContent(.solid(RGB(0.5, 0.5, 0.5)))), name: "Background")
            DocumentFactory.lockAsBackground(&b); return b }(), DocLayer(.fill(FillContent(.solid(RGB(0.3, 0.3, 0.3)))), name: "Solid")])
        var (file, _) = try PSDExport.file(d, renderer: DocumentRenderer(package: zoo.package))
        let n = DocumentPixels.documentNumbers(RGB(0.5, 0.5, 0.5), in: .grayGamma22).r
        // Dot Gain's place taken by an sRGB-curve grey profile
        let icc = GrayProfile.sRGBCurve.copyICCData()! as Data
        file.resources = file.resources.map { $0.id == 0x040F ? ($0.id, icc) : $0 }
        let back = try PSDImport.read(data: file.write(), into: zoo.package).document
        #expect(back.canvas.colorSpace == .grayGamma22)
        var one = back; one.layers = [back.layers[0]]
        let v = Double(Self.stored(one, DocumentRenderer(package: zoo.package))[0]) / 65535
        // the file's number n, read on sRGB's curve
        let want = pow(n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4), 1 / 2.19921875)
        #expect(abs(v - want) < 0.006 && abs(v - n) > 0.0005, "\(v), \(want), \(n)")
        guard case .fill(let f) = back.layers[1].content, case .solid(let c) = f.kind else { Issue.record("solid"); return }
        let m = DocumentPixels.documentNumbers(RGB(0.3, 0.3, 0.3), in: .grayGamma22).r
        #expect(abs(c.r - m) < 0.004, "\(c.r), \(m)")
        // no profile at all: the numbers stay
        file.resources.removeAll { $0.id == 0x040F }
        let bare = try PSDImport.read(data: file.write(), into: zoo.package).document
        guard case .fill(let g) = bare.layers[1].content, case .solid(let s) = g.kind else { return }
        #expect(bare.canvas.colorSpace == .grayGamma22 && abs(s.r - 0.3) < 0.001)
    }
}
