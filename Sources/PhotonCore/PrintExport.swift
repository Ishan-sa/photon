import CoreGraphics
import Foundation
import ImageIO

/// Print ▸ to a JPEG File, and the PDF that a printer gets.
public enum PrintExport {
    public struct Made: Sendable {
        /// The file, or the folder of JPEGs when there's more than one page.
        public var url: URL
        public var pages: Int
        public var failed: [SlideshowExport.Failed]
    }

    private static func check(_ r: PrintRenderer) throws {
        guard !r.photos.isEmpty || r.layout.cells.contains(where: { $0.photo != nil }) && r.layout.style == .custom else { throw ModuleProblem("There are no photos to print.") }
        guard r.layout.style == .grid || !r.layout.cells.isEmpty else { throw ModuleProblem("The package has no cells: add some first.") }
    }

    private static func finish(_ r: PrintRenderer) throws {
        // every photo that was asked for failed: a blank page isn't a print
        let asked = Set((0..<r.pages).flatMap { r.layout.places(page: $0, count: r.photos.count) }.compactMap { p -> URL? in
            switch p.source { case .photo(let i): r.photos[i].item.id; case .pinned(let s): URL(fileURLWithPath: s); case nil: nil }
        })
        if let f = r.failed.first, asked.subtracting(r.failed.map(\.photo)).isEmpty { throw ModuleProblem("None of the photos could be read. \(f.photo.lastPathComponent): \(f.why)") }
    }

    /// Every page, or those in `only` (from 0), in a scratch file that is the caller's to delete: a
    /// shoot at print resolution is too much to hold in memory.
    public static func scratchPDF(_ r: PrintRenderer, only: Range<Int>? = nil, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> URL {
        try check(r)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("photon-print-\(UUID().uuidString).pdf")
        var box = CGRect(origin: .zero, size: r.pageSize)
        guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ModuleProblem("The PDF couldn't be made.") }
        r.intoPDF = true
        defer { r.intoPDF = false }
        do {
            let all = only ?? 0..<r.pages
            for (n, i) in all.enumerated() {
                if cancelled() { throw CancellationError() }
                pdf.beginPDFPage(nil)
                try autoreleasepool { try r.draw(page: i, in: pdf, cancelled: cancelled) }
                pdf.endPDFPage()
                progress(n + 1, all.count)
            }
            pdf.closePDF()
            try finish(r)
        } catch {
            pdf.closePDF()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    /// The PDF as a file.
    public static func pdf(_ r: PrintRenderer, to url: URL, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> Made {
        try SafeFiles.checkOutput(url, madeFrom: r.photos.map(\.item.master))
        let made = try scratchPDF(r, cancelled: cancelled, progress: progress)
        defer { try? FileManager.default.removeItem(at: made) }
        try FileHygiene.makeDirectory(url.deletingLastPathComponent())
        try FileHygiene.write(Data(contentsOf: made, options: .mappedIfSafe), to: url)
        return Made(url: url, pages: r.pages, failed: r.failed)
    }

    /// One page is `url`; more are `url`'s name-001.jpg… in a new folder of that name.
    public static func jpeg(_ r: PrintRenderer, quality: Int = 90, to url: URL, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> Made {
        try check(r)
        let ppi = r.pageResolution, meta: [CFString: Any] = [kCGImagePropertyDPIWidth: ppi, kCGImagePropertyDPIHeight: ppi]
        func page(_ i: Int) throws -> Data {
            if cancelled() { throw CancellationError() }
            return try autoreleasepool { ImageWriter.encode(try r.image(page: i, cancelled: cancelled), format: .jpeg, quality: quality, metadata: meta) }
        }
        if r.pages == 1 {
            try SafeFiles.checkOutput(url, madeFrom: r.photos.map(\.item.master))
            let d = try page(0)
            try finish(r)
            progress(1, 1)
            try FileHygiene.makeDirectory(url.deletingLastPathComponent())
            try FileHygiene.write(d, to: url)
            return Made(url: url, pages: 1, failed: r.failed)
        }
        let folder = url.deletingPathExtension(), name = folder.lastPathComponent
        let out = try ModuleFiles.folder(folder) { work in
            for i in 0..<r.pages {
                try FileHygiene.write(page(i), to: work.appendingPathComponent(String(format: "%@-%03d.jpg", name, i + 1)))
                progress(i + 1, r.pages)
            }
            try finish(r)
        }
        return Made(url: out, pages: r.pages, failed: r.failed)
    }
}

enum ModuleFiles {
    /// Fills a new folder out of sight and moves it to `folder` (`folder 2` when that's there already), so a cancelled one leaves nothing.
    static func folder(_ folder: URL, _ fill: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default, parent = folder.deletingLastPathComponent(), name = folder.lastPathComponent
        try FileHygiene.makeDirectory(parent)
        let work = parent.appendingPathComponent(".photon-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try fill(work)
        var out = folder, k = 2
        while fm.fileExists(atPath: out.path) { out = parent.appendingPathComponent("\(name) \(k)", isDirectory: true); k += 1 }
        try fm.moveItem(at: work, to: out)
        return out
    }
}
