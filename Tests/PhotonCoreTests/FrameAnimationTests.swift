import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The Timeline panel's frame animation: what a frame keeps, how edits go into frames, and the
/// panel's commands. Tweening is in FrameTweenTests, the files in WebAnimationTests.
@Suite struct FrameAnimationTests {
    typealias T = LayerCompsTests
    static func x(_ d: PhotonDocument, _ f: Int, _ id: UUID) -> Double { d.animation?.frames[f][id]?.transform?.x ?? .nan }
    static func on(_ d: PhotonDocument, _ f: Int, _ id: UUID) -> Bool? { d.animation?.frames[f][id]?.visible }
    /// An edit as the app and the CLI make it.
    static func edit(_ d: inout PhotonDocument, _ body: (inout PhotonDocument) -> Void) { let was = d; body(&d); d.followComps(from: was) }

    @Test func eachFrameKeepsWhatWasChangedInIt() throws {
        var (d, _, red, blue, group) = try T.doc()
        d.createFrameAnimation()
        #expect(d.animation?.frames.count == 1 && d.animation?.loopsLabel == "Once" && d.animation?.frames[0].delay == 0)
        try d.newFrames()
        #expect(d.animation?.currentIndex == 1)
        Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 150; $0.opacity = 0.5 }; $0.update(group) { $0.visible = false } }
        let first = try #require(d.animation?.frames[0].id), second = d.animation!.current
        try d.selectFrame(first)
        #expect(T.x(d, red) == 30 && d.layer(red)?.opacity == 1 && d.layer(group)?.visible == true)
        try d.selectFrame(second)
        #expect(T.x(d, red) == 150 && d.layer(red)?.opacity == 0.5 && d.layer(group)?.visible == false)
        #expect(d.showing(frame: first).animation == nil && T.x(d.showing(frame: first), red) == 30 && T.x(d, red) == 150)
        // a layer in a group too, and a deleted layer goes from every frame
        Self.edit(&d) { $0.update(blue) { $0.content.transform?.y = 9 } }
        #expect(d.animation?.frames[1][blue]?.transform?.y == 9 && d.animation?.frames[0][blue]?.transform?.y == 50)
        Self.edit(&d) { $0.layers.removeAll { $0.id == red } }
        #expect(d.animation?.frames.allSatisfy { $0[red] == nil } == true)
        #expect(throws: FrameError.noSuchFrame) { try d.selectFrame(UUID()) }
        d.deleteFrameAnimation()
        #expect(d.animation == nil && d.layer(group)?.visible == false)
        #expect(throws: FrameError.none) { try d.newFrames() }
    }

    @Test func propagatesTheFirstFrame() throws {
        var (d, _, red, _, group) = try T.doc()
        d.createFrameAnimation()
        try d.newFrames()
        Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 100 } }
        try d.selectFrame(d.animation!.frames[0].id)
        // moved 5 px in the first: 5 px in the second as well, from where it is there
        Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 35; $0.styles = [.stroke(StyleStroke())] }; $0.update(group) { $0.visible = false } }
        #expect(Self.x(d, 0, red) == 35 && Self.x(d, 1, red) == 105)
        #expect(d.animation?.frames[1][red]?.styles.count == 1 && Self.on(d, 1, group) == false)
        d.animation?.propagateFrame1 = false
        Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 50 }; $0.update(group) { $0.visible = true } }
        #expect(Self.x(d, 0, red) == 50 && Self.x(d, 1, red) == 105 && Self.on(d, 1, group) == false)
        // a change in another frame is that frame's alone
        d.animation?.propagateFrame1 = true
        try d.selectFrame(d.animation!.frames[1].id)
        Self.edit(&d) { $0.update(red) { $0.opacity = 0.2 } }
        #expect(d.animation?.frames[0][red]?.opacity == 1)
    }

    @Test func newLayersGoIntoTheOtherFrames() throws {
        var (d, _, _, _, _) = try T.doc()
        d.createFrameAnimation()
        try d.newFrames()
        let a = DocLayer(.fill(FillContent(.solid(.black))), name: "A"), b = DocLayer(.fill(FillContent(.solid(.black))), name: "B")
        Self.edit(&d) { $0.layers.append(a) }
        #expect(Self.on(d, 0, a.id) == true && Self.on(d, 1, a.id) == true)
        d.animation?.newLayersInAllFrames = false
        Self.edit(&d) { $0.layers.append(b) }
        #expect(Self.on(d, 0, b.id) == false && Self.on(d, 1, b.id) == true)
        // Create New Layer for Each New Frame
        d.animation?.newLayerPerFrame = true
        let n = d.layers.count
        try d.newFrames()
        let made = try #require(d.layers.last)
        #expect(d.layers.count == n + 1 && made.name == "Layer 1" && d.animation?.currentIndex == 2)
        #expect([0, 1, 2].map { Self.on(d, $0, made.id) } == [false, false, true] && d.layer(made.id)?.visible == true)
    }

    @Test func framesFromLayersAndBack() throws {
        var (d, p, red, blue, group) = try T.doc()
        let white = d.layers[0].id
        d.createFrameAnimation()
        d.animation?.frames[0].delay = 0.2
        try d.makeFramesFromLayers()
        #expect(d.animation?.frames.count == 3 && d.animation?.currentIndex == 0 && d.animation?.frames.allSatisfy { $0.delay == 0.2 } == true)
        #expect([white, red, group].map { id in (0..<3).map { Self.on(d, $0, id)! } } == [[true, false, false], [false, true, false], [false, false, true]])
        #expect((0..<3).allSatisfy { Self.on(d, $0, blue) == true })            // what's in a group shows with the group
        #expect(d.layers.map(\.visible) == [true, false, false])
        let r = DocumentRenderer(package: p)
        try d.flattenFramesIntoLayers(renderer: r)
        #expect(d.layers.suffix(3).map(\.name) == ["Frame 1", "Frame 2", "Frame 3"] && d.layers.map(\.visible) == [false, false, false, true, false, false])
        // the second frame has the red square and nothing else
        let cg = try #require(r.cgImage(r.render(d.showing(frame: d.animation!.frames[1].id), scale: 1), colorSpace: .sRGB))
        let px = WebOptimize.rgba(cg, space: CGColorSpace(name: CGColorSpace.sRGB)!).bytes
        func at(_ x: Int, _ y: Int) -> [UInt8] { Array(px[((y * 200 + x) * 4)..<((y * 200 + x) * 4 + 4)]) }
        #expect(at(30, 50) == [255, 0, 0, 255] && at(100, 50)[3] == 0)
    }

    @Test func framesAreCopiedMovedReversedAndDeleted() throws {
        var (d, _, red, _, _) = try T.doc()
        d.createFrameAnimation()
        for i in 1...3 { try d.newFrames(); Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 30 + Double(i) } } }
        func xs() -> [Double] { d.animation!.frames.indices.map { Self.x(d, $0, red) } }
        func id(_ i: Int) -> UUID { d.animation!.frames[i].id }
        #expect(xs() == [30, 31, 32, 33])
        try d.reverseFrames()
        #expect(xs() == [33, 32, 31, 30] && d.animation?.currentIndex == 0 && T.x(d, red) == 33)
        try d.reverseFrames([id(1), id(2)])
        #expect(xs() == [33, 31, 32, 30])
        try d.moveFrames([id(0)], to: 4)
        #expect(xs() == [31, 32, 30, 33])
        try d.moveFrames([id(3), id(1)], to: 0)
        #expect(xs() == [32, 33, 31, 30])
        // two selected: both copied, after the last of them
        let two = try d.newFrames(from: [id(0), id(1)])
        #expect(xs() == [32, 33, 32, 33, 31, 30] && two.count == 2 && d.animation?.current == two[0])
        try d.deleteFrames(Set(two))
        #expect(xs() == [32, 33, 31, 30] && d.animation?.currentIndex == 2 && T.x(d, red) == 31)
        let copied = [d.animation!.frames[3]]
        try d.pasteFrames(copied, .before, at: [id(0)])
        #expect(xs() == [30, 32, 33, 31, 30] && T.x(d, red) == 30)
        try d.pasteFrames(copied, .replace, at: [id(1), id(2)])
        #expect(xs() == [30, 30, 31, 30])
        try d.pasteFrames(copied, .after, at: [id(2)])
        #expect(xs() == [30, 30, 31, 30, 30] && Set(d.animation!.frames.map(\.id)).count == 5)
        // one always stays
        try d.deleteFrames(Set(d.animation!.frames.map(\.id)))
        #expect(d.animation?.frames.count == 1)
        try d.deleteFrames()
        #expect(d.animation?.frames.count == 1)
    }

    @Test func matchesALayerAcrossFrames() throws {
        var (d, _, red, _, _) = try T.doc()
        d.createFrameAnimation()
        try d.newFrames()
        Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 80; $0.opacity = 0.3; $0.visible = false } }
        try d.matchLayers([red], .position)
        #expect(Self.x(d, 0, red) == 80 && d.animation?.frames[0][red]?.opacity == 1 && Self.on(d, 0, red) == true)
        try d.matchLayers([red], [.appearance, .visibility])
        #expect(d.animation?.frames[0][red]?.opacity == 0.3 && Self.on(d, 0, red) == false)
    }

    /// Image Size, Canvas Size and a crop change where every frame has the layers.
    @Test func canvasChangesGoToEveryFrame() throws {
        var (d, _, red, _, _) = try T.doc()
        d.createFrameAnimation()
        try d.newFrames()
        Self.edit(&d) { $0.update(red) { $0.content.transform?.x = 130; var s = StyleStroke(); s.width = 4; $0.styles = [.stroke(s)] } }
        let big = DocumentOps.resizeImage(d, width: 400, height: 200)
        #expect(Self.x(big, 0, red) == 60 && Self.x(big, 1, red) == 260 && T.x(big, red) == 260)
        if case .stroke(let s)? = big.animation?.frames[1][red]?.styles.first { #expect(s.width == 8) } else { Issue.record("no stroke") }
        let cut = DocumentOps.crop(d, to: CGRect(x: 20, y: 0, width: 100, height: 100))
        #expect(Self.x(cut, 0, red) == 10 && Self.x(cut, 1, red) == 110 && cut.animation?.current == d.animation?.current)
        // new pixels of another size stay where each frame has them
        Self.edit(&d) { d in d.update(red) { l in
            guard case .paint(var p) = l.content else { return }
            p.width = 80; p.transform.x += 20; l.content = .paint(p)              // 40 px added at the right
        } }
        #expect(Self.x(d, 1, red) == 150 && Self.x(d, 0, red) == 50)
    }

    /// A document without an animation is written as before, one with it comes back as it was.
    @Test func isKeptInTheDocument() throws {
        var (d, _, _, _, _) = try T.doc()
        func object(_ d: PhotonDocument) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any]) }
        #expect(try object(d)["animation"] == nil)
        d.createFrameAnimation()
        try d.newFrames()
        d.animation?.loops = 0; d.animation?.frames[1].delay = 0.12; d.animation?.frames[1].disposal = .dispose
        d.animation?.propagateFrame1 = false; d.animation?.newLayersInAllFrames = false; d.animation?.newLayerPerFrame = true; d.animation?.boundingBox = false; d.animation?.redundantPixels = false
        let back = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d))
        #expect(back == d)
        // every field is read back: one changed in the file is changed in the document
        let a = try #require(try object(d)["animation"] as? [String: Any])
        #expect(Set(a.keys) == Set(Mirror(reflecting: d.animation!).children.compactMap(\.label)))
        // nonsense in the file: no animation rather than no document
        var o = try object(d); o["animation"] = ["frames": []]
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONSerialization.data(withJSONObject: o)).animation == nil)
        #expect(FrameAnimation.valid(delay: .nan) == 0 && FrameAnimation.valid(delay: 9999) == 240 && FrameAnimation.valid(delay: 0.126) == 0.13)
    }

    /// Editing in a frame can still be recorded as an action; choosing a frame can't.
    @Test func actionsStillRecordEdits() throws {
        var (d, _, red, _, _) = try T.doc()
        d.createFrameAnimation(); try d.newFrames()
        let was = d
        Self.edit(&d) { $0.update(red) { $0.opacity = 0.5 } }
        #expect(DocActionRecorder.commands(label: "Opacity", before: was, after: d, activeBefore: red)?.isEmpty == false)
        let now = d
        try d.selectFrame(d.animation!.frames[0].id)
        #expect(DocActionRecorder.commands(label: "Select Frame", before: now, after: d, activeBefore: red) == nil)
    }
}
