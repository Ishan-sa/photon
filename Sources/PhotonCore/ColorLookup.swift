import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// Color Lookup (Layer ▸ New Adjustment Layer ▸ Color Lookup…): a 3D LUT over what is below.
//
// - The LUT file itself is kept in the document's `assets/` ("lut-<hash>.cube"), so the document
//   looks the same on another Mac and the original file can be moved or deleted.
// - A LUT maps numbers, not colours. As in Photoshop those are the document's own numbers in its
//   profile (gamma-encoded): the compositor's colours are converted to the document's profile,
//   looked up, and converted back. The same LUT therefore looks different in an sRGB and a
//   ProPhoto document, as it does in Photoshop.
// - The table is sampled in 32-bit float with tetrahedral interpolation, so a 16-bit document
//   keeps its steps. In an 8-bit document Dither adds half a level of noise before the pixels are
//   rounded (Photoshop's checkbox); at 16 bits it does nothing.

/// The Color Lookup adjustment's settings.
public struct ColorLookup: Codable, Equatable, Hashable, Sendable {
    /// The LUT file's name, as the 3DLUT File menu shows it ("" = none loaded).
    public var name = ""
    /// The LUT in the document's `assets/`; nil = none loaded (the layer changes nothing).
    public var assetID: String?
    public var dataOrder: ColorLUTOrder = .rgb
    /// nil = the file format's own order.
    public var tableOrder: ColorLUTOrder?
    public var dither = true

    public init() {}

    public init(name: String, assetID: String?, dataOrder: ColorLUTOrder = .rgb, tableOrder: ColorLUTOrder? = nil, dither: Bool = true) {
        self.name = name; self.assetID = assetID; self.dataOrder = dataOrder; self.tableOrder = tableOrder; self.dither = dither
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        assetID = ((try? c.decodeIfPresent(String.self, forKey: .assetID)) ?? nil).flatMap { ColorLookup.validAsset($0) ? $0 : nil }
        dataOrder = (try? c.decodeIfPresent(ColorLUTOrder.self, forKey: .dataOrder)) ?? .rgb
        tableOrder = (try? c.decodeIfPresent(ColorLUTOrder.self, forKey: .tableOrder)) ?? nil
        dither = (try? c.decodeIfPresent(Bool.self, forKey: .dither)) ?? true
    }

    /// A plain file name with a LUT extension: a document from elsewhere can't point at files
    /// outside its own package.
    static func validAsset(_ id: String) -> Bool {
        !id.isEmpty && !id.contains("/") && !id.hasPrefix(".") && ColorLUTFormat(pathExtension: (id as NSString).pathExtension) != nil
    }

    public var format: ColorLUTFormat? { assetID.flatMap { ColorLUTFormat(pathExtension: ($0 as NSString).pathExtension) } }
    /// The table order in effect (the format's own unless changed).
    public var effectiveTableOrder: ColorLUTOrder { tableOrder ?? (format == .threeDL ? .rgb : .bgr) }

    // MARK: Loading

    /// Reads and checks a LUT file, then copies it into the document. Throws `ColorLUTError` for
    /// anything that isn't a sound LUT; nothing is written then.
    public static func load(_ url: URL, into package: DocumentPackage) throws -> ColorLookup {
        let lut = try ColorLUT.read(url)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let ext = url.pathExtension.lowercased()
        return try embed(data, lut: lut, name: url.lastPathComponent, ext: ext, into: package)
    }

    /// The same from bytes (a PSD's embedded LUT).
    public static func load(_ data: Data, format: ColorLUTFormat, name: String, into package: DocumentPackage) throws -> ColorLookup {
        try embed(data, lut: try ColorLUT.read(data, format: format), name: name, ext: format.rawValue, into: package)
    }

    private static func embed(_ data: Data, lut: ColorLUT, name: String, ext: String, into package: DocumentPackage) throws -> ColorLookup {
        let id = "lut-" + SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() + "." + ext
        let dest = package.assetURL(id)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        }
        return ColorLookup(name: name, assetID: id)
    }
}

