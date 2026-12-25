import CoreML
import CoreImage
import Foundation

/// Something that sees how far away things are in one ordinary photo. The Core ML model is one; tests
/// use stand-ins.
public protocol DepthEngine: Sendable {
    var name: String { get }
    /// The photo's depth, at any size of the same shape.
    func depth(of image: CGImage) throws -> DepthMap
}

public enum DepthEngines {
    /// Used instead of the installed model (tests, the app's harness).
    nonisolated(unsafe) public static var override: (any DepthEngine)?

    /// macOS itself has nothing that estimates depth from one photo (Vision and Core Image don't), so
    /// this is the installed model; throws when there's none.
    static func current() throws -> any DepthEngine {
        if let e = EngineScope.current?.depth ?? override { return e }
        return try DepthModel.engine()
    }
}

/// A Core ML depth model: takes a picture (an image input of any size, or a [1, 3, H, W] array) and
/// gives one number per pixel (a grey image or an array).
public final class CoreMLDepthEngine: DepthEngine, @unchecked Sendable {
    public let name: String
    /// The model gives distances (the larger the farther), not nearness.
    let givesDistance: Bool
    private let model: MLModel
    private let input: String, output: String
    private let sizes: [(w: Int, h: Int)]
    private let takesImage: Bool
    private static let thread = OwnThread("photon.depth")

    public init(compiled url: URL, name: String, givesDistance: Bool = false, units: MLComputeUnits = .cpuAndGPU) throws {
        self.name = name; self.givesDistance = givesDistance
        model = try Self.thread.sync {
            let c = MLModelConfiguration()
            c.computeUnits = units            // not the Neural Engine: getting ready for it takes 9 s the first time, the GPU 2, and both answer in 0.03
            return try MLModel(contentsOf: url, configuration: c)
        }
        let d = model.modelDescription
        if let (k, i) = d.inputDescriptionsByName.first(where: { $0.value.imageConstraint != nil }), let c = i.imageConstraint {
            input = k; takesImage = true
            let listed = c.sizeConstraint.enumeratedImageSizes.map { (w: $0.pixelsWide, h: $0.pixelsHigh) }.filter { $0.w > 0 && $0.h > 0 }
            sizes = listed.isEmpty ? [(c.pixelsWide, c.pixelsHigh)] : listed
        } else if let (k, i) = d.inputDescriptionsByName.first(where: { $0.value.multiArrayConstraint != nil }),
                  let s = i.multiArrayConstraint?.shape.map(\.intValue), s.count == 4, s[1] == 3, s[2] > 0, s[3] > 0 {
            input = k; takesImage = false
            sizes = [(s[3], s[2])]
        } else {
            throw DepthError.unusable("This model doesn't take a picture.")
        }
        guard d.inputDescriptionsByName.count == 1, let o = d.outputDescriptionsByName.first(where: { $0.value.imageConstraint != nil || $0.value.multiArrayConstraint != nil }) else {
            throw DepthError.unusable("This model has no depth output.")
        }
        output = d.outputDescriptionsByName["depth"] != nil ? "depth" : o.key
    }

    public func depth(of image: CGImage) throws -> DepthMap {
        let aspect = Double(image.width) / Double(image.height)
        let s = sizes.min { abs(log(Double($0.w) / Double($0.h) / aspect)) < abs(log(Double($1.w) / Double($1.h) / aspect)) }!
        // the picture fills the model's square-ish frame, stretched a little if need be; one of another
        // shape (a portrait in a landscape model) goes in the middle, its edges drawn out to the sides
        let stretch = aspect / (Double(s.w) / Double(s.h))
        var w = s.w, h = s.h
        if stretch < 0.7 { w = max(16, Int((Double(s.h) * aspect).rounded())) } else if stretch > 1.43 { h = max(16, Int((Double(s.w) / aspect).rounded())) }
        let x0 = (s.w - w) / 2, y0 = (s.h - h) / 2
        let frame = CGRect(x: 0, y: 0, width: s.w, height: s.h)
        let small = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(h) / Double(image.height),
                                                                    kCIInputAspectRatioKey: Double(w) / Double(image.width) / (Double(h) / Double(image.height))])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h)).clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: CGFloat(x0), y: CGFloat(s.h - h - y0))).cropped(to: frame)

        let value: MLFeatureValue
        if takesImage {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, s.w, s.h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            guard let pb else { throw DepthError.unusable("There's no memory for the depth model's picture.") }
            AIMasks.ctx.render(small, to: pb, bounds: frame, colorSpace: nil)
            value = MLFeatureValue(pixelBuffer: pb)
        } else {
            var px = [Float](repeating: 0, count: s.w * s.h * 4)
            AIMasks.ctx.render(small, toBitmap: &px, rowBytes: s.w * 16, bounds: frame, format: .RGBAf, colorSpace: nil)
            let a = try MLMultiArray(shape: [1, 3, NSNumber(value: s.h), NSNumber(value: s.w)], dataType: .float32)
            let p = a.dataPointer.assumingMemoryBound(to: Float.self), n = s.w * s.h
            // ImageNet's mean and spread, as these networks were trained
            for (c, (m, d)) in [(Float(0.485), Float(0.229)), (0.456, 0.224), (0.406, 0.225)].enumerated() { for i in 0..<n { p[c * n + i] = (px[i * 4 + c] - m) / d } }
            value = MLFeatureValue(multiArray: a)
        }
        let (input, output, model) = (input, output, model)
        let out: (values: [Float], width: Int, height: Int)? = try Self.thread.sync {
            let r = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [input: value]))
            if let pb = r.featureValue(for: output)?.imageBufferValue { return DepthMap.floats(pb) }
            return r.featureValue(for: output)?.multiArrayValue.flatMap(Self.floats)
        }
        guard let out, out.width > 1, out.height > 1 else { throw DepthError.unusable("The depth model gave no depth.") }
        // cut the picture's own part back out
        let sx = Double(out.width) / Double(s.w), sy = Double(out.height) / Double(s.h)
        let ox = Int((Double(x0) * sx).rounded()), oy = Int((Double(y0) * sy).rounded())
        let ow = min(out.width - ox, max(2, Int((Double(w) * sx).rounded()))), oh = min(out.height - oy, max(2, Int((Double(h) * sy).rounded())))
        var v = [Float](); v.reserveCapacity(ow * oh)
        for y in 0..<oh { v.append(contentsOf: out.values[((y + oy) * out.width + ox)..<((y + oy) * out.width + ox + ow)]) }
        if givesDistance { v = v.map { $0 > 1e-6 ? 1 / $0 : .nan } }
        guard let m = DepthMap(nearness: v, width: ow, height: oh) else { throw DepthError.unusable("The depth model found no depth in this photo.") }
        return m
    }

    /// The last two dimensions of an array, whatever its type and strides.
    static func floats(_ a: MLMultiArray) -> (values: [Float], width: Int, height: Int)? {
        let s = a.shape.map(\.intValue), t = a.strides.map(\.intValue), n = s.count
        guard n >= 2, s.dropLast(2).allSatisfy({ $0 == 1 }) else { return nil }
        let w = s[n - 1], h = s[n - 2]
        var o = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let k = y * t[n - 2] + x * t[n - 1]
            switch a.dataType {
            case .float16: o[y * w + x] = Float(a.dataPointer.assumingMemoryBound(to: Float16.self)[k])
            case .float32: o[y * w + x] = a.dataPointer.assumingMemoryBound(to: Float.self)[k]
            case .double: o[y * w + x] = Float(a.dataPointer.assumingMemoryBound(to: Double.self)[k])
            default: return nil
            }
        } }
        return (o, w, h)
    }
}

