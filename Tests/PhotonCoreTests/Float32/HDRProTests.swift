import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Merge to HDR Pro: the light of a bracket against the scene it was made from, at 32 bits and toned, ghosts, and the presets.
@Suite struct HDRProTests {
    static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("hdrpro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func bracket(_ d: URL, shift: Bool, ball: Bool, evs: [Double] = [-2, 0, 2]) throws -> PhotoMergeSynth.Bracket {
        let scene = d.appendingPathComponent("scene.jpg")
        try PhotoMergeSynth.writeScene(to: scene, width: 720, height: 480)
        return try PhotoMergeSynth.bracket(from: scene, to: d, evs: evs, maxEdge: nil, shift: shift, movingObject: ball)
    }
    /// How far apart two pictures are, stops, for the middle pixel in order.
    static func off(_ a: MergePixels, _ b: MergePixels, where use: (Int) -> Bool = { _ in true }) -> Double {
        var v: [Double] = []
        for i in stride(from: 0, to: min(a.w * a.h, b.w * b.h), by: 3) where use(i) && b.lum(i) > 0.03 && a.lum(i) > 0 { v.append(abs(log2(Double(a.lum(i) / b.lum(i))))) }
        v.sort()
        return v.isEmpty ? .infinity : v[v.count / 2]
    }

