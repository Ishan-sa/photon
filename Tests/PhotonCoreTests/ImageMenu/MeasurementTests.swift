import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Analysis: what's measured, the log and the scale marker.
@Suite struct MeasurementTests {
    let dir: URL, p: DocumentPackage
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-measure-\(UUID().uuidString)", isDirectory: true)
        p = DocumentPackage(directory: dir.appendingPathComponent("m.photon"))
        try p.ensureFolders()
    }
    /// White, grey mode.
    func document(_ bits: Int = 8) -> PhotonDocument {
        var c = DocCanvas(width: 400, height: 300, ppi: 72); c.bitDepth = bits; c.colorSpace = .grayGamma22
        var d = PhotonDocument(canvas: c)
        d.layers = [DocLayer(.fill(FillContent(.solid(.white))), name: "Background")]
        return d
    }
    func bitmap(_ rows: [String]) -> SelectionBitmap { SelectionBitmap(width: rows[0].count, height: rows.count, pixels: rows.flatMap { $0.map { $0 == "#" ? 255 : 0 } }) }

    @Test func areasAndOutlines() throws {
        func one(_ r: [String]) throws -> [Measuring.Area] { try Measuring.separate(bitmap(r)).areas }
        #expect(try one(["....", ".##.", "...."]).map(\.perimeter) == [6])
        #expect(try one(["#"]).map(\.perimeter) == [4])
        // corners touching: one area; apart: two, from the top down
        #expect(try one(["#..", ".#.", "..#"]).map(\.pixels) == [3])
        let two = try one(["......", "...##.", "...##.", "..#...", ".##..."])
        #expect(two.count == 1)
        let apart = try one(["...##", "...##", ".....", "##...", "##..."])
        #expect(apart.map(\.box) == [CGRect(x: 3, y: 0, width: 2, height: 2), CGRect(x: 0, y: 3, width: 2, height: 2)])
        // a hole's edge counts
        let ring = try one((0..<30).map { y in String((0..<30).map { x in (10..<20).contains(x) && (10..<20).contains(y) ? "." : "#" }) })
        #expect(ring.count == 1 && ring[0].pixels == 800 && ring[0].perimeter == 160)
        #expect(throws: DocExporter.Failure.self) { try one(["..", ".."]) }
        // a U whose arms join only at the bottom is one
        #expect(try one(["#.#", "#.#", "###"]).count == 1)
        // speckles: too many to list
        #expect(throws: DocExporter.Failure.self) { try Measuring.separate(SelectionBitmap(width: 200, height: 200, pixels: (0..<40000).map { $0 % 2 == 0 && ($0 / 200) % 2 == 0 ? 255 : 0 })) }
    }

    @Test func circlesAndSlopes() throws {
        let c = CGSize(width: 400, height: 300)
        func perimeter(_ m: Mask) throws -> Measuring.Area { try Measuring.separate(DocumentSelection.bitmap(m, width: 400, height: 300, rasters: nil)).areas[0] }
        for r in [20.0, 60, 140] {
            let a = try perimeter(DocumentSelection.ellipse(CGRect(x: 200 - r, y: 150 - r, width: 2 * r, height: 2 * r), canvas: c))
            let round = 2 * Double.pi * r, full = Double.pi * r * r
            #expect(abs(a.perimeter - round) < 0.025 * round, "\(r): \(a.perimeter) \(a.circularity)")
            #expect(abs(Double(a.pixels) - full) < 0.01 * full); #expect(abs(a.circularity - 1) < 0.05)
        }
        let r = try perimeter(DocumentSelection.rect(CGRect(x: 30, y: 40, width: 100, height: 50), canvas: c))
        #expect(r.perimeter == 300 && r.pixels == 5000 && r.box == CGRect(x: 30, y: 40, width: 100, height: 50))
        let t = try perimeter(DocumentSelection.polygon([CGPoint(x: 20, y: 20), CGPoint(x: 320, y: 60), CGPoint(x: 120, y: 260)], canvas: c))
        let want = (90000.0 + 1600).squareRoot() + (40000.0 + 40000).squareRoot() + (10000.0 + 57600).squareRoot()
        #expect(abs(t.perimeter / want - 1) < 0.02, "\(t.perimeter) \(want)")
    }

    @Test func greyValues() throws {
        for (bits, dark, light) in [(8, 0.0, 255.0), (16, 0, 32768)] {
            var d = document(bits)
            d.layers.append(DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 200, height: 300)), fill: FillContent(.solid(.black)), transform: LayerTransform(x: 100, y: 150)))))
            // three quarters over the black, a quarter over the white
            let a = try Measuring.areas(of: DocumentSelection.rect(CGRect(x: 50, y: 100, width: 200, height: 40), canvas: d.size), in: d, renderer: DocumentRenderer(package: p)).all
            #expect(a.minimum == dark && a.maximum == light && a.median == dark, "\(bits): \(a)")
            let mean = light / 4, sum = light * 2000
            #expect(abs(a.mean - mean) < 0.01 * light); #expect(abs(a.sum - sum) < 1)
        }
        // a colour document: its greys, as Grayscale mode would have them
        var d = PhotonDocument(canvas: DocCanvas(width: 40, height: 40, ppi: 72))
        d.layers = [DocLayer(.fill(FillContent(.solid(RGB(0.5, 0.5, 0.5)))))]
        let a = try Measuring.areas(of: DocumentSelection.all, in: d, renderer: DocumentRenderer(package: p)).all
        #expect(abs(a.mean - 128) <= 2 && a.pixels == 1600, "\(a.mean)")
    }

    @Test func rowsByTheScale() throws {
        let s = MeasurementScale(pixelLength: 50, logicalLength: 2, units: "m")                         // 25 px a metre
        #expect(s.factor == 25 && s.text == "50 pixels = 2.0000 m" && MeasurementScale.standard.text == "1 pixels = 1.0000 pixels")
        let d = document(), c = d.size
        let a = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 100, height: 50), canvas: c), b = DocumentSelection.rect(CGRect(x: 200, y: 100, width: 50, height: 50), canvas: c)
        guard case .mask(let both?) = DocumentSelection.combine(a, b, op: .add) else { Issue.record("no selection"); return }
        let two = try Measuring.areas(of: both, in: d, renderer: DocumentRenderer(package: p))
        let rows = Measuring.rows(.areas(two.all, two.each), number: 3, document: "a.photon", scale: s, points: Set(MeasurementSource.selection.points))
        #expect(rows.map(\.label) == ["Measurement 3", "Measurement 3 - Feature 1", "Measurement 3 - Feature 2"])
        #expect(rows.map { $0.numbers["count"] } == [2, 1, 1] && rows.map { $0.numbers["area"] } == [12, 8, 4] && rows.map { $0.numbers["perimeter"] } == [20, 12, 8])
        #expect(rows[0].numbers["width"] == 10 && rows[0].numbers["height"] == 6 && rows[1].numbers["width"] == 4 && rows[2].text(.area) == "4.000000" && rows[0].text(.count) == "2" && rows[0].text(.length) == "")
        let line = Measuring.rows(.ruler(RulerMeasure(CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0))), number: 1, document: "a", scale: s, points: [.length, .angle, .count])[0]
        #expect(line.numbers == ["length": 4, "angle": 0, "count": 1] && line.texts.isEmpty && line.date == nil)
        #expect(Measuring.rows(.count(7), number: 1, document: "a", scale: s, points: [.count, .document])[0].text(.count) == "7")
        for bad in [MeasurementScale(pixelLength: 0), .init(logicalLength: -1), .init(units: " "), .init(pixelLength: .nan)] { #expect(bad.problem != nil) }
    }

    @Test func savedWithTheDocument() throws {
        var d = document()
        d.measurementScale = MeasurementScale(pixelLength: 12.5, logicalLength: 3, units: "miles")
        try p.write(d)
        #expect(try p.read().scale == d.measurementScale)
        var j = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: p.documentURL)) as? [String: Any])
        j["measurementScale"] = ["pixelLength": 0, "logicalLength": 1, "units": "x"]
        try JSONSerialization.data(withJSONObject: j).write(to: p.documentURL)
        #expect(try p.read().scale == .standard)
    }

    @Test func theLog() throws {
        let log = MeasurementLog(file: dir.appendingPathComponent("log.json"))
        #expect(log.sheet == MeasurementSheet() && log.sheet.columns == DataPoint.allCases)
        try log.change { s in
            s.setPoints([.length, .document], for: .ruler)
            for x in [30.0, 10, 20] { s.record(.ruler(RulerMeasure(.zero, CGPoint(x: x, y: 0))), document: "a\tb.photon", scale: .standard) }
            s.record(.count(2), document: "c", scale: .standard)
        }
        var s = log.sheet
        #expect(s.rows.map(\.label) == (1...4).map { "Measurement \($0)" } && s.next == 5)
        #expect(s.columns == [.dateTime, .document, .source, .scale, .scaleUnits, .scaleFactor, .count, .length])
        #expect(s.sorted(by: .length, ascending: true).map(\.label) == [2, 3, 1, 4].map { "Measurement \($0)" })
        #expect(s.sorted(by: .length, ascending: false).map(\.label) == [1, 3, 2, 4].map { "Measurement \($0)" })      // none: last
        #expect(s.sorted(by: nil, ascending: false).first?.label == "Measurement 4")
        let t = MeasurementSheet.text(Array(s.rows[..<2]), columns: [.document, .length, .area])
        #expect(t == "Label\tDocument\tLength\tArea\nMeasurement 1\ta b.photon\t30.000000\t\nMeasurement 2\ta b.photon\t10.000000\t\n", "\(t)")
        let u = dir.appendingPathComponent("m.txt")
        try MeasurementSheet.export(s.rows, columns: s.columns, to: u)
        #expect(try String(contentsOf: u, encoding: .utf16).hasPrefix("Label\tDate and Time\tDocument"))
        #expect(try DataSetText(u).rows.count == 4)
        #expect(throws: DocExporter.Failure.self) { try MeasurementSheet.export([], columns: [], to: u) }
        // emptied, the numbers start again
        s.rows = []; s.record(.count(1), document: "", scale: .standard)
        #expect(s.rows[0].label == "Measurement 1")
        // a damaged row is left out
        var j = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: log.file)) as? [String: Any])
        j["rows"] = [["label": 3], ["label": "kept"]]
        try JSONSerialization.data(withJSONObject: j).write(to: log.file)
        #expect(log.sheet.rows.map(\.label) == ["kept"])
    }

    @Test func scaleMarker() throws {
        var d = document(), m = ScaleMarker()
        d.measurementScale = MeasurementScale(pixelLength: 50, logicalLength: 1, units: "miles")
        m.length = 3
        let id = try m.place(in: &d)
        guard case .group(let g)? = d.layer(id)?.content else { Issue.record("no group"); return }
        #expect(d.layers.last?.id == id && d.layer(id)?.name == "Measurement Scale Marker" && g.children.count == 2)
        let bar = DocumentRenderer.bounds(of: g.children[0], in: d)!, words = DocumentRenderer.bounds(of: g.children[1], in: d)!
        #expect(bar.width == 150 && bar.minX < 20, "\(bar)")
        let under = bar.maxY - 0.5, off = abs(words.midX - bar.midX)
        #expect(words.minY >= under && words.maxY <= 300 && off < 1, "\(bar) \(words)")
        guard case .text(let t) = g.children[1].content else { Issue.record("no text"); return }
        #expect(t.plainText == "3 miles" && t.runs[0].color == .black)
        // on top, white, in place of the first
        m.textOnTop = true; m.white = true
        let two = try m.place(in: &d, replacing: true)
        #expect(ScaleMarker.markers(in: d) == [two])
        if case .group(let g)? = d.layer(two)?.content { #expect(DocumentRenderer.bounds(of: g.children[1], in: d)!.maxY <= DocumentRenderer.bounds(of: g.children[0], in: d)!.minY + 0.5) }
        m.displayText = false; try m.place(in: &d)
        #expect(ScaleMarker.markers(in: d).count == 2)
        if case .group(let g)? = d.layers.last?.content { #expect(g.children.count == 1) }
        m.length = 9
        #expect(throws: DocExporter.Failure.self) { try m.place(in: &d) }                                // 450 px in 400
        m.length = 0.001
        #expect(m.problem(d) != nil)
    }
}
