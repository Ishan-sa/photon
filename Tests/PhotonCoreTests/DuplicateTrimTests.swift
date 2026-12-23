import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Duplicate, and Trim's Based On and Trim Away.
@Suite struct DuplicateTrimTests {
    /// A 4000 × 3000 white document with a black box at `box` and a green line `line`.
    static func document(_ box: CGRect, _ body: (CGContext) -> Void = { _ in }) throws -> (PhotonDocument, DocumentPackage, URL) {
        let c = try #require(CGContext(data: nil, width: 4000, height: 3000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 4000, height: 3000))
        c.translateBy(x: 0, y: 3000); c.scaleBy(x: 1, y: -1)
        c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(box)
        body(c)
        return try CropAndStraightenTests.document(try #require(c.makeImage()))
    }

    @Test func trimsToThePixel() throws {
        let box = CGRect(x: 701, y: 403, width: 2222, height: 1777)
        let (d, p, dir) = try Self.document(box)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = DocumentRenderer(package: p)
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .topLeftColor) == box)
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .bottomRightColor) == box)
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .transparent) == nil)
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .topLeftColor, sides: [.top, .right]) == CGRect(x: 0, y: 403, width: 2923, height: 2597))
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .topLeftColor, sides: []) == nil)
    }

    @Test func eachCornerHasItsOwnColour() throws {
        // a red band along the bottom: it's a frame for the bottom-right pixel only
        let (d, p, dir) = try Self.document(CGRect(x: 1000, y: 1000, width: 500, height: 500)) { c in
            c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 2801, width: 4000, height: 199))
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = DocumentRenderer(package: p)
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .topLeftColor) == CGRect(x: 0, y: 1000, width: 4000, height: 2000))
        #expect(DocumentOps.trimRect(d, renderer: r, basis: .bottomRightColor) == CGRect(x: 0, y: 0, width: 4000, height: 2801))
    }

    @Test func aDuplicateIsItsOwn() throws {
        var (d, p, dir) = try Self.document(CGRect(x: 100, y: 100, width: 200, height: 200))
        defer { try? FileManager.default.removeItem(at: dir) }
        d.layers.append(DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red"))
        d.layers[1].opacity = 0.5
        d.addComp(name: "Red on")
        let files = try FileManager.default.subpathsOfDirectory(atPath: p.directory.path).sorted()

        let whole = try DuplicateDocument.make(d, in: p, to: dir.appendingPathComponent("a.photon"))
        #expect(whole.document == d && whole.package.directory != p.directory)
        #expect(try whole.package.read().layers == d.layers)
        #expect(d.referencedFiles.allSatisfy { FileManager.default.fileExists(atPath: whole.package.assetURL($0).path) })

        let one = try DuplicateDocument.make(d, in: p, to: dir.appendingPathComponent("b.photon"), merged: true)
        #expect(one.document.layers.count == 1 && one.document.comps.isEmpty && !one.document.layers[0].isBackground && one.document.layers[0].name == "Layer 1")
        let look = try CropAndStraightenTests.pixels(.init(document: d, package: p, photo: .init(center: .zero, size: .zero, angle: 0)))
        let same = try CropAndStraightenTests.pixels(.init(document: one.document, package: one.package, photo: .init(center: .zero, size: .zero, angle: 0)))
        for (x, y) in [(50, 50), (200, 200), (3900, 2900)] { #expect(zip(look(x, y), same(x, y)).allSatisfy { abs($0 - $1) <= 1 }) }

        d.layers[0].isBackground = true
        #expect(try DuplicateDocument.make(d, in: p, to: dir.appendingPathComponent("c.photon"), merged: true).document.layers[0].isBackground)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: p.directory.path).sorted() == files)
    }

    @Test func names() {
        #expect(DuplicateDocument.name(of: "scan") == "scan copy")
        #expect(DuplicateDocument.name(of: "scan") { ["scan copy", "scan copy 2"].contains($0) } == "scan copy 3")
    }
}