/// LUTs loaded before, for the 3DLUT File menu, kept as copies in
/// `~/Library/Application Support/Photon/LUTs`. Also where a layer whose document lacks its LUT
/// (an action played on another document) finds it.
public final class ColorLUTLibrary: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        /// The asset name it has in documents.
        public var file: String
        public var id: String { file }
    }

    public let folder: URL
    private let lock = NSLock()
    public static let limit = 30

    public init(folder: URL) { self.folder = folder }

    /// The app's library (tests and the harness point it elsewhere; PHOTON_LUTS_DIR does too).
    nonisolated(unsafe) public static var shared = ColorLUTLibrary(
        folder: ProcessInfo.processInfo.environment["PHOTON_LUTS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? DocumentPackage.supportDirectory.appendingPathComponent("LUTs", isDirectory: true))

    private var index: URL { folder.appendingPathComponent("luts.json") }

    /// Most recent first.
    public var entries: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return read()
    }

    private func read() -> [Entry] {
        ((try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []).filter { ColorLookup.validAsset($0.file) }
    }

    /// Remembers a LUT a document has embedded.
    public func remember(_ c: ColorLookup, from package: DocumentPackage) {
        guard let id = c.assetID else { return }
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = folder.appendingPathComponent(id)
            if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: package.assetURL(id), to: dest) }
            var list = read().filter { $0.file != id }
            list.insert(Entry(name: c.name, file: id), at: 0)
            for old in list.dropFirst(Self.limit) { try? fm.removeItem(at: folder.appendingPathComponent(old.file)) }
            try JSONEncoder().encode(Array(list.prefix(Self.limit))).write(to: index, options: .atomic)
        } catch { }                                    // a missing menu entry isn't worth an alert
    }

    public func url(_ file: String) -> URL { folder.appendingPathComponent(file) }
}

// MARK: - Drawing

public enum ColorLookupRender {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    [[stitchable]] float4 clOpaque(coreimage::sample_t s) { return float4(s.rgb, 1.0); }
    [[stitchable]] float4 clAlpha(coreimage::sample_t c, coreimage::sample_t s) { return float4(c.rgb, s.a); }

    static float4 cell(coreimage::sampler t, float i, float w) {
        float y = floor(i / w);
        return t.sample(t.transform(float2(i - y * w + 0.5, y + 0.5)));
    }
    static float hash21(float2 p, float k) {
        uint x = uint(int(floor(p.x))) * 0x8da6b343u ^ uint(int(floor(p.y))) * 0xd8163841u ^ uint(k) * 0xcb1ab31fu;
        x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
        return float(x >> 8) / 16777216.0;
    }
    // Input 0…1 to a grid position 0…n − 1, through the mesh points when they aren't even.
    static float gridPos(float x, float n, coreimage::sampler mesh, float hasMesh) {
        x = clamp(x, 0.0, 1.0);
        if (hasMesh < 0.5) { return x * (n - 1.0); }
        float prev = cell(mesh, 0.0, 256.0).r;
        if (x <= prev) { return 0.0; }
        for (int i = 1; i < int(n); i++) {
            float m = cell(mesh, float(i), 256.0).r;
            if (x < m) { return float(i - 1) + (x - prev) / (m - prev); }
            prev = m;
        }
        return n - 1.0;
    }

    // n1 / n3: points in the 1D and 3D stages (0 = no such stage). w1 / w3: the width their
    // entries are wrapped at in their textures.
    [[stitchable]] float4 clLookup(coreimage::sampler src, coreimage::sampler t1, coreimage::sampler t3, coreimage::sampler mesh,
                                   float4 size, float3 lo1, float3 hi1, float3 lo3, float3 hi3, float hasMesh, float dither,
                                   coreimage::destination dest) {
        float3 v = src.sample(src.coord()).rgb;
        float n1 = size.x, w1 = size.y, n3 = size.z, w3 = size.w;
        if (n1 > 1.5) {
            float3 x = clamp((v - lo1) / (hi1 - lo1), 0.0, 1.0) * (n1 - 1.0);
            float3 i = min(floor(x), n1 - 2.0), f = x - i;
            v = float3(mix(cell(t1, i.r, w1).r, cell(t1, i.r + 1.0, w1).r, f.r),
                       mix(cell(t1, i.g, w1).g, cell(t1, i.g + 1.0, w1).g, f.g),
                       mix(cell(t1, i.b, w1).b, cell(t1, i.b + 1.0, w1).b, f.b));
        }
        if (n3 > 1.5) {
            float3 u = (v - lo3) / (hi3 - lo3);
            float3 p = float3(gridPos(u.r, n3, mesh, hasMesh), gridPos(u.g, n3, mesh, hasMesh), gridPos(u.b, n3, mesh, hasMesh));
            float3 i = min(floor(p), n3 - 2.0), f = p - i;
            // tetrahedral: from the cell's black corner along the largest fraction first
            float3 a, b; float h, m, l;
            if (f.r >= f.g) {
                if (f.g >= f.b) { a = float3(1,0,0); b = float3(1,1,0); h = f.r; m = f.g; l = f.b; }
                else if (f.r >= f.b) { a = float3(1,0,0); b = float3(1,0,1); h = f.r; m = f.b; l = f.g; }
                else { a = float3(0,0,1); b = float3(1,0,1); h = f.b; m = f.r; l = f.g; }
            } else {
                if (f.b >= f.g) { a = float3(0,0,1); b = float3(0,1,1); h = f.b; m = f.g; l = f.r; }
                else if (f.b >= f.r) { a = float3(0,1,0); b = float3(0,1,1); h = f.g; m = f.b; l = f.r; }
                else { a = float3(0,1,0); b = float3(1,1,0); h = f.g; m = f.r; l = f.b; }
            }
            float3 k = float3(1.0, n3, n3 * n3);
            float o = dot(i, k);
            v = cell(t3, o, w3).rgb * (1.0 - h) + cell(t3, o + dot(a, k), w3).rgb * (h - m)
              + cell(t3, o + dot(b, k), w3).rgb * (m - l) + cell(t3, o + dot(float3(1.0), k), w3).rgb * l;
        }
        if (dither > 0.0) {
            float2 q = dest.coord();
            v += (float3(hash21(q, 1.0), hash21(q, 2.0), hash21(q, 3.0)) - 0.5) * dither;
        }
        return float4(clamp(v, 0.0, 1.0), 1.0);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon color lookup kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch { fatalError("Color Lookup kernels failed to compile: \(error)") }
    }

