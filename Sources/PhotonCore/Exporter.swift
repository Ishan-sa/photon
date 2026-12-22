import CoreImage
import Foundation

public struct ExportJob: Sendable {
    public let item: PhotoItem
    public let settings: EditSettings
    public init(item: PhotoItem, settings: EditSettings) { self.item = item; self.settings = settings }
}

public struct ExportResult: Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public var size: CGSize = .zero
    public var quality: Int = 0
    public var bytes: Int = 0
    /// True when a size cap made the photo smaller than asked.
    public var shrunk = false
    public var error: String?

    /// A photo that couldn't be exported, and why.
    public init(name: String, error: String) { self.name = name; self.error = error }
    init(name: String) { self.name = name }
}

public final class Exporter: @unchecked Sendable {
    public let options: ExportOptions
    let watermark: Watermark?
    static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])

    public init(options: ExportOptions) throws {
        self.options = options
        watermark = try options.watermark.map(Watermark.init)
    }

    /// What to do when a file with an export's name is already in the folder. Camera numbering
    /// repeats, so it can be another shoot's photo.
    public enum Existing: String, CaseIterable, Sendable {
        /// Keep it, and number the new one: `a 2.jpg`.
        case rename
        /// Replace it (originals and photos with edits are still refused). Only after asking.
        case replace
        /// Keep it, and report the photo as not exported.
        case skip
    }

    /// Exports every job into `folder` (created if needed), at most 4 at a time.
    public func run(_ jobs: [ExportJob], to folder: URL, existing: Existing = .rename, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> [ExportResult] {
        let names = ExportNaming.names(for: jobs.map(\.item), options: options, avoiding: existing == .rename ? folder : nil)
        // Never write into a folder that holds the originals.
        if jobs.contains(where: { SafeFiles.same($0.item.master.deletingLastPathComponent(), folder) }) {
            return names.map { ExportResult(name: $0, error: "Refused: exports can't go into the folder with the original photos.") }
        }
        do { try FileHygiene.makeDirectory(folder) } catch {
            return names.map { ExportResult(name: $0, error: "Can't create \(folder.lastPathComponent): \(error.localizedDescription)") }
        }
        var results = [ExportResult?](repeating: nil, count: jobs.count)
        var done = 0
        await withTaskGroup(of: (Int, ExportResult).self) { group in
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let i = next; next += 1
                group.addTask { (i, self.export(jobs[i], name: names[i], to: folder, existing: existing)) }
            }
            for _ in 0..<min(4, jobs.count) { add() }
            for await (i, r) in group {
                results[i] = r
                done += 1
                progress(done, jobs.count)
                add()
            }
        }
        return results.compactMap { $0 }
    }

    public func export(_ job: ExportJob, name: String, to folder: URL, existing: Existing = .replace) -> ExportResult {
        var result = ExportResult(name: name)
        let out = folder.appendingPathComponent(name)
        if existing == .skip, FileManager.default.fileExists(atPath: out.path) {
            result.error = "Skipped: a file with this name is already there."
            return result
        }
        do {
            let src = try SourceImage(url: job.item.master, isRAW: job.item.isRAW)
            let edited = Pipeline.render(src, Upright.resolved(job.settings, src), maxDimension: nil)
            let target = options.targetSize(for: edited.extent.size)
            let cs = CGColorSpace(name: options.colorProfile == .sRGB ? CGColorSpace.sRGB : CGColorSpace.displayP3)!
            let meta = { (size: CGSize) in ImageWriter.exportMetadata(from: src.properties, size: size, stripLocation: self.options.stripLocation) }
            let data: Data
            if let kb = options.maxKB, options.format.isLossy {
                guard let fit = ImageWriter.fitUnderCap(
                    fullWidth: Int(target.width), maxBytes: kb * 1000, format: options.format, quality: options.quality,
                    metadata: meta, render: { w in
                        // a smaller width keeps the shape
                        let h = w == Int(target.width) ? Int(target.height) : max(1, Int((target.height * CGFloat(w) / target.width).rounded()))
                        return self.finish(edited, width: w, height: h, colorSpace: cs)
                    })
                else {
                    result.error = "Too detailed to fit under \(kb) KB even at a quarter of its size."
                    return result
                }
                data = fit.data
                result.size = fit.size; result.quality = fit.quality; result.shrunk = Int(fit.size.width) < Int(target.width)
            } else {
                guard let cg = finish(edited, width: Int(target.width), height: Int(target.height), colorSpace: cs) else { throw SourceError.unreadable(job.item.master) }
                let size = CGSize(width: cg.width, height: cg.height)
                data = ImageWriter.encode(cg, format: options.format, quality: options.quality, metadata: meta(size))
                result.size = size; result.quality = options.quality
            }
            try SafeFiles.checkOutput(out, madeFrom: [job.item.master])     // another folder's photos are originals too
            try FileHygiene.write(data, to: out)
            result.bytes = data.count
        } catch {
            result.error = error.localizedDescription
        }
        return result
    }

    /// Scales the edited photo to `width` × `height` (Lanczos), adds the watermark and renders it.
    /// Both sides are given: working one out from the other, already rounded, put a "Long edge 2048"
    /// export of a portrait photo at 2047 or 2049.
    func finish(_ edited: CIImage, width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        var img = edited
        let sx = Double(width) / Double(edited.extent.width), sy = Double(height) / Double(edited.extent.height)
        if sx < 1 || sy < 1 {
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(edited.clampedToExtent(), forKey: kCIInputImageKey)   // no dark fringe at the edges
            f.setValue(sy, forKey: kCIInputScaleKey)
            f.setValue(sx / sy, forKey: kCIInputAspectRatioKey)
            img = f.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        }
        if let watermark { img = watermark.place(on: img) }
        let format: CIFormat = options.format == .tiff || options.format == .png ? .RGBA16 : .RGBA8
        return Self.context.createCGImage(img, from: img.extent, format: format, colorSpace: colorSpace)
    }
}

/// Where the app keeps a copy of the watermark image the user chose.
public enum WatermarkStore {
    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Photon", isDirectory: true)
    }

    /// Copies `url` into Application Support (so it survives drives being unplugged) and returns the copy.
    public static func install(from url: URL) throws -> URL {
        let fm = FileManager.default
        _ = try Watermark(WatermarkStyle(imagePath: url.path))       // validate it's an image
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent("watermark." + (url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()))
        try SafeFiles.replacing(dest) { try fm.copyItem(at: url, to: $0) }
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("watermark.") && old.lastPathComponent != dest.lastPathComponent {
            try? fm.removeItem(at: old)
        }
        return dest
    }
}
