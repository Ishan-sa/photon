import Foundation
import Testing
@testable import PhotonCore

@Suite struct FrameTweenTests {
    typealias T = LayerCompsTests
    typealias F = FrameAnimationTests

    /// Two frames: red goes from 30 to 130 and to 20 % opacity; the group only shows in the second.
    static func two() throws -> (PhotonDocument, red: UUID, group: UUID) {
        var (d, _, red, _, group) = try T.doc()
        d.update(group) { $0.visible = false }
        d.createFrameAnimation()
        try d.newFrames()
        F.edit(&d) { $0.update(red) { $0.content.transform?.x = 130; $0.opacity = 0.2; var s = StyleShadow(); s.distance = 25; $0.styles = [.dropShadow(s)] }; $0.update(group) { $0.visible = true } }
        return (d, red, group)
    }
    static func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-9 } }

    @Test func goesEvenlyFromOneToTheOther() throws {
        var (d, red, group) = try Self.two()
        d.animation?.frames[0].delay = 0.1
        var o = TweenOptions(); o.count = 4
        let made = try d.tween(Set(d.animation!.frames.map(\.id)), o)
        let f = d.animation!.frames
        #expect(made == f[1...4].map(\.id) && f.count == 6 && d.animation?.currentIndex == 5)
        #expect(Self.near(f.map { $0[red]!.transform!.x }, [30, 50, 70, 90, 110, 130]))
        #expect(Self.near(f.map { $0[red]!.opacity }, [1, 0.84, 0.68, 0.52, 0.36, 0.2]))
        #expect(f[1...4].allSatisfy { $0.delay == 0.1 })
        // the one that only the second frame shows fades in
        #expect(f.map { $0[group]!.visible } == [false, true, true, true, true, true])
        #expect(Self.near(f[1...4].map { $0[group]!.opacity }, [0.2, 0.4, 0.6, 0.8]))
        // so does an effect only the second has
        let shadows = f[1...4].map { f -> Double in if case .dropShadow(let s)? = f[red]!.styles.first { return s.opacity }; return -1 }
        #expect(Self.near(shadows, [0.15, 0.3, 0.45, 0.6]))
    }

    @Test func onlyWhatIsAskedFor() throws {
        let (d, red, group) = try Self.two()
        var o = TweenOptions(); o.count = 1; o.position = true; o.opacity = false; o.effects = false
        var a = d; try a.tween(Set(d.animation!.frames.map(\.id)), o)
        #expect(a.animation!.frames[1][red]!.transform!.x == 80 && a.animation!.frames[1][red]!.opacity == 1 && a.animation!.frames[1][red]!.styles.isEmpty && a.animation!.frames[1][group]!.visible == false)
        o.position = false; o.opacity = true; o.layers = [group]
        var b = d; try b.tween(Set(d.animation!.frames.map(\.id)), o)
        #expect(b.animation!.frames[1][red] == d.animation!.frames[0][red] && b.animation!.frames[1][group]!.opacity == 0.5)
        o.opacity = false
        var c = d
        #expect(throws: FrameError.nothingToTween) { try c.tween([], o) }
    }

    @Test func whichFramesItGoesBetween() throws {
        var (d, red, _) = try Self.two()
        let first = d.animation!.frames[0].id, last = d.animation!.frames[1].id
        #expect(d.animation!.tweenChoices([first]) == [.nextFrame] && d.animation!.tweenChoices([last]) == [.previousFrame, .firstFrame] && d.animation!.tweenChoices([first, last]) == [.selection])
        var o = TweenOptions(); o.count = 1; o.with = .firstFrame
        try d.tween([last], o)                                                  // after the last, back to the first
        #expect(F.x(d, 2, red) == 80 && d.animation!.frames.count == 3)
        try d.newFrames(from: [d.animation!.frames[2].id])
        F.edit(&d) { $0.update(red) { $0.content.transform?.x = 0 } }
        // 30, 130, 80, 0: the first three selected make the middle one again
        o.with = .selection; o.count = 50
        let same = d.animation!.frames[1].id
        try d.tween(Set(d.animation!.frames.prefix(3).map(\.id)), o)
        #expect(d.animation!.frames.count == 4 && F.x(d, 1, red) == 55 && d.animation!.frames[1].id == same)
        #expect(throws: FrameError.notInARow) { try d.tween([d.animation!.frames[0].id, d.animation!.frames[2].id], o) }
        // the first and the last count as neighbours: the new ones go after the last
        o.count = 2
        try d.tween([d.animation!.frames[0].id, d.animation!.frames[3].id], o)
        #expect(F.near([F.x(d, 4, red), F.x(d, 5, red)], [10, 20]) && d.animation!.frames.count == 6)
        var one = d; one.deleteFrameAnimation(); one.createFrameAnimation()
        #expect(throws: FrameError.needsTwo) { try one.tween([], o) }
    }

    /// Every effect gives its two ends exactly, and something between them in the middle.
    @Test(arguments: LayerStyleKind.allCases) func effects(_ k: LayerStyleKind) throws {
        let a = k.defaultStyle
        #expect(a.tweened(to: a, 0.5) == a)
        #expect(LayerStyle.tween([a], [], 0) == [a.faded(1)] && LayerStyle.tween([a], [a], 0.3) == [a])
        #expect(LayerStyle.tween([], [a], 0.5) == [a.faded(0.5)] && a.faded(0.5) != a && a.tweened(to: a.faded(0.5), 0.5) == a.faded(0.75))
    }

    @Test func transforms() {
        let a = LayerTransform(x: 0, y: 10, scaleX: 1, scaleY: 2, rotation: 0), b = LayerTransform(x: 10, y: 0, scaleX: 3, scaleY: 1, rotation: 90, distortion: [4, 0, 0, 0, 0, 0, 0, 8])
        let m = a.tweened(to: b, 0.5)
        #expect(m == LayerTransform(x: 5, y: 5, scaleX: 2, scaleY: 1.5, rotation: 45, distortion: [2, 0, 0, 0, 0, 0, 0, 4]))
        #expect(a.tweened(to: b, 1) == b && a.tweened(to: b, 0) == a)
    }
}
extension FrameAnimationTests { static func near(_ a: [Double], _ b: [Double]) -> Bool { FrameTweenTests.near(a, b) } }
