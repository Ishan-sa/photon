import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// CMYK pictures brought into a document: placed, linked and embedded files, pasted pixels, patterns.
// In a CMYK document they keep their inks. Photoshop's rules, from memory: a placed file with another
// profile is converted through both; pasted pixels keep their numbers whatever the profiles; a file
// without a profile is taken to be in the document's.

extension InkFiles {
    /// The inks a placed file brings a CMYK document whose profile is `profile`, at `size` px: nil
    /// when it isn't a CMYK picture. The compositor takes them when the profiles are the same, and
    /// otherwise converts how the file looks.
    static func placed(_ url: URL, size: CGSize, in profile: InkProfile) -> InkPicture? {
        guard !profile.isLab, !PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()), let f = read(url) else { return nil }
        let own = f.bitmap.picture(f.tagged ? f.profile : profile), e = own.cmy.extent
        guard e.width >= 1, e.height >= 1, size.width >= 1, size.height >= 1 else { return nil }
        guard e.size != size else { return own }
        let t = CGAffineTransform(scaleX: size.width / e.width, y: size.height / e.height), to = CGRect(origin: .zero, size: size)
        return own.map { $0.clampedToExtent().transformed(by: t, highQualityDownsample: true).cropped(to: to) }
    }

    /// A CMYK picture file as something to paste: how it looks, carrying its inks. Nil for any other.
    public static func pasted(_ url: URL) -> CGImage? {
        guard !PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()), let f = read(url) else { return nil }
        return f.bitmap.look(f.profile)
    }

    /// `b` upright, for a file whose orientation tag (1…8) says it is stored turned.
    static func upright(_ b: InkBitmap, _ o: Int, bits: Int) -> InkBitmap? {
        guard (2...8).contains(o) else { return b }
        guard let v = b.cmyk(bits: 16, alpha: true) else { return nil }
        let w = b.cmy.width, h = b.cmy.height, W = o >= 5 ? h : w, H = o >= 5 ? w : h
        /// Where in the file the upright picture's pixel `i` is.
        func from(_ i: Int) -> Int {
            let x = i % W, y = i / W
            let (sx, sy): (Int, Int) = switch o {
            case 2: (w - 1 - x, y)
            case 3: (w - 1 - x, h - 1 - y)
            case 4: (x, h - 1 - y)
            case 5: (y, x)
            case 6: (y, h - 1 - x)
            case 7: (w - 1 - y, h - 1 - x)
            default: (w - 1 - y, x)
            }
            return sy * w + sx
        }
        return v.withUnsafeBufferPointer { p in
            InkBitmap.make(W, H, bits: bits, ink: { Int(p[from($0) * 5 + $1]) }, alpha: { Int(p[from($0) * 5 + 4]) })
        }
    }
}

extension CGImage {
    /// The numbers this picture brings a document in `canvas`'s mode: the inks it carries, or its own
    /// when it is a CMYK picture itself. Nil when it has to be converted.
    func ownInks(for canvas: DocCanvas) -> InkBitmap? {
        guard canvas.hasPlanes else { return nil }
        if let k = carriedInk { return (k.profile?.isLab == true) == canvas.isLab ? k : nil }
        guard canvas.isCMYK, colorSpace?.model == .cmyk else { return nil }
        return InkFiles.inks(self, bits: bitsPerComponent >= 16 ? 16 : 8)
    }
}

// MARK: - Patterns

/// A pattern's tile is stored as it looks (sRGB). One made from a CMYK or Lab picture has its numbers
/// in files beside it: `<tile>.cmy.png` and `<tile>.cmy.k.png`, or `<tile>.lab.png`.
extension PatternTiles {
    static func inkFiles(beside tile: URL) -> [URL] {
        let base = tile.deletingPathExtension()
        return ["cmy.png", "cmy.k.png", "lab.png"].map { base.appendingPathExtension($0) }
    }

    static func keepInks(of image: CGImage, beside tile: URL) throws {
        guard let k = image.carriedInk else { return }
        let f = inkFiles(beside: tile)
        if k.profile?.isLab == true { return try DocumentPackage.writePNG(k.cmy, to: f[2]) }
        try DocumentPackage.writePNG(k.k, to: f[1])
        try DocumentPackage.writePNG(k.cmy, to: f[0])
    }

    static func copyInks(beside from: URL, to: URL) throws {
        for (a, b) in zip(inkFiles(beside: from), inkFiles(beside: to)) where FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: b.path) {
            try FileManager.default.copyItem(at: a, to: b)
        }
    }

    /// The tile a numbers file belongs to; nil for any other file.
    static func owner(ofInks f: String) -> String? {
        guard f.hasPrefix("pattern-") else { return nil }
        for s in [".cmy.k.png", ".cmy.png", ".lab.png"] where f.hasSuffix(s) { return String(f.dropLast(s.count)) + ".png" }
        return nil
    }

    /// A pattern's own numbers in one plane, as an encoded tile; nil when it has none of that kind.
    static func inks(_ p: PatternFill, _ plane: InkPlane, lab: Bool, assets: URL?, library: PatternLibrary = .shared) -> CGImage? {
        guard !p.isBuiltIn else { return nil }
        let tile = p.assetID.flatMap { a in assets?.appendingPathComponent(a) } ?? library.url(for: p.patternID)
        guard let tile else { return nil }
        let u = inkFiles(beside: tile)[lab ? 2 : plane == .k ? 1 : 0]
        guard FileManager.default.fileExists(atPath: u.path), let cg = DocumentPixels.read(u) else { return nil }
        return normalized(cg)
    }
}

