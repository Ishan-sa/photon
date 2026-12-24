import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Hue/Saturation's eyedroppers, and what Lens Correction and Red Eye do with a mask and a selection.
struct HueRangePickTests {
    @Test func aColoursHue() {
        #expect(HueSaturation.hue(of: RGB(1, 0, 0)) == 0 && HueSaturation.hue(of: RGB(0, 0.5, 0)) == 120)
        #expect(abs(HueSaturation.hue(of: RGB(1, 0, 0.5))! - 330) < 1e-9)
        #expect(HueSaturation.hue(of: RGB(0.5, 0.5, 0.5)) == nil)
    }

    @Test func pickMovesTheRange() {
        var h = HueSaturation()
        let took = h.pick(RGB(1, 0.5, 0), range: ColorRange.reds.rawValue, .pick)
        #expect(took)
        #expect(h.stops(0) == [345, 15, 45, 75])
        // the shorter way round
        h = HueSaturation()
        h.pick(RGB(1, 0, 0.5), range: 0, .pick)
        #expect(h.stops(0) == [285, 315, 345, 15])
        let before = h
        let grey = h.pick(RGB(0.4, 0.4, 0.4), range: 0, .pick), master = h.pick(RGB(1, 0, 0), range: -1, .pick)
        #expect(!grey && !master && h == before, "a grey has no hue, Master no range")
    }

    @Test func addGrowsItAndSubtractShrinksIt() {
        var h = HueSaturation()
        h.pick(RGB(1, 1, 0), range: 0, .add)
        #expect(h.stops(0) == [315, 345, 60, 90] && h.weight(of: 60, in: 0) == 1)
        h.pick(RGB(1, 0, 0), range: 0, .add)
        #expect(h.stops(0) == [315, 345, 60, 90], "it's in already")
        h.pick(RGB(1, 0, 1), range: 0, .add)
        #expect(h.stops(0) == [270, 300, 60, 90])
        h.pick(RGB(1, 0.75, 0), range: 0, .subtract)
        #expect(h.stops(0) == [270, 300, 15, 45] && h.weight(of: 45, in: 0) == 0 && h.weight(of: 0, in: 0) == 1)
        h.pick(RGB(0, 1, 1), range: 0, .subtract)
        #expect(h.stops(0) == [270, 300, 15, 45], "it wasn't in")
    }

    /// Whatever is clicked, the stops stay in order and the range never reaches round to itself.
    @Test func theStopsStayInOrder() {
        for start in [ColorRange.reds.stops, [350, 350, 10, 10], [0, 10, 340, 350], [100, 100, 100, 100]] {
            for hue in stride(from: 0.0, to: 360, by: 7) { for m in HueRangePick.allCases {
                let s = HueSaturation.picking(start, hue, m)
                #expect(s[0] <= s[1] && s[1] <= s[2] && s[2] <= s[3] && s[3] - s[0] <= 360, "\(start) \(hue) \(m) \(s)")
            } }
        }
    }

    /// The colour is the picture's own, not as the adjustment has made it.
    @Test func theColourIsFromBelowTheAdjustment() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Hue.photon", isDirectory: true))
        try package.ensureFolders()
        let id = try package.addAsset(image: TestImages.cgImage(40, 40) { _, _ in (200, 100, 0) }, format: .legacy)
        var h = HueSaturation(); h.master.hue = 120
        let adj = DocLayer(.adjustment(.hueSaturation(h)))
        let d = PhotonDocument(canvas: DocCanvas(width: 40, height: 40), layers: [DocLayer(.image(ImageContent(assetID: id, pixelWidth: 40, pixelHeight: 40, transform: LayerTransform(x: 20, y: 20)))), adj])
        let c = try #require(HueRangeSample.color(at: CGPoint(x: 20, y: 20), below: adj.id, in: d, renderer: DocumentRenderer(package: package)))
        #expect(abs(HueSaturation.hue(of: c)! - 30) < 1)
    }

    // MARK: Red Eye in a selection

    @Test func redEyeStaysInTheSelection() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Eye.photon", isDirectory: true))
        try package.ensureFolders()
        let img = TestImages.cgImage(200, 200) { x, y in hypot(Double(x) - 100, Double(y) - 100) < 8 ? (220, 30, 30) : (200, 170, 150) }
        let id = try package.addAsset(image: img, format: .legacy)
        let l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 200, transform: LayerTransform(x: 100, y: 100))))
        let d = PhotonDocument(canvas: DocCanvas(width: 200, height: 200), layers: [l]), r = DocumentRenderer(package: package)
        func red(_ sel: Mask?, _ x: Double) throws -> Double {
            var e = d
            let p = try ContentAwareTools.redEye(at: CGPoint(x: 100, y: 100), pupilSize: 50, darken: 50, in: d, active: l.id, selection: sel, renderer: r)
            _ = try ContentAwareDocument.addRetouchPatch(p, engine: "red-eye", active: l.id, in: &e, package: package)
            return DocInfo.sample(e, renderer: r, at: CGPoint(x: x, y: 100))!.r
        }
        let left = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 100, height: 200), canvas: d.size)
        #expect(try red(nil, 96) < 0.4 && red(nil, 104) < 0.4)
        #expect(try red(left, 96) < 0.4 && red(left, 104) > 0.8, "only the selected half of the pupil changes")
        #expect(throws: ContentAwareError.self) { try red(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 40, height: 200), canvas: d.size), 96) }
    }

    // MARK: Lens Correction on a mask

    @Test func lensCorrectionWorksOnAMask() throws {
        #expect(DocumentChannels.canFilter(.lensCorrection) && !DocumentChannels.canFilter(.lensFlare) && !DocumentChannels.canFilter(.adaptiveWideAngle))
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Lens.photon", isDirectory: true))
        try package.ensureFolders()
        var l = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))))
        l.mask = LayerMask(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 100, height: 100), canvas: CGSize(width: 200, height: 100)), linked: true)
        var d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100), layers: [l])
        let r = DocumentRenderer(package: package)
        try DocumentChannels.onMask(of: l.id, in: &d, renderer: r) { try DocumentChannels.filter(SmartFilter(.lensCorrection, ["angle": 180]), on: $0, in: &$1, renderer: r) }
        func alpha(_ x: Int) -> Double { DocInfo.sample(d, renderer: r, at: CGPoint(x: x, y: 50))!.alpha }
        #expect(alpha(50) < 0.02 && alpha(150) > 0.98, "turned half round, the white is on the right: \(alpha(50)) \(alpha(150))")
        #expect(d.layer(l.id)?.filters.isEmpty == true)
    }
}
