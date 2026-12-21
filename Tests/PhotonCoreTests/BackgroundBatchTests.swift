import Foundation
import Testing
@testable import PhotonCore

/// The batched background work behind thumbnails, edited badges and capture dates for big folders.
@Suite struct BackgroundBatchTests {
    actor Sink {
        var items: [Int] = []
        var batches: [Int] = []
        func take(_ b: [Int]) { items += b; batches.append(b.count) }
    }

    @Test func everyResultArrivesOnceInBoundedBatches() async {
        let sink = Sink()
        await BackgroundBatch.run(Array(0..<1000), concurrency: 4, interval: 10, maxBatch: 64,
                                  work: { $0 * 2 }, deliver: { await sink.take($0) })
        let items = await sink.items, batches = await sink.batches
        #expect(items.sorted() == (0..<1000).map { $0 * 2 })
        #expect(batches.allSatisfy { $0 <= 64 })
        #expect(batches.count >= 1000 / 64)          // batched: a few handovers, not one per item
        #expect(batches.count < 1000)
    }

    @Test func nilResultsAreDropped() async {
        let sink = Sink()
        await BackgroundBatch.run(Array(0..<100), concurrency: 3, work: { $0 % 2 == 0 ? $0 : nil }, deliver: { await sink.take($0) })
        #expect(await sink.items.sorted() == Array(stride(from: 0, to: 100, by: 2)))
    }

    @Test func cancellingStopsTheWorkAndTheDeliveries() async {
        let sink = Sink()
        let generation = Generation()
        let token = generation.current
        let started = Counter()
        await BackgroundBatch.run(Array(0..<10_000), concurrency: 2, interval: 0, maxBatch: 1,
                                  cancelled: { generation.current != token },
                                  work: { i -> Int? in
                                      if started.increment() == 50 { generation.next() }       // a new folder opened
                                      return i
                                  },
                                  deliver: { await sink.take($0) })
        #expect(started.value < 100)
        #expect(await sink.items.count < 60)
    }

    @Test func emptyInputDeliversNothing() async {
        let sink = Sink()
        await BackgroundBatch.run([Int](), work: { $0 }, deliver: { await sink.take($0) })
        #expect(await sink.batches.isEmpty)
    }

    @Test func exifDatesParseTheSameEveryTime() {
        // one formatter is kept: the results must not depend on calls before
        let a = PhotoInfo.exifDate("2024:05:01 18:30:12")
        let b = PhotoInfo.exifDate(" 2024:05:01 18:30:12 ")
        #expect(a != nil && a == b)
        #expect(PhotoInfo.exifDate("not a date") == nil)
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: a!)
        #expect([c.year, c.month, c.day, c.hour, c.minute, c.second] == [2024, 5, 1, 18, 30, 12])
        // many threads at once
        let dates = (0..<200).map { String(format: "2020:01:%02d 10:00:00", $0 % 28 + 1) }
        var out = [Date?](repeating: nil, count: dates.count)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let b = buf
            DispatchQueue.concurrentPerform(iterations: dates.count) { i in b[i] = PhotoInfo.exifDate(dates[i]) }
        }
        #expect(out.allSatisfy { $0 != nil })
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

@Suite struct RecentKeysTests {
    @Test func trimsTheLeastRecentlyUsed() {
        var r = RecentKeys<String>()
        for k in ["a", "b", "c", "d"] { r.touch(k) }
        r.touch("a")                               // a is recent again
        #expect(r.trim(to: 2) == ["b", "c"])
        #expect(r.count == 2)
        #expect(r.trim(to: 2).isEmpty)            // within the limit: nothing goes
        r.touch("e")
        #expect(r.trim(to: 1) == ["d", "a"])
        r.remove("e")
        #expect(r.count == 0)
    }
}
