import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Auto-Stack by Capture Time and by exposure bracket, on shots described by their EXIF (the ways
/// real estate brackets go wrong), and the framing check on drawn scenes.
@Suite struct AutoStackTests {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)

    /// A shot at `t` seconds, `ev` from 1/60 at f/8.
    static func shot(_ n: Int, _ t: Double, _ ev: Double, bias: Double? = nil, flash: Bool = false, focal: Double = 16, camera: String = "A",
                     size: CGSize = CGSize(width: 6000, height: 4000), raw: Bool = true) -> ExposureBrackets.Shot {
        let time = exp2(ev) / 60
        return .init(id: URL(fileURLWithPath: String(format: "/s/IMG_%04d.ARW", n)), time: base.addingTimeInterval(t), exposureEV: log2(time * 100 / 64),
                     exposureTime: time, fNumber: 8, bias: bias, flash: flash, focalLength: focal, camera: camera, size: size, isRAW: raw)
    }

    /// Shots from (time, EV) pairs, grouped: the sizes.
    static func sizes(_ s: [ExposureBrackets.Shot], framing: (Int, Int) -> Bool? = { _, _ in nil }) -> [Int] {
        ExposureBrackets.groups(s, sameFraming: framing).map(\.count)
    }
    static func shots(_ list: [(Double, Double)]) -> [ExposureBrackets.Shot] { list.enumerated().map { shot($0.offset, $0.element.0, $0.element.1) } }

    @Test func bracketsShotBackToBackComeApart() {
        // the same exposures twice, without a pause
        #expect(Self.sizes(Self.shots([(0, -2), (0.3, 0), (0.6, 2), (0.9, -2), (1.2, 0), (1.5, 2)])) == [3, 3])
        // 0 − + order
        #expect(Self.sizes(Self.shots([(0, 0), (0.3, -2), (0.6, 2), (0.9, 0), (1.2, -2), (1.5, 2)])) == [3, 3])
        // the next room is darker: no exposure repeats, only the steps say it
        #expect(Self.sizes(Self.shots([(0, -2), (0.3, 0), (0.6, 2), (0.9, 1), (1.4, 3), (2.4, 5)])) == [3, 3])
        // … or carries on evenly, and only the pause between them says it
        #expect(Self.sizes(Self.shots([(0, -4), (0.2, -2), (0.4, 0), (9, 2), (9.3, 4), (10, 6)])) == [3, 3])
        // … or the exposure compensation, which starts again
        let b = [-2.0, 0, 2, -2, 0, 2]
        #expect(Self.sizes(b.indices.map { Self.shot($0, Double($0) * 0.3, Double($0) * 2, bias: b[$0]) }) == [3, 3])
    }

    @Test func fiveFramesAndTheirNeighbours() {
        let five = [-4.0, -2, 0, 2, 4]
        #expect(Self.sizes(Self.shots(five.enumerated().map { (Double($0.offset) * 0.4, $0.element) })) == [5])
        // a test shot of the same exposure as one of them, just before
        #expect(Self.sizes(Self.shots([(0, 0), (2, -2), (2.3, 0), (2.6, 2)])) == [1, 3])
        // and one that isn't
        #expect(Self.sizes(Self.shots([(0, 0.6), (4, -2), (4.3, 0), (4.6, 2)])) == [1, 3])
        // the same picture ten times isn't a bracket, and neither is the meter wandering
        #expect(Self.sizes(Self.shots((0..<10).map { (Double($0) * 0.2, 0) })) == [Int](repeating: 1, count: 10))
        #expect(Self.sizes(Self.shots([(0, 0), (1, 0.33), (2, -0.33)])) == [1, 1, 1])
    }

    @Test func longExposuresAndTheSelfTimerDontSplitOne() {
        // up to 8 s, each followed by as long a wait for noise reduction
        #expect(Self.sizes(Self.shots([(0, 3), (0.5, 5), (1.6, 7), (6, 9), (23, 11)])) == [5])
        // every frame on a 10 s timer
        #expect(Self.sizes(Self.shots([(0, -2), (10, 0), (20, 2)])) == [3])
        // but not minutes later
        #expect(Self.sizes(Self.shots([(0, -2), (1, 0), (120, 2)])) == [1, 1, 1] || Self.sizes(Self.shots([(0, -2), (1, 0), (120, 2)])) == [2, 1])
    }

    @Test func flashFramesStayOut() {
        var s = Self.shots([(0, -2), (0.3, 0), (0.6, 2), (4, -1), (9, -2), (9.3, 0), (9.6, 2), (13, 0.5)])
        s[3].flash = true; s[7].flash = true
        #expect(ExposureBrackets.groups(s) == [[0, 1, 2], [3], [4, 5, 6], [7]])
        // in the middle of one: the bracket around it stays whole
        var m = Self.shots([(0, 0), (1, -1), (1.5, -2), (2, 2)])
        m[1].flash = true
        #expect(ExposureBrackets.groups(m) == [[0, 2, 3], [1]])
    }

    @Test func anotherLensCameraOrWayUpIsAnotherBracket() {
        #expect(Self.sizes([Self.shot(0, 0, -2), Self.shot(1, 0.3, 0), Self.shot(2, 0.6, 2, focal: 24)]).max()! < 3)
        #expect(Self.sizes([Self.shot(0, 0, -2), Self.shot(1, 0.3, 0), Self.shot(2, 0.6, 2, size: CGSize(width: 4000, height: 6000))]).max()! < 3)
        // two bodies at once
        let two = (0..<6).map { Self.shot($0, Double($0) * 0.2, [-2.0, -2, 0, 0, 2, 2][$0], camera: $0 % 2 == 0 ? "A" : "B") }
        #expect(ExposureBrackets.groups(two) == [[0, 2, 4], [1, 3, 5]])
        // no exposure recorded: by itself
        var none = Self.shots([(0, -2), (0.3, 0), (0.6, 2)])
        none[1].exposureEV = nil
        #expect(Self.sizes(none).max()! < 3)
    }

    @Test func framingDecidesWhatTheExposuresCant() {
        // six rooms, one shot each, a few seconds apart, each metered differently: EXIF alone sees steps
        let rooms = Self.shots([(0, -2), (6, 0), (12, 2)])
        #expect(Self.sizes(rooms) == [3])
        #expect(Self.sizes(rooms, framing: { _, _ in false }) == [1, 1, 1])
        #expect(Self.sizes(rooms, framing: { _, _ in true }) == [3])
    }

    static func photo(_ n: Int, _ t: Double, _ ev: Double = 0, folder: String = "/s", copy: Int? = nil, made: String? = nil) -> AutoStack.Photo {
        var s = shot(n, t, ev)
        let u = URL(fileURLWithPath: made.map { "\(folder)/\($0).dng" } ?? String(format: "%@/IMG_%04d.ARW", folder, n))
        let item = PhotoItem(master: u, copyIndex: copy)
        s.id = item.id; s.file = u
        return .init(item: item, shot: s, isMade: made != nil)
    }

    @Test func capturesTimeAsAdobeDescribes() {
        // "A new stack is created when the next contiguous photo has a capture time that is 1 minute or more later"
        let p = [0.0, 59, 118, 178, 500].enumerated().map { Self.photo($0.offset, $0.element) }
        let plan = AutoStack.plan(p, stacks: [:], method: .time, seconds: 60)
        #expect(plan.stacks.map(\.ids.count) == [3] && plan.unstacked == 2 && plan.summary == "1 stack, 2 unstacked")
        #expect(plan.stacks[0].top == p[0].item.id)
        #expect(AutoStack.plan(p, stacks: [:], method: .time, seconds: 3600).stacks.map(\.ids.count) == [5])
        // 0 seconds: the same second
        let same = [0.0, 0.4, 0.8, 1.1].enumerated().map { Self.photo($0.offset, $0.element) }
        #expect(AutoStack.plan(same, stacks: [:], method: .time, seconds: 0).stacks.map(\.ids.count) == [3])
        // never across folders
        #expect(AutoStack.plan([Self.photo(1, 0), Self.photo(2, 1, folder: "/t")], stacks: [:], method: .time).stacks.isEmpty)
        #expect(AutoStack.intervals.first == 0 && AutoStack.intervals.last == 3600 && AutoStack.text(3600) == "1:00:00" && AutoStack.text(65) == "0:01:05")
        #expect(AutoStack.intervals[AutoStack.index(of: 61)] == 60)
    }

    @Test func stacksHoldingAMergeStayAndCopiesGoWithTheirPhoto() {
        let a = [-2.0, 0, 2].enumerated().map { Self.photo($0.offset, Double($0.offset) * 0.3, $0.element) }
        let b = [-2.0, 0, 2].enumerated().map { Self.photo(10 + $0.offset, 5 + Double($0.offset) * 0.3, $0.element) }
        let merge = Self.photo(0, 0.3, made: "IMG_0000-HDR"), copy = Self.photo(11, 5.3, 0, copy: 1)
        let all = a + b + [merge, copy]
        // nothing stacked yet: the merge goes on top of the photos it's named after
        let fresh = AutoStack.plan(all, stacks: [:], method: .bracket)
        #expect(fresh.stacks.count == 2 && fresh.unstacked == 0)
        #expect(fresh.stacks[0].top == merge.item.id && fresh.stacks[0].ids.count == 4)
        #expect(fresh.stacks[1].top == b[1].item.id && fresh.stacks[1].ids.contains(copy.item.id))
        // stacked with its merge already: that one is left alone, a stack made by hand is replaced
        var s: [URL: PhotoStack] = [:]
        for p in a + [merge] { s[p.item.id] = PhotoStack(id: "merged", top: p.item.id == merge.item.id) }
        for p in b.prefix(2) { s[p.item.id] = PhotoStack(id: "hand", top: p.item.id == b[0].item.id) }
        let again = AutoStack.plan(all, stacks: s, method: .bracket)
        #expect(again.kept == ["merged"] && again.replaced == ["hand"] && again.stacks.count == 1 && again.stackCount == 2)
        let changes = AutoStack.changes(again, photos: all.map(\.item), stacks: s)
        #expect(Set(changes.map(\.0.id)) == Set((b + [copy]).map(\.item.id)))
        // Keep: both stay
        let keep = AutoStack.plan(all, stacks: s, method: .bracket, keepStacks: true)
        #expect(keep.kept == ["merged", "hand"] && keep.stacks.isEmpty && keep.unstacked == 2)
        // a time that stacks nothing takes the old stacks apart
        let none = AutoStack.plan(b, stacks: s.filter { $0.value.id == "hand" }, method: .time, seconds: 0)
        #expect(none.stacks.count == 1)
    }

    /// Drawn brackets (−4…+4 EV, clipping, noise, handheld) against each other: same scene, other scene.
    @Test func framingFromTheirPictures() throws {
        let dir = TestImages.dir()
        var pics: [[FramingCheck.Picture]] = []
        for seed in [11, 23] as [UInt64] {
            let scene = dir.appendingPathComponent("scene\(seed).jpg")
            try PhotoMergeSynth.writeScene(to: scene, width: 900, height: 600, seed: seed)
            let b = try PhotoMergeSynth.bracket(from: scene, to: dir, name: "s\(seed)", evs: [-4, -2, 0, 2, 4], maxEdge: nil, movingObject: false, seed: seed)
            pics.append(try b.urls.map { try #require(FramingCheck.Picture($0)) })
        }
        for (n, p) in pics.enumerated() {
            for k in 1..<p.count { #expect(FramingCheck.same(p[k - 1], p[k]) != false) }
            #expect(FramingCheck.same(p[1], p[2]) == true && FramingCheck.same(p[2], p[3]) == true)
            for (o, q) in pics.enumerated() where o != n {
                for k in 1..<p.count { #expect(FramingCheck.same(p[k - 1], q[k]) != true) }
            }
        }
    }
}
