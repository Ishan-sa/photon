import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

@Suite struct PrintTests {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("print-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func photo(_ name: String, _ w: Int, _ h: Int, _ c: CIColor = .red) throws -> SlidePhoto {
        let u = dir.appendingPathComponent(name)
        try CIContext().writePNGRepresentation(of: CIImage(color: c).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)), to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return SlidePhoto(PhotoItem(master: u), EditSettings())
    }

    /// 0…255, at inches from the page's top left.
    func pixel(_ cg: CGImage, _ x: Double, _ y: Double, ppi: Double = 100) -> [Int] {
        var b = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &b, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: -(x * ppi).rounded(), y: (y * ppi).rounded() - Double(cg.height) + 1, width: Double(cg.width), height: Double(cg.height)))
        return b.prefix(3).map(Int.init)
    }
    let red = [255, 0, 0], white = [255, 255, 255], blue = [0, 0, 255]

    func plain(_ f: (inout PrintLayout) -> Void = { _ in }) -> PrintLayout {
        var s = PrintLayout()
        s.paperWidth = 4; s.paperHeight = 6; s.resolution = 100; s.sharpening = .off
        f(&s)
        return s
    }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    // MARK: Geometry

    @Test func gridCellsAndSpacing() {
        var s = plain { $0.rows = 2; $0.columns = 3; $0.spacingHorizontal = 0.3; $0.spacingVertical = 0.5 }
        #expect(near(s.cellSize.width, 0.8) && near(s.cellSize.height, 2.25))
        let p = s.places(page: 0, count: 4)
        #expect(p.count == 6 && p.map(\.source) == [.photo(0), .photo(1), .photo(2), .photo(3), nil, nil])
        #expect(near(p[5].rect.maxX, 3.5 * 72) && near(p[5].rect.maxY, 5.5 * 72) && near(p[1].rect.minX, 1.6 * 72))
        // a cell size of its own: the spacing makes up the rest, and the outer cells stay on the margins
        s.cellWidth = 0.5
        #expect(near(s.gaps.width, 0.75) && near(s.places(page: 0, count: 6)[2].rect.maxX, 3.5 * 72))
        s.keepSquare = true
        #expect(near(s.cellSize.width, 0.5) && near(s.cellSize.height, 0.5) && near(s.gaps.height, 4))
        // one cell sits in the middle
        s = plain { $0.cellWidth = 1; $0.cellHeight = 2 }
        #expect(near(s.places(page: 0, count: 1)[0].rect.midX, 2 * 72) && near(s.places(page: 0, count: 1)[0].rect.midY, 3 * 72))
        // too large a cell stops at the margins
        s.cellWidth = 9
        #expect(near(s.cellSize.width, 3))
    }

    @Test func guidesDragged() {
        // 3 x 5 in between the margins, cells of 0.8 x 2.25
        let s = plain { $0.rows = 2; $0.columns = 3; $0.spacingHorizontal = 0.3; $0.spacingVertical = 0.5 }
        #expect(near(s.dragging(.left, by: 0.25).marginLeft, 0.75) && near(s.dragging(.right, by: 0.25).marginRight, 0.25) && near(s.dragging(.top, by: -0.1).marginTop, 0.4) && near(s.dragging(.bottom, by: -0.1).marginBottom, 0.6))
        // the sliders' limits, and room for the photos
        #expect(s.dragging(.left, by: -9).marginLeft == 0 && near(s.dragging(.left, by: 9).marginLeft, 2) && near(s.dragging(.top, by: 9).marginTop, 3))
        let tight = plain { $0.columns = 8; $0.marginRight = 1.5 }
        #expect(near(tight.dragging(.left, by: 9).marginLeft, 0.5) && tight.dragging(.left, by: 9).problem == nil)
        // whichever side is held stays under the pointer
        let guides: [PrintLayout.Guide] = [.columnSpace(0, far: false), .columnSpace(0, far: true), .columnSpace(1, far: false), .columnSpace(1, far: true), .rowSpace(0, far: false), .rowSpace(0, far: true),
                                           .cellWidth(0, far: true), .cellWidth(1, far: false), .cellWidth(1, far: true), .cellWidth(2, far: false), .cellHeight(0, far: true), .cellHeight(1, far: false), .left, .right, .top, .bottom]
        for g in guides {
            for d in [0.04, -0.04] {
                let t = s.dragging(g, by: d)
                #expect(near(t.position(of: g) - s.position(of: g), d) && t.problem == nil, "\(g) by \(d)")
                // the outer cells stay on the margins
                #expect(near(t.places(page: 0, count: 6)[5].rect.maxX, (4 - t.marginRight) * 72) && near(t.places(page: 0, count: 6)[0].rect.minX, t.marginLeft * 72))
            }
        }
        var t = s.dragging(.columnSpace(0, far: false), by: -0.1)
        #expect(t.cellWidth == nil && near(t.spacingHorizontal, 0.45) && near(t.gaps.height, 0.5))
        t = s.dragging(.cellWidth(0, far: true), by: -0.1)
        #expect(near(t.cellWidth ?? 0, 0.7) && t.cellHeight == nil)
        #expect(near(s.dragging(.cellWidth(0, far: true), by: -9).cellWidth ?? 0, 0.25) && near(s.dragging(.cellWidth(0, far: true), by: 9).cellWidth ?? 0, 1))
        #expect(s.dragging(.columnSpace(0, far: true), by: -9).spacingHorizontal == 0 && near(s.dragging(.columnSpace(0, far: true), by: 9).spacingHorizontal, 1))
        // Keep Square: the cell's size stays square, spacing lets it go, as the sliders do
        let square = plain { $0.columns = 2; $0.rows = 2; $0.keepSquare = true; $0.cellWidth = 1; $0.cellHeight = 1 }
        t = square.dragging(.cellHeight(0, far: true), by: 0.2)
        #expect(t.keepSquare && near(t.cellSize.width, 1.2) && near(t.cellSize.height, 1.2))
        #expect(!square.dragging(.rowSpace(0, far: true), by: 0.2).keepSquare)
        // one cell is in the middle; cells that touch can only be pulled apart; the slider's steps
        let one = plain { $0.cellWidth = 1 }
        #expect(near(one.dragging(.cellWidth(0, far: false), by: -0.2).cellWidth ?? 0, 1.4))
        let touching = plain { $0.columns = 2 }
        #expect(near(touching.dragging(.columnSpace(0, far: false), by: 0.2).gaps.width, 0.4) && near(touching.dragging(.columnSpace(0, far: true), by: 0.2).gaps.width, 0.4))
        #expect(near(s.dragging(.left, by: 0.1234, step: 0.01).marginLeft, 0.62))
    }

    @Test func guidesUnderThePointer() {
        let s = plain { $0.rows = 2; $0.columns = 3; $0.spacingHorizontal = 0.3; $0.spacingVertical = 0.5 }
        func at(_ x: Double, _ y: Double, margins: Bool = true, cells: Bool = true) -> PrintLayout.Guide? { s.guide(at: CGPoint(x: x, y: y), near: 0.06, margins: margins, cells: cells) }
        #expect(at(0.5, 0.2) == .left && at(0.46, 2) == .left && at(0.54, 2) == .left && at(3.52, 2) == .right && at(2, 0.48) == .top && at(2, 5.53) == .bottom)
        // on a cell's side and outside it: the spacing; just inside it: the cell
        #expect(at(1.3, 2) == .columnSpace(0, far: false) && at(1.34, 2) == .columnSpace(0, far: false) && at(1.26, 2) == .cellWidth(0, far: true))
        #expect(at(1.6, 2) == .columnSpace(0, far: true) && at(1.64, 2) == .cellWidth(1, far: false) && at(1, 2.72) == .cellHeight(0, far: true) && at(1, 3.2) == .rowSpace(0, far: true))
        #expect(at(0.9, 1.5) == nil && at(1.45, 2) == nil && at(1.3, 0.2) == nil)
        // only what shows
        #expect(at(1.26, 2, cells: false) == .columnSpace(0, far: false) && at(1.3, 2, margins: false) == .cellWidth(0, far: true) && at(0.5, 0.2, margins: false) == nil)
        // cells that touch: the line is the spacing, either side of it that cell
        let touching = plain { $0.columns = 2 }
        #expect([1.95, 1.99, 2.01, 2.05].map { touching.guide(at: CGPoint(x: $0, y: 3), near: 0.06) } == [.cellWidth(0, far: true), .columnSpace(0, far: false), .columnSpace(0, far: false), .cellWidth(1, far: false)])
        // a single cell on the margins, then a smaller one
        var one = plain()
        #expect(one.guide(at: CGPoint(x: 0.5, y: 3), near: 0.06) == .left && one.guide(at: CGPoint(x: 0.54, y: 3), near: 0.06) == .cellWidth(0, far: false))
        one.cellWidth = 1
        #expect(one.guide(at: CGPoint(x: 1.47, y: 3), near: 0.06) == .cellWidth(0, far: false) && one.guide(at: CGPoint(x: 0.54, y: 3), near: 0.06) == .left)
        one.style = .picture
        #expect(one.guide(at: CGPoint(x: 0.5, y: 3), near: 0.06) == nil)
    }

    @Test func pageCounts() {
        var s = plain { $0.rows = 2; $0.columns = 2 }
        #expect([0, 1, 4, 5, 8, 9].map(s.pages) == [1, 1, 1, 2, 2, 3])
        s.repeatOne = true
        #expect(s.pages(for: 3) == 3 && s.places(page: 2, count: 3).allSatisfy { $0.source == .photo(2) })
        s = plain { $0.style = .picture; $0.cells = [.init(0, 0, 1, 1), .init(0, 0, 1, 1, page: 2)] }
        #expect(s.pages(for: 3) == 6 && s.places(page: 5, count: 3).map(\.source) == [.photo(2)])
        s.style = .custom
        s.cells = [.init(0, 0, 1, 1), .init(1, 0, 1, 1, photo: "/a.jpg"), .init(2, 0, 1, 1)]
        #expect(s.pages(for: 3) == 2 && s.places(page: 1, count: 3).map(\.source) == [.photo(2), .pinned("/a.jpg"), nil])
        s.cells = [.init(1, 0, 1, 1, photo: "/a.jpg")]
        #expect(s.pages(for: 9) == 1)
    }

    @Test func packagesFillThePage() {
        // (4) 4x5 on 8.5x11 leaves a quarter inch all round
        var s = PrintLayout(); s.style = .picture
        var fits = (0..<4).map { _ in s.add(5, 4) }
        #expect(fits.allSatisfy { $0 })
        #expect(s.packagePages == 1 && !s.overlaps && s.problem == nil)
        s.add(2, 2.5)
        #expect(s.packagePages == 2 && !s.overlaps)
        fits = [s.add(9, 12)]
        #expect(fits == [false] && s.cells.count == 5)
        // 8.5 x 11 takes the whole page: the clear edge gives way
        s.cells = []
        fits = [s.add(8.5, 11)]
        #expect(fits == [true] && s.cells[0].rect == CGRect(x: 0, y: 0, width: 8.5, height: 11))
        // Auto Layout: added in a bad order, still one page
        s.cells = [.init(3, 3, 2, 3), .init(0, 0, 2, 3), .init(0, 0, 2, 3), .init(0, 0, 2, 3), .init(0, 0, 2, 3), .init(0, 0, 2, 3), .init(0, 0, 4, 6, photo: "/a")]
        #expect(s.overlaps)
        s.autoLayout()
        #expect(!s.overlaps && s.packagePages == 1 && s.cells.count == 7 && s.cells[0].photo == "/a" && s.problem == nil)
    }

    @Test func builtInTemplatesAreSound() {
        #expect(PrintLayout.builtIns.count == 13 && Set(PrintLayout.builtIns.map(\.id)).count == 13)
        for t in PrintLayout.builtIns {
            #expect(t.settings.problem == nil, "\(t.name): \(t.settings.problem ?? "")")
            #expect(t.settings.packagePages == 1 && (t.name.contains("Overlap") || !t.settings.overlaps), "\(t.name)")
            #expect(t.settings.style == .grid || !t.settings.cells.isEmpty)
        }
    }

    @Test func settingsByName() throws {
        let s = try PrintLayout().merging(["rows": 3, "cellWidth": 2, "cells": [["width": 2, "height": 3]], "identityPlate": ["on": true, "text": "Hi"]])
        #expect(s.rows == 3 && s.cellWidth == 2 && s.cells == [.init(0, 0, 2, 3)] && s.identityPlate.size == 24)
        #expect(try s.merging(["cellWidth": NSNull()]).cellWidth == nil)
        #expect(PrintLayout.read(try JSONEncoder().encode(s)) == s)
        for bad: [String: Any] in [["x": 1], ["rows": 0], ["rows": 16], ["paperWidth": 0.2], ["marginLeft": 8.4], ["resolution": 20], ["style": "poster"], ["identityPlate": ["angle": 45]],
                                   ["cells": [["width": 9, "height": 2]]], ["cells": [["width": 2]]], ["cells": [["width": 0.1, "height": 2]]], ["cellWidth": 0]] {
            #expect(throws: (any Error).self, "\(bad)") { try PrintLayout().merging(bad) }
        }
    }

    // MARK: Pages

    @Test func fitFillAndTurn() throws {
        let p = try photo("wide.png", 300, 150)
        // 3 x 5 in between the margins: the photo is 3 x 1.5, in the middle
        var cg = try PrintRenderer(plain(), [p]).image(page: 0)
        #expect(cg.width == 400 && cg.height == 600)
        #expect(pixel(cg, 2, 3) == red && pixel(cg, 0.55, 2.3) == red && pixel(cg, 2, 2.2) == white && pixel(cg, 0.45, 3) == white)
        cg = try PrintRenderer(plain { $0.zoomToFill = true }, [p]).image(page: 0)
        #expect(pixel(cg, 0.55, 0.55) == red && pixel(cg, 3.45, 5.45) == red && pixel(cg, 0.45, 3) == white)
        // turned it's 2.5 x 5
        cg = try PrintRenderer(plain { $0.rotateToFit = true }, [p]).image(page: 0)
        #expect(pixel(cg, 2, 0.55) == red && pixel(cg, 0.8, 5.4) == red && pixel(cg, 0.7, 3) == white)
    }

    /// Rotate to Fit turns the photo to the left, as Lightroom does.
    @Test func turnsLeft() throws {
        let u = dir.appendingPathComponent("two.png")
        let two = CIImage(color: .blue).cropped(to: CGRect(x: 100, y: 0, width: 100, height: 100)).composited(over: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100)))
        try CIContext().writePNGRepresentation(of: two, to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let cg = try PrintRenderer(plain { $0.rotateToFit = true }, [SlidePhoto(PhotoItem(master: u), EditSettings())]).image(page: 0)
        #expect(pixel(cg, 2, 1) == blue && pixel(cg, 2, 5) == red)
    }

    /// A red, green, blue and white quarter each: top left, top right, bottom left, bottom right.
    func quarters(_ w: Int, _ h: Int) throws -> SlidePhoto {
        func q(_ c: CIColor, _ x: Int, _ y: Int) -> CIImage { CIImage(color: c).cropped(to: CGRect(x: x * w / 2, y: y * h / 2, width: w / 2, height: h / 2)) }
        let all = q(.red, 0, 1).composited(over: q(.green, 1, 1)).composited(over: q(.blue, 0, 0)).composited(over: q(.white, 1, 0)), u = dir.appendingPathComponent("q\(w)x\(h).png")
        try CIContext().writePNGRepresentation(of: all, to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return SlidePhoto(PhotoItem(master: u), EditSettings())
    }

    /// Zoom to Fill: the part of the photo that its cell shows, alike in the preview, a JPEG and a PDF.
    @Test func offsetsInCells() throws {
        let green = [0, 255, 0]
        // cells of 3 x 5 in: a wide photo hides its sides, a tall one its top and bottom
        let wide = try quarters(800, 400), tall = try quarters(200, 800)
        func corners(_ p: SlidePhoto, _ x: Double, _ y: Double, turn: Bool = false) throws -> [[Int]] {
            let l = plain { $0.zoomToFill = true; $0.rotateToFit = turn; $0.offsets = [.init(x, y)] }
            let r = try PrintRenderer(l, [p]), cg = try r.image(page: 0)
            let at = [(0.6, 0.6), (3.4, 0.6), (0.6, 5.4), (3.4, 5.4)].map { pixel(cg, $0.0, $0.1) }
            let seen = try PrintRenderer(l, [p], preview: 100).image(page: 0)
            #expect([(0.6, 0.6), (3.4, 0.6), (0.6, 5.4), (3.4, 5.4)].map { pixel(seen, $0.0, $0.1) } == at, "the preview")
            let u = try PrintExport.scratchPDF(PrintRenderer(l, [p]))
            defer { try? FileManager.default.removeItem(at: u) }
            let c = CGContext(data: nil, width: 400, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.scaleBy(x: 400 / 288, y: 600 / 432); c.drawPDFPage(CGPDFDocument(u as CFURL)!.page(at: 1)!)
            let pdf = c.makeImage()!
            #expect([(0.6, 0.6), (3.4, 0.6), (0.6, 5.4), (3.4, 5.4)].map { pixel(pdf, $0.0, $0.1) } == at, "the PDF")
            return at
        }
        #expect(try corners(wide, 0, 0) == [red, green, blue, white])
        #expect(try corners(wide, -1, 0) == [red, red, blue, blue])
        #expect(try corners(wide, 1, 1) == [green, green, white, white])
        #expect(try corners(tall, 0, -1) == [red, green, red, green])
        #expect(try corners(tall, 0, 1) == [blue, white, blue, white])
        // Rotate to Fit: 800 x 400 turned to the left is 3 x 6 in; its right end is at the top and still what 1 shows
        #expect(try corners(wide, 0, 0, turn: true) == [green, white, red, blue])
        let right = try PrintRenderer(plain { $0.zoomToFill = true; $0.rotateToFit = true; $0.offsets = [.init(1, 0)] }, [wide]).image(page: 0)
        #expect(pixel(right, 0.6, 3.4) == green && pixel(right, 0.6, 3.6) == red)              // the middle is 3 in down from the top edge
        let left = try PrintRenderer(plain { $0.zoomToFill = true; $0.rotateToFit = true; $0.offsets = [.init(-1, 0)] }, [wide]).image(page: 0)
        #expect(pixel(left, 0.6, 2.4) == green && pixel(left, 0.6, 2.6) == red)
    }

    @Test func draggingAPhotoInItsCell() throws {
        let wide = try quarters(800, 400)
        let r = try PrintRenderer(plain { $0.zoomToFill = true }, [wide])
        _ = try r.image(page: 0)
        // 5 in high, so 10 wide in a cell of 3
        let p = try #require(r.placed[0])
        #expect(p.photo == wide.item.id.path && !p.turned && abs(p.hidden.width - 7 * 72) < 0.01 && abs(p.hidden.height) < 0.01)
        #expect(p.dragged(.zero, by: CGSize(width: 1.75 * 72, height: 90)) == CGPoint(x: -0.5, y: 0))          // to the right shows more of the left
        #expect(p.dragged(CGPoint(x: 0.5, y: 0.3), by: CGSize(width: -999, height: 5)) == CGPoint(x: 1, y: 0.3))
        let turned = PrintRenderer.Placed(photo: "/a", hidden: CGSize(width: 0, height: 72), turned: true)
        #expect(turned.dragged(.zero, by: CGSize(width: 9, height: 18)) == CGPoint(x: 0.5, y: 0))               // down shows more of the top: the photo's right end
        #expect(turned.dragged(.zero, by: CGSize(width: 0, height: -999)) == CGPoint(x: -1, y: 0))
        // without Zoom to Fill nothing is hidden
        let fit = try PrintRenderer(plain(), [wide])
        _ = try fit.image(page: 0)
        #expect(fit.placed[0]?.hidden == .zero)
        // one cache for many drawings: an edit, a watermark and an offset are never mixed up
        let cache = PrintRenderer.Cache()
        func drawn(_ e: EditSettings, _ x: Double, _ bright: Double = 0) throws -> [Int] {
            let l = plain { $0.zoomToFill = true; $0.offsets = [.init(x, 0)]; $0.brightness = bright }
            return pixel(try PrintRenderer(l, [SlidePhoto(wide.item, e)], preview: 100, cache: cache).image(page: 0), 2, 1)
        }
        var dark = EditSettings(); dark.light.exposure = -2
        #expect(try drawn(EditSettings(), -1) == red && drawn(EditSettings(), 1) == [0, 255, 0] && drawn(EditSettings(), -1) == red)
        #expect(try drawn(dark, -1)[0] < 200 && drawn(EditSettings(), -1) == red)
    }

    @Test func offsetsAreKeptWithPhotosAndCells() throws {
        var s = plain { $0.zoomToFill = true }
        s.setOffset(CGPoint(x: 0.5, y: 3), of: "/a", cell: 0)
        #expect(s.offset(of: "/a", cell: 7) == CGPoint(x: 0.5, y: 1) && s.offset(of: "/b", cell: 0) == .zero && s.problem == nil)
        s.offsets.append(.init(0, -1))
        #expect(s.offset(of: "/b", cell: 0) == CGPoint(x: 0, y: -1) && s.offset(of: "/a", cell: 0) == CGPoint(x: 0.5, y: 1))
        s.setOffset(.zero, of: "/b", cell: 0)
        #expect(s.offset(of: "/b", cell: 0) == .zero)
        // a package: each cell has its own, and the cell keeps it through Auto Layout and a template
        s.style = .custom; s.cells = [.init(0, 0, 1, 1), .init(0, 0, 2, 3, photo: "/p")]
        s.setOffset(CGPoint(x: 1, y: 0), of: "/a", cell: 0)
        s.setOffset(CGPoint(x: -1, y: 0), of: "/p", cell: 1)
        #expect(s.offset(of: "/a", cell: 0).x == 1 && s.offset(of: "/a", cell: 1).x == 0.5)
        s.autoLayout()
        let i = try #require(s.cells.firstIndex { $0.photo == "/p" })
        #expect(s.offset(of: "/p", cell: i).x == -1 && s.offset(of: "/a", cell: 1 - i).x == 1)
        #expect(PrintLayout.read(try JSONEncoder().encode(s)) == s)
        let t = s.forTemplate
        #expect(t.offsets == [.init(0, -1)] && t.cells[i].offsets == [.init(-1, 0, photo: "/p")] && t.cells[1 - i].offsets.isEmpty)
        // many photos: the oldest go, and the settings stay readable
        s.style = .grid
        for n in 0..<700 { s.setOffset(CGPoint(x: 1, y: 1), of: "/\(n)", cell: 0) }
        #expect(s.offsets.count == PrintLayout.offsetsKept && s.offset(of: "/699", cell: 0).x == 1 && s.offset(of: "/zz", cell: 0).y == -1 && s.problem == nil)
        #expect(throws: (any Error).self) { try PrintLayout().merging(["offsets": [["x": 2]]]) }
        #expect(throws: (any Error).self) { try PrintLayout().merging(["cells": [["width": 2, "height": 2, "offsets": [["y": -1.5]]]]]) }
        #expect(try PrintLayout().merging(["offsets": [["y": -1]]]).offsets == [.init(0, -1)])
    }

    /// A layout and a template from before offsets.
    @Test func olderLayoutsStillLoad() throws {
        var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(PrintLayout.builtIns.first { $0.name == "Custom Square" }!.settings)) as? [String: Any])
        o["offsets"] = nil
        o["cells"] = (o["cells"] as! [[String: Any]]).map { $0.filter { $0.key != "offsets" } }
        let s = PrintLayout.read(try JSONSerialization.data(withJSONObject: o))
        #expect(s == PrintLayout.builtIns.first { $0.name == "Custom Square" }!.settings)
        let folder = dir.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["name": "Old", "show": o]).write(to: folder.appendingPathComponent("a.json"))
        #expect(ModuleTemplateStore<PrintLayout>(folder: folder).named("old")?.settings == s)
    }

    @Test func strokeBackgroundPlateAndText() throws {
        let p = try photo("a.png", 300, 500)
        var cg = try PrintRenderer(plain { $0.stroke = true; $0.strokeColor = .init(0, 0, 1); $0.strokeWidth = 7.2; $0.pageColor = true; $0.background = .black }, [p]).image(page: 0)
        #expect(pixel(cg, 0.55, 3) == blue && pixel(cg, 0.7, 3) == red && pixel(cg, 0.2, 3) == [0, 0, 0])
        func dark(_ cg: CGImage, _ r: CGRect) -> Int {
            stride(from: r.minX, to: r.maxX, by: 0.01).reduce(0) { n, x in n + stride(from: r.minY, to: r.maxY, by: 0.01).count { pixel(cg, x, $0)[1] < 100 } }
        }
        // the plate at the bottom, turned to the left side, and on every image
        let foot = CGRect(x: 1, y: 5.52, width: 2, height: 0.25), side = CGRect(x: 0.24, y: 2, width: 0.25, height: 2)
        func plate(_ f: (inout PrintLayout.IdentityPlate) -> Void) throws -> CGImage {
            try PrintRenderer(plain { $0.identityPlate.on = true; $0.identityPlate.text = "MMMMMM"; $0.identityPlate.size = 14; f(&$0.identityPlate) }, [p]).image(page: 0)
        }
        cg = try plate { _ in }
        #expect(dark(cg, foot) > 100 && dark(cg, side) == 0)
        cg = try plate { $0.anchor = .left; $0.angle = 270 }
        #expect(dark(cg, side) > 100 && dark(cg, foot) == 0)
        cg = try plate { $0.everyImage = true; $0.color = .init(0, 0, 1) }
        #expect(dark(cg, foot) == 0 && stride(from: 1.5, to: 2.5, by: 0.01).contains { pixel(cg, $0, 3)[2] > 200 })
        // a caption takes its line from the cell
        cg = try PrintRenderer(plain { $0.caption = .custom; $0.customText = "MMMMMM"; $0.captionSize = 14; $0.zoomToFill = true }, [p]).image(page: 0)
        #expect(pixel(cg, 0.6, 5.4) == white && pixel(cg, 0.6, 5.15) == red)
        #expect(stride(from: 1.4, to: 2.6, by: 0.01).contains { pixel(cg, $0, 5.36) == [0, 0, 0] })
        // numbers and the job's details at the foot of the page
        cg = try PrintRenderer(plain { $0.pageNumbers = true; $0.pageInfo = true }, [p]).image(page: 0)
        #expect(dark(cg, CGRect(x: 3.3, y: 5.55, width: 0.5, height: 0.25)) > 10 && dark(cg, CGRect(x: 0.2, y: 5.55, width: 1, height: 0.25)) > 10)
    }

    /// Photo info keeps its size and ends in “…” at the cell's edge.
    @Test func longCaptionsEndInDots() throws {
        let p = try photo("a.png", 300, 500)
        func ink(_ words: String) throws -> (x: [Int], y: [Int]) {
            let cg = try PrintRenderer(plain { $0.caption = .custom; $0.customText = words; $0.captionSize = 14; $0.zoomToFill = true }, [p]).image(page: 0)
            var xs = Set<Int>(), ys = Set<Int>()
            for x in 0..<400 { for y in 522..<560 where pixel(cg, Double(x) / 100, Double(y) / 100)[1] < 128 { xs.insert(x); ys.insert(y) } }
            return (xs.sorted(), ys.sorted())
        }
        let short = try ink("MMMM"), long = try ink(String(repeating: "M", count: 60)), lines = try ink("MM\nMM")
        #expect(long.x.first! >= 50 && long.x.last! <= 350 && long.x.last! - long.x.first! > 270)
        // as tall as a short one, so not made smaller; the last marks are three dots on the baseline
        #expect(long.y == short.y && lines.y == short.y)
        let dots = stride(from: long.x.count - 1, to: 0, by: -1).count { long.x[$0] - long.x[$0 - 1] > 1 && long.x[$0] > long.x.last! - 18 }
        #expect(dots >= 2)
        // no room for a letter: nothing, and no trouble
        _ = try PrintRenderer(plain { $0.columns = 12; $0.caption = .custom; $0.customText = "MMMMMM"; $0.captionSize = 72 }, [p]).image(page: 0)
    }

    @Test func packageBordersAndCutGuides() throws {
        let a = try photo("a.png", 200, 200), b = try photo("b.png", 200, 200, .blue)
        let s = plain { $0.style = .custom; $0.zoomToFill = true; $0.photoBorder = 7.2; $0.cells = [.init(0.5, 0.5, 2, 2), .init(1.5, 1.5, 2, 2)]; $0.cutGuides = .lines }
        let cg = try PrintRenderer(s, [a, b]).image(page: 0)
        // the second lies over the first, its border too
        #expect(pixel(cg, 1, 1) == red && pixel(cg, 2, 2) == blue && pixel(cg, 1.55, 2) == white && pixel(cg, 0.55, 1) == white)
        #expect(pixel(cg, 0.5, 5)[0] < 250 && pixel(cg, 1, 5) == white)
    }

    @Test func profilesAndAdjustments() throws {
        let grey = try photo("g.png", 100, 100, CIColor(red: 0.5, green: 0.5, blue: 0.5))
        func middle(_ f: (inout PrintLayout) -> Void) throws -> Int { pixel(try PrintRenderer(plain(f), [grey]).image(page: 0), 2, 3)[1] }
        #expect(abs(try middle { _ in } - 128) <= 1)
        let up = try middle { $0.brightness = 50 }, down = try middle { $0.brightness = -50 }
        #expect(up > 145 && down < 110)
        #expect(abs(try middle { $0.contrast = 60 } - 128) <= 2)
        for p in ["sRGB", "displayP3", "adobeRGB"] {
            let r = try PrintRenderer(plain { $0.profile = p }, [grey]), cg = try r.image(page: 0)
            #expect(abs(pixel(cg, 2, 3)[1] - 128) <= 2 && cg.colorSpace?.name == r.space.name, "\(p)")
        }
        #expect(throws: (any Error).self) { try PrintRenderer(plain { $0.profile = "/nope.icc" }, [grey]) }
        // Lightroom's Print has RGB profiles only
        let cmyk = "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"
        if FileManager.default.fileExists(atPath: cmyk) { #expect(throws: (any Error).self) { try PrintRenderer(plain { $0.profile = cmyk }, [grey]) } }
    }

    // MARK: Files

    @Test func files() throws {
        let photos = [try photo("a.png", 300, 200), try photo("b.png", 200, 300)]
        var m = try PrintExport.pdf(PrintRenderer(plain(), photos), to: dir.appendingPathComponent("o.pdf"))
        let pdf = try #require(CGPDFDocument(m.url as CFURL))
        #expect(m.pages == 2 && pdf.numberOfPages == 2 && pdf.page(at: 1)?.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 288, height: 432))
        m = try PrintExport.jpeg(PrintRenderer(plain { $0.columns = 2 }, photos), to: dir.appendingPathComponent("one.jpg"))
        let src = try #require(CGImageSourceCreateWithURL(m.url as CFURL, nil)), props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        #expect(m.url.lastPathComponent == "one.jpg" && props?[kCGImagePropertyDPIWidth] as? Double == 100 && props?[kCGImagePropertyPixelWidth] as? Int == 400)
        m = try PrintExport.jpeg(PrintRenderer(plain(), photos), to: dir.appendingPathComponent("many.jpg"))
        let names = try FileManager.default.contentsOfDirectory(atPath: m.url.path).sorted()
        #expect(m.url.lastPathComponent == "many" && names == ["many-001.jpg", "many-002.jpg"])
        // over a photo it's made from: never
        #expect(throws: (any Error).self) { try PrintExport.pdf(PrintRenderer(plain(), photos), to: photos[0].item.master) }
        // stopped: nothing is left
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(throws: CancellationError.self) { try PrintExport.jpeg(PrintRenderer(plain(), photos), to: dir.appendingPathComponent("stop.jpg"), cancelled: { true }) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == before)
    }

    @Test func unreadablePhotos() throws {
        let good = try photo("a.png", 300, 200), u = dir.appendingPathComponent("bad.jpg")
        try Data("not a photo".utf8).write(to: u)
        let bad = SlidePhoto(PhotoItem(master: u), EditSettings())
        let r = try PrintRenderer(plain { $0.columns = 2 }, [bad, good])
        let m = try PrintExport.pdf(r, to: dir.appendingPathComponent("o.pdf"))
        #expect(m.failed.map(\.photo.lastPathComponent) == ["bad.jpg"])
        #expect(throws: (any Error).self) { try PrintExport.pdf(PrintRenderer(plain(), [bad]), to: dir.appendingPathComponent("p.pdf")) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("p.pdf").path))
        #expect(throws: (any Error).self) { try PrintExport.pdf(PrintRenderer(plain(), []), to: dir.appendingPathComponent("q.pdf")) }
        #expect(throws: (any Error).self) { try PrintExport.pdf(PrintRenderer(plain { $0.style = .picture }, [good]), to: dir.appendingPathComponent("q.pdf")) }
    }

    @Test func templates() throws {
        let store = ModuleTemplateStore<PrintLayout>(folder: dir.appendingPathComponent("t"))
        try store.save("Mine", plain { $0.rows = 4 })
        #expect(store.named("mine")?.settings.rows == 4 && store.list().count == 1)
        #expect(throws: (any Error).self) { try store.save("Triptych", plain()) }
    }

    @Test func anotherPaperNeverBreaksALayout() {
        for t in PrintLayout.builtIns {
            for (w, h) in [(4.0, 6.0), (6, 4), (8.268, 11.693), (11, 8.5), (1, 1), (60, 2), (13, 19)] {
                var l = t.settings
                l.setPaper(w, h)
                #expect(l.problem == nil, "\(t.name) on \(w) × \(h): \(l.problem ?? "")")
                #expect(l.paperWidth == w && l.paperHeight == h && l.cells.count == t.settings.cells.count)
                let page = CGRect(x: -0.01, y: -0.01, width: w * 72 + 0.02, height: h * 72 + 0.02)
                #expect(l.places(page: 0, count: 5).allSatisfy { page.contains($0.rect) }, "\(t.name) on \(w) × \(h)")
            }
        }
    }
}
