import Foundation
import Testing
@testable import PhotonCore

/// HDR on many stacks: one result per stack, on top of it; what can't be merged is reported and
/// doesn't stop the rest; nothing is merged twice.
@Suite(.serialized) struct StackMergeTests {
    /// A folder of `n` stacked brackets, the middle photo on top, some `open`.
    static func listing(_ n: Int, open: Set<Int> = []) throws -> (dir: URL, stacks: [[URL]]) {
        let dir = TestImages.dir()
        let made = TestImages.dir().appendingPathComponent("scene.jpg")
        try PhotoMergeSynth.writeScene(to: made, width: 240, height: 160, seed: 5)
        var out: [[URL]] = []
        for k in 0..<n {
            let u = try PhotoMergeSynth.bracket(from: made, to: dir, name: "room\(k)", evs: [-2, 0, 2], maxEdge: nil, shift: false, movingObject: false, startSecond: k * 20).urls
            for (i, f) in u.enumerated() { try Sidecar.saveMetadata(LibraryMetadata(rating: i == 0 ? 3 : 0, stack: PhotoStack(id: "s\(k)", top: i == 1, collapsed: !open.contains(k))), for: f) }
            out.append(u)
        }
        return (dir, out)
    }

    static func jobs(_ dir: URL, selected: Set<URL>? = nil) throws -> [StackMerge.Job] {
        let items = try PhotoScanner.scan(dir, virtualCopies: true)
        return StackMerge.jobs(selected: selected ?? Set(items.map(\.id)), photos: items.map { .init(item: $0, stack: Sidecar.metadata(for: $0.id)?.stack) })
    }

    @Test func eachStackGetsOneResultOnTop() throws {
        let (dir, stacks) = try Self.listing(3, open: [1])
        // the top of each is enough to mean the stack
        let jobs = try Self.jobs(dir, selected: Set(stacks.map { $0[1] }))
        #expect(jobs.map(\.sources.count) == [3, 3, 3])
        final class Log: @unchecked Sendable { var started = 0, finished = 0 }
        let log = Log()
        let r = StackMerge.run(jobs, options: HDRMergeOptions(), started: { _, _ in log.started += 1 }, finished: { _ in log.finished += 1 })
        #expect(log.started == 3 && log.finished == 3 && StackMerge.summary(r, of: 3) == "3 stacks merged")
        for (k, x) in r.enumerated() {
            let out = try #require(x.output)
            #expect(out.lastPathComponent == "room\(k)-1-HDR.dng")
            #expect(Sidecar.metadata(for: out)?.stack == PhotoStack(id: "s\(k)", top: true, collapsed: k != 1))
            for u in stacks[k] { #expect(Sidecar.metadata(for: u)?.stack == PhotoStack(id: "s\(k)", top: false, collapsed: k != 1)) }
            #expect(Sidecar.metadata(for: stacks[k][0])?.rating == 3)                    // its marks stay
        }
        // the same again makes nothing new, whether the plan saw the merges or was made before them
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".dng") }
        for again in [try Self.jobs(dir), jobs] {
            #expect(again.map(\.sources.count) == [3, 3, 3])                               // the merge isn't one of its photos
            let s = StackMerge.run(again, options: HDRMergeOptions())
            #expect(s.allSatisfy { $0.output == nil && !$0.failed && $0.reason?.contains("-HDR.dng") == true })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".dng") }.sorted() == files.sorted())
        // asked for: a second, on top
        let two = StackMerge.run([try Self.jobs(dir)[0]], options: HDRMergeOptions(), again: true)
        #expect(two[0].output?.lastPathComponent == "room0-1-HDR-2.dng")
        #expect(Sidecar.metadata(for: two[0].output!)?.stack?.top == true && Sidecar.metadata(for: r[0].output!)?.stack?.top == false)
    }

    @Test func aMergeMadeWithoutAStackCounts() throws {
        let (dir, stacks) = try Self.listing(1)
        _ = try PhotoMerge.mergeHDR(stacks[0], options: HDRMergeOptions())
        let r = StackMerge.run(try Self.jobs(dir), options: HDRMergeOptions())
        #expect(r[0].reason == "Already merged: room0-1-HDR.dng.")
    }

    @Test func whatCantBeMergedIsReportedAndTheRestGoOn() throws {
        let (dir, stacks) = try Self.listing(4)
        // one photo is a different size, one stack is a burst, and one photo isn't a picture any more
        TestImages.write(TestImages.cgImage(100, 80) { x, y in (UInt8(x), UInt8(y), 90) }, to: stacks[0][2], type: .jpeg)
        for u in stacks[1].dropFirst() { try FileManager.default.removeItem(at: u); try FileManager.default.copyItem(at: stacks[1][0], to: u) }
        try Data("not a photo".utf8).write(to: stacks[2][0])
        let r = StackMerge.run(try Self.jobs(dir), options: HDRMergeOptions())
        #expect(r.map(\.failed) == [true, true, true, false], "\(r.map { $0.reason ?? "ok" })")
        #expect(r[0].reason?.contains("same size") == true && r[1].reason?.contains("same exposure") == true && r[2].reason?.contains("room2-1") == true)
        #expect(StackMerge.summary(r, of: 4) == "1 stack merged, 3 failed")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".dng") } == ["room3-1-HDR.dng"])
        // their stacks are as they were
        #expect(Sidecar.metadata(for: stacks[1][1])?.stack == PhotoStack(id: "s1", top: true, collapsed: true))
    }

    @Test func cancelKeepsWhatsFinishedAndWritesNoHalf() throws {
        let (dir, _) = try Self.listing(3)
        final class Flag: @unchecked Sendable { var on = false }
        let f = Flag()
        let r = StackMerge.run(try Self.jobs(dir), options: HDRMergeOptions(), cancelled: { f.on }, started: { n, _ in if n == 1 { f.on = true } })
        #expect(r.count == 1 && StackMerge.summary(r, of: 3) == "1 stack merged, 2 not started")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("HDR") }.sorted() == ["room0-1-HDR.dng", "room0-1-HDR.dng.photon.json"])
    }

    @Test func twoRunsAtOnceDontMakeTwo() throws {
        let (dir, _) = try Self.listing(2)
        let jobs = try Self.jobs(dir)
        final class Made: @unchecked Sendable { let lock = NSLock(); var n = 0 }
        let made = Made()
        OwnThread.perform(iterations: 2) { _ in
            let n = StackMerge.run(jobs, options: HDRMergeOptions()).filter { $0.output != nil }.count
            made.lock.withLock { made.n += n }
        }
        #expect(made.n == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".dng") }.count == 2)
    }
}
