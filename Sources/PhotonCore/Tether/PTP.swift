import Foundation

/// The little of PTP (ISO 15740, the language cameras speak over USB) that reading four settings takes.
/// Only questions are asked here; nothing on the camera is ever set.
enum PTP {
    static let getDeviceInfo: UInt16 = 0x1001, getDevicePropValue: UInt16 = 0x1015
    static let devicePropChanged: UInt16 = 0x4006
    static let ok: UInt16 = 0x2001

    static let whiteBalance: UInt16 = 0x5005, fNumber: UInt16 = 0x5007, exposureTime: UInt16 = 0x500D, exposureIndex: UInt16 = 0x500F
    static let shown = [exposureTime, fNumber, exposureIndex, whiteBalance]

    /// Numbers in order, least significant byte first; nil past the end.
    struct Reader {
        let bytes: [UInt8]
        var at = 0
        init(_ d: Data) { bytes = [UInt8](d) }
        mutating func u8() -> UInt8? { guard at < bytes.count else { return nil }; defer { at += 1 }; return bytes[at] }
        mutating func u16() -> UInt16? { guard let a = u8(), let b = u8() else { return nil }; return UInt16(a) | UInt16(b) << 8 }
        mutating func u32() -> UInt32? { guard let a = u16(), let b = u16() else { return nil }; return UInt32(a) | UInt32(b) << 16 }
        mutating func skipString() -> Bool {
            guard let n = u8(), at + Int(n) * 2 <= bytes.count else { return false }
            at += Int(n) * 2
            return true
        }
        mutating func codes() -> [UInt16]? {
            guard let n = u32(), Int(n) * 2 <= bytes.count - at else { return nil }
            return (0..<Int(n)).compactMap { _ in u16() }
        }
    }

    private static func le(_ v: UInt16) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8)] }
    private static func le(_ v: UInt32) -> [UInt8] { le(UInt16(v & 0xFFFF)) + le(UInt16(v >> 16)) }

    /// A command container. ImageCaptureCore numbers the transaction itself.
    static func command(_ code: UInt16, _ parameters: UInt32...) -> Data {
        Data(le(UInt32(12 + parameters.count * 4)) + le(UInt16(1)) + le(code) + le(UInt32(0)) + parameters.flatMap { le($0) })
    }

    /// A container's type and code, when `d` is a whole one.
    private static func container(_ d: Data) -> (type: UInt16, code: UInt16)? {
        var r = Reader(d)
        guard let n = r.u32(), Int(n) == d.count, d.count >= 12, let t = r.u16(), (1...4).contains(t), let c = r.u16() else { return nil }
        return (t, c)
    }

    /// The data the camera answered with; nil when it said no. The two arrive as a pair whose order
    /// isn't written down clearly, so the response is known by its form.
    static func answer(_ a: Data, _ b: Data) -> Data? {
        for (response, data) in [(b, a), (a, b)] {
            guard let c = container(response), c.type == 3 else { continue }
            guard c.code == ok, !data.isEmpty else { return nil }
            if let d = container(data), d.type == 2 { return Data(data.dropFirst(12)) }
            return Data(data)
        }
        return nil
    }

    /// The operations and properties a camera has, from its DeviceInfo.
    static func deviceInfo(_ d: Data) -> (operations: [UInt16], properties: [UInt16])? {
        var r = Reader(d)
        guard r.u16() != nil, r.u32() != nil, r.u16() != nil, r.skipString(), r.u16() != nil,
              let operations = r.codes(), r.codes() != nil, let properties = r.codes() else { return nil }
        return (operations, properties)
    }

    /// The property a DevicePropChanged event is about.
    static func changedProperty(_ event: Data) -> UInt16? {
        var r = Reader(event)
        guard r.u32() != nil, r.u16() == 4, r.u16() == devicePropChanged, r.u32() != nil, let p = r.u32() else { return nil }
        return UInt16(truncatingIfNeeded: p)
    }

    /// A value as a photographer writes it; nil when it can't be told for certain.
    static func words(_ property: UInt16, _ value: Data) -> String? {
        var r = Reader(value)
        switch property {
        case fNumber:
            guard let v = r.u16(), v > 0, v < 0xFFFF else { return nil }
            let f = (Double(v) / 10).rounded() / 10
            return "f/" + (f == f.rounded() ? String(Int(f)) : String(f))
        case exposureTime:
            guard value.count >= 4, let v = r.u32(), v >= 4, v < 0xFFFF_0000 else { return nil }     // in 1/10000 s
            if v >= 3000 {
                let s = (Double(v) / 1000).rounded() / 10
                return (s == s.rounded() ? String(Int(s)) : String(s)) + " s"
            }
            let speeds = [2500, 2000, 1600, 1250, 1000, 800, 640, 500, 400, 320, 250, 200, 160, 125, 100, 80, 60, 50, 40, 30, 25, 20, 15, 13, 10, 8, 6, 5, 4]
            let exact = 10000 / Double(v)
            let near = speeds.min { abs(Double($0) - exact) < abs(Double($1) - exact) }!
            return "1/\(abs(Double(near) - exact) / exact < 0.08 ? near : Int(exact.rounded()))"
        case exposureIndex:
            guard let v = r.u16(), v > 0 else { return nil }
            return v == 0xFFFF ? "Auto" : String(v)
        case whiteBalance:
            return r.u16().flatMap { [1: "Manual", 2: "Auto", 3: "One-push", 4: "Daylight", 5: "Fluorescent", 6: "Tungsten", 7: "Flash"][Int($0)] }
        default: return nil
        }
    }
}
