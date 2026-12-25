import Foundation
import Testing
@testable import PhotonCore

/// A frame animation to a PSD and back: the frames, their timing and what shows where.
@Suite struct PSDFramesTests {
    static func animated() throws -> (PhotonDocument, DocumentPackage) {
        var (d, p, red, _, group) = try LayerCompsTests.doc()
        d.createFrameAnimation()
        try d.newFrames()
        FrameAnimationTests.edit(&d) { $0.update(red) { $0.content.transform?.x = 100; $0.content.transform?.y = 60 } }
        try d.newFrames()
        FrameAnimationTests.edit(&d) { $0.update(group) { $0.visible = false } }
        d.animation?.loops = 0
        d.animation?.frames[0].delay = 0.1; d.animation?.frames[1].delay = 1.25
        d.animation?.frames[1].disposal = .dispose; d.animation?.frames[2].disposal = .doNotDispose
        try d.selectFrame(d.animation!.frames[1].id)
        return (d, p)
    }

    @Test func goesBothWays() throws {
        var (d, p) = try Self.animated()
        d.addComp(name: "Look")                                                 // both share the layers' metadata block
        let (data, report) = try PSDExport.data(d, renderer: DocumentRenderer(package: p))
        #expect(!report.notes.contains { $0.contains("animation") })
        let q = try LayerCompsTests.package()
        let back = try PSDImport.read(data: data, into: q).document
        let a = try #require(back.animation), o = d.animation!
        #expect(a.frames.map(\.delay) == [0.1, 1.25, 0] && a.frames.map(\.disposal) == [.automatic, .dispose, .doNotDispose] && a.loops == 0 && a.currentIndex == 1)
        #expect(back.comps.map(\.name) == ["Look"])
        for i in 0..<3 {
            func look(_ d: PhotonDocument, _ f: FrameAnimation.Frame, _ p: DocumentPackage) throws -> [UInt8] {
                let r = DocumentRenderer(package: p)
                return WebOptimize.rgba(try #require(r.cgImage(r.render(d.showing(frame: f.id), scale: 1), colorSpace: .sRGB)), space: DocColorSpace.sRGB.cgSpace).bytes
            }
            let x = try look(d, o.frames[i], p), y = try look(back, a.frames[i], q)
            #expect(x.count == y.count && zip(x, y).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "frame \(i + 1)")
        }
    }

    @Test func saysWhatIsLeftOut() throws {
        var (d, p) = try Self.animated()
        let red = d.layers[1].id
        FrameAnimationTests.edit(&d) { $0.update(red) { $0.opacity = 0.4; $0.content.transform?.rotation = 20 } }
        let notes = try PSDExport.data(d, renderer: DocumentRenderer(package: p)).1.notes
        #expect(notes.contains { $0.contains("Opacity") && $0.contains("Red") } && notes.contains { $0.contains("turned") && $0.contains("Red") })
    }

    /// A PSD without an animation has no such parts, and damaged ones are left alone.
    @Test func onlyWhenThereIsOne() throws {
        let (plain, p, _, _, _) = try LayerCompsTests.doc()
        let f = try PSDExport.file(plain, renderer: DocumentRenderer(package: p)).0
        #expect(f.resource(PSDFrames.resourceID) == nil && f.layers.allSatisfy { $0.block("shmd") == nil })
        let good = try #require(PSDFrames.resource(try Self.animated().0))
        for n in stride(from: 0, to: good.count, by: 7) {
            var d = plain
            PSDFrames.read(good.prefix(n), layers: [:], into: &d)
            #expect(d.animation == nil || n > good.count - 8)
        }
    }
}