extension DocumentPackage {
    /// The bitmap a file of numbers beside it belongs to; nil for any other file.
    static func owner(of f: String) -> String? { PatternTiles.owner(ofInks: f) ?? owner(ofBlackPlane: f) }

    /// The files that go with asset `id` wherever it is copied.
    static func companions(of id: String) -> [String] {
        let u = URL(fileURLWithPath: "/" + id)
        return [blackPlane(id)] + (id.hasPrefix("pattern-") ? PatternTiles.inkFiles(beside: u).map(\.lastPathComponent) : [])
    }

    /// Keeps a pattern's tile, and its numbers when it has some.
    public func addPattern(tile: CGImage, id: String) throws -> String {
        try ensureFolders()
        let name = "pattern-\(id).png", u = assetURL(name)
        guard let flat = PatternTiles.normalized(tile) else { throw DocumentError.unreadable(u, "can't draw the pattern") }
        try Self.writePNG(flat, to: u)
        try PatternTiles.keepInks(of: tile, beside: u)
        return name
    }
}

// MARK: - Placed PSDs

extension DocumentFactory {
    static let layeredExtensions: Set<String> = ["psd", "psb"]

    /// Place Embedded of a PSD: a smart object holding it as a document, so its layers, mode and inks stay.
    static func smartObject(psd file: URL, canvas: DocCanvas, into package: DocumentPackage) throws -> DocLayer {
        let name = file.deletingPathExtension().lastPathComponent, assetID = LinkedAssets.nestedAssetID(name)
        try package.ensureFolders()
        let nested = DocumentPackage(directory: package.assetURL(assetID))
        do {
            try FileManager.default.createDirectory(at: nested.directory, withIntermediateDirectories: true)
            try nested.ensureFolders()
            var d = try PSDImport.read(file, into: nested).document
            d.source = nil
            try nested.write(d, preview: LinkedAssets.previewImage(d, package: nested))
            var t = LayerTransform.centred(in: canvas)
            let k = fitScale(d.size, in: canvas)
            t.scaleX = k; t.scaleY = k
            var i = ImageContent(assetID: assetID, originalName: file.lastPathComponent, pixelWidth: d.canvas.width, pixelHeight: d.canvas.height, transform: t)
            i.linkedModified = LinkedAssets.modified(nested.directory)
            return DocLayer(.image(i), name: name)
        } catch {
            try? FileManager.default.removeItem(at: nested.directory)
            throw error
        }
    }
}

extension LinkedAssets {
    /// A file with layers: a Photon document, or a PSD or PSB, which is read as one.
    public static func hasLayers(_ url: URL) -> Bool {
        isDocument(url) || DocumentFactory.layeredExtensions.contains(url.pathExtension.lowercased())
    }

    private static let psdLock = NSLock()

    /// The package behind a file with layers: a document's own; for a PSD, the document it makes, kept
    /// in the temporary folder until the file changes.
    static func layered(_ url: URL) throws -> DocumentPackage {
        guard !isDocument(url) else { return DocumentPackage(directory: url) }
        let stamp = "\(url.standardizedFileURL.path)|\(modified(url)?.timeIntervalSinceReferenceDate ?? 0)"
        let name = SHA256.hash(data: Data(stamp.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("photon-linked-psd", isDirectory: true)
        let made = DocumentPackage(directory: folder.appendingPathComponent("\(name).\(DocumentPackage.pathExtension)"))
        psdLock.lock(); defer { psdLock.unlock() }
        if FileManager.default.fileExists(atPath: made.directory.appendingPathComponent("document.json").path) { return made }
        // whole or not at all: another process may be reading the same file
        let part = DocumentPackage(directory: folder.appendingPathComponent("\(UUID().uuidString).\(DocumentPackage.pathExtension)"))
        defer { try? FileManager.default.removeItem(at: part.directory) }
        try FileManager.default.createDirectory(at: part.directory, withIntermediateDirectories: true)
        try part.ensureFolders()
        try part.write(try PSDImport.read(url, into: part).document)
        do { try FileManager.default.moveItem(at: part.directory, to: made.directory) } catch {
            guard FileManager.default.fileExists(atPath: made.directory.path) else { throw error }
        }
        return made
    }
}

// MARK: - Colours written out

extension InkProfile {
    public struct BadColor: LocalizedError { public let errorDescription: String? }

    /// `cmyk(c/m/y/k)`, inks in percent, or `lab(L/a/b)`, which a document in that mode keeps as they
    /// are; nil for text that is neither.
    public static func color(text s: String) throws -> RGB? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("cmyk") {
            let v = t.dropFirst(4).split(whereSeparator: { "(),/ %".contains($0) }).map { Double($0) }
            guard v.count == 4, v.allSatisfy({ $0.map { (0...100).contains($0) } ?? false }) else { throw BadColor(errorDescription: "“\(s)”: inks are cmyk(c/m/y/k), each 0–100.") }
            return working.color(Ink(v[0]! / 100, v[1]! / 100, v[2]! / 100, v[3]! / 100))
        }
        if t.hasPrefix("lab") {
            let v = t.dropFirst(3).split(whereSeparator: { "(),/ ".contains($0) }).map { Double($0) }
            guard v.count == 3, let l = v[0], let a = v[1], let b = v[2], (0...100).contains(l), (-128...127).contains(a), (-128...127).contains(b) else {
                throw BadColor(errorDescription: "“\(s)”: a Lab colour is lab(L/a/b), L 0–100, a and b -128–127.")
            }
            return lab(LabColor(l: l, a: a, b: b))
        }
        return nil
    }
}
