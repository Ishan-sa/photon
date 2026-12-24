import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The ways into and out of Photos mode's pipeline keep a photo's colours too: RAW decoding, Photo
/// Merge's and Enhance's inputs, the histogram and clipping warnings, soft proof, Edit in Compose.
struct PhotoPathsTests {
    let dir: URL
    init() { dir = TestImages.dir() }
    static let linear2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    /// A RAW (linear DNG) of a colour Rec. 2020 holds and sRGB doesn't.
    @Test func aRAWsColoursOutsideSRGBAreDecoded() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for (i, c) in [[0.05, 0.4, 0.05], [0.4, 0.05, 0.03]].enumerated() {
            var img = PlanarImage(width: 320, height: 240)
            for k in 0..<3 { for j in 0..<(320 * 240) { img.data[k * 320 * 240 + j] = Float(c[k]) } }
            let url = dir.appendingPathComponent("wide-\(i).dng")
            try EnhanceFixtures.writeRAW(img, to: url)
            let src = try SourceImage(url: url, isRAW: true)
            let p = PhotoColours.middle(Pipeline.render(src, EditSettings(), maxDimension: nil))
            #expect(p.min()! < -0.005, "\(c) decodes to \(p)")
            let small = PhotoColours.middle(Pipeline.render(src, EditSettings(), maxDimension: 160))
            #expect(PhotoColours.deltaE(p, small) < 1, "preview \(small), export \(p)")
        }
    }

    @Test func mergeAndEnhanceReadWideFilesWhole() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for c in PhotoColourTests.wide {
            let src = try PhotoColours.flat(c, dir: dir)
            let was = PhotoColours.middle(src.image(light: LightParams(), maxDimension: nil))
            let light = try MergeSource(url: src.url).linear(maxDimension: nil)
            // the merge's develop curve brings back what its inverse took away
            let back = PhotoColours.middle(light).map(BaseCurve.apply)
            #expect(PhotoColours.deltaE(was, back) < 1, "Photo Merge reads \(was) as \(back)")
            let (img, space, _) = try Enhance.decodeRaster(src.url)
            #expect(DocColorSpace.matching(space) == .proPhotoRGB)
            for k in 0..<3 { #expect(abs(Double(img.data[k * img.width * img.height + 100]) - c[k]) < 0.002) }
        }
        // white in the file stays white
        let white = try PhotoColours.flat([1, 1, 1], dir: dir)
        let w = PhotoColours.middle(try MergeSource(url: white.url).linear(maxDimension: nil))
        #expect(w.allSatisfy { abs($0 - 1) < 0.01 }, "\(w)")
    }

    /// A saturated colour isn't a blown highlight: only what no profile could hold is.
    @Test func clippingWarningsLeaveSaturatedColoursAlone() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        func warned(_ c: [Double], _ ev: Double = 0) throws -> (overlay: Bool, histogram: Bool) {
            var e = EditSettings(); e.light.exposure = ev
            let img = Pipeline.render(try PhotoColours.flat(c, dir: dir), e, maxDimension: nil)
            return (PhotoColours.middle(ClippingOverlay.apply(img)) == [1, 0, 0], Histogram.compute(img, context: TestImages.ctx).highlightClipping > 0.5)
        }
        #expect(try warned([0.75, 0.2, 0.1]) == (false, false))
        #expect(try warned([0.25, 0.75, 0.25]) == (false, false))
        #expect(try warned([0.75, 0.2, 0.1], 1.5) == (true, true))
        #expect(try warned([1, 1, 1]) == (true, true))
        #expect(try warned([0.9, 0.9, 0.9]) == (false, false))
    }

    /// Soft proof shows what the export to that profile holds.
    @Test func softProofIsTheExport() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for (proof, profile) in [(ProofProfile.sRGB, ExportOptions.ColorProfile.sRGB), (.displayP3, .displayP3), (.adobeRGB, .adobeRGB)] {
            for c in PhotoColourTests.wide + [[0.5, 0.4, 0.35]] {
                let src = try PhotoColours.flat(c, dir: dir)
                var s = SoftProofSettings(); s.profile = proof
                let shown = PhotoColours.middle(SoftProof.apply(Pipeline.render(src, EditSettings(), maxDimension: nil), s))
                var o = ExportOptions(); o.format = .tiff; o.colorProfile = profile
                let file = PhotoColours.middle(try #require(CIImage(contentsOf: try await PhotoExportTests.export(src, o, dir: dir))))
                #expect(PhotoColours.deltaE(shown, file) < 1, "\(profile.label), \(c): proof \(shown), file \(file)")
            }
        }
    }

    /// Edit in Compose opens the photo as Photos mode shows it, layers and all.
    @Test func editInComposeIsTheSamePicture() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir.appendingPathComponent("Photo.photon", isDirectory: true)); try pkg.ensureFolders()
        for c in PhotoColourTests.wide + [[0.5, 0.4, 0.35]] {
            let src = try PhotoColours.flat(c, dir: dir)
            var e = EditSettings(); e.light.contrast = 20; e.light.clarity = 20
            var m = Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0.5, x2: 1, y2: 0.5))]); m.invert = true
            var curves = Curves(); curves.rgb = [CurvePoint(0, 0), CurvePoint(100, 130), CurvePoint(255, 255)]
            e.layers = [PhotoColours.layer(.curves(curves)) { $0.mask = m; $0.blend = .softLight; $0.opacity = 0.7 }]
            let here = PhotoColours.middle(Pipeline.render(src, e, maxDimension: nil))
            let doc = try DocumentFactory.fromPhoto(src.url, settings: e, into: pkg, editing: .lightroomDefault)
            let there = PhotoColours.middle(DocumentRenderer(package: pkg).render(doc, scale: 1))
            #expect(PhotoColours.deltaE(here, there) < 0.5, "\(c): Photos \(here), Compose \(there)")
        }
    }

    /// Remove's patch keeps what is around it.
    @Test func removeKeepsColoursOutsideSRGB() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for c in PhotoColourTests.wide.prefix(2) {
            let src = try PhotoColours.flat(c, w: 300, h: 200, dir: dir)
            let img = Pipeline.render(src, EditSettings(), maxDimension: nil)
            let f = try await Remover.run(engine: ContentAwareEngine(), composite: img, strokes: [BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.1)], prompt: nil, photo: src.url)
            var e = EditSettings(); e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [f])))]
            let now = PhotoColours.middle(Pipeline.render(src, e, maxDimension: nil))
            #expect(PhotoColours.deltaE(PhotoColours.middle(img), now) < 1, "\(PhotoColours.middle(img)) → \(now)")
        }
    }
}
