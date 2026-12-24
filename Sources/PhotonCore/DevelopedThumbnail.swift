import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The Grid's and filmstrip's picture of an edited photo: the photo as Develop shows it, with its
/// crop and turns, 320 px on the long side. Drawn from a small proxy, off the main thread.
///
/// Photos without edits don't come through here: their thumbnail is the file's own, scaled.
public enum DevelopedThumbnail {
    /// The long side, the same as an unedited photo's thumbnail.
    public static let edge: CGFloat = 320
    /// The proxy the photo is developed at: three times the thumbnail's size, then scaled down. Texture,
    /// Clarity, sharpening, noise reduction and grain work in the photo's own pixels, scaled to the
    /// proxy; at 320 px there's too little left of them to look like Develop. Opening the file takes most
    /// of the time whatever the size, so this one costs nothing (docs/performance.md has it measured).
    public static let proxy: CGFloat = 960
    /// Part of every cached picture's key: bump it when the pipeline draws the same settings differently.
    static let renderVersion = 2

    static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])
    /// Wide enough for a P3 photo's colours; the display converts it, as it does Develop's.
    static let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    /// The proxy's long side for these settings: bigger for a tight crop (what's left of it still has
    /// the pixels), and Develop's own when a mask is found by Apple Vision, so that the mask is the
    /// one Develop shows (both keep it in the same cache).
    static func proxyEdge(_ e: EditSettings, size: CGSize, base: CGFloat = proxy) -> CGFloat {
        let s = e.workingSize(size), long = max(s.width, s.height, 1)
        if e.layers.contains(where: { $0.visible && $0.opacity > 0 && findsThings($0.mask) }) { return min(long, developProxy) }
        let share = e.crop.isFull ? 1 : max(CGFloat(e.crop.w) * s.width, CGFloat(e.crop.h) * s.height) / long
        return min(long, developProxy, base / max(share, 0.05))
    }

    /// The preview's proxy in Develop (`LibraryModel.proxyEdge`).
    static let developProxy: CGFloat = 2560

    private static func findsThings(_ m: Mask?) -> Bool {
        m?.items.contains { i in
            switch i.shape { case .subject, .sky, .background, .people, .object: true; default: false }
        } ?? false
    }

    /// Develops the photo and scales it down. `cancelled` is asked before the slow parts (opening
    /// the file, drawing it); nil when it says yes, or the photo can't be read.
    public static func render(_ url: URL, isRAW: Bool, _ e: EditSettings, cancelled: () -> Bool = { false }) -> CGImage? {
        render(url, isRAW: isRAW, e, proxy: proxy, cancelled: cancelled)
    }

    static func render(_ url: URL, isRAW: Bool, _ settings: EditSettings, proxy: CGFloat, cancelled: () -> Bool = { false }) -> CGImage? {
        guard !cancelled(), let src = try? SourceImage(url: url, isRAW: isRAW, time: settings.posterIfVideo(url)), !cancelled() else { return nil }
        let settings = Upright.resolved(settings, src)
        let img = Pipeline.render(src, settings, maxDimension: proxyEdge(settings, size: src.size, base: proxy))
        return cancelled() ? nil : draw(img, context: context)
    }

    /// The thumbnail of a photo already developed (Develop's preview of the one being edited, whose RAW
    /// is decoded in the context it's drawn in).
    public static func draw(_ img: CIImage, context: CIContext) -> CGImage? {
        let ext = img.extent
        guard ext.width >= 1, ext.height >= 1, !ext.isInfinite else { return nil }
        let k = min(1, edge / max(ext.width, ext.height))
        let w = max(1, (ext.width * k).rounded()), h = max(1, (ext.height * k).rounded())
        var out = img.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
        if k < 1 {
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(out.clampedToExtent(), forKey: kCIInputImageKey)      // no dark fringe at the edges
            f.setValue(h / ext.height, forKey: kCIInputScaleKey)
            f.setValue((w / ext.width) / (h / ext.height), forKey: kCIInputAspectRatioKey)
            out = f.outputImage ?? out
        }
        return context.createCGImage(out, from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: colorSpace)
    }

    /// Names the picture of the photo file as it is now with these settings: its path, date and
    /// size, and a hash of what's drawn (guides aren't). Nil when the file isn't there.
    public static func key(_ url: URL, _ e: EditSettings) -> String? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        var drawn = e
        drawn.guides = []
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let json = try? enc.encode(drawn) else { return nil }
        var h = SHA256()
        h.update(data: Data("\(renderVersion)|\(Int(edge))|\(url.standardizedFileURL.path)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)|\(st.st_size)|".utf8))
        h.update(data: json)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Developed thumbnails kept on disk, so a folder opened again shows them at once: small JPEGs