    @Test func allTheLight() throws {
        let d = try Self.folder(); defer { try? FileManager.default.removeItem(at: d) }
        let b = try Self.bracket(d, shift: false, ball: false)
        var o = HDRPro(); o.align = false; o.whitePoint = -1.5
        let package = DocumentPackage(directory: d.appendingPathComponent("a.photon"))
        let r = try o.document(b.urls, into: package)
        #expect(r.document.canvas.modeLabel == "RGB/32" && r.document.canvas.width == 720 && r.document.canvas.height == 480)
        #expect(r.document.layers.count == 1 && r.document.layers[0].isBackground && r.document.canvas.floatPreview?.exposure == -1.5)
        #expect(zip(r.light.exposures, [-2.0, 0, 2]).allSatisfy { abs($0 - $1) < 0.15 }, "\(r.light.exposures)")
        #expect(r.light.middle == 1 && r.light.base == 1 && abs(r.light.range - 4) < 0.3)
        let got = MergePixels(DocumentRenderer(package: package).render(r.document, scale: 1)), truth = MergePixels(try #require(b.truth))
        let light = Self.off(got, truth)
        #expect(light < 0.08, "\(light) stops off")
        // brighter than white is in it, as bright as the scene was
        let top = Self.off(got, truth) { truth.lum($0) > 1.3 && truth.lum($0) < 3 }
        #expect(got.peakQuantile(1) > 1.5 && top < 0.15, "\(got.peakQuantile(1)), \(top) stops off")
    }

    @Test func tonedDownTo8And16() throws {
        let d = try Self.folder(); defer { try? FileManager.default.removeItem(at: d) }
        let b = try Self.bracket(d, shift: true, ball: false)
        for bits in [8, 16] {
            var o = HDRPro(); o.bits = bits; o.toning = HDRToning(.highlightCompression)
            let package = DocumentPackage(directory: d.appendingPathComponent("\(bits).photon"))
            let r = try o.document(b.urls, into: package)
            #expect(r.document.canvas.modeLabel == "RGB/\(bits)" && r.document.canvas.floatPreview == nil && r.document.layers[0].isBackground)
            // the edges Auto Align left are cut off
            #expect(r.document.canvas.width < 720 && r.document.canvas.width > 660)
            // as HDR Toning makes it from the 32-bit document
            var f = HDRPro(); f.bits = 32
            let fp = DocumentPackage(directory: d.appendingPathComponent("f\(bits).photon"))
            var fd = try f.document(b.urls, into: fp).document
            try DocumentMode.tone(&fd, o.toning, to: bits, renderer: DocumentRenderer(package: fp))
            let one = MergePixels(DocumentRenderer(package: package).render(r.document, scale: 1)), two = MergePixels(DocumentRenderer(package: fp).render(fd, scale: 1))
            #expect(one.w == two.w && one.h == two.h && Self.off(one, two) < 0.02)
            #expect(one.peakQuantile(1) <= 1.001)
        }
    }

    /// The ball is in another place in each photo: with Remove Ghosts it's where the chosen photo has it, and the picture is as bright as without.
    @Test func ghostsGoByTheChosenPhoto() throws {
        let d = try Self.folder(); defer { try? FileManager.default.removeItem(at: d) }
        let b = try Self.bracket(d, shift: false, ball: true)
        func at(_ base: Int?) throws -> (MergePixels, HDRPro.Light) {
            var o = HDRPro(); o.removeGhosts = true; o.base = base
            let l = try o.light(b.urls)
            return (MergePixels(l.image), l)
        }
        /// Red over green at a ball's place: the ball is red.
        func red(_ p: MergePixels, _ k: Int) -> Float {
            let i = Int(b.ball[k].1) * p.w + Int(b.ball[k].0)
            return p.px[i * 4] / max(p.px[i * 4 + 1], 1e-4)
        }
        let mid = try at(nil), dark = try at(0)
        #expect(mid.1.base == 1 && dark.1.base == 0 && dark.1.middle == 1)
        #expect(red(mid.0, 1) > 4 && red(mid.0, 0) < 3, "\(red(mid.0, 1)) \(red(mid.0, 0))")
        #expect(red(dark.0, 0) > 4 && red(dark.0, 1) < 3, "\(red(dark.0, 0)) \(red(dark.0, 1))")
        #expect(Self.off(dark.0, mid.0) < 0.12, "\(Self.off(dark.0, mid.0)) stops")
        #expect(zip(dark.1.exposures, mid.1.exposures).allSatisfy { abs($0 - $1) < 0.2 }, "\(dark.1.exposures) \(mid.1.exposures)")
    }

    @Test func thePreviewIsThePicture() throws {
        let d = try Self.folder(); defer { try? FileManager.default.removeItem(at: d) }
        let b = try Self.bracket(d, shift: false, ball: false)
        var o = HDRPro(); o.align = false
        let p = HDRPro.Proxy(try o.light(b.urls, edge: 360), full: CGSize(width: 720, height: 480))
        let plain = try #require(p.shown(o))
        #expect(plain.width == 360 && plain.height == 240)
        func mean(_ i: CGImage) -> Float { let m = MergePixels(CIImage(cgImage: i)); return (0..<(m.w * m.h)).reduce(0) { $0 + m.lum($1) } / Float(m.w * m.h) }
        var up = o; up.whitePoint = 1
        #expect(mean(try #require(p.shown(up))) > mean(plain) * 1.2)
        var t = o; t.bits = 8
        #expect(try #require(p.shown(t)).width == 360)
        let h = p.measure.histogram(-12...8, bins: 40)
        #expect(h.count == 40 && h.max() == 1 && h[39] == 0)
        #expect(HDRPro.thumbnail(b.urls[0], edge: 100).map { max($0.width, $0.height) } == 100)
    }

    @Test func refusals() throws {
        let d = try Self.folder(); defer { try? FileManager.default.removeItem(at: d) }
        let b = try Self.bracket(d, shift: false, ball: false, evs: [0, 1])
        #expect(throws: PhotoMergeError.needTwo) { try HDRPro().light([b.urls[0]]) }
        let other = d.appendingPathComponent("small.jpg")
        try PhotoMergeSynth.writeScene(to: other, width: 300, height: 200)
        #expect(throws: PhotoMergeError.self) { try HDRPro().light([b.urls[0], other]) }
        #expect(throws: PhotoMergeError.cancelled) { try HDRPro().light(b.urls, cancelled: { true }) }
    }

    @Test func presets() throws {
        let d = try Self.folder(); defer { try? FileManager.default.removeItem(at: d) }
        let s = HDRToningPresetStore(file: d.appendingPathComponent("p.json"))
        #expect(s.all().map(\.name) == HDRToningPreset.builtIn.map(\.name) && HDRToningPreset.builtIn[0].toning == HDRToning())
        #expect(HDRToningPreset.builtIn.allSatisfy { $0.toning == $0.toning.clamped } && Set(HDRToningPreset.builtIn.map(\.id)).count == HDRToningPreset.builtIn.count)
        var t = HDRToning(); t.detail = 999; t.shadow = 12
        try s.save(HDRToningPreset(name: " Mine ", toning: t))
        #expect(try s.find("mine").toning.detail == 300)
        t.shadow = 40
        try s.save(HDRToningPreset(name: "MINE", toning: t))
        #expect(s.saved().map(\.name) == ["MINE"] && s.saved()[0].toning.shadow == 40)
        #expect(throws: HDRToningPresetStore.Failure.builtIn("Default")) { try s.save(HDRToningPreset(name: "Default", toning: t)) }
        #expect(throws: HDRToningPresetStore.Failure.builtIn("Default")) { try s.delete("default") }
        #expect(throws: HDRToningPresetStore.Failure.noName) { try s.save(HDRToningPreset(name: "  ", toning: t)) }
        #expect(throws: HDRToningPresetStore.Failure.notFound("x")) { try s.find("x") }
        try s.delete("mine")
        #expect(s.saved().isEmpty)
    }
}
