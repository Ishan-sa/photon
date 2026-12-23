import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Custom, Displace, Shear and Extrude on known pixels.
struct SmartFilterShapesTests {
    let m: SmartFilterMoreTests
    var t: SmartFilterTests { m.t }
    init() throws { m = try SmartFilterMoreTests() }

    func map(_ w: Int = 40, _ h: Int = 40, _ f: @escaping (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> DisplaceMap {
        let url = TestImages.dir().appendingPathComponent("a map.png")
        try DocumentPackage.writePNG(TestImages.cgImage(w, h, f), to: url)
        return try DisplaceMap.load(url, into: t.package)
    }

    func filter(_ k: SmartFilterKind, _ v: [String: Double] = [:], _ set: (inout SmartFilter) throws -> Void) rethrows -> SmartFilter {
        var f = SmartFilter(k, v); try set(&f); return f
    }

    func filter(_ k: SmartFilterKind, _ v: [String: Double] = [:]) -> SmartFilter { SmartFilter(k, v) }

    /// Red says how far across, green how far down.
    func place() throws -> DocLayer { try m.layer { x, y in (UInt8(x), UInt8(y), 60) } }

    @Test func customWeighsItsNeighbours() throws {
        let l = try place()
        func at(_ f: SmartFilter, _ x: Int = 60, _ y: Int = 90) throws -> (Int, Int, Int, Int) { t.px(try m.render(f, l), x, y) }
        #expect(try at(filter(.custom)) == (60, 90, 60, 255), "Photoshop's own table leaves an even slope alone")
        // one weight reads one neighbour: the one two to the left and one up
        #expect(try at(filter(.custom) { $0.weights = (0..<25).map { $0 == 5 ? 1 : 0 } }) == (58, 89, 60, 255))
        #expect(try at(filter(.custom) { $0.weights = (0..<25).map { $0 == 23 ? 1 : 0 } }) == (61, 92, 60, 255))
        // the very corners too
        let one = try m.render(filter(.custom) { $0.weights = (0..<25).map { $0 == 12 ? 1 : 0 } }, l)
        #expect(t.px(one, 0, 0) == (0, 0, 60, 255) && t.px(one, 199, 199) == (199, 199, 60, 255))
        #expect(try at(filter(.custom, ["scale": 2, "offset": 20]) { $0.weights = (0..<25).map { $0 == 12 ? 1 : 0 } }) == (50, 65, 50, 255))
        #expect(try at(filter(.custom, ["offset": -100]) { $0.weights = (0..<25).map { $0 == 12 ? 2 : 0 } }) == (20, 80, 20, 255))
    }

    @Test func customFilesAndTables() throws {
        var f = filter(.custom, ["scale": 300, "offset": -40]); f.weights = Array(-12...12).map { $0 * 80 }
        #expect(f.customFile.count == 54)
        var g = SmartFilter(.custom)
        try g.load(customFile: f.customFile)
        #expect(g.weights == f.weights && g.value("scale") == 300 && g.value("offset") == -40)
        #expect(throws: SmartFilterParams.BadValue.self) { try g.load(customFile: Data(count: 53)) }
        #expect(throws: SmartFilterParams.BadValue.self) { try g.load(customFile: Data(count: 54)) }        // a scale of 0
        #expect(try SmartFilter.weights(text: f.weightsText) == f.weights)
        #expect(try SmartFilter.weights(text: "1 2 3, 4 5 6, 7 8 9")[6...8] == [1, 2, 3])
        for bad in ["1:2:3", "0:0:0:0:x:0:0:0:0", "0:0:0:0:1000:0:0:0:0", ""] { #expect(throws: SmartFilterParams.BadValue.self) { try SmartFilter.weights(text: bad) } }
    }

    @Test func displaceMovesByTheMapsNumbers() throws {
        let l = try place()
        func at(_ f: SmartFilter, _ x: Int = 60, _ y: Int = 90) throws -> (Int, Int, Int, Int) { t.px(try m.render(f, l), x, y) }
        func with(_ d: DisplaceMap, _ v: [String: Double] = [:]) -> SmartFilter { filter(.displace, ["horizontal": 100, "vertical": 100].merging(v) { $1 }) { $0.displaceMap = d } }
        #expect(try at(with(map { _, _ in (128, 128, 128) })) == (60, 90, 60, 255), "middle grey moves nothing")
        // a level a pixel: lighter brings what is right and below
        #expect(try at(with(map { _, _ in (148, 128, 0) })) == (80, 90, 60, 255))
        #expect(try at(with(map { _, _ in (128, 118, 0) })) == (60, 80, 60, 255))
        #expect(try at(with(map { _, _ in (148, 118, 0) }, ["horizontal": 50, "vertical": -100])) == (70, 100, 60, 255))
        // undefined areas
        #expect(try at(with(map { _, _ in (168, 128, 0) }), 180, 90).0 == 20)
        let edge = try m.render(with(map { _, _ in (168, 128, 0) }, ["undefined": 1]), l)
        let run = [150, 158, 159, 160, 170, 180, 199].map { t.px(edge, $0, 90).0 }
        #expect(run == [190, 198, 199, 199, 199, 199, 199], "\(run)")
        // stretched over the layer, or repeated at its own size
        let halves = try map { x, _ in x < 20 ? (128, 128, 128) : (138, 128, 128) }
        #expect(try at(with(halves), 40, 90).0 == 40 && at(with(halves), 150, 90).0 == 160)
        #expect(try at(with(halves, ["fit": 1]), 50, 90).0 == 50 && at(with(halves, ["fit": 1]), 70, 90).0 == 80)
        // no map, or one that's gone: nothing moves
        #expect(try at(filter(.displace, ["horizontal": 100])) == (60, 90, 60, 255))
        #expect(try at(with(DisplaceMap(name: "x", assetID: "displace-00.png", width: 4, height: 4))) == (60, 90, 60, 255))
    }

    @Test func theMapStaysWithTheDocument() throws {
        let d = try map { x, y in (UInt8(x), UInt8(y), 0) }, again = try map { x, y in (UInt8(x), UInt8(y), 0) }
        #expect(d == again && d.width == 40, "the same picture is kept once")
        var l = try place(); l.filters = [filter(.displace) { $0.displaceMap = d }]
        let doc = t.doc([l])
        #expect(doc.referencedFiles.contains(d.assetID))
        t.package.collectGarbage(keeping: doc)
        #expect(FileManager.default.fileExists(atPath: t.package.assetURL(d.assetID).path))
        let other = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Other.photon", isDirectory: true))
        try d.copied(from: t.package, to: other)
        #expect(FileManager.default.fileExists(atPath: other.assetURL(d.assetID).path))
        #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(l.filters[0])) == l.filters[0])
        // a document can't name a file outside itself
        for bad in ["/etc/hosts", "displace-/../../x.png", "photo.jpg"] {
            let f = filter(.displace) { $0.displaceMap = DisplaceMap(name: "x", assetID: bad, width: 1, height: 1) }
            #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(f)).displaceMap == nil, "\(bad)")
        }
        let text = TestImages.dir().appendingPathComponent("not.png")
        try Data("hello".utf8).write(to: text)
        #expect(throws: DisplaceMap.Failure.self) { try DisplaceMap.load(text, into: t.package) }
    }

    /// Greys and other profiles: the map's numbers, not its colours.
    @Test func mapsAreReadAsNumbers() throws {
        let l = try place()
        for space in [CGColorSpace(name: CGColorSpace.displayP3)!, CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, CGColorSpace(name: CGColorSpace.linearGray)!] {
            let grey = space.model == .monochrome
            let c = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                           bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue))
            memset(c.data!, 148, c.bytesPerRow * 8)
            let url = TestImages.dir().appendingPathComponent("p.png")
            try DocumentPackage.writePNG(try #require(c.makeImage()), to: url)
            let f = try filter(.displace, ["horizontal": 100, "vertical": 100]) { $0.displaceMap = try DisplaceMap.load(url, into: t.package) }
            #expect(t.px(try m.render(f, l), 60, 90) == (80, 110, 60, 255), "\(space)")
        }
    }

    @Test func shearFollowsItsCurve() throws {
        let c = try ShearCurve(text: "0:0/50:20/100:0")
        #expect(c.value(0) == 0 && abs(c.value(0.5) - 0.2) < 1e-9 && c.value(1) == 0 && c.value(0.25) > 0.08 && c.text == "0:0/50:20/100:0")
        #expect(ShearCurve([.init(0.6, 9), .init(.nan, 0)]).points == [.init(0, 0.5), .init(0.6, 0.5), .init(1, 0.5)])
        #expect(ShearCurve((0..<40).map { .init(Double($0) / 39, 0.1) }).points.count <= ShearCurve.limit)
        #expect(throws: SmartFilterParams.BadValue.self) { try ShearCurve(text: "1:2:3") }
        let l = try place()
        func at(_ x: Int, _ y: Int, _ edge: Double = 0) throws -> Int { t.px(try m.render(filter(.shear, ["undefined": edge]) { $0.shear = c }, l), x, y).0 }
        #expect(try abs(at(100, 100) - 60) <= 1, "the middle row moved 40 px to the right")
        #expect(try abs(at(100, 1) - 100) <= 2)
        #expect(try abs(at(10, 100) - 170) <= 1 && at(10, 100, 1) <= 1)
        #expect(t.row(try m.render(filter(.shear), l), y: 50) == t.row(try m.render(filter(.solarize) { $0.enabled = false }, l), y: 50), "a straight line does nothing")
    }

    @Test func extrudeStandsBlocksOut() throws {
        let flat = try m.layer { _, _ in (200, 100, 60) }
        func colours(_ v: [String: Double]) throws -> Set<Int> {
            let out = try m.render(filter(.extrude, ["size": 20, "depth": 40].merging(v) { $1 }) { $0.seed = 3 }, flat)
            return Set(stride(from: 2, to: 200, by: 6).flatMap { y in stride(from: 2, to: 200, by: 6).map { t.px(out, $0, y).0 } })
        }
        let blocks = try colours([:])
        #expect(blocks.contains(200) && blocks.contains { $0 < 130 }, "fronts, and shaded sides: \(blocks.sorted())")
        #expect(try !colours(["type": 1]).contains(200), "a pyramid has no front")
        // the block over the middle keeps its place; one by the edge leans out from it
        let l = try place()
        let level = t.px(try m.render(filter(.extrude, ["size": 40, "depth": 100, "mode": 1, "solid": 1]), l), 100, 100)
        #expect(level.3 == 255 && abs(level.0 - 100) < 30)
        // Mask Incomplete Blocks: the rim stays the photo
        let masked = try m.render(filter(.extrude, ["size": 30, "depth": 200, "mask": 1, "solid": 1]) { $0.seed = 3 }, l)
        #expect(t.px(masked, 197, 100).0 == 197 && t.px(masked, 100, 197).1 == 197)
        // black stands out by nothing when the depth is by level
        let black = try m.layer { x, y in (0, 0, UInt8((x + y) % 2 * 3)) }
        let out = TestImages.pixels(try m.render(filter(.extrude, ["mode": 1, "depth": 255]), black))
        #expect(out.p.allSatisfy { $0 <= 1 })
    }

    /// At half size each looks like the export made half as big.
    @Test func previewsMatch() throws {
        let l = try m.layer { x, y in (UInt8(40 + x / 2), UInt8(200 - y / 2), UInt8((x / 20 + y / 20) % 2 == 0 ? 60 : 180)) }
        let wavy = try map(200, 200) { x, y in (UInt8(128 + 60 * sin(Double(x) / 20)), UInt8(128 + 60 * cos(Double(y) / 25)), 0) }
        let all: [SmartFilter] = [
            filter(.custom) { $0.weights = Array(repeating: 1, count: 25); $0["scale"] = 25 },
            filter(.displace, ["horizontal": 30, "vertical": 30]) { $0.displaceMap = wavy },
            filter(.displace, ["horizontal": 30, "vertical": 30, "fit": 1]) { $0.displaceMap = wavy },
            try filter(.shear) { $0.shear = try ShearCurve(text: "0:10/40:-20/100:30") },
            filter(.extrude, ["size": 24, "depth": 50]) { $0.seed = 4 }, filter(.extrude, ["size": 24, "depth": 50, "type": 1]) { $0.seed = 4 },
        ]
        for f in all {
            let a = try m.render(f, l), b = try m.render(f, l, scale: 0.5)
            var off = 0
            for y in stride(from: 11, to: 190, by: 10) { for x in stride(from: 11, to: 190, by: 10) {
                let p = t.px(a, x, y), q = t.px(b, x / 2, y / 2)
                if abs(p.0 - q.0) > 14 || abs(p.1 - q.1) > 14 { off += 1 }
            } }
            #expect(off < 40, "\(f.kind): \(off) of 324 places differ")       // along the edges, which are half a pixel off
        }
    }
}
