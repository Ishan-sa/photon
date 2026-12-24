import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

@Suite struct BookTests {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("book-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Its left half red, its right half blue.
    func photo(_ name: String, _ w: Int, _ h: Int) throws -> String {
        let u = dir.appendingPathComponent(name), all = CGRect(x: 0, y: 0, width: w, height: h)
        let img = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: w / 2, height: h)).composited(over: CIImage(color: .blue).cropped(to: all))
        try CIContext().writePNGRepresentation(of: img, to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return u.path
    }
    func find(_ p: String) -> SlidePhoto? { FileManager.default.fileExists(atPath: p) ? SlidePhoto(PhotoItem(master: URL(fileURLWithPath: p)), EditSettings()) : nil }

    /// 0…255, from the top left, as parts of the picture.
    func pixel(_ cg: CGImage, _ x: Double, _ y: Double) -> [Int] {
        var b = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &b, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: -Int(x * Double(cg.width)), y: Int(y * Double(cg.height)) - cg.height + 1, width: cg.width, height: cg.height))
        return b.prefix(3).map(Int.init)
    }
    func isRed(_ p: [Int]) -> Bool { p[0] > 200 && p[1] < 60 && p[2] < 60 }
    func isBlue(_ p: [Int]) -> Bool { p[2] > 200 && p[0] < 60 && p[1] < 60 }

    @Test func spreadsLieAsInABook() {
        var b = Book()
        b.pages = Array(repeating: .init(.one), count: 7)
        #expect(b.spreads.map { [$0.left, $0.right] } == [[nil, 0], [nil, 1], [2, 3], [4, 5], [6, nil]])
        #expect(b.name(0) == "Front Cover" && b.name(1) == "Page 1" && b.name(6) == "Back Cover")
        b.cover = false
        #expect(b.spreads.map { [$0.left, $0.right] } == [[nil, 0], [1, 2], [3, 4], [5, 6]] && b.number(0) == 1)
        b.pages = []
        #expect(b.spreads.isEmpty)
    }

    @Test func pagesGoInsideTheCovers() {
        var b = Book()
        b.pages = [.init(.title), .init(.one), .init(.full)]
        #expect(b.insert(.init(.blank), after: 2) == 2 && b.pages[3].layout == .full)              // before the back cover
        #expect(b.insert(.init(.four), after: nil) == 3 && b.insert(.init(.six), after: 0) == 1)
        #expect(!b.canMove(0, by: 1) && !b.canMove(1, by: -1) && b.canMove(1, by: 1) && !b.canMove(4, by: 1))
        b.move(1, by: 1)
        #expect(b.pages.map(\.layout) == [.title, .one, .six, .blank, .four, .full])
        var e = Book()
        #expect(e.insert(.init(.one), after: nil) == 0)
    }

    @Test func aLayoutKeepsThePhotosThatFit() {
        var p = Book.Page(.four, ["a", "b"])
        p.cells[3] = .init("d")
        p.setLayout(.twoAcross)
        #expect(p.cells.map(\.photo) == ["a", "b"])
        p.setLayout(.one)
        #expect(p.cells.map(\.photo) == ["a"])
        p.setLayout(.nine)
        #expect(p.cells.count == 9 && p.cells[0].photo == "a" && p.cells[1].photo == nil)
        p.setLayout(.title)
        #expect(p.textSize == 40)
    }

    @Test(arguments: Book.Auto.allCases) func autoLayoutUsesEveryPhotoInOrder(_ a: Book.Auto) {
        for n in [0, 1, 2, 3, 7, 40] {
            var b = Book()
            b.cover = false
            let list = (0..<n).map { "p\($0)" }
            b.autoLayout(list, a)
            #expect(b.pages.flatMap(\.cells).compactMap(\.photo) == list && b.problem == nil)
            if a == .leftBlank { #expect(b.spreads.allSatisfy { $0.right.map { b.pages[$0].layout == .one } ?? true }) }
            b.cover = true
            b.autoLayout(list, a, title: "Maple St")
            if n > 0 { #expect(b.pages[0].layout == .title && b.pages[0].text == "Maple St" && b.pages[0].cells[0].photo == "p0" && b.pages.last?.cells[0].photo == "p\(n - 1)") } else { #expect(b.pages.isEmpty) }
        }
    }

    @Test(arguments: Book.Size.allCases) func cellsStayOnThePageAndApart(_ s: Book.Size) {
        let page = CGSize(width: s.inches.width * 72, height: s.inches.height * 72), all = CGRect(origin: .zero, size: page)
        for l in Book.Layout.allCases {
            let b = l.boxes(page)
            #expect(b.photos.count == l.count && (b.text != nil) == l.hasText)
            let every = b.photos + (l == .title ? [] : b.text.map { [$0] } ?? [])
            #expect(every.allSatisfy { all.contains($0) && $0.width > 60 && $0.height > 60 })
            for (i, r) in every.enumerated() { for q in every[(i + 1)...] { #expect(!r.intersects(q), "\(l)") } }
        }
    }

    @Test func howAPhotoLiesInItsCell() {
        let cell = CGRect(x: 10, y: 10, width: 100, height: 100), wide = CGSize(width: 400, height: 200)
        let fills = BookRenderer.lie(wide, in: cell, .init()), whole = BookRenderer.lie(wide, in: cell, .init(zoom: 0.1)), close = BookRenderer.lie(wide, in: cell, .init(zoom: 2))
        #expect(fills.whole == CGSize(width: 200, height: 100) && fills.shown == cell)
        #expect(whole.whole == CGSize(width: 100, height: 50) && whole.shown == CGRect(x: 10, y: 35, width: 100, height: 50))
        #expect(close.whole == CGSize(width: 400, height: 200) && close.shown == cell)
    }

    @Test(arguments: [nil, 36.0]) func thePartThatShows(_ preview: Double?) throws {
        let p = try photo("a.png", 400, 100)                                                   // much wider than the page, so half of it hides
        var b = Book()
        b.cover = false; b.resolution = 72; b.sharpening = .off
        for (x, left, right) in [(-1.0, true, true), (1.0, false, false), (0.0, true, false)] {
            b.pages = [.init(.full)]
            b.pages[0].cells[0] = .init(p, x: x)
            let cg = try BookRenderer(b, preview: preview, find: find).image(0)
            #expect(isRed(pixel(cg, 0.05, 0.5)) == left && isRed(pixel(cg, 0.95, 0.5)) == right && (left || isBlue(pixel(cg, 0.05, 0.5))), "\(x)")
        }
        // all of it, with the page round it
        b.pages[0].cells[0] = .init(p, zoom: 0.1)
        let cg = try BookRenderer(b, preview: preview, find: find).image(0)
        #expect(pixel(cg, 0.5, 0.05) == [255, 255, 255] && isRed(pixel(cg, 0.1, 0.5)) && isBlue(pixel(cg, 0.9, 0.5)))
    }

    @Test func aPDFForThePrinter() throws {
        var b = Book()
        let list = [try photo("a.png", 300, 200), try photo("b.png", 200, 300)]
        b.resolution = 72; b.pageNumbers = .corner; b.photoText = .filename
        b.autoLayout(list, .onePerPage, title: "Maple")
        let out = dir.appendingPathComponent("book.pdf"), made = try BookRenderer(b, find: find).pdf(to: out)
        let pdf = try #require(CGPDFDocument(out as CFURL)), page = try #require(pdf.page(at: 1))
        #expect(made.pages == 4 && pdf.numberOfPages == 4 && made.failed.isEmpty)
        #expect(page.getBoxRect(.mediaBox).size == CGSize(width: 738, height: 594) && page.getBoxRect(.trimBox) == CGRect(x: 9, y: 9, width: 720, height: 576))
        let j = try BookRenderer(b, find: find).jpegs(to: dir.appendingPathComponent("pages"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: j.url.path).sorted() == ["pages-001.jpg", "pages-002.jpg", "pages-003.jpg", "pages-004.jpg"])
    }

    @Test func photosThatAreGoneAreTold() throws {
        var b = Book()
        b.cover = false; b.resolution = 72
        b.pages = [.init(.twoAcross, [try photo("a.png", 90, 60), "/nope/x.jpg"])]
        let out = dir.appendingPathComponent("b.pdf")
        #expect(try BookRenderer(b, find: find).pdf(to: out).failed.map(\.photo.path) == ["/nope/x.jpg"])
        b.pages = [.init(.one, ["/nope/x.jpg"])]
        #expect(throws: ModuleProblem.self) { try BookRenderer(b, find: find).pdf(to: dir.appendingPathComponent("c.pdf")) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("c.pdf").path))
        // never over one of its own photos
        b.pages = [.init(.one, [try photo("d.png", 90, 60)])]
        #expect(throws: (any Error).self) { try BookRenderer(b, find: find).pdf(to: dir.appendingPathComponent("d.png")) }
        b.pages = []
        #expect(throws: ModuleProblem.self) { try BookRenderer(b, find: find).pdf(to: out) }
    }

    @Test func settingsAndFiles() throws {
        let b = try Book().merging(["size": "smallSquare", "pages": [["layout": "twoAcross", "cells": ["/a.jpg", ["photo": "/b.jpg", "zoom": 2]]], ["layout": "text", "text": "Hi"]]])
        #expect(b.pageSize == CGSize(width: 504, height: 504) && b.pages[0].cells == [.init("/a.jpg"), .init("/b.jpg", zoom: 2)] && b.pages[1].text == "Hi")
        for bad: [String: Any] in [["size": "huge"], ["bleed": 2], ["pages": [["layout": "one", "cells": [["zoom": 9]]]]], ["pages": [["layout": "nope"]]]] { #expect(throws: ModuleProblem.self, "\(bad)") { try Book().merging(bad) } }
        let store = ModuleTemplateStore<Book>(folder: dir.appendingPathComponent("Books"))
        try store.save("Maple", b)
        #expect(store.named("maple")?.settings == b)
    }

    @Test func swappingPhotos() {
        var b = Book()
        b.pages = [.init(.twoAcross, ["a", "b"]), .init(.one)]
        b.pages[0].cells[0].zoom = 2
        b.swap(.init(0, 0), .init(1, 0))
        #expect(b.pages[1].cells[0] == .init("a") && b.pages[0].cells[0].photo == nil && b.photos == ["b", "a"])
        b.swap(.init(0, 0), .init(9, 9))
        #expect(b.photos == ["b", "a"])
    }
}