/// named by `DevelopedThumbnail.key`, in Photon's caches folder. The ones not used for longest go
/// when they take more than `limit`. Everything in it can be made again: macOS or the user may
/// empty it at any time.
public final class ThumbnailCache: @unchecked Sendable {
    public static let shared = ThumbnailCache(folder: defaultFolder)

    /// ~/Library/Caches/Photon/Thumbnails. PHOTON_CACHE_DIR moves it, and so does
    /// PHOTON_LIBRARY_DIR (into that folder), so test and harness runs leave the real one alone.
    public static var defaultFolder: URL {
        let env = ProcessInfo.processInfo.environment
        if let d = env["PHOTON_CACHE_DIR"] { return URL(fileURLWithPath: d, isDirectory: true).appendingPathComponent("Thumbnails", isDirectory: true) }
        if let d = env["PHOTON_LIBRARY_DIR"] { return URL(fileURLWithPath: d, isDirectory: true).appendingPathComponent("Caches/Thumbnails", isDirectory: true) }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Photon/Thumbnails", isDirectory: true)
    }

    public let folder: URL
    /// In bytes. A thumbnail takes 10–40 KB: this is some 15,000 of them.
    public let limit: Int
    private let lock = NSLock()
    private var stored = 0
    private let housekeeping = DispatchQueue(label: "com.ishansachdeva.photon.thumbnail-cache", qos: .background)

    public init(folder: URL, limit: Int = 400 << 20) { self.folder = folder; self.limit = limit }

    func file(_ key: String) -> URL {
        folder.appendingPathComponent(String(key.prefix(2)), isDirectory: true).appendingPathComponent(key + ".jpg")
    }

    /// The picture kept under this key. Its pixels aren't decoded until it's drawn.
    public func image(_ key: String) -> CGImage? {
        let f = file(key)
        guard let data = try? Data(contentsOf: f), let img = Self.decode(data) else { return nil }
        // used now (a write once a day at most)
        var st = stat()
        if stat(f.path, &st) == 0, time(nil) - st.st_mtimespec.tv_sec > 86_400 { utimes(f.path, nil) }
        return img
    }

    /// Keeps the picture and returns it as it's read back (undecoded: a few KB in memory until it's
    /// drawn). A full disk only means it's made again next time.
    @discardableResult
    public func store(_ image: CGImage, _ key: String) -> CGImage {
        guard let data = Self.encode(image) else { return image }
        let f = file(key)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: f, options: .atomic)
        // look at the size now and then, starting with the first one of this launch
        lock.lock(); let n = stored; stored += 1; lock.unlock()
        if n % 500 == 0 { housekeeping.async { [weak self] in self?.trim() } }
        return Self.decode(data) ?? image
    }

    /// Deletes the pictures used longest ago until the rest take less than four fifths of the limit.
    public func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        var files: [(url: URL, size: Int, used: Date)] = []
        for case let u as URL in walk {
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            files.append((u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for f in files.sorted(by: { $0.used < $1.used }) {
            guard total > limit / 5 * 4 else { break }
            try? FileManager.default.removeItem(at: f.url)
            total -= f.size
        }
    }

    static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }

    static func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}
