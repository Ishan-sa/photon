import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Every case of the zoo out to PSD and back: the same picture, and nothing lost that isn't in the
/// list below (each entry is either rebuilt as pixels, which the export's report says, or noted).
struct ComposePSDRoundTripTests {
    @Test(arguments: ComposeZoo.formats)
    func psdRoundTripKeepsThePicture(_ format: DocPixelFormat) throws {
        let zoo = try ComposeZoo(format)
        var bad: [String] = []
        for c in try zoo.all() {
            let r = DocumentRenderer(package: zoo.package)
            let (data, report) = try PSDExport.data(c.doc, renderer: r)
            let result = try PSDImport.read(data: data, into: zoo.package)
            let back = result.document
            #expect(back.canvas == c.doc.canvas, "\(c.name): \(back.canvas)")
            let a = ZooPixels.shown(c.doc, r), b = ZooPixels.shown(back, DocumentRenderer(package: zoo.package))
            let worst = ZooPixels.worst(a, b), mean = ZooPixels.mean(a, b)
            // dissolve's speckle is drawn from the layer's id; a baked adjustment covers soft edges twice
            if c.name == "blend dissolve" { continue }
            // these jump at a threshold: a value rounded into the file may land on its other side
            if ["adjustment threshold", "blend darkerColor", "blend lighterColor", "blend hardMix", "blend saturation"].contains(c.name), mean < 1 { continue }
            if mean > 0.8 || worst > 26 { bad.append("\(c.name): worst \(String(format: "%.1f", worst)), mean \(String(format: "%.2f", mean))") }

            // what the layer is afterwards
            func shape(_ ls: [DocLayer]) -> [String] {
                ls.flatMap { l in ["\(l.name)|\(l.visible)|\(l.clipped)|\(l.isGroup)|\(l.colorLabel)|\(l.locks)|\(l.mask != nil)|\(l.vectorMask != nil)"] + shape(l.children) }
            }
            let was = shape(c.doc.layers).filter { !$0.hasPrefix("Backdrop") }, now = shape(back.layers).filter { !$0.hasPrefix("Backdrop") }
            if was != now, report.rasterized.isEmpty, report.bakedStyles.isEmpty { bad.append("\(c.name): layers were \(was), are \(now)") }
            // pixels made of something editable are reported
            if let l = c.doc.layer(c.layer), PSDExport.Builder.editable(l), let n = back.allLayers.first(where: { $0.name == l.name }),
               case .paint = n.content, !report.pixels.contains(l.name) { bad.append("\(c.name): became pixels, and the report doesn't say so") }
        }
        ComposeOperationTests.report(bad, "PSD round trips at \(format.space)/\(format.bits)")
    }

    @Test func guidesPathsAndLabelsRoundTrip() throws {
        let zoo = try ComposeZoo(.legacy)
        for c in try zoo.trees() where c.name.hasPrefix("guides") {
            let (data, report) = try PSDExport.data(c.doc, renderer: DocumentRenderer(package: zoo.package))
            let back = try PSDImport.read(data: data, into: zoo.package).document
            #expect(back.guides == c.doc.guides)
            #expect(back.paths.map(\.name) == ["Path 1"])
            let a = c.doc.paths[0].path.bounds, b = try #require(back.paths.first).path.bounds
            #expect(abs(a.minX - b.minX) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.maxY - b.maxY) < 0.01)
            let w = try #require(back.workPath).bounds
            #expect(abs(w.minX - 2) < 0.01 && abs(w.minY - 3) < 0.01 && abs(w.width - 20) < 0.01 && abs(w.height - 10) < 0.01)
            #expect(back.savedSelections.map(\.name) == ["Alpha 1"] && !report.notes.contains { $0.contains("Alpha 1") })     // PSDChannels.swift
        }
    }

    /// A mask's link, a mask made of shapes and a live shape's settings aren't in the file, and the report says whose.
    @Test func whatAPSDCantHoldIsInTheNotes() throws {
        let zoo = try ComposeZoo(.legacy)
        func notes(_ l: DocLayer) throws -> [String] { try PSDExport.data(zoo.document([l]), renderer: DocumentRenderer(package: zoo.package)).1.notes }
        var l = try zoo.pixels(); l.name = "Sea"
        #expect(try notes(l).isEmpty)
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 1, y2: 1))]))
        var n = try notes(l)
        #expect(n.count == 1 && n[0].contains("“Sea”") && n[0].contains("saved as pixels"), "\(n)")
        l.mask?.linked = false
        n = try notes(l)
        #expect(n.count == 2 && n.contains { $0.contains("“Sea”") && $0.contains("linked") }, "\(n)")
        l.mask = LayerMask(Mask(base: 0)); l.mask?.linked = false
        n = try notes(l)
        #expect(n.count == 1 && n[0].contains("linked"), "\(n)")
        let path = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 30, height: 20))
        var s = DocLayer(.shape(ShapeContent(path: path, live: .rectangle(width: 30, height: 20, radii: [4, 4, 4, 4]), transform: LayerTransform(x: 30, y: 20))), name: "Button")
        n = try notes(s)
        #expect(n.count == 1 && n[0].contains("“Button”") && n[0].contains("live shape"), "\(n)")
        s = DocLayer(.shape(ShapeContent(path: path, transform: LayerTransform(x: 30, y: 20))), name: "Button")
        #expect(try notes(s).isEmpty)
    }

    /// Colours in effects, adjustments and artboards are written as the document's numbers.
    @Test func coloursAreTheDocumentsNumbers() throws {
        let zoo = try ComposeZoo(ComposeZoo.formats[3])
        var l = try zoo.pixels()
        l.styles = [.colorOverlay(StyleColorOverlay(color: zoo.vivid))]
        var pf = PhotoFilter(); pf.color = zoo.vivid
        let d = zoo.document([l, DocLayer(.adjustment(.photoFilter(pf)), name: "PF")])
        let (f, _) = try PSDExport.file(d, renderer: DocumentRenderer(package: zoo.package))
        let rec = try #require(f.layers.first { $0.name == "Pixels" })
        let read = try #require(PSDEffects.read(rec) { _, _ in nil })
        guard case .colorOverlay(let o)? = read.styles.first else { Issue.record("no overlay"); return }
        #expect(abs(o.color.r - 0.15) < 0.01 && abs(o.color.g - 0.75) < 0.01 && abs(o.color.b - 0.2) < 0.01, "\(o.color)")
        let back = try PSDImport.read(data: f.write(), into: zoo.package).document
        guard case .adjustment(.photoFilter(let q))? = back.layers.last?.content else { Issue.record("no filter"); return }
        #expect(abs(q.color.r - zoo.vivid.r) < 0.02 && abs(q.color.g - zoo.vivid.g) < 0.02, "\(q.color)")
    }
}
