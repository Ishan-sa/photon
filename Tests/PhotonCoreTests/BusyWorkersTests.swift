import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// The system's encoders hand parts of their work to dispatch and block until it's done. With every one of Swift
/// concurrency's workers (one per core) inside such a call there's nobody to do those parts, and all of it stops
/// for good: it did on a Mac with three cores (see `OwnThread`).
struct BusyWorkersTests {
    /// Three callers per core, all at once, from tasks.
    static func crowd(_ body: @escaping @Sendable (Int) throws -> Bool) async -> Bool {
        let callers = ProcessInfo.processInfo.activeProcessorCount * 3
        let ok = await withTaskGroup(of: Int.self) { g in
            for i in 0..<callers { g.addTask { (try? body(i)) == true ? 1 : 0 } }
            return await g.reduce(0, +)
        }
        return ok == callers
    }

    @Test(.timeLimit(.minutes(10)), arguments: [ExportOptions.Format.avif, .heic]) func picturesAreWritten(_ format: ExportOptions.Format) async {
        let img = TestImages.cgImage(640, 480) { x, y in (UInt8(x % 256), UInt8(y % 256), 90) }
        #expect(await Self.crowd { _ in
            let d = ImageWriter.encode(img, format: format, quality: 80, metadata: [:])
            guard let s = CGImageSourceCreateWithData(d as CFData, nil), let back = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return false }
            let p = TestImages.srgb8(CIImage(cgImage: back)).p                        // decoded, not only opened
            return back.width == 640 && abs(Int(p[2]) - 90) < 12
        })
    }

    @Test(.timeLimit(.minutes(10))) func clipsAreWrittenAndRead() async {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await Self.crowd { i in
            let u = dir.appendingPathComponent("\(i).mov")
            var o = VideoSynth.Options(); o.seconds = 0.5
            try VideoSynth.write(to: u, o)
            return VideoScrubber(u, maxPixel: 200).picture(at: 0.2) != nil          // (VideoFrames.frame needs a free worker, wherever it's called from)
        })
    }
}
