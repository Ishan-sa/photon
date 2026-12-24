import Foundation
@testable import PhotonCore
import Testing

/// The PSD writer's mapped buffers: they grow, hand their bytes to `Data` without a copy, and a
/// channel built in them is byte for byte what the format wants.
@Suite struct MappedBytesTests {
    @Test func growsKeepsBytesAndHandsThemOver() {
        let m = MappedBytes()
        var expect: [UInt8] = []
        for i in 0..<70_000 {                     // past the first 64 KB, so it moves once
            var b = UInt8(i & 0xff)
            m.append(&b, 1)
            expect.append(b)
        }
        m.u16(0xBEEF)
        expect += [0xBE, 0xEF]
        #expect(m.count == expect.count && m.capacity >= m.count)
        let d = m.data()
        #expect(Array(d) == expect)
        #expect(m.count == 0 && m.base == nil, "the Data owns the mapping now")
    }

    @Test func rowsAreZeroedAndTyped() {
        let r = MappedRows<UInt16>(count: 1000)
        r.withUnsafeBufferPointer { p in
            #expect(p.count == 1000 && p.allSatisfy { $0 == 0 })
        }
        r.raw.assumingMemoryBound(to: UInt16.self)[999] = 7
        #expect(r.withUnsafeBufferPointer { $0[999] } == 7)
    }

    @Test func channelDataIsRLEWithRowCounts() {
        var b = PSDChannelBuilder(rows: 3)
        let rows: [[UInt8]] = [[1, 1, 1, 1], [1, 2, 3, 4], [9, 9, 9, 9]]
        for r in rows { b.append(r) }
        let d = [UInt8](b.layerChannelData(wide: false))
        #expect(d[0] == 0 && d[1] == 1)                                     // compression 1
        let counts = (0..<3).map { Int(d[2 + $0 * 2]) << 8 | Int(d[3 + $0 * 2]) }
        var packed = Array(d[8...])
        for (i, r) in rows.enumerated() {
            let n = counts[i]
            var out = [UInt8]()
            var k = 0
            let src = Array(packed[0..<n])
            while k < src.count {                                          // PackBits decode
                let h = Int(Int8(bitPattern: src[k])); k += 1
                if h >= 0 { out += src[k..<(k + h + 1)]; k += h + 1 } else { out += [UInt8](repeating: src[k], count: 1 - h); k += 1 }
            }
            #expect(out == r)
            packed.removeFirst(n)
        }
        #expect(packed.isEmpty)
    }
}
