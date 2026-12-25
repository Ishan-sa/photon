import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// File ▸ Automate's PDF Presentation and Conditional Mode Change.
@Suite struct AutomateTests {
    private func rendered(_ p: CGPDFPage) -> CGImage {
        let b = p.getBoxRect(.mediaBox)
        let c = CGContext(data: nil, width: Int(b.width.rounded()), height: Int(b.height.rounded()), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.drawPDFPage(p)
        return c.makeImage()!
    }

    private func pictures(_ u: URL) throws -> [ContactSheet.Source] {
        try ScriptsTests.save(ScriptsTests.drawing(300, 200, (200, 40, 40)), u.appendingPathComponent("a.png"), [kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72])
        try ScriptsTests.save(ScriptsTests.drawing(200, 400, (40, 90, 200)), u.appendingPathComponent("b.png"), [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144])
        return SourceFiles.list([u]).map { ContactSheet.Source($0) }
    }

    @Test func aPageForEachPicture() throws {
        let u = try ScriptsTests.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        let files = try pictures(u)
        var p = PDFPresentation()
        #expect(!p.presentation && p.background == .white && p.include.isEmpty && p.fontSize == 12 && p.advance == 5 && p.transition == .none)
        let plain = u.appendingPathComponent("plain.pdf")
        #expect(try p.run(files, to: plain).pages == 2)
        var pdf = try #require(CGPDFDocument(plain as CFURL))
        #expect(pdf.numberOfPages == 2 && pdf.page(at: 1)!.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(pdf.page(at: 2)!.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 100, height: 200))                  // 200 × 400 at 144 ppi
        #expect(ScriptsTests.near(ScriptsTests.rgb(rendered(pdf.page(at: 1)!), 150, 100), [200, 40, 40], 5))

        // the name under it: a line of 12 × 1.35, rounded up, and 12 around it
        p.include = [.filename, .extension]; p.background = .black
        let named = u.appendingPathComponent("named.pdf")
        _ = try p.run(files, to: named)
        pdf = try #require(CGPDFDocument(named as CFURL))
        #expect(pdf.page(at: 1)!.getBoxRect(.mediaBox).height == 229)
        let page = rendered(pdf.page(at: 1)!)
        #expect(ScriptsTests.near(ScriptsTests.rgb(page, 5, 220), [0, 0, 0]) && ScriptsTests.near(ScriptsTests.rgb(page, 5, 190), [200, 40, 40], 5))
        #expect((130..<170).contains { x in (205..<226).contains { ScriptsTests.rgb(page, x, $0)[0] > 150 } })
        #expect(throws: (any Error).self) { try p.run(files, to: files[0].url) }                                      // never over a source
        p.fontSize = 1
        #expect(throws: (any Error).self) { try p.run(files, to: u.appendingPathComponent("x.pdf")) }
    }

    @Test(arguments: PDFPresentation.Transition.allCases) func aPresentationTurnsItsPages(t: PDFPresentation.Transition) throws {
        let u = try ScriptsTests.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        var p = PDFPresentation()
        p.presentation = true; p.advance = 3.5; p.transition = t
        let to = u.appendingPathComponent("show.pdf")
        _ = try p.run(try pictures(u), to: to)
        let pdf = try #require(CGPDFDocument(to as CFURL))
        var name: UnsafePointer<CChar>?
        #expect(pdf.numberOfPages == 2 && CGPDFDictionaryGetName(pdf.catalog!, "PageMode", &name) && name.map { String(cString: $0) } == "FullScreen")
        for i in 1...2 {
            let page = try #require(pdf.page(at: i)), d = try #require(page.dictionary)
            var s: CGPDFReal = 0, trans: CGPDFDictionaryRef?
            #expect(CGPDFDictionaryGetNumber(d, "Dur", &s) && s == 3.5)
            #expect(CGPDFDictionaryGetDictionary(d, "Trans", &trans) == (t != .none))
            if let trans, let want = t.pdf?.split(separator: " ")[1] { #expect(CGPDFDictionaryGetName(trans, "S", &name) && "/" + String(cString: name!) == want) }
            #expect(ScriptsTests.near(ScriptsTests.rgb(rendered(page), 50, 100), i == 1 ? [200, 40, 40] : [40, 90, 200], 5))
        }
    }

    @Test func modesChangeWhenTheyAreAskedFor() throws {
        let u = try ScriptsTests.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        let pkg = DocumentPackage(directory: u.appendingPathComponent("a.photon"))
        try pkg.ensureFolders()
        let r = DocumentRenderer(package: pkg)
        for bits in [8, 16] {
            for target in ConditionalMode.Mode.targets {
                var d = DocumentFactory.blank(width: 40, height: 30, background: .white, bitDepth: bits)
                d.layers.append(ScriptsTests.box("box", CGRect(x: 5, y: 5, width: 20, height: 20), RGB(0.8, 0.2, 0.1)))
                let was = d
                #expect(try ConditionalMode(sources: [.cmyk, .grayscale], target: target).run(on: &d, renderer: r) == false && d == was)
                #expect(try ConditionalMode(sources: [.rgb, .lab], target: target).run(on: &d, renderer: r) == (target != .rgb))
                #expect(ConditionalMode.Mode(d.canvas) == target, "RGB, \(bits) bits, to \(target.label)")
                // and from there to each of the others
                for next in ConditionalMode.Mode.targets where next != target {
                    var e = d
                    #expect(try ConditionalMode(sources: Set(ConditionalMode.Mode.allCases), target: next).run(on: &e, renderer: r))
                    #expect(ConditionalMode.Mode(e.canvas) == next, "\(target.label) to \(next.label)")
                }
            }
        }
    }
}
