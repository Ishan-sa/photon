import CoreImage
import CryptoKit
import Foundation

public struct ExportJob: Sendable {
    public let item: PhotoItem
    public let settings: EditSettings
    public init(item: PhotoItem, settings: EditSettings) { self.item = item; self.settings = settings }
}

public struct ExportResult: Sendable, Identifiable {
    public var id: String { name }
    public internal(set) var name: String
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
    /// How the library's keywords nest, and which are exported.
    let keywords: KeywordList
    /// The private Saved Locations: photos there are exported without their location.
    let privacy: SavedLocationStore.Privacy
    static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])

    public init(options: ExportOptions, keywords: KeywordList = KeywordStore().load(), privacy: SavedLocationStore.Privacy = SavedLocationStore().privacy()) throws {
        self.options = options
        self.keywords = keywords
        self.privacy = privacy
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
    /// `reserved`: names (lowercased) this export has written there already, never to be written again.
    /// `names`: each file's name, when it has one already. `each`: told of every job's result as it's done.
    public func run(_ jobs: [ExportJob], to folder: URL, existing: Existing = .rename, reserved: Set<String> = [], names given: [String]? = nil,
                    cancelled: @escaping @Sendable () -> Bool = { false }, each: @escaping @Sendable (Int, ExportResult) -> Void = { _, _ in },
                    progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> [ExportResult] {
        func none(_ r: [ExportResult]) -> [ExportResult] { for (i, x) in r.enumerated() { each(i, x) }; return r }
        // a name with the finished file's size in it is made once that's known
        let late = given == nil && options.naming?.needsSize == true
        let names = given ?? (late ? jobs.map(\.item.displayName) : ExportNaming.names(for: jobs.map(\.item), options: options, avoiding: existing == .rename ? folder : nil, reserved: reserved))
        if let p = options.naming?.problem { return none(names.map { ExportResult(name: $0, error: p) }) }
        // Never write into a folder that holds the originals.
        if jobs.contains(where: { SafeFiles.same($0.item.master.deletingLastPathComponent(), folder) }) {
            return none(names.map { ExportResult(name: $0, error: "Refused: exports can't go into the folder with the original photos.") })
        }
        do { try FileHygiene.makeDirectory(folder) } catch {
            return none(names.map { ExportResult(name: $0, error: "Can't create \(folder.lastPathComponent): \(error.localizedDescription)") })
        }
        var used = late ? (existing == .rename ? ExportNaming.taken(in: folder) : []).union(reserved) : []
        var results = [ExportResult?](repeating: nil, count: jobs.count)
        var waiting: [Int: Made] = [:], named = 0
        var done = 0
        await withTaskGroup(of: (Int, Made?, ExportResult?).self) { group in
            var next = 0
            func add() {
                // finished files waiting for an earlier one's name are few
                while next < jobs.count, next - done < 4, !late || next - named < 8, !cancelled() {
                    let i = next; next += 1
                    group.addTask { () -> (Int, Made?, ExportResult?) in
                        if jobs[i].item.isVideo {
                            let name = late ? ExportNaming.stem(ExportNaming.facts(jobs[i].item, options: self.options, index: i, total: jobs.count), options: self.options) : names[i]
                            if late { return (i, Made(result: ExportResult(name: name), clip: true), nil) }
                            return await Self.onItsOwnThread { (i, nil, autoreleasepool { self.exportClip(jobs[i], name: name, to: folder, existing: existing, cancelled: cancelled) }) }
                        }
                        let one = { @Sendable () -> (Int, Made?, ExportResult?) in
                            if late { return (i, autoreleasepool { self.make(jobs[i]) }, nil) }
                            return (i, nil, autoreleasepool { self.export(jobs[i], name: names[i], to: folder, existing: existing) })
                        }
                        return [.avif, .heic].contains(self.options.format) ? await Self.onItsOwnThread(one) : one()
                    }
                }
            }
            add()
            for await (i, made, r) in group {
                if let made {
                    waiting[i] = made
                    // in the photos' order, so the same export always numbers the same way
                    while let m = waiting.removeValue(forKey: named) {
                        if m.clip {
                            let name = ExportNaming.free(m.result.name, ext: options.fileExtension(for: jobs[named].item), used: &used)
                            results[named] = exportClip(jobs[named], name: name, to: folder, existing: existing, cancelled: cancelled)
                            each(named, results[named]!)
                            named += 1
                            continue
                        }
                        let f = ExportNaming.facts(jobs[named].item, options: options, index: named, total: jobs.count, size: m.result.size)
                        var r = m
                        r.result.name = m.data == nil ? names[named] : ExportNaming.free(ExportNaming.stem(f, options: options), options: options, used: &used)
                        results[named] = write(r, jobs[named], to: folder, existing: existing)
                        each(named, results[named]!)
                        named += 1
                    }
                } else { results[i] = r; if let r { each(i, r) } }
                done += 1
                progress(done, jobs.count)
                add()
            }
        }
        return results.compactMap { $0 }
    }

    /// The system's AVIF encoder needs a free thread of Swift's pool: called from all of them at once, none ever finishes.
    static func onItsOwnThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in
            let t = Thread { c.resume(returning: work()) }
            t.stackSize = 8 << 20; t.qualityOfService = .userInitiated
            t.start()
        }
    }

    /// A finished file that isn't written yet.
    struct Made: Sendable { var result: ExportResult; var data: Data?; var clip = false }

    public func export(_ job: ExportJob, name: String, to folder: URL, existing: Existing = .replace) -> ExportResult {
        if job.item.isVideo { return exportClip(job, name: name, to: folder, existing: existing, cancelled: { false }) }
        if existing == .skip, FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { return Self.skipped(name) }     // before the work
        var made = make(job)
        made.result.name = name
        return write(made, job, to: folder, existing: existing)
    }

    private static func skipped(_ name: String) -> ExportResult { ExportResult(name: name, error: "Skipped: a file with this name is already there.") }

    private func write(_ made: Made, _ job: ExportJob, to folder: URL, existing: Existing) -> ExportResult {
        guard let data = made.data else { return made.result }
        var result = made.result
        var out = folder.appendingPathComponent(result.name)
        if FileManager.default.fileExists(atPath: out.path) {
            if existing == .skip { return Self.skipped(result.name) }
            if existing == .rename {                                                // someone else put it there since the names were made
                var used = ExportNaming.taken(in: folder)
                result.name = ExportNaming.free(out.deletingPathExtension().lastPathComponent, options: options, used: &used)
                out = folder.appendingPathComponent(result.name)
            }
        }
        do {
            try SafeFiles.checkOutput(out, madeFrom: [job.item.master])     // another folder's photos are originals too
            try FileHygiene.write(data, to: out)
            result.bytes = data.count
        } catch {
            result.error = error.localizedDescription
        }
        return result
    }

    /// The photo with its edits, at its size and in its format.
    /// `encode`: writes the picture some other way (Photo ▸ Edit In's files).
    func make(_ job: ExportJob, encode: ((CGImage, [CFString: Any]) -> Data?)? = nil) -> Made {
        var result = ExportResult(name: job.item.displayName)
        do {
            let src = try SourceImage(url: job.item.master, isRAW: job.item.isRAW)
            let settings = job.settings.resolved(src)
            let edited = Pipeline.render(src, settings, maxDimension: nil)
            let wide = options.hdr != nil && settings.hdr.enabled ? Pipeline.render(src, settings, maxDimension: nil, hdr: .hdr) : nil
            let target = options.targetSize(for: edited.extent.size)
            guard max(target.width, target.height) <= Self.longestEdge else {
                result.error = "\(Int(target.width)) × \(Int(target.height)) is too large: \(Int(Self.longestEdge)) px is the longest edge."
                return Made(result: result)
            }
            let cs = options.colorProfile.space.cgSpace
            // HDR Output: the SDR picture and a gain map, or the HDR picture alone
            let mapped = wide != nil && (options.format == .jpeg || options.format.choosesGainMap && options.hdr?.maximizeCompatibility != false)
            let draw = { (w: Int, h: Int) -> CGImage? in
                guard let wide, !mapped else { return self.finish(edited, width: w, height: h, colorSpace: cs) }
                return self.finishHDR(wide, width: w, height: h)
            }
            let gain = { (w: Int, h: Int) -> CFDictionary? in
                guard let wide, mapped else { return nil }
                return HDRFiles.gainMap(sdr: self.scaled(edited, width: w, height: h), hdr: self.scaled(wide, width: w, height: h, wide: true), colorSpace: cs, context: Self.context)
            }
            // a smaller width keeps the shape
            let height = { (w: Int) in w == Int(target.width) ? Int(target.height) : max(1, Int((target.height * CGFloat(w) / target.width).rounded())) }
            let o = options, list = keywords, item = job.item
            // the stars, label and keywords the library shows, not what the original has in it
            let own = Sidecar.metadata(for: item.id)
            let marks = own ?? (item.isVirtualCopy ? nil : LibraryMetadataXMP.read(item.master, companion: item.companion))
            // where the library shows it was taken; in a private Saved Location, nothing about where goes along
            let place = PhotoLocation.shown(item, own: marks?.location)
            let hidden = o.stripLocation || place.map { privacy.hides($0.location) } ?? false
            let source = PhotoLocation.applied(item, own: marks?.location, to: src.properties)
            let faces = marks.map { FaceRegionsXMP.regions($0, on: src.size, job.settings.resolved(src), keywords: list) } ?? []
            let meta = { (size: CGSize) in
                var props = ImageWriter.exportMetadata(from: source, size: size, stripLocation: hidden, resolution: o.resolution)
                if let marks { props = ImageWriter.mark(props, marks, keywords: list, keepsKeywords: item.isVirtualCopy) }
                if !faces.isEmpty { props[ImageWriter.facesKey] = faces }
                return o.metadata.filtered(props, removePeople: o.removePeople, removeLocation: hidden)
            }
            if let kb = options.maxKB, options.format.isLossy {
                guard let fit = ImageWriter.fitUnderCap(
                    fullWidth: Int(target.width), maxBytes: kb * 1000, format: options.format, quality: options.quality,
                    metadata: meta, render: { draw($0, height($0)) }, gainMap: { gain($0, height($0)) })
                else {
                    result.error = "Too detailed to fit under \(kb) KB even at a quarter of its size."
                    return Made(result: result)
                }
                result.size = fit.size; result.quality = fit.quality; result.shrunk = Int(fit.size.width) < Int(target.width)
                return Made(result: result, data: fit.data)
            }
            guard let cg = draw(Int(target.width), Int(target.height)) else { throw SourceError.unreadable(job.item.master) }
            result.size = CGSize(width: cg.width, height: cg.height); result.quality = options.quality
            if let encode { return Made(result: result, data: encode(cg, meta(result.size))) }
            return Made(result: result, data: ImageWriter.encode(cg, format: options.format, quality: options.quality, metadata: meta(result.size), gainMap: gain(cg.width, cg.height)))
        } catch {
            result.error = error.localizedDescription
            return Made(result: result)
        }
    }

    /// What JPEG can hold (65,535), rounded as Lightroom does.
    static let longestEdge: CGFloat = 65000

    /// Scales the edited photo to `width` × `height` (Lanczos), adds the watermark and renders it.
    /// Both sides are given: working one out from the other, already rounded, put a "Long edge 2048"
    /// export of a portrait photo at 2047 or 2049.
    func finish(_ edited: CIImage, width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        let img = scaled(edited, width: width, height: height)
        let format: CIFormat = !options.format.isLossy && options.bitDepth != 8 ? .RGBA16 : .RGBA8
        return Self.context.createCGImage(img, from: img.extent, format: format, colorSpace: colorSpace)
    }

    /// The HDR picture by itself: PQ (10 bits in HEIC and AVIF, 16 in PNG), floating point in TIFF.
    func finishHDR(_ wide: CIImage, width: Int, height: Int) -> CGImage? {
        var img = scaled(wide, width: width, height: height, wide: true)
        if options.format == .tiff { return Self.context.createCGImage(img, from: img.extent, format: .RGBAf, colorSpace: HDRFiles.linear(options.colorProfile)) }
        // how bright it gets is written in the file, for screens that can't show all of it
        if #available(macOS 26, *) { img = img.settingContentHeadroom(Float(HDRFiles.peak(img, context: Self.context))) }
        return Self.context.createCGImage(img, from: img.extent, format: .RGBA16, colorSpace: HDRFiles.pq(options.colorProfile))
    }

    /// `wide`: an HDR picture, with light above white.
    private func scaled(_ edited: CIImage, width: Int, height: Int, wide: Bool = false) -> CIImage {
        var img = edited
        let sx = Double(width) / Double(edited.extent.width), sy = Double(height) / Double(edited.extent.height)
        let resize = sx < 1 || sy < 1 || options.enlarge && (sx > 1 || sy > 1)
        if resize, wide {
            img = HDR.scaled(edited, to: CGRect(x: 0, y: 0, width: width, height: height))
        } else if resize {
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(edited.clampedToExtent(), forKey: kCIInputImageKey)   // no dark fringe at the edges
            f.setValue(sy, forKey: kCIInputScaleKey)
            f.setValue(sx / sy, forKey: kCIInputAspectRatioKey)
            img = f.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        }
        if let s = options.sharpening { img = s.apply(img, resolution: options.resolution) }
        if let watermark { img = watermark.place(on: img) }
        return img
    }
}

/// Where the app keeps a copy of the watermark image the user chose.
public enum WatermarkStore {
    public static var folder: URL {
        DocumentPackage.supportDirectory
    }

    /// Copies `url` into Application Support (so it survives drives being unplugged) and returns the copy.
    public static func install(from url: URL, in folder: URL = WatermarkStore.folder) throws -> URL {
        let fm = FileManager.default
        _ = try Watermark(WatermarkStyle(imagePath: url.path))       // validate it's an image
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // named after what's in it: a preset keeps the picture it was made with when another is chosen
        let hash = SHA256.hash(data: try Data(contentsOf: url)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let dest = folder.appendingPathComponent("watermark-\(hash)." + (url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()))
        if !fm.fileExists(atPath: dest.path) { try SafeFiles.replacing(dest) { try fm.copyItem(at: url, to: $0) } }
        return dest
    }
}
