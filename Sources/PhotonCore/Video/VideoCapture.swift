import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Capture Frame: a frame of a clip as a JPEG beside it.
public enum VideoCapture {
    public struct Made: Sendable {
        public var photo: URL
        public var seconds: Double
        public var stack: PhotoStack
        /// The clip's own marks, when it had to be put in a stack.
        public var clip: LibraryMetadata?
    }

    /// Writes the frame at `seconds`, as it's in the clip, to `<clip>-frame-1.jpg` (or the next free
    /// number), gives it the clip's settings, and stacks it with the clip. `clip` can be a virtual
    /// copy: the frame gets that version's settings.
    public static func capture(_ clip: URL, at seconds: Double, settings: EditSettings? = nil) throws -> Made {
        let master = VirtualCopy.master(of: clip)
        let e = try settings ?? Sidecar.loadOrXMP(for: clip) ?? EditSettings()
        let a = VideoAsset(master)
        let t = min(max(0, seconds.isFinite ? seconds : 0), a.info.duration)
        let frame = try VideoFrames.frame(a, at: t)
        // (colours outside sRGB keep a space that holds them)
        let space = CGColorSpace(name: a.color.isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        guard let cg = VideoExporter.context.createCGImage(frame, from: frame.extent, format: .RGBA8, colorSpace: space) else { throw VideoError.problem("The frame couldn't be drawn.") }
        let dir = master.deletingLastPathComponent(), stem = master.deletingPathExtension().lastPathComponent
        let photo = try FileLock.hold(master, kind: "video-frame", wait: 30) { () -> URL in
            var n = 1
            func name(_ n: Int) -> URL { dir.appendingPathComponent("\(stem)-frame-\(n).jpg") }
            while [name(n), Sidecar.url(for: name(n))].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) { n += 1 }
            let to = name(n), part = dir.appendingPathComponent(".\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: part) }
            guard let d = CGImageDestinationCreateWithURL(part as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteNoPermission) }
            CGImageDestinationAddImage(d, cg, properties(a.info, at: t) as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.moveItem(at: part, to: to)
            return to
        }
        // stacked with the clip, which stays on top; the stack is open so the frame is there to see
        var own = Sidecar.metadata(for: clip) ?? LibraryMetadata(), changed = false
        if own.stack == nil { own.stack = PhotoStack(id: UUID().uuidString, top: true, collapsed: false); changed = true }
        var stack = own.stack!
        stack.top = false
        var marks = LibraryMetadata()
        marks.stack = stack
        var s = e.forVideo
        s.video = nil
        do {
            try Sidecar.write(s, snapshots: [], metadata: marks, for: photo)
            if changed { try Sidecar.saveMetadata(own, for: clip) }
        } catch {
            try? FileManager.default.removeItem(at: photo)
            try? FileManager.default.removeItem(at: Sidecar.url(for: photo))
            throw error
        }
        return Made(photo: photo, seconds: t, stack: stack, clip: changed ? own : nil)
    }

    /// When and where the frame was filmed, and with what.
    private static func properties(_ i: VideoInfo, at t: Double) -> [CFString: Any] {
        var p: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let d = i.captureDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            let s = f.string(from: d.addingTimeInterval(t))
            p[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: s, kCGImagePropertyExifDateTimeDigitized: s]
        }
        if let c = i.camera { p[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFModel: c] }
        if let l = i.location { p[kCGImagePropertyGPSDictionary] = l.properties }
        return p
    }
}
