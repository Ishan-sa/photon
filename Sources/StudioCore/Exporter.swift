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
    public var shrunk = false
    public var error: String?
}

public final class Exporter: @unchecked Sendable {
    public let preset: ExportPreset
    public let maxBytes: Int
    let watermark: Watermark?
    static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])

    public init(preset: ExportPreset, logoURL: URL?, maxBytes: Int = 2_000_000) throws {
        self.preset = preset
        self.maxBytes = maxBytes
        if preset == .mls {
            guard let logoURL else { throw WatermarkError.unreadable(URL(fileURLWithPath: "(no logo set)")) }
            watermark = try Watermark(logoURL: logoURL)
        } else {
            watermark = nil
        }
    }

    /// Exports every job into `folder` (created if needed), at most 4 at a time.
    public func run(_ jobs: [ExportJob], to folder: URL, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> [ExportResult] {
        // Never write into a folder that holds the originals.
        let dest = folder.standardizedFileURL.resolvingSymlinksInPath().path
        if jobs.contains(where: { $0.item.master.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == dest }) {
            return jobs.map { ExportResult(name: ExportNaming.outputName(for: $0.item), error: "Refused: exports can't go into the folder with the original photos.") }
        }
        do { try FileHygiene.makeDirectory(folder) } catch {
            return jobs.map { ExportResult(name: ExportNaming.outputName(for: $0.item), error: "Can't create \(folder.lastPathComponent): \(error.localizedDescription)") }
        }
        var results = [ExportResult?](repeating: nil, count: jobs.count)
        var done = 0
        await withTaskGroup(of: (Int, ExportResult).self) { group in
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let i = next; next += 1
                group.addTask { (i, self.export(jobs[i], to: folder)) }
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

    public func export(_ job: ExportJob, to folder: URL) -> ExportResult {
        let name = ExportNaming.outputName(for: job.item)
        var result = ExportResult(name: name)
        do {
            let src = try SourceImage(url: job.item.master, isRAW: job.item.isRAW)
            let edited = Pipeline.render(src, job.settings, maxDimension: nil)
            let fullW = Int(edited.extent.width)
            let cs = src.colorSpace
            let data: Data
            switch preset {
            case .fullRes:
                guard let cg = Self.context.createCGImage(edited, from: edited.extent, format: .RGBA8, colorSpace: cs) else {
                    throw SourceError.unreadable(job.item.master)
                }
                let size = CGSize(width: cg.width, height: cg.height)
                data = JPEGWriter.encode(cg, quality: 95, metadata: JPEGWriter.exportMetadata(from: src.properties, size: size))
                result.size = size; result.quality = 95
            case .mls:
                guard let fit = JPEGWriter.fitUnderCap(
                    fullWidth: fullW, maxBytes: maxBytes,
                    metadata: { JPEGWriter.exportMetadata(from: src.properties, size: $0) },
                    render: { w in self.renderMLS(edited, width: w, colorSpace: cs) })
                else {
                    result.error = "Too detailed to fit under \(maxBytes / 1000) KB even at 2400 px wide."
                    return result
                }
                data = fit.data
                result.size = fit.size; result.quality = fit.quality; result.shrunk = Int(fit.size.width) < fullW
            }
            try FileHygiene.write(data, to: folder.appendingPathComponent(name))
            result.bytes = data.count
        } catch {
            result.error = error.localizedDescription
        }
        return result
    }

    func renderMLS(_ edited: CIImage, width: Int, colorSpace: CGColorSpace) -> CGImage? {
        var img = edited
        let fullW = Int(edited.extent.width)
        if width < fullW {
            let s = Double(width) / Double(fullW)
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(edited.clampedToExtent(), forKey: kCIInputImageKey)   // no dark fringe at the edges
            f.setValue(s, forKey: kCIInputScaleKey)
            f.setValue(1.0, forKey: kCIInputAspectRatioKey)
            let h = (Double(edited.extent.height) * s).rounded()
            img = f.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: Double(width), height: h))
        }
        if let watermark { img = watermark.place(on: img) }
        return Self.context.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: colorSpace)
    }
}
