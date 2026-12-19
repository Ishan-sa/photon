import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The Custom Shape tool's shapes, boxes and library, and the Triangle live shape.
struct CustomShapeTests {
    @Test func builtInsAreClosedAndSized() {
        #expect(CustomShapes.builtIns.count == CustomShapes.BuiltIn.allCases.count)
        for s in CustomShapes.builtIns {
            #expect(!s.path.isEmpty, "\(s.name)")
            #expect(s.path.subpaths.allSatisfy { $0.closed }, "\(s.name)")
            #expect(s.size.width > 40 && s.size.height > 40, "\(s.name) \(s.size)")
            #expect(abs(s.path.bounds.minX) < 1e-6 && abs(s.path.bounds.minY) < 1e-6)
        }
        // holes are subtract components
        let frame = CustomShapes.builtIns.first { $0.name == "Square Frame" }!
        #expect(frame.path.subpaths.count == 2 && frame.path.subpaths[1].operation == .subtract)
    }

    @Test func boxes() {
        let s = CustomShape(name: "Wide", path: .rectangle(CGRect(x: 5, y: 5, width: 200, height: 100)))
        #expect(s.path.bounds.origin == .zero)
        let free = CustomShapes.box(for: s, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 110), shift: false, option: false)
        #expect(free == CGRect(x: 10, y: 10, width: 50, height: 100))
        let kept = CustomShapes.box(for: s, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 110), shift: true, option: false)
        #expect(abs(kept.width / kept.height - 2) < 1e-9)
        let centred = CustomShapes.box(for: s, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 110, y: 120), shift: false, option: true)
        #expect(centred == CGRect(x: 90, y: 80, width: 20, height: 40))
        let fixed = CustomShapes.box(for: s, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 300), shift: false, option: false, sizing: .definedSize)
        #expect(fixed.size == CGSize(width: 200, height: 100))
        let c = CustomShapes.content(s, in: CGRect(x: 10, y: 20, width: 50, height: 30), fill: nil, stroke: nil)
        #expect(ShapeGeometry.canvasPath(c).bounds.integral == CGRect(x: 10, y: 20, width: 50, height: 30))
    }

    @Test func libraryKeepsDefinedShapes() throws {
        let lib = CustomShapeLibrary(folder: TestImages.dir().appendingPathComponent("Shapes-\(UUID().uuidString)"))
        #expect(lib.defined.isEmpty && lib.nextName == "Shape 1")
        let s = try lib.add(name: "", path: .ellipse(in: CGRect(x: 40, y: 40, width: 30, height: 20)))
        #expect(s.name == "Shape 1" && s.path.bounds.origin == .zero)
        #expect(lib.find("shape 1")?.id == s.id && lib.find("heart")?.isBuiltIn == true && lib.find("arrowRight") != nil)
        try lib.rename(s.id, to: "Oval")
        #expect(lib.defined.first?.name == "Oval")
        try lib.remove(s.id)
        #expect(lib.defined.isEmpty)
    }

    @Test func triangleIsLive() {
        let live = LiveShape.triangle(width: 60, height: 40, cornerRadius: 0)
        let p = ShapeGeometry.path(for: live)
        #expect(p.bounds.size == CGSize(width: 60, height: 40))
        #expect(p.subpaths[0].nodes.count == 3 && p.subpaths[0].nodes[0].anchor == CGPoint(x: 30, y: 0))
        #expect(ShapeGeometry.label(live) == "Triangle" && live.size == CGSize(width: 60, height: 40))
        var s = ShapeGeometry.make(.triangle(width: 60, height: 40, cornerRadius: 6), centre: CGPoint(x: 100, y: 100), fill: nil, stroke: nil)
        #expect(s.path.subpaths[0].nodes.count == 6)              // each corner rounded
        ShapeGeometry.resize(&s, width: 90)
        #expect(s.live == .triangle(width: 90, height: 40, cornerRadius: 6))
    }
}
