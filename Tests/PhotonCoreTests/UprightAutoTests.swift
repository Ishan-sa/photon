import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Upright's automatic modes against rooms whose camera tilt and roll are known.
@Suite struct UprightAutoTests {
    /// Hand-held and tripod interiors: up to 12° up or down, 4° of roll, 16–28 mm.
    static let rooms: [(room: SyntheticRoom, scene: Upright.Scene)] = (0..<14).map { i in
        var r = SyntheticRoom.RNG(s: UInt64(i) &* 7919 &+ 17)
        for _ in 0..<5 { _ = r.next() }
        var room = SyntheticRoom(pitch: (r.next() - 0.5) * 24, roll: (r.next() - 0.5) * 8, yaw: (r.next() - 0.5) * 40)
        room.focal35 = [16, 18, 20, 24, 28][i % 5]
        room.seed = UInt64(i + 1)
        room.standing = SIMD2((r.next() - 0.5) * 2, 1 + r.next())
        return (room, room.scene())
    }

    @Test func verticalMakesPlumbLinesUpright() throws {
        var left: [Double] = []
        for (i, (room, scene)) in Self.rooms.enumerated() {
            let m = try #require(Upright.matrix(.vertical, scene), "room \(i): no lines found")
            let e = room.leaning(m)
            #expect(e < 0.5, "room \(i) (pitch \(room.pitch), roll \(room.roll)): plumb lines still lean \(e)°, before \(room.leaning(.identity))°")
            left.append(e)
        }
        left.sort()
        #expect(left[left.count / 2] < 0.06, "half the rooms: \(left[left.count / 2])°")
    }

    @Test func levelOnlyTurnsThePhoto() throws {
        for (room, scene) in Self.rooms {
            let m = try #require(Upright.matrix(.level, scene))
            // a turn about the middle: no perspective, the same size every way
            #expect(abs(m.m[6]) < 1e-9 && abs(m.m[7]) < 1e-9)
            #expect(abs(m.m[0] - m.m[4]) < 1e-9 && abs(m.m[1] + m.m[3]) < 1e-9)
            let turned = atan2(m.m[3], m.m[0]) * 180 / .pi
            let roll = atan2(room.down.x, room.down.y) * 180 / .pi
            #expect(abs(turned - roll) < 0.15, "turned \(turned)°, held \(roll)° off")
        }
    }

    @Test func fullAlsoLevelsTheWallAhead() throws {
        var left: [Double] = []
        for (room, scene) in Self.rooms where abs(room.yaw) < 18 {
            let m = try #require(Upright.matrix(.full, scene))
            #expect(room.leaning(m) < 0.5)
            left.append(room.leaning(m, room.along, level: true))
        }
        left.sort()
        #expect(left[left.count / 2] < 0.15 && left[left.count * 4 / 5] < 0.6, "the wall's level edges still slope \(left)")
    }

    @Test func autoSquaresAWallNearlyFacedAndKeepsAnglesOtherwise() throws {
        var near = SyntheticRoom(pitch: 5, roll: 2, yaw: 4), turned = SyntheticRoom(pitch: 5, roll: 2, yaw: 28)
        near.seed = 3; turned.seed = 3
        let a = try #require(Upright.matrix(.auto, near.scene())), b = try #require(Upright.matrix(.auto, turned.scene()))
        #expect(near.leaning(a) < 0.3 && near.leaning(a, near.along, level: true) < 0.4)
        #expect(turned.leaning(b) < 0.3)
        #expect(turned.leaning(b, turned.along, level: true) > 5, "a wall seen at an angle keeps its perspective")
    }

    @Test func theFocalLengthIsntNeededForVerticals() throws {
        for (room, known) in Self.rooms {
            var scene = known
            scene.focal = nil
            let m = try #require(Upright.matrix(.vertical, scene))
            #expect(room.leaning(m) < 0.6, "\(room.leaning(m))°")
        }
    }

    @Test func portraitPhotosWork() throws {
        var left: [Double] = []
        for i in 1...7 {
            var room = SyntheticRoom(pitch: Double(i * 5 % 18) - 9, roll: Double(i % 4) - 1.5, yaw: Double(i * 7 % 24) - 12)
            room.width = 933; room.height = 1400; room.seed = UInt64(i)
            if let m = Upright.matrix(.vertical, room.scene()) { left.append(room.leaning(m)) }
        }
        left.sort()
        #expect(left.count >= 6, "lines found in \(left.count) of 7")
        #expect(left[left.count / 2] < 0.2 && left.last! < 2, "\(left)")
    }