    /// A LUT ready for the GPU.
    final class Prepared: NSObject, @unchecked Sendable {
        let lut: ColorLUT
        let t1: CIImage, t3: CIImage, mesh: CIImage
        let w1: Int, w3: Int
        init(_ lut: ColorLUT) {
            self.lut = lut
            let blank = ColorLookupRender.table([0, 0, 0], width: 1)
            t1 = lut.table1D.map { ColorLookupRender.table($0.values, width: 4096) } ?? blank
            t3 = lut.table3D.map { ColorLookupRender.table($0.values, width: 4096) } ?? blank
            mesh = lut.table3D?.mesh.map { m in ColorLookupRender.table(m.flatMap { [$0, $0, $0] }, width: 256) } ?? blank
            w1 = 4096; w3 = 4096
        }
        var cost: Int { ((lut.table1D?.values.count ?? 0) + (lut.table3D?.values.count ?? 0)) * 4 * 7 / 3 }
    }

    /// Triples as a 32-bit float RGBA image, `width` a row (padded with zeros), row 0 at y = 0.
    static func table(_ v: [Float], width: Int) -> CIImage {
        let n = v.count / 3, w = width, h = (n + w - 1) / w
        var px = [Float](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBufferPointer { o in
            v.withUnsafeBufferPointer { s in
                for i in 0..<n {
                    let row = h - 1 - i / w                   // Core Image's first row of bytes is the top one
                    let d = (row * w + i % w) * 4
                    o[d] = s[i * 3]; o[d + 1] = s[i * 3 + 1]; o[d + 2] = s[i * 3 + 2]; o[d + 3] = 1
                }
            }
        }
        return CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: w * 16,
                       size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil).samplingNearest()
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, Prepared> = {
        let c = NSCache<NSString, Prepared>(); c.totalCostLimit = 256 << 20; return c
    }()

    /// The layer's LUT, from the document or the library; nil when it's gone or damaged.
    static func prepared(_ p: ColorLookup, package: DocumentPackage?, library: ColorLUTLibrary = .shared) -> Prepared? {
        guard let id = p.assetID, ColorLookup.validAsset(id) else { return nil }
        // the name is the content's hash, so every document with this LUT shares one entry; a file
        // that doesn't carry a hash is keyed by its place
        for url in [package?.assetURL(id), library.url(id)].compactMap({ $0 }) {
            let key = "\(url.path)|\(p.dataOrder.rawValue)|\(p.effectiveTableOrder.rawValue)" as NSString
            if let hit = cache.object(forKey: key) { return hit }
            guard let lut = try? ColorLUT.read(url, dataOrder: p.dataOrder, tableOrder: p.effectiveTableOrder) else { continue }
            let made = Prepared(lut)
            cache.setObject(made, forKey: key, cost: made.cost)
            return made
        }
        return nil
    }

    /// The table a layer uses, for the Properties panel ("33³"); nil when it's missing.
    public static func lut(_ p: ColorLookup, package: DocumentPackage?) -> ColorLUT? { prepared(p, package: package)?.lut }

    /// `img` (linear, unpremultiplied, the compositor's working space) through the layer's LUT, in
    /// `canvas`'s profile and for its depth. No LUT (or a missing one): `img` as it is.
    static func apply(_ p: ColorLookup, to img: CIImage, canvas: DocCanvas, package: DocumentPackage?) -> CIImage {
        guard let t = prepared(p, package: package) else { return img }
        return apply(t, to: img, space: canvas.colorSpace, dither: p.dither && canvas.bitDepth == 8)
    }

    static func apply(_ t: Prepared, to img: CIImage, space: DocColorSpace, dither: Bool) -> CIImage {
        let ext = img.extent
        func v(_ s: SIMD3<Float>?) -> CIVector { CIVector(x: CGFloat(s?.x ?? 0), y: CGFloat(s?.y ?? 0), z: CGFloat(s?.z ?? 0)) }
        let one = SIMD3<Float>(repeating: 1)
        guard let opaque = (kernel("clOpaque") as? CIColorKernel)?.apply(extent: ext, arguments: [img]),
              let numbers = opaque.matchedFromWorkingSpace(to: space.cgSpace) else { return img }
        let a = t.lut.table1D, b = t.lut.table3D
        let args: [Any] = [numbers, t.t1, t.t3, t.mesh,
                           CIVector(x: CGFloat(a?.count ?? 0), y: CGFloat(t.w1), z: CGFloat(b?.size ?? 0), w: CGFloat(t.w3)),
                           v(a?.lo), v(a?.hi ?? one), v(b?.lo), v(b?.hi ?? one), b?.mesh == nil ? 0.0 : 1.0, dither ? 1.0 / 255 : 0.0]
        let sizes = [CGRect.null, t.t1.extent, t.t3.extent, t.mesh.extent]
        guard let out = kernel("clLookup").apply(extent: ext, roiCallback: { i, r in i == 0 ? r : sizes[Int(i)] }, arguments: args),
              let back = out.matchedToWorkingSpace(from: space.cgSpace) else { return img }
        return (kernel("clAlpha") as? CIColorKernel)?.apply(extent: ext, arguments: [back, img]) ?? img
    }
}

// MARK: - PSD

/// Photoshop's Color Lookup block ('clrL'): a version, then a descriptor with the kind of lookup,
/// the LUT file's bytes and an ICC profile made from it. Photon reads the 3DLUT kind from the file
/// bytes. It doesn't write one: Photoshop also stores that made-up profile, whose contents Adobe
/// doesn't document, and there is no Photoshop here to check a block without it against, so the
/// exporter rasterizes the layer and says so.
enum PSDColorLookup {
    static let key = "clrL"