/// Where Lens Blur's depth model lives (in Photon's Models folder, with Enhance's and Remove's) and how
/// it gets there. It isn't part of Photon.
public enum DepthModel {
    public static let defaultName = "Depth Anything V2 Small"
    public static let defaultRepo = "apple/coreml-depth-anything-v2-small"
    public static let defaultPackage = "DepthAnythingV2SmallF16.mlpackage"
    public static let license = "Apache-2.0"
    public static let downloadSize = "50 MB"
    public static let installHint = "Install it with scripts/depth-model/install.sh (downloads Depth Anything V2 Small, 50 MB, Apache-2.0, as Apple converted it to Core ML), or `photon-cli install-depth-model <file.mlpackage>`."

    static var compiled: URL { EnhanceModels.folder.appendingPathComponent("DepthEstimation.mlmodelc", isDirectory: true) }
    private static var infoFile: URL { EnhanceModels.folder.appendingPathComponent("DepthEstimation.json") }
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: compiled.path) }
    public static var path: String { compiled.path }

    struct Info: Codable { var name: String; var givesDistance: Bool }
    static var info: Info { (try? Data(contentsOf: infoFile)).flatMap { try? JSONDecoder().decode(Info.self, from: $0) } ?? Info(name: defaultName, givesDistance: false) }
    /// The installed model's name; nil without one.
    public static var installedName: String? { isInstalled ? info.name : nil }

    nonisolated(unsafe) private static var cache: (path: String, engine: CoreMLDepthEngine)?
    private static let lock = NSLock()

    static func engine() throws -> CoreMLDepthEngine {
        guard isInstalled else { throw DepthError.notInstalled }
        let url = compiled
        return try lock.withLock {
            if let c = cache, c.path == url.path { return c.engine }
            let i = info
            let e = try CoreMLDepthEngine(compiled: url, name: i.name, givesDistance: i.givesDistance)
            cache = (url.path, e)
            return e
        }
    }

    /// Compiles a .mlpackage or .mlmodel, tries it on a small picture, and installs it in place of any older one.
    /// `givesDistance`: larger numbers are farther (nil: by the model's name).
    public static func install(package: URL, name: String? = nil, givesDistance: Bool? = nil) async throws {
        let n = name ?? readable(package.deletingPathExtension().lastPathComponent)
        let far = givesDistance ?? distanceModel(n)
        let c = try await MLModel.compileModel(at: package)
        do {
            let e = try CoreMLDepthEngine(compiled: c, name: n, givesDistance: far, units: .cpuOnly)
            _ = try? e.depth(of: probe())           // loads and answers; what it says about a test picture doesn't matter
        } catch { try? FileManager.default.removeItem(at: c); throw error }
        try FileManager.default.createDirectory(at: EnhanceModels.folder, withIntermediateDirectories: true)
        let dest = compiled
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: c, to: dest)
        try JSONEncoder().encode(Info(name: n, givesDistance: far)).write(to: infoFile, options: .atomic)
        lock.withLock { cache = nil }
        PhotoDepths.forgetMissing()
    }

    public static func uninstall() throws {
        for u in [compiled, infoFile] where FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
        lock.withLock { cache = nil }
    }

    static func readable(_ file: String) -> String {
        let s = file.lowercased()
        return s.contains("depthanythingv2small") || s.contains("depth-anything-v2-small") || s.contains("depth_anything_v2_small") ? defaultName : file
    }
    /// Depth Anything 3, Depth Pro, ZoeDepth and "metric" models answer with distances.
    static func distanceModel(_ name: String) -> Bool {
        let s = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["depthanything3", "da3", "depthpro", "zoedepth", "metric"].contains { s.contains($0) }
    }

    private static func probe() -> CGImage { SubjectEngines.greyImage((0..<(64 * 48)).map { UInt8(($0 / 64) * 5) }, 64, 48) }
}
