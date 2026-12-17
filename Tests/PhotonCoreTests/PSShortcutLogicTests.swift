import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The logic behind Photoshop mode's new shortcuts: layer stepping, blend cycling, snapping, auto levels.
struct PSShortcutLogicTests {
    private func doc() -> (PhotonDocument, [String: UUID]) {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 100))
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "bg")
        bg.isBackground = true
        let a = DocLayer(.fill(FillContent(.solid(.black))), name: "a")
        let c1 = DocLayer(.fill(FillContent(.solid(.black))), name: "c1")
        let c2 = DocLayer(.fill(FillContent(.solid(.black))), name: "c2")
        let g = DocLayer(.group(GroupContent(children: [c1, c2])), name: "g")
        let top = DocLayer(.fill(FillContent(.solid(.black))), name: "top")
        d.layers = [bg, a, g, top]
        return (d, ["bg": bg.id, "a": a.id, "c1": c1.id, "c2": c2.id, "g": g.id, "top": top.id])
    }

    @Test func rowsFollowTheLayersPanel() {
        var (d, id) = doc()
        #expect(PSLayerNavigation.rows(d) == [id["top"]!, id["g"]!, id["c2"]!, id["c1"]!, id["a"]!, id["bg"]!])
        d.update(id["g"]!) { l in if case .group(var g) = l.content { g.collapsed = true; l.content = .group(g) } }
        #expect(PSLayerNavigation.rows(d) == [id["top"]!, id["g"]!, id["a"]!, id["bg"]!])
    }

    @Test func stepWrapsAndExtends() {
        let (d, id) = doc()
        #expect(PSLayerNavigation.step(from: id["a"], up: true, in: d) == id["c1"])
        #expect(PSLayerNavigation.step(from: id["a"], up: false, in: d) == id["bg"])
        #expect(PSLayerNavigation.step(from: id["top"], up: true, in: d) == id["bg"])        // wraps
        #expect(PSLayerNavigation.step(from: id["bg"], up: false, in: d) == id["top"])
        let r = PSLayerNavigation.extend([id["a"]!], active: id["a"], up: true, in: d)
        #expect(r.selection == [id["a"]!, id["c1"]!] && r.active == id["c1"])
        let none = PSLayerNavigation.extend([id["top"]!], active: id["top"], up: true, in: d)    // no wrap
        #expect(none.selection == [id["top"]!])
    }

    @Test func blendCycleFollowsPhotoshopsMenu() {
        #expect(PSBlendCycle.next(.normal, by: 1, group: false) == .dissolve)
        #expect(PSBlendCycle.next(.dissolve, by: 1, group: false) == .darken)
        #expect(PSBlendCycle.next(.darken, by: 1, group: false) == .multiply)
        #expect(PSBlendCycle.next(.colorBurn, by: 1, group: false) == .linearBurn)
        #expect(PSBlendCycle.next(.hardMix, by: 1, group: false) == .difference)
        #expect(PSBlendCycle.next(.divide, by: 1, group: false) == .hue)
        #expect(PSBlendCycle.next(.normal, by: -1, group: false) == .luminosity)        // wraps
        #expect(PSBlendCycle.next(nil, by: 1, group: true) == .normal)                 // Pass Through first for groups
        #expect(PSBlendCycle.next(.normal, by: -1, group: true) == nil)
        #expect(Set(PSBlendCycle.order) == Set(BlendMode.allCases))
    }

    @Test func snapping() {
        #expect(PSSnapMath.snap(98, to: [0, 50, 100], threshold: 4) == 100)
        #expect(PSSnapMath.snap(90, to: [0, 50, 100], threshold: 4) == 90)
        // a 20 px box at x 10 moved by 37: its right edge (67) lands on the guide at 70
        let d = PSSnapMath.snapDelta(CGPoint(x: 37, y: 0), box: CGRect(x: 10, y: 10, width: 20, height: 20), xs: [70], ys: [], threshold: 5)
        #expect(d.x == 40 && d.y == 0)
        // its centre (20+38 = 58) snaps to 60 before the edges do
        let c = PSSnapMath.snapDelta(CGPoint(x: 38, y: 0), box: CGRect(x: 10, y: 10, width: 20, height: 20), xs: [60], ys: [], threshold: 5)
        #expect(c.x == 40)
    }

    @Test func autoLevels() {
        // red spans 20…200, green 40…220, blue 10…250 (uniform)
        func flat(_ lo: Int, _ hi: Int) -> [Int] { (0..<256).map { $0 >= lo && $0 <= hi ? 100 : 0 } }
        let h = PSAutoLevels.Histograms(red: flat(20, 200), green: flat(40, 220), blue: flat(10, 250))
        let tone = PSAutoLevels.levels(.tone, h)
        #expect(tone.red.inBlack == 20 && tone.red.inWhite == 200)
        #expect(tone.green.inBlack == 40 && tone.green.inWhite == 220)
        #expect(tone.rgb.isIdentity)
        let contrast = PSAutoLevels.levels(.contrast, h)
        #expect(contrast.rgb.inBlack == 10 && contrast.rgb.inWhite == 250)
        #expect(contrast.red.isIdentity && contrast.green.isIdentity && contrast.blue.isIdentity)
        // a warm cast: red sits high in its range, blue low → gammas pull them together
        let warm = PSAutoLevels.Histograms(red: (0..<256).map { $0 == 0 || $0 == 255 ? 50 : ($0 == 200 ? 1000 : 0) },
                                           green: (0..<256).map { $0 == 0 || $0 == 255 ? 50 : ($0 == 128 ? 1000 : 0) },
                                           blue: (0..<256).map { $0 == 0 || $0 == 255 ? 50 : ($0 == 60 ? 1000 : 0) })
        let color = PSAutoLevels.levels(.color, warm)
        #expect(color.red.gamma < 1 && color.blue.gamma > 1)
        // clipping ignores the extreme 0.1%
        var spiky = flat(50, 150); spiky[0] = 1; spiky[255] = 1
        #expect(PSAutoLevels.range(spiky) == (50, 150))
    }

    @Test func histogramFromPixels() {
        let px: [UInt8] = [10, 20, 30, 255, 10, 20, 30, 0, 200, 100, 50, 255]
        let h = PSAutoLevels.Histograms(rgba: px)
        #expect(h.red[10] == 1 && h.red[200] == 1 && h.red.reduce(0, +) == 2)      // the transparent pixel isn't counted
    }
}