    /// Nothing but white walls: the corners where they meet, a few grey levels, are enough.
    @Test func faintWallCornersAreFound() throws {
        var room = SyntheticRoom(pitch: 6, roll: 1.5, yaw: 25)
        room.details = false; room.clutter = false; room.wallStep = 9; room.focal35 = 16; room.standing = SIMD2(1.5, 0.5)
        let up = room.scene().segments.filter { s in Upright.Ray(s, width: 1400, height: 933, focal: room.focal).map { $0.miss(room.down) < 0.5 } ?? false }
        #expect(up.contains { $0.length > 200 }, "\(up.map(\.length))")
    }

    @Test func aLevelPhotoStaysAsItIs() throws {
        var room = SyntheticRoom(pitch: 0, roll: 0, yaw: 0)
        room.seed = 4
        let m = try #require(Upright.matrix(.auto, room.scene()))
        for (x, y) in [(-1.0, -0.6), (1, 0.6), (0, 0)] {
            let p = m.apply(x, y)
            #expect(hypot(p.x - x, p.y - y) < 0.006, "\(p) from \((x, y))")
        }
    }

    /// Leaves and noise have edges every way: nothing to go by, so nothing's done.
    @Test func leavesAndNoiseHaveNoStrongLines() {
        for seed in 1...4 as ClosedRange<UInt64> {
            var r = SyntheticRoom.RNG(s: seed &* 104_729)
            let w = 1200, h = 800
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.setFillColor(gray: 0.6, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for _ in 0..<900 {
                ctx.setStrokeColor(gray: CGFloat(r.next()), alpha: 1); ctx.setLineWidth(CGFloat(1 + r.next() * 6))
                let x = r.next() * Double(w), y = r.next() * Double(h), a = r.next() * 6.3, l = 20 + r.next() * 90
                ctx.move(to: CGPoint(x: x, y: y))
                ctx.addQuadCurve(to: CGPoint(x: x + cos(a) * l, y: y + sin(a) * l), control: CGPoint(x: x + cos(a + 0.7) * l * 0.6, y: y + sin(a + 0.7) * l * 0.6))
                ctx.strokePath()
            }
            let g = UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h).map(Float.init)
            let s = Upright.Scene(segments: LineDetector.edges(grey: g, width: w, height: h), width: Double(w), height: Double(h))
            for mode in UprightMode.allCases where mode.isAutomatic { #expect(Upright.matrix(mode, s) == nil, "leaves \(seed), \(mode)") }
        }
        let flat = Upright.Scene(segments: [], width: 1200, height: 800)
        #expect(Upright.matrix(.auto, flat) == nil)
    }

    /// The sea: no plumb line in sight, but a horizon.
    @Test func aHorizonIsLevelled() throws {
        let t = 2.3 * Double.pi / 180
        let s = Upright.Scene(segments: [LineSegment(x1: 0, y1: 400, x2: 1200 * cos(t), y2: 400 + 1200 * sin(t))], width: 1200, height: 800, focal: 900)
        let m = try #require(Upright.matrix(.auto, s))
        #expect(abs(atan2(m.m[3], m.m[0]) * 180 / .pi + 2.3) < 0.05)
    }

    @Test func aWildCorrectionIsntMade() throws {
        // a wall seen almost along itself: Full makes the verticals upright and leaves the wall alone
        var room = SyntheticRoom(pitch: 6, roll: 1, yaw: 44)
        room.seed = 2; room.focal35 = 16
        if let m = Upright.matrix(.full, room.scene()) { #expect(Upright.keptShare(m, width: 1400, height: 933) >= 0.3) }
    }

    // MARK: Guided

    @Test func guidesEndUpStraight() throws {
        var r = SyntheticRoom.RNG(s: 77)
        let W = 6000.0, H = 4000.0
        for (nv, nh) in [(2, 0), (0, 2), (1, 1), (2, 1), (1, 2), (2, 2)] {
            for _ in 0..<20 {
                func jitter(_ a: Double) -> Double { (r.next() - 0.5) * a }
                var g: [Guide] = []
                for i in 0..<nv { let x = i == 0 ? 1100 : 4700.0; g.append(Guide(x1: x + jitter(300), y1: 700, x2: x + jitter(300), y2: 3300)) }
                for i in 0..<nh { let y = i == 0 ? 900 : 3200.0; g.append(Guide(x1: 900, y1: y + jitter(260), x2: 5100, y2: y + jitter(260))) }
                let m = try #require(Upright.guided(g, width: W, height: H, focal: 4000), "\(nv) up, \(nh) level")
                let h = W / 2, px = Matrix3.translate(W / 2, H / 2) * Matrix3.scale(h, h) * m * Matrix3.scale(1 / h, 1 / h) * Matrix3.translate(-W / 2, -H / 2)
                for x in g { #expect(abs(Upright.residualAngle(x, px)) * 180 / .pi < 0.12, "\(nv) up, \(nh) level: \(Upright.residualAngle(x, px) * 180 / .pi)°") }
            }
        }
        #expect(Upright.guided([Guide(x1: 0, y1: 0, x2: 10, y2: 900)], width: W, height: H, focal: nil) == nil, "one guide waits for a second")
    }

    // MARK: On a photo, and in its settings

    static func write(_ room: SyntheticRoom, _ url: URL, focal: Bool = true) {
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let exif: [CFString: Any] = focal ? [kCGImagePropertyExifFocalLenIn35mmFilm: Int(room.focal35)] : [:]
        CGImageDestinationAddImage(d, room.draw(), [kCGImageDestinationLossyCompressionQuality: 0.92, kCGImagePropertyExifDictionary: exif] as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
    }

    @Test func aPhotoIsCorrectedAndDrawnThatWay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("upright-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var room = SyntheticRoom(pitch: 8, roll: 2.5, yaw: 5)
        room.seed = 6; room.clutter = false
        let url = dir.appendingPathComponent("room.jpg")
        Self.write(room, url)
        let src = try SourceImage(url: url, isRAW: false)
        var e = EditSettings()
        e.crop = CropRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5); e.transform.vertical = 20
        let v = Upright.choose(.vertical, e, src)
        #expect(v.crop.isFull && v.transform.vertical == 0, "choosing a mode starts the crop and the sliders over")
        #expect(Upright.choose(.vertical, e, src, keepingCrop: true).crop == e.crop, "and ⌥ keeps them")
        #expect(!v.transform.upright.noLines && !v.transform.isIdentity)
        // the picture as drawn: its own plumb lines, found again, are upright, and there are no empty corners
        let out = Pipeline.render(src, v, maxDimension: nil)
        #expect(out.extent.size == CGSize(width: 1400, height: 933))
        let again = Upright.scene(out, focal: nil)
        let pose = try #require(Upright.pose(again, horizontals: false))
        #expect(abs(pose.down.x) < 0.004 && abs(pose.down.z) < 0.02, "left over: \(pose.down)")
        #expect(Geometry.fits(v.transform, width: 1400, height: 933, s: Geometry.effectiveScale(v.transform, width: 1400, height: 933) * 1.0001))
        // the same at a preview's size
        let small = Pipeline.render(src, v, maxDimension: 700)
        #expect(difference(small, out.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))) < 0.02)
        // another photo's lens profile or distortion: Update has something to do
        #expect(!Upright.needsUpdate(v))
        var d = v; d.lens.distortion = 20
        #expect(Upright.needsUpdate(d))
        d = Upright.choose(d.transform.upright.mode, d, src, keepingCrop: true)
        #expect(!Upright.needsUpdate(d) && d.transform.upright.distortion == 20)
    }

    private func difference(_ a: CIImage, _ b: CIImage) -> Double {
        let r = CGRect(x: 20, y: 20, width: 640, height: 420)
        let c = CIContext()
        func px(_ i: CIImage) -> [Float] {
            var p = [Float](repeating: 0, count: 64 * 42 * 4)
            c.render(i.cropped(to: r).transformed(by: CGAffineTransform(translationX: -20, y: -20).concatenating(CGAffineTransform(scaleX: 0.1, y: 0.1))),
                     toBitmap: &p, rowBytes: 64 * 16, bounds: CGRect(x: 0, y: 0, width: 64, height: 42), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return p
        }
        let x = px(a), y = px(b)
        return Double(zip(x, y).reduce(0) { $0 + abs($1.0 - $1.1) }) / Double(x.count)
    }

    @Test func settingsKeepItAndOldOnesRead() throws {
        var e = EditSettings()
        let plain = String(decoding: try JSONEncoder().encode(e.transform), as: UTF8.self)
        #expect(!plain.contains("upright"), "left out while it's off: subjects kept from cloud engines are named by this JSON")
        e.transform.upright = UprightCorrection(mode: .auto)
        #expect(e.transform.upright.isPending && !e.isDefault && e.transform.isIdentity)
        e.transform.upright.matrix = Matrix3.scale(1.1, 1.1).m
        let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
        #expect(back == e && !back.transform.isIdentity)
        let bad = try JSONDecoder().decode(TransformParams.self, from: Data(#"{"upright": {"mode": "auto", "matrix": [0, 0, 0, 0, 0, 0, 0, 0, 0]}}"#.utf8))
        #expect(bad.upright.isPending, "a matrix that can't be drawn is worked out again")
        let unknown = try JSONDecoder().decode(TransformParams.self, from: Data(#"{"upright": {"mode": "newer"}, "vertical": 5}"#.utf8))
        #expect(unknown.upright.mode == .off && unknown.vertical == 5)
    }

    @Test func pastedModesAreWorkedOutForEachPhoto() {
        var a = EditSettings(), b = EditSettings()
        a.transform.upright = UprightCorrection(mode: .vertical)
        a.transform.upright.matrix = Matrix3.scale(1.2, 1.2).m
        #expect(a.pasting(onto: b).transform.upright == UprightCorrection(mode: .vertical), "the mode goes, not the other photo's correction")
        b.transform.upright = UprightCorrection(mode: .vertical); b.transform.upright.matrix = Matrix3.scale(1.3, 1.3).m
        #expect(a.pasting(onto: b).transform.upright.matrix == b.transform.upright.matrix, "and the same mode keeps its own")
        a.transform.upright.mode = .guided
        #expect(a.pasting(onto: b).transform.upright.mode == .vertical, "guides stay with their photo")
        #expect(a.rotated(clockwise: true, sourceSize: CGSize(width: 60, height: 40)).transform.upright.isPending)
    }

    /// Real photos, tilted by known amounts: how far apart what's found for the photo and for the tilted
    /// one are. PHOTON_TEST_ROOMS=<folder of copies> swift test --filter realRoomsTilted
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTON_TEST_ROOMS"] != nil)) func realRoomsTilted() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PHOTON_TEST_ROOMS"]!)
        var off: [Double] = [], refused = 0
        for it in try PhotoScanner.scan(dir) {
            let src = try SourceImage(url: it.master, isRAW: it.isRAW)
            let img = src.image(light: LightParams(), maxDimension: 1400, lensProfile: true)
            let W = Double(img.extent.width), H = Double(img.extent.height)
            let f = Upright.focal(src.properties, width: W, height: H)
            guard let base = Upright.pose(Upright.scene(img, focal: f), horizontals: false), base.hasVerticals else { print("tilt \(it.id.lastPathComponent): no lines"); continue }
            for (pitch, roll) in [(6.0, 2.0), (-8, -3), (3, 5)] {
                // the picture the same camera would have taken, turned: K·R·K⁻¹
                var room = SyntheticRoom(pitch: pitch, roll: roll)
                room.width = Int(W); room.height = Int(H)
                let R = room.rotation, F = base.focal
                let m = Matrix3.translate(W / 2, H / 2) * Matrix3([R[0].x, R[0].y, R[0].z * F, R[1].x, R[1].y, R[1].z * F, R[2].x / F, R[2].y / F, R[2].z]) * Matrix3.translate(-W / 2, -H / 2)
                let flip = Matrix3([1, 0, 0, 0, -1, H, 0, 0, 1]), inv = (flip * m * flip).inverse().m
                let all = CIVector(x: -1e6, y: -1e6, z: 2e6, w: 2e6)
                let out = try #require(Kernels.warp.apply(extent: img.extent, roiCallback: { _, _ in img.extent },
                                                          arguments: [img.clampedToExtent(), CIVector(x: inv[0], y: inv[1], z: inv[2]), CIVector(x: inv[3], y: inv[4], z: inv[5]), CIVector(x: inv[6], y: inv[7], z: inv[8]), all]))
                // the middle of it, where there's picture all round
                let inner = CGRect(x: W * 0.17, y: H * 0.17, width: W * 0.66, height: H * 0.66).integral
                let cut = out.cropped(to: inner).transformed(by: CGAffineTransform(translationX: -inner.minX, y: -inner.minY))
                guard let p = Upright.pose(Upright.scene(cut, focal: F), horizontals: false), p.hasVerticals else { refused += 1; continue }
                let b = base.down, want = SIMD3(R[0].x * b.x + R[0].y * b.y + R[0].z * b.z, R[1].x * b.x + R[1].y * b.y + R[1].z * b.z, R[2].x * b.x + R[2].y * b.y + R[2].z * b.z)
                let e = acos(min(1, want.x * p.down.x + want.y * p.down.y + want.z * p.down.z)) * 180 / .pi
                off.append(e)
                if e > 1 { print(String(format: "tilt %@ pitch %.0f roll %.0f: %.2f° off", it.id.lastPathComponent, pitch, roll, e)) }
            }
        }
        off.sort()
        print(String(format: "tilt: %d pictures, p50 %.2f° p90 %.2f° max %.2f°, refused %d", off.count, off[off.count / 2], off[off.count * 9 / 10], off.last ?? 0, refused))
    }
}
