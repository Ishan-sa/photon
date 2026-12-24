import Foundation
import ImageIO

/// Whether a photo or clip arrived whole: its format's own bookkeeping says where the file ends, and it opens.
public enum FileWholeness {
    /// Why it can't be used, in a few words; nil when it's fine.
    public static func problem(_ url: URL) -> String? {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return "it can't be read" }
        guard !d.isEmpty else { return "it's empty" }
        let ext = url.pathExtension.lowercased()
        if isCut(d) { return "it's cut short" }
        if PhotoScanner.isVideo(url) { return nil }
        guard PhotoScanner.rasterExtensions.union(PhotoScanner.rawExtensions).union(["hif", "heif"]).contains(ext) else { return nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(src) > 0,
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], ((p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0) > 0
        else { return "it doesn't open" }
        // a RAW's pixels take seconds; a JPEG's small version is quick and goes through the whole picture
        if !PhotoScanner.rawExtensions.contains(ext) {
            let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160] as CFDictionary
            guard CGImageSourceCreateThumbnailAtIndex(src, 0, o) != nil else { return "it doesn't open" }
        }
        return nil
    }

    /// The file ends before its own format says it does.
    static func isCut(_ d: Data) -> Bool {
        d.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            guard b.count >= 12 else { return true }
            if b[0] == 0xFF, b[1] == 0xD8 { return jpegIsCut(b) }
            if b[0] == 0x89, b[1] == 0x50 { return pngIsCut(b) }
            if b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { return boxesAreCut(b) }          // ftyp: HEIC, CR3, MP4, MOV
            if (b[0] == 0x49 && b[1] == 0x49 && b[2] == 42 && b[3] == 0) || (b[0] == 0x4D && b[1] == 0x4D && b[2] == 0 && b[3] == 42) { return tiffIsCut(b) }
            return false
        }
    }

    private typealias Bytes = UnsafeBufferPointer<UInt8>

    /// Goes past the headers (and the small picture in them) to the photo itself, and looks for its end.
    private static func jpegIsCut(_ b: Bytes) -> Bool {
        var i = 2
        while i + 4 <= b.count {
            guard b[i] == 0xFF else { return true }
            let m = b[i + 1]
            if m == 0xFF { i += 1; continue }
            if m == 0xD9 { return false }
            i += 2 + Int(b[i + 2]) << 8 + Int(b[i + 3])
            if m == 0xDA {
                while i + 1 < b.count { if b[i] == 0xFF, b[i + 1] == 0xD9 { return false }; i += 1 }
                return true
            }
        }
        return true
    }

    private static func pngIsCut(_ b: Bytes) -> Bool {
        var i = 8
        while i + 12 <= b.count {
            let n = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
            if b[i + 4] == 0x49, b[i + 5] == 0x45, b[i + 6] == 0x4E, b[i + 7] == 0x44 { return false }       // IEND
            i += 12 + n
        }
        return true
    }

    private static func boxesAreCut(_ b: Bytes) -> Bool {
        func be(_ at: Int, _ n: Int) -> UInt64 { (0..<n).reduce(0) { $0 << 8 | UInt64(b[at + $1]) } }
        var i = 0
        while i < b.count {
            guard i + 8 <= b.count else { return true }
            var n = be(i, 4)
            if n == 0 { return false }                              // to the end of the file
            if n == 1 { guard i + 16 <= b.count else { return true }; n = be(i + 8, 8) }
            guard n >= 8, n <= UInt64(b.count - i) else { return true }
            i += Int(n)
        }
        return false
    }

    /// TIFF, and the RAWs built on it (ARW, DNG, NEF, CR2): every picture's data has to be inside the file.
    private static func tiffIsCut(_ b: Bytes) -> Bool {
        let little = b[0] == 0x49
        func n16(_ at: Int) -> Int { little ? Int(b[at]) | Int(b[at + 1]) << 8 : Int(b[at]) << 8 | Int(b[at + 1]) }
        func n32(_ at: Int) -> Int { little ? n16(at) | n16(at + 2) << 16 : n16(at) << 16 | n16(at + 2) }
        /// A short or long field's numbers; nil when they're past the end of the file.
        func values(_ e: Int) -> [Int]? {
            let type = n16(e + 2), count = n32(e + 4), each = type == 3 ? 2 : 4
            guard [3, 4, 13].contains(type), count > 0 else { return [] }
            let at = count * each <= 4 ? e + 8 : n32(e + 8)
            guard count < b.count, at + count * each <= b.count else { return nil }
            return (0..<count).map { each == 2 ? n16(at + $0 * 2) : n32(at + $0 * 4) }
        }
        var todo = [n32(4)], seen: Set<Int> = []
        while let at = todo.popLast() {
            guard at != 0, seen.insert(at).inserted, seen.count < 64 else { continue }
            guard at + 2 <= b.count else { return true }
            let n = n16(at)
            guard at + 2 + n * 12 + 4 <= b.count else { return true }
            var found: [Int: [Int]] = [:]
            for k in 0..<n {
                let e = at + 2 + k * 12, tag = n16(e)
                guard [273, 279, 324, 325, 513, 514, 330].contains(tag) else { continue }
                guard let v = values(e) else { return true }
                found[tag] = v
            }
            for (offsets, counts) in [(273, 279), (324, 325), (513, 514)] {
                for (o, c) in zip(found[offsets] ?? [], found[counts] ?? []) where o + c > b.count { return true }
            }
            todo += (found[330] ?? []) + [n32(at + 2 + n * 12)]
        }
        return false
    }
}
