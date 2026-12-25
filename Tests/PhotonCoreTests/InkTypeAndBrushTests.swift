import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photoshop's type and shapes, and brushes with colours of their own, in CMYK and Lab documents.
struct InkTypeAndBrushTests {
    static let black = InkProfile.generic.color(Ink(0, 0, 0, 1))

    private static func document(_ space: DocColorSpace, bits: Int = 8) throws -> (PhotonDocument, DocumentPackage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ink-type-\(UUID().uuidString).photon")
        let d = PhotonDocument(canvas: DocCanvas(width: 200, height: 120, ppi: 72, colorSpace: space, bitDepth: bits))
        let p = DocumentPackage(directory: url)
        try p.ensureFolders()
        return (d, p)
    }
    private static func type(_ c: RGB) -> TextContent {
        var r = TextRun("HI")
        r.size = 80; r.color = c
        return TextContent(runs: [r], transform: LayerTransform(x: 100, y: 60))
    }
    /// The most of each ink anywhere, percent.
    private static func most(_ d: PhotonDocument, _ p: DocumentPackage) -> [Double] {
        let v = InkDocumentTests.all(d, DocumentRenderer(package: p))
        return (0..<4).map { c in Double(stride(from: c, to: v.count, by: 5).map { v[$0] }.max() ?? 0) / 655.35 }
    }

    /// Black type and shapes stay black ink through a PSD another program could have written, as they
    /// came and once they're changed here.
    @Test func blackStaysBlackInk() throws {
        var (d, package) = try Self.document(.workingCMYK)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        var st = ShapeStroke()
        st.color = Self.black; st.width = 6
        d.layers = [DocLayer(.text(Self.type(Self.black)), name: "Type"),
                    DocLayer(.shape(ShapeGeometry.make(.rectangle(width: 150, height: 90, radii: [0, 0, 0, 0]), centre: CGPoint(x: 100, y: 60), fill: nil, stroke: st)), name: "Frame")]
        var (f, _) = try PSDExport.file(d, renderer: DocumentRenderer(package: package))
        f.resources.removeAll { $0.id == PSDType.recordResource }
        #expect(f.layers.contains { $0.block(PSDType.key) != nil } && f.layers.contains { $0.block(PSDShape.strokeKey) != nil })

        let (_, other) = try Self.document(.workingCMYK)
        defer { try? FileManager.default.removeItem(at: other.directory) }
        var e = try PSDImport.read(data: f.write(), into: other).document
        guard case .text(var t)? = e.layers.first(where: { $0.name == "Type" })?.content, case .shape(var s)? = e.layers.first(where: { $0.name == "Frame" })?.content else {
            Issue.record("they came in as something else"); return
        }
        #expect(t.psd != nil && s.psd != nil, "shown with their own pixels")
        #expect(t.runs[0].color.ink == Ink(0, 0, 0, 1) && s.stroke?.color.ink == Ink(0, 0, 0, 1), "\(t.runs[0].color) \(String(describing: s.stroke?.color))")
        var m = Self.most(e, other)
        #expect(m[0] < 0.01 && m[1] < 0.01 && m[2] < 0.01 && m[3] > 99.9, "as it came: \(m)")
        t.psd = nil; s.psd = nil
        for l in e.layers { e.update(l.id) { if $0.name == "Type" { $0.content = .text(t) } else if $0.name == "Frame" { $0.content = .shape(s) } } }
        m = Self.most(e, other)
        #expect(m[0] < 0.01 && m[1] < 0.01 && m[2] < 0.01 && m[3] > 99.9, "drawn here: \(m)")
    }

    /// Lab type comes back in its colour.
    @Test func labType() throws {
        var (d, package) = try Self.document(.lab, bits: 16)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        d.layers = [DocLayer(.text(Self.type(RGB(0.8, 0.2, 0.1))), name: "Type")]
        var (f, _) = try PSDExport.file(d, renderer: DocumentRenderer(package: package))
        f.resources.removeAll { $0.id == PSDType.recordResource }
        let e = try PSDImport.read(data: f.write(), into: package).document
        guard case .text(let t)? = e.layers.last?.content else { Issue.record("it came in as something else"); return }
        let c = t.runs[0].color.plain
        #expect(abs(c.r - 0.8) < 0.01 && abs(c.g - 0.2) < 0.01 && abs(c.b - 0.1) < 0.01, "\(c)")
        let a = SpotChannelTests.all(DocumentRenderer(package: package).render(d, scale: 1)), b = SpotChannelTests.all(DocumentRenderer(package: package).render(e, scale: 1))
        #expect(zip(a, b).map { abs($0 - $1) }.max()! < 0.02)
    }

    private static func painted(_ space: DocColorSpace, _ c: ColorDynamics, _ color: RGB) throws -> (PhotonDocument, DocumentPackage) {
        var (d, package) = try document(space, bits: 16)
        var settings = BrushSettings()
        settings.color = c
        var b = BrushStroke(points: [CurvePoint(0.1, 0.5), CurvePoint(0.9, 0.5)], size: 0.2)
        b.hardness = 1
        b.brush = BrushMark(settings, seed: 7, background: RGB(0.2, 0.6, 0.3))
        var p = PaintContent(width: 200, height: 120, transform: .centred(in: d.canvas))
        p.items = [.stroke(PaintStroke(stroke: b, color: color))]
        d.layers = [DocLayer(.fill(FillContent(.solid(.white)))), DocLayer(.paint(p))]
        return (d, package)
    }

    /// Color Dynamics changes the colour, not its Lab or ink numbers: a stroke's dabs look as they do in RGB.
    @Test(arguments: [true, false]) func colorDynamicsLooksAsInRGB(_ perTip: Bool) throws {
        var c = ColorDynamics()
        c.perTip = perTip; c.hue = 0.2; c.brightness = 0.3; c.saturation = 0.2; c.foregroundBackground = BrushDynamic(jitter: 0.5)
        func look(_ space: DocColorSpace) throws -> [Float] {
            let (d, p) = try Self.painted(space, c, RGB(0.6, 0.45, 0.4))
            defer { try? FileManager.default.removeItem(at: p.directory) }
            return SpotChannelTests.all(DocumentRenderer(package: p).render(d, scale: 1))
        }
        let rgb = try look(.sRGB)
        #expect(rgb.enumerated().contains { $0.offset % 4 == 0 && $0.element < 0.9 }, "it painted")
        for (space, most) in [(DocColorSpace.lab, Float(0.02)), (.workingCMYK, 0.06)] {
            let v = try look(space)
            // inside the stroke, away from its soft edges
            var sum: Float = 0, n: Float = 0
            for y in 56..<64 { for x in 40..<160 { for c in 0..<3 {
                let i = (y * 200 + x) * 4 + c
                sum += abs(v[i] - rgb[i]); n += 1
            } } }
            let mean = sum / n
            #expect(mean < most, "\(space): \(mean)")
        }
    }

    /// With nothing to change, black ink stays black ink.
    @Test(arguments: [true, false]) func quietColorDynamicsKeepsInks(_ perTip: Bool) throws {
        var c = ColorDynamics()
        c.perTip = perTip
        let (d, package) = try Self.painted(.workingCMYK, c, Self.black)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let v = InkDocumentTests.inks(d, DocumentRenderer(package: package), 100, 60)
        #expect(InkDocumentTests.near(Array(v.prefix(4)), [0, 0, 0, 100]), "\(v)")
    }
}
