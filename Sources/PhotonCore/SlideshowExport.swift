import CoreGraphics
import Foundation

/// Slideshow ▸ Export PDF Slideshow… and Export JPEG Slideshow….
public enum SlideshowExport {
    public struct Failed: Sendable, Equatable { public var photo: URL; public var why: String }
    public struct Made: Sendable {
        /// The PDF, or the folder of JPEGs.
        public var url: URL
        /// Slides in it, the title screens too.
        public var slides: Int
        public var failed: [Failed]
    }

    /// Lightroom's sizes for a slideshow.
    public static let sizes: [(label: String, size: CGSize)] = [
        ("1280 × 720", .init(width: 1280, height: 720)), ("1920 × 1080", .init(width: 1920, height: 1080)), ("1920 × 1200", .init(width: 1920, height: 1200)),
        ("2560 × 1440", .init(width: 2560, height: 1440)), ("3840 × 2160", .init(width: 3840, height: 2160)),
    ]
    public static let sides = 100.0...8192.0

    /// Draws the slides in turn. Photos that can't be read are left out and named.
    private static func each(_ show: Slideshow, _ photos: [SlidePhoto], size: CGSize, cancelled: () -> Bool, progress: (Int, Int) -> Void,
                             _ body: (CGImage, Int) throws -> Void) throws -> (Int, [Failed]) {
        guard sides.contains(size.width), sides.contains(size.height) else { throw Slideshow.Problem("A slide is \(Int(sides.lowerBound))…\(Int(sides.upperBound)) px each way.") }
        guard !photos.isEmpty else { throw Slideshow.Problem("There are no photos to show.") }
        let r = try SlideshowRenderer(show, size: size), order = show.order(photos.count)
        var n = 0, failed: [Failed] = []
        func put(_ s: Slide) throws {
            guard let cg = r.flat(s) else { throw Slideshow.Problem("There isn't enough memory to draw the slide.") }
            n += 1
            try body(cg, n)
        }
        if show.intro.on { try put(r.title(show.intro)) }
        for (i, at) in order.enumerated() {
            if cancelled() { throw CancellationError() }
            try autoreleasepool {
                let s: Slide
                do { s = try r.slide(photos[at], number: i + 1, of: photos.count) } catch {
                    failed.append(.init(photo: photos[at].item.id, why: error.localizedDescription)); return
                }
                try put(s)
            }
            progress(i + 1, photos.count)
        }
        guard failed.count < photos.count else { throw Slideshow.Problem("None of the photos could be read. \(failed[0].photo.lastPathComponent): \(failed[0].why)") }
        if show.ending.on { try put(r.title(show.ending)) }
        return (n, failed)
    }

    /// One page a slide. Nothing is written until every page is ready.
    public static func pdf(_ show: Slideshow, _ photos: [SlidePhoto], size: CGSize, quality: Int = 90, to url: URL,
                           cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> Made {
        try SafeFiles.checkOutput(url, madeFrom: photos.map(\.item.master))
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw Slideshow.Problem("The PDF couldn't be made.") }
        let (n, failed) = try each(show, photos, size: size, cancelled: cancelled, progress: progress) { cg, _ in
            // as JPEGs, so the file stays small enough to send
            let jpeg = ImageWriter.encode(cg, format: .jpeg, quality: quality, metadata: [:])
            let img = CGDataProvider(data: jpeg as CFData).flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
            pdf.beginPDFPage(nil)
            pdf.draw(img ?? cg, in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        try FileHygiene.makeDirectory(url.deletingLastPathComponent())
        try FileHygiene.write(data as Data, to: url)
        return Made(url: url, slides: n, failed: failed)
    }

    /// `folder`/`folder's name`-001.jpg… in a new folder (`folder 2` when it's there already).
    public static func jpegs(_ show: Slideshow, _ photos: [SlidePhoto], size: CGSize, quality: Int = 90, to folder: URL,
                             cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> Made {
        let fm = FileManager.default, parent = folder.deletingLastPathComponent(), name = folder.lastPathComponent
        try FileHygiene.makeDirectory(parent)
        // made out of sight and moved there when it's done, so a cancelled one leaves nothing
        let work = parent.appendingPathComponent(".slideshow-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let (n, failed) = try each(show, photos, size: size, cancelled: cancelled, progress: progress) { cg, i in
            try FileHygiene.write(ImageWriter.encode(cg, format: .jpeg, quality: quality, metadata: [:]), to: work.appendingPathComponent(String(format: "%@-%03d.jpg", name, i)))
        }
        var out = folder, k = 2
        while fm.fileExists(atPath: out.path) { out = parent.appendingPathComponent("\(name) \(k)", isDirectory: true); k += 1 }
        try fm.moveItem(at: work, to: out)
        return Made(url: out, slides: n, failed: failed)
    }
}
