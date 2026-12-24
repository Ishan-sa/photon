import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Core Image keeps the plan of a drawing for the next one with the same steps. When two layers
/// showed one bitmap, each through a `CIImage` of its own, the plan had them as one picture, and was
/// used again after one of them had changed: the change wasn't drawn, on the canvas or in an export.
@Suite struct SharedPictureTests {
    static let W = 120, H = 80, f = DocPixelFormat(space: .sRGB, bits: 8)

    /// A background and a copy of it, smaller and turned (each test by its own angle, for a plan of its
    /// own). At 80% both layers still use the bitmap at full size, so they share it.
    private func document(_ angle: Double, _ body: (PhotonDocument, DocumentPackage) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shared-picture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir.appendingPathComponent("a.photon", isDirectory: true))
        let ctx = try #require(DocumentPixels.workingContext(Self.W, Self.H, Self.f))
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.3, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: Self.W, height: Self.H))
        let asset = try pkg.addAsset(image: try #require(ctx.makeImage()), format: Self.f)
        let canvas = DocCanvas(width: Self.W, height: Self.H, ppi: 72)
        let copy = DocLayer(.paint(PaintContent(width: Self.W, height: Self.H, transform: LayerTransform(x: 60, y: 40, scaleX: 0.8, scaleY: 0.8, rotation: angle), bitmapAssetID: asset)), name: "Copy")
        try body(PhotonDocument(canvas: canvas, layers: [DocumentLayerOps.bitmapLayer(asset: asset, name: "Background", canvas: canvas), copy]), pkg)
    }

    private func picture(_ d: PhotonDocument, _ pkg: DocumentPackage) throws -> [UInt8] {
        let r = DocumentRenderer(package: pkg), cg = try #require(r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB))
        let c = try #require(DocumentPixels.workingContext(Self.W, Self.H, Self.f))
        c.draw(cg, in: CGRect(x: 0, y: 0, width: Self.W, height: Self.H))
        return [UInt8](Data(bytes: try #require(c.data), count: c.bytesPerRow * Self.H))
    }

    /// How many values changed by more than a rounding.
    private func changed(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).filter { abs(Int($0) - Int($1)) > 8 }.count }

    @Test func aFillOnADuplicatedLayerIsDrawn() throws {
        try document(12.3) { d, pkg in
            var filled = d
            _ = try DocumentSelection.paintFill(DocumentSelection.all, color: RGB(0.1, 0.7, 0.9), opacity: 1, layer: d.layers[1].id, in: &filled, package: pkg)
            let before = try picture(d, pkg)
            #expect(changed(before, try picture(filled, pkg)) > 5000)
            #expect(changed(before, try picture(d, pkg)) == 0)
        }
    }

    @Test func aPatternChangedOnOneOfTwoLayersIsDrawn() throws {
        try document(17.9) { d, pkg in
            func overlay(_ a: BuiltInPattern, _ b: BuiltInPattern) -> PhotonDocument {
                var e = d
                for (i, p) in [a, b].enumerated() { e.layers[i].styles = [.patternOverlay(StylePatternOverlay(PatternFill(p)))] }
                return e
            }
            // two tiles of one size, so only the picture differs
            let sizes = Dictionary(grouping: BuiltInPattern.allCases) { p in p.makeTile().map { "\($0.width)×\($0.height)" } ?? "" }
            let same = try #require(sizes.values.first { $0.count > 1 })
            for linked in [true, false] {
                func set(_ a: BuiltInPattern, _ b: BuiltInPattern) -> PhotonDocument {
                    var e = overlay(a, b)
                    for i in 0...1 { if case .patternOverlay(var o) = e.layers[i].styles[0] { o.pattern.linked = linked; e.layers[i].styles[0] = .patternOverlay(o) } }
                    return e
                }
                #expect(changed(try picture(set(same[0], same[0]), pkg), try picture(set(same[0], same[1]), pkg)) > 500)
                #expect(changed(try picture(set(same[1], same[1]), pkg), try picture(set(same[1], same[0]), pkg)) > 500)
            }
        }
    }

    /// The same for two Pattern Fill layers.
    @Test(arguments: [1.0, 0.6]) func aPatternChangedOnOneOfTwoFillLayersIsDrawn(_ opacity: Double) throws {
        try document(23.1) { d, pkg in
            let sizes = Dictionary(grouping: BuiltInPattern.allCases) { p in p.makeTile().map { "\($0.width)×\($0.height)" } ?? "" }
            let same = try #require(sizes.values.first { $0.count > 1 })
            for angle in [0.0, 31] {
                func fills(_ a: BuiltInPattern, _ b: BuiltInPattern) -> PhotonDocument {
                    var e = d
                    e.layers = [a, b].map { p in
                        var f = PatternFill(p)
                        f.angle = angle
                        return DocLayer(.fill(FillContent(.pattern(f))), name: p.label)
                    }
                    e.layers[1].opacity = opacity
                    return e
                }
                for (one, other) in [(same[0], same[1]), (same[1], same[0])] {
                    let before = try picture(fills(one, one), pkg), after = try picture(fills(one, other), pkg)
                    #expect(changed(before, after) > 500, "\(one) to \(other) at \(angle)°")
                    #expect(changed(before, try picture(fills(one, one), pkg)) == 0)
                }
            }
        }
    }
}
