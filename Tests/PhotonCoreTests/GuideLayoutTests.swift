import CoreImage
import Foundation
import Testing
@testable import PhotonCore

@Suite struct GuideLayoutTests {
    private func x(_ g: [DocGuide]) -> [Double] { g.filter(\.vertical).map(\.position) }
    private func y(_ g: [DocGuide]) -> [Double] { g.filter { !$0.vertical }.map(\.position) }
    private let page = CGRect(x: 0, y: 0, width: 1000, height: 600)

    @Test func columnsShareTheWidth() {
        let g = GuideLayout(columns: .init(number: 4, gutter: 20)).guides(in: page)
        #expect(x(g) == [0, 235, 255, 490, 510, 745, 765, 1000] && y(g).isEmpty)
        // no gutter: neighbours share a guide
        #expect(x(GuideLayout(columns: .init(number: 4)).guides(in: page)) == [0, 250, 500, 750, 1000])
    }

    @Test func aWidthAloneMakesAsManyAsFit() {
        #expect(x(GuideLayout(columns: .init(size: 300, gutter: 50)).guides(in: page)) == [0, 300, 350, 650, 700, 1000])
        let fixed = GuideLayout(columns: .init(number: 2, size: 100, gutter: 20), centerColumns: true).guides(in: page)
        #expect(x(fixed) == [390, 490, 510, 610])
        #expect(GuideLayout(columns: .init(size: 2000)).guides(in: page).isEmpty)
        #expect(GuideLayout(columns: .init(gutter: 20)).guides(in: page).isEmpty)
    }

    @Test func rowsAndColumnsStayInsideTheMargin() {
        let g = GuideLayout(columns: .init(number: 2), rows: .init(number: 2, gutter: 10), margin: .init(top: 50, left: 100, bottom: 40, right: 100)).guides(in: page)
        #expect(Set(x(g)) == [100, 500, 900])
        #expect(Set(y(g)) == [50, 300, 310, 560])
        #expect(x(GuideLayout(margin: .init(left: 30)).guides(in: page.offsetBy(dx: 200, dy: 0))) == [230])
    }

    @Test func addsOnceAndClears() {
        var d = PhotonDocument(canvas: DocCanvas(width: 1000, height: 600))
        d.guides = [DocGuide(vertical: true, position: 500), DocGuide(vertical: false, position: 7)]
        var l = GuideLayout(columns: .init(number: 2))
        l.apply(to: &d, over: [page])
        #expect(d.guides.count == 4)
        l.apply(to: &d, over: [page])
        #expect(d.guides.count == 4)
        l.clears = true
        l.apply(to: &d, over: [page])
        #expect(x(d.guides) == [0, 500, 1000] && y(d.guides).isEmpty)
        #expect(GuideLayout.round([CGRect(x: 10, y: 20, width: 30, height: 40)]).map(\.position) == [10, 40, 20, 60])
        #expect(GuideLayout.preset("12 column")?.columns == .init(number: 12, gutter: 20))
    }
}

@Suite struct PatternPreviewTests {
    let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("p.photon"))
    var renderer: DocumentRenderer { DocumentRenderer(package: package) }

    /// A 100 × 80 canvas with a red box 40 × 20 whose middle is at `at`.
    func document(_ at: CGPoint) -> PhotonDocument {
        let l = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 40, height: 20)), fill: FillContent(.solid(RGB(1, 0, 0))),
                                             transform: LayerTransform(x: at.x, y: at.y))), name: "Box")
        return PhotonDocument(canvas: DocCanvas(width: 100, height: 80), layers: [l])
    }
    /// Which of the picture's pixels are covered, by canvas px from the top left.
    func covered(_ img: CIImage, _ p: [(Int, Int)]) -> [Bool] {
        let e = img.extent, w = Int(e.width), h = Int(e.height)
        var b = [UInt8](repeating: 0, count: w * h * 4)
        TestImages.ctx.render(img, toBitmap: &b, rowBytes: w * 4, bounds: e, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return p.map { b[($0.1 * w + $0.0) * 4 + 3] > 128 }
    }

    @Test func aLayerOverTheEdgeComesBackOnTheOtherSide() {
        let d = document(CGPoint(x: 100, y: 40)), w = PatternPreview.wrapped(d, renderer: renderer)
        #expect(d.layers.count == 1 && w.layers.count == 2 && w.layers.last == d.layers[0] && w.layers[0].id != d.layers[0].id)
        let spots = [(90, 40), (10, 40), (30, 40)]
        #expect(covered(renderer.render(d, scale: 1), spots) == [true, false, false])
        #expect(covered(renderer.render(w, scale: 1), spots) == [true, true, false])
        // in a corner it comes back in the other three
        let c = PatternPreview.wrapped(document(.zero), renderer: renderer)
        #expect(c.layers.count == 4)
        #expect(covered(renderer.render(c, scale: 1), [(5, 5), (95, 5), (5, 75), (95, 75), (50, 40)]) == [true, true, true, true, false])
        // inside, nothing changes
        #expect(PatternPreview.wrapped(document(CGPoint(x: 50, y: 40)), renderer: renderer).layers.count == 1)
    }

    @Test func groupsAndClippedLayersWrapToo() {
        var d = document(CGPoint(x: 100, y: 40))
        var top = DocLayer(.fill(FillContent(.solid(RGB(0, 0, 1)))), name: "Tint")
        top.clipped = true
        d.layers = [DocLayer(.group(GroupContent(children: d.layers + [top])), name: "Group")]
        let w = PatternPreview.wrapped(d, renderer: renderer)
        #expect(w.layers.count == 1 && w.layers[0].children.map(\.clipped) == [false, true, false, true])
        #expect(covered(renderer.render(w, scale: 1), [(10, 40), (90, 40), (50, 40)]) == [true, true, false])
    }

    @Test func tilesRepeatWithoutASeam() {
        let img = PatternPreview.tiled(document(CGPoint(x: 100, y: 40)), renderer: renderer, across: 3, down: 2)
        #expect(img.extent == CGRect(x: 0, y: 0, width: 300, height: 160))
        #expect(covered(img, [(99, 40), (100, 40), (119, 40), (121, 40), (200, 120), (50, 120)]) == [true, true, true, false, true, false])
        let small = PatternPreview.tiled(document(CGPoint(x: 100, y: 40)), renderer: renderer, across: 3, down: 1, scale: 0.33)
        #expect(small.extent == CGRect(x: 0, y: 0, width: 99, height: 26))
        var boards = document(.zero)
        boards.layers = [DocLayer(.group({ var g = GroupContent(children: boards.layers); g.artboard = Artboard(rect: CGRect(x: 0, y: 0, width: 50, height: 50)); return g }()), name: "A")]
        #expect(!PatternPreview.canShow(boards) && PatternPreview.wrapped(boards, renderer: renderer) == boards)
    }
}
