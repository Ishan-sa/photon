import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Smart objects in smart objects, each in more groups than Photoshop allows (10), are drawn on the small stacks of background threads.
@Suite struct NestingStackTests {
    /// Runs `body` on a thread with `kb` of stack, as Dispatch's and Swift's own are.
    static func small(_ kb: Int, _ body: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        let t = Thread { body(); done.signal() }
        t.stackSize = kb * 1024
        t.start(); done.wait()
    }

    @Test func theDeepestDocumentFitsASmallStack() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let groups = ProcessInfo.processInfo.environment["NEST_GROUPS"].flatMap(Int.init) ?? 40
        let kb = ProcessInfo.processInfo.environment["NEST_KB"].flatMap(Int.init) ?? 512
        func inGroups(_ l: DocLayer) -> DocLayer {
            var l = l
            for i in 0..<groups {
                var g = GroupContent(children: [l]); g.passThrough = i % 2 == 0
                l = DocLayer(.group(g), name: "G\(i)")
            }
            return l
        }
        let bottom = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")
        var layer = bottom, last: (PhotonDocument, DocumentPackage)?
        for level in 0...DocumentRenderer.maxNesting {
            let p = DocumentPackage(directory: dir.appendingPathComponent("L\(level).photon", isDirectory: true))
            try p.ensureFolders()
            var d = PhotonDocument(canvas: DocCanvas(width: 32, height: 32))
            d.layers = [inGroups(layer)]
            try p.write(d)
            last = (d, p)
            var c = ImageContent(assetID: "", pixelWidth: 32, pixelHeight: 32, transform: LayerTransform(x: 16, y: 16))
            c.linkedPath = p.directory.path
            layer = DocLayer(.image(c), name: "Smart \(level)")
        }
        let (d, p) = try #require(last)
        nonisolated(unsafe) var px: [Float] = []
        Self.small(kb) { px = Array(TestImages.pixels(DocumentRenderer(package: p).render(d, scale: 1)).p.prefix(4)) }
        #expect(px.count == 4 && px[0] > 0.9 && px[1] < 0.05 && px[3] > 0.9, "\(px)")
        nonisolated(unsafe) var back: PhotonDocument?
        Self.small(kb) { back = try? { try p.write(d); return try p.read() }() }
        #expect(back?.layers == d.layers)
    }

    /// As many groups of rules in each other as a Lightroom file can bring in, on a worker's stack.
    @Test(arguments: ["read", "write", "matches", "json", "compare"]) func theDeepestSmartCollectionFitsASmallStack(_ what: String) throws {
        var rules = SmartRuleGroup(rules: [SmartRule(.rating, .is, "3")])
        for _ in 0..<96 { rules = SmartRuleGroup(match: .any, [.group(rules)]) }
        let deep = rules, again = rules, text = LightroomSmartCollection.write(name: "Deep", rules: deep)
        nonisolated(unsafe) var ok = false
        Self.small(512) {
            switch what {
            case "read": ok = (try? LightroomSmartCollection.read(text))?.rules.allRules.count == 1
            case "write": ok = LightroomSmartCollection.write(name: "Deep", rules: deep).count == text.count
            case "matches": ok = !deep.matches(SmartPhotoFacts(PhotoItem(master: URL(fileURLWithPath: "/a.jpg"), companion: nil, copyIndex: nil))) && !deep.summary.isEmpty
            case "json": ok = (try? LibraryFile.decode(SmartRuleGroup.self, JSONEncoder().encode(deep)))?.value.allRules.count == 1
            default: var other = deep; other.match = .all; ok = deep == again && other != deep && deep.hashValue == again.hashValue
            }
        }
        #expect(ok)
    }

    /// `==` is written by hand for groups: a new property has to go in it.
    @Test func groupsAreComparedByEverythingTheyHold() {
        let g = GroupContent(children: [DocLayer(.fill(FillContent(.solid(.black))), name: "A")])
        #expect(Mirror(reflecting: g).children.compactMap(\.label).sorted() == ["artboard", "children", "collapsed", "passThrough"])
        var h = g; #expect(h == g)
        h.children[0].name = "B"; #expect(h != g)
        h = g; h.passThrough = false; #expect(h != g)
        h = g; h.collapsed = true; #expect(h != g)
        h = g; h.artboard = Artboard(rect: CGRect(x: 0, y: 0, width: 10, height: 10)); #expect(h != g)
    }

    @Test func whatATaskHasSetIsSeenThereAndErrorsComeBack() throws {
        struct Oops: Error {}
        nonisolated(unsafe) var seen: (gray: Bool, moved: Bool, room: Int, error: Bool, here: Bool) = (false, false, 0, false, false)
        Self.small(512) {
            let me = Thread.current
            PSDEffects.$grayscale.withValue(true) {
                let r = StackRoom.with(StackRoom.document) { (PSDEffects.grayscale, Thread.current !== me, StackRoom.left) }
                seen.gray = r.0; seen.moved = r.1; seen.room = r.2
            }
            do { try StackRoom.with(StackRoom.document) { throw Oops() } } catch { seen.error = error is Oops }
            seen.here = StackRoom.with { Thread.current === me }          // plenty for one step: no other thread
        }
        #expect(seen.gray && seen.moved && seen.error && seen.here && seen.room > StackRoom.document, "\(seen)")
    }
}
