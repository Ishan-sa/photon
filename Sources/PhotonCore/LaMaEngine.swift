import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation

/// Local AI removal with a LaMa-style Core ML model (image + mask in, filled image out).
/// The model's inputs are read at runtime, so both pixel-buffer and multi-array conversions
/// (512 or 800 px, mask 1 = fill) work, including a model file the user picks themselves.
public final class LaMaEngine: InpaintEngine, @unchecked Sendable {
    public let id = "lama-local"
    public let name = "LaMa (on this Mac)"
    public let acceptsPrompt = false
    public let needsExactSize = true
    public let workingSize: Int

    let model: MLModel
    let imageInput: String, maskInput: String, output: String
    let lock = NSLock()

    public init(compiledModel url: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: config)
        let ins = model.modelDescription.inputDescriptionsByName
        let mask = ins.keys.first { $0.lowercased().contains("mask") }
            ?? ins.first { Self.channels($0.value) == 1 }?.key
        let image = ins.keys.first { $0 != mask }
        guard let mask, let image, let out = model.modelDescription.outputDescriptionsByName.keys.sorted().first else {
            throw InpaintError.engine("This model doesn't look like an inpainting model (it needs an image and a mask input).")
        }
        imageInput = image; maskInput = mask; output = out
        workingSize = Self.size(ins[image]!) ?? 512
    }

    static func channels(_ d: MLFeatureDescription) -> Int? {
        if let s = d.multiArrayConstraint?.shape, s.count >= 3 { return s[s.count - 3].intValue }
        if let i = d.imageConstraint { return i.pixelFormatType == kCVPixelFormatType_OneComponent8 ? 1 : 3 }
        return nil
    }

    static func size(_ d: MLFeatureDescription) -> Int? {
        if let i = d.imageConstraint { return i.pixelsWide }
        if let s = d.multiArrayConstraint?.shape, let last = s.last { return last.intValue }
        return nil
    }

    public func inpaint(image original: CGImage, mask originalMask: CGImage, prompt: String?) async throws -> CGImage {
        // the model is square: pad (don't stretch) areas cut short by the photo's edge
        let side = max(original.width, original.height)
        let image = CloudEngine.pad(original, to: side, fill: nil)
        let mask = CloudEngine.pad(originalMask, to: side, fill: 0)
        let n = workingSize
        let ins = model.modelDescription.inputDescriptionsByName
        let img = try Self.feature(image, for: ins[imageInput]!, size: n, isMask: false)
        let msk = try Self.feature(mask, for: ins[maskInput]!, size: n, isMask: true)
        let provider = try MLDictionaryFeatureProvider(dictionary: [imageInput: img, maskInput: msk])
        let result: MLFeatureProvider = try lock.withLock { try model.prediction(from: provider) }
        guard let value = result.featureValue(for: output) else { throw InpaintError.badResult }
        let filled: CGImage
        if let pb = value.imageBufferValue {
            guard let cg = CIContext().createCGImage(CIImage(cvPixelBuffer: pb), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb)))
            else { throw InpaintError.badResult }
            filled = cg
        } else if let arr = value.multiArrayValue {
            filled = try Self.image(from: arr)
        } else {
            throw InpaintError.badResult
        }
        // scale to the padded square, then cut the original area back out (top-left)
        let ctx = CGContext(data: nil, width: original.width, height: original.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(filled, in: CGRect(x: 0, y: CGFloat(original.height - side), width: CGFloat(side), height: CGFloat(side)))
        return ctx.makeImage()!
    }

    /// Model input for a CGImage: a pixel buffer or a [1, C, n, n] float array in 0…1.
    static func feature(_ cg: CGImage, for d: MLFeatureDescription, size n: Int, isMask: Bool) throws -> MLFeatureValue {
        // draw at n×n (top row first)
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &rgba, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = isMask ? .none : .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        if let ic = d.imageConstraint {
            let gray = ic.pixelFormatType == kCVPixelFormatType_OneComponent8
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, ic.pixelsWide, ic.pixelsHigh, gray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA, nil, &pb)
            guard let pb else { throw InpaintError.badResult }
            CVPixelBufferLockBaseAddress(pb, [])
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<min(n, ic.pixelsHigh) { for x in 0..<min(n, ic.pixelsWide) {
                let s = (y * n + x) * 4
                if gray {
                    base[y * row + x] = isMask ? (rgba[s] > 127 ? 255 : 0) : rgba[s]
                } else {
                    let o = y * row + x * 4
                    base[o] = rgba[s + 2]; base[o + 1] = rgba[s + 1]; base[o + 2] = rgba[s]; base[o + 3] = 255
                }
            } }
            CVPixelBufferUnlockBaseAddress(pb, [])
            return MLFeatureValue(pixelBuffer: pb)
        }
        guard let shape = d.multiArrayConstraint?.shape else { throw InpaintError.badResult }
        let arr = try MLMultiArray(shape: shape, dataType: .float32)
        let c = shape.count >= 3 ? shape[shape.count - 3].intValue : 1
        let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
        for ch in 0..<c { for i in 0..<(n * n) {
            let v = Float(rgba[i * 4 + (isMask ? 0 : min(ch, 2))]) / 255
            p[ch * n * n + i] = isMask ? (v > 0.5 ? 1 : 0) : v
        } }
        return MLFeatureValue(multiArray: arr)
    }

    static func image(from arr: MLMultiArray) throws -> CGImage {
        let shape = arr.shape.map(\.intValue)
        guard shape.count >= 3 else { throw InpaintError.badResult }
        let h = shape[shape.count - 2], w = shape[shape.count - 1], c = shape[shape.count - 3]
        var vals = [Float](repeating: 0, count: c * h * w)
        for i in 0..<vals.count { vals[i] = arr[i].floatValue }
        let scale: Float = (vals.max() ?? 1) > 1.5 ? 1 : 255     // some models output 0…255
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) { for ch in 0..<3 {
            rgba[i * 4 + ch] = UInt8(max(0, min(255, (vals[min(ch, c - 1) * w * h + i] * scale).rounded())))
        } }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