    enum Read {
        case lookup(ColorLookup)
        /// Why it can't come across.
        case unreadable(String)
    }

    static func read(_ data: Data, into package: DocumentPackage) -> Read {
        var c = PSDCursor(data)
        guard (try? c.u16()) == 1, let d = try? PSDDescriptor.read(block: Data(data.dropFirst(2))) else { return .unreadable("its settings can't be read") }
        func e(_ k: String) -> String? { if case .enumerated(_, let v)? = d[k] { return v }; return nil }
        func text(_ k: String) -> String? { if case .text(let s)? = d[k] { return s }; return nil }
        guard e("lookupType") ?? "3DLUT" == "3DLUT" else { return .unreadable("it uses an ICC profile, not a 3D LUT file") }
        let format: ColorLUTFormat
        switch e("LUTFormat") {
        case "LUTFormatCUBE": format = .cube
        case "LUTFormat3DL": format = .threeDL
        default: return .unreadable("its LUT isn't a .cube or .3dl file")
        }
        guard case .raw(let file)? = d["LUT3DFileData"] else { return .unreadable("the LUT file isn't in the PSD") }
        let name = text("LUT3DFileName") ?? text("Nm  ") ?? "LUT"
        do {
            var p = try ColorLookup.load(file, format: format, name: (name as NSString).lastPathComponent, into: package)
            if e("dataOrder") == "bgrOrder" { p.dataOrder = .bgr }
            if let t = e("tableOrder") { p.tableOrder = t == "bgrOrder" ? .bgr : .rgb }
            p.dither = d.bool("Dthr") ?? true
            return .lookup(p)
        } catch { return .unreadable(error.localizedDescription) }
    }

    /// The export note for a baked Color Lookup layer.
    static func note(_ layer: String) -> String {
        "“\(layer)”: Color Lookup layers are rasterized in the PSD (the result looks the same; the LUT can't be changed there)."
    }
}