/// Dodge & Burn's layer: 50% grey in Overlay leaves the picture as it is.
struct PSDodgeBurnLayerTests {
    @Test func greyOverlayIsNeutral() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("DB.photon", isDirectory: true))
        try package.ensureFolders()
        let renderer = DocumentRenderer(package: package)
        var d = PhotonDocument(canvas: DocCanvas(width: 16, height: 16))
        d.layers = [DocLayer(.fill(FillContent(.solid(RGB(0.3, 0.6, 0.8)))), name: "bg")]
        let before = TestImages.pixels(renderer.render(d, scale: 1)).p
        var db = DocumentLayerOps.makePixelLayer(in: d)
        db.blend = .overlay
        if case .paint(var p) = db.content {
            p.items.append(.fill(PaintFill(color: RGB(0.5, 0.5, 0.5), area: DocumentSelection.all)))
            db.content = .paint(p)
        }
        d.layers.append(db)
        let after = TestImages.pixels(renderer.render(d, scale: 1)).p
        let diff = zip(before, after).map { abs($0 - $1) }.max() ?? 1
        #expect(diff < 2.0 / 255, "overlay grey shifted the picture by \(diff * 255) levels")
        // white on it lightens (Dodge)
        if case .paint(var p) = d.layers[1].content {
            p.items.append(.fill(PaintFill(color: .white, area: DocumentSelection.all, opacity: 0.5)))
            d.layers[1].content = .paint(p)
        }
        let dodged = TestImages.pixels(renderer.render(d, scale: 1)).p
        #expect(dodged[0] > before[0] && dodged[1] > before[1])
    }
}