/// Where the LaMa model lives and how it gets there.
public enum LaMaModel {
    /// The default download: Apache-2.0 Core ML conversion of LaMa (about 217 MB).
    public static let defaultRepo = "mlboydaisuke/LaMa-CoreML"
    public static let defaultPackage = "LaMa.mlpackage"

    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Photon/Models", isDirectory: true)
    }
    public static var compiled: URL { folder.appendingPathComponent("LaMa.mlmodelc", isDirectory: true) }
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: compiled.path) }

    nonisolated(unsafe) private static var cached: LaMaEngine?
    nonisolated(unsafe) private static var failed = false
    private static let lock = NSLock()

    /// The loaded engine (loading takes a few seconds: call it off the main thread).
    /// A model that fails to load isn't retried until it's reinstalled.
    public static func engine() -> LaMaEngine? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        guard isInstalled, !failed else { return nil }
        guard let e = try? LaMaEngine(compiledModel: compiled) else { failed = true; return nil }
        cached = e
        return e
    }

    /// Compiles a .mlpackage / .mlmodel the user chose (or downloaded) and installs it.
    public static func install(package: URL) async throws {
        let c = try await MLModel.compileModel(at: package)
        do { _ = try LaMaEngine(compiledModel: c) }            // check it's usable before replacing
        catch { try? FileManager.default.removeItem(at: c); throw error }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: compiled.path) { try FileManager.default.removeItem(at: compiled) }
        try FileManager.default.moveItem(at: c, to: compiled)
        lock.lock(); cached = nil; failed = false; lock.unlock()
    }

    public static func uninstall() throws {
        if FileManager.default.fileExists(atPath: compiled.path) { try FileManager.default.removeItem(at: compiled) }
        lock.lock(); cached = nil; failed = false; lock.unlock()
    }

    /// Downloads a .mlpackage folder from Hugging Face file by file, then installs it.
    public static func download(repo: String = defaultRepo, package: String = defaultPackage,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        struct Entry: Decodable { let type: String; let path: String; let size: Int? }
        let api = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main/\(package)?recursive=true")!
        let (listData, listResponse) = try await URLSession.shared.data(from: api)
        guard (listResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw InpaintError.engine("Hugging Face didn't list the model (status \((listResponse as? HTTPURLResponse)?.statusCode ?? 0)). Try again later.")
        }
        let files = try JSONDecoder().decode([Entry].self, from: listData).filter { $0.type == "file" }
        guard !files.isEmpty else { throw InpaintError.engine("Couldn't find the model files on Hugging Face.") }
        let total = Double(files.compactMap(\.size).reduce(0, +))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-model-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }      // also on failure
        var done = 0.0
        for f in files {
            let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(f.path)")!
            let (file, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InpaintError.engine("Download failed for \(f.path).") }
            let dest = tmp.appendingPathComponent(f.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: dest)
            done += Double(f.size ?? 0)
            progress(total > 0 ? done / total : 0)
        }
        try await install(package: tmp.appendingPathComponent(package))
    }
}
