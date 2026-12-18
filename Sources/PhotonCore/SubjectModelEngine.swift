import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation

/// Select Subject with a downloaded Core ML segmentation model (BiRefNet-style: an image in, a
/// one-channel mask out). The model's input and output are read at runtime, so these work:
/// an image input, or a [1, 3, H, W] float array (fed ImageNet-normalised, as BiRefNet, U²-Net and
/// IS-Net conversions expect) or [1, 1, H, W]; a mask output as an image or an array of
/// probabilities, 0…255 values or logits (sigmoid applied).
public final class SubjectModelRunner: @unchecked Sendable {
    let model: MLModel
    let input: String, output: String
    let width: Int, height: Int
    let lock = NSLock()

    public init(compiledModel url: URL, computeUnits: MLComputeUnits = SubjectModel.computeUnits) throws {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        model = try MLModel(contentsOf: url, configuration: config)
        let ins = model.modelDescription.inputDescriptionsByName
        guard let (name, d) = ins.sorted(by: { $0.key < $1.key }).first(where: { $0.value.imageConstraint != nil || $0.value.multiArrayConstraint != nil }),
              let size = Self.size(d), let c = Self.channels(d), c == 1 || c == 3 else {
            throw SubjectError.failed("This model doesn't look like a segmentation model (it needs one image input, 1 or 3 channels).")
        }
        let outs = model.modelDescription.outputDescriptionsByName
        let usable = outs.filter { $0.value.imageConstraint != nil || $0.value.multiArrayConstraint != nil }.keys.sorted()
        guard let out = usable.first(where: { $0.lowercased().contains("mask") || $0.lowercased().contains("logit") }) ?? usable.first else {
            throw SubjectError.failed("This model has no mask output.")
        }
        input = name; output = out
        width = size.w; height = size.h
    }

    static func size(_ d: MLFeatureDescription) -> (w: Int, h: Int)? {
        if let i = d.imageConstraint { return (i.pixelsWide, i.pixelsHigh) }
        if let s = d.multiArrayConstraint?.shape.map(\.intValue), s.count >= 3 { return (s[s.count - 1], s[s.count - 2]) }
        return nil
    }

    static func channels(_ d: MLFeatureDescription) -> Int? {
        if let i = d.imageConstraint { return i.pixelFormatType == kCVPixelFormatType_OneComponent8 ? 1 : 3 }
        if let s = d.multiArrayConstraint?.shape, s.count >= 3 { return s[s.count - 3].intValue }
        return nil
    }

    /// The model's mask for `image`, at the model's own size (the caller fits it to the photo).
    public func mask(for image: CGImage) throws -> CGImage {
        let d = model.modelDescription.inputDescriptionsByName[input]!
        let n = width * height
        // the photo stretched to the model's input, top row first
        var rgba = [UInt8](repeating: 0, count: n * 4)
        let ctx = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let value: MLFeatureValue
        if let ic = d.imageConstraint {
            let gray = ic.pixelFormatType == kCVPixelFormatType_OneComponent8
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, gray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA, nil, &pb)
            guard let pb else { throw SubjectError.failed("Couldn't prepare the model's input.") }
            CVPixelBufferLockBaseAddress(pb, [])
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<height { for x in 0..<width {
                let s = (y * width + x) * 4
                if gray {
                    let r = 0.2126 * Double(rgba[s]), g = 0.7152 * Double(rgba[s + 1]), b = 0.0722 * Double(rgba[s + 2])
                    base[y * row + x] = UInt8(min(255, (r + g + b).rounded()))
                } else {
                    let o = y * row + x * 4
                    base[o] = rgba[s + 2]; base[o + 1] = rgba[s + 1]; base[o + 2] = rgba[s]; base[o + 3] = 255
                }
            } }
            CVPixelBufferUnlockBaseAddress(pb, [])
            value = MLFeatureValue(pixelBuffer: pb)
        } else {
            let c = d.multiArrayConstraint!
            let channels = Self.channels(d) ?? 3
            let type: MLMultiArrayDataType = c.dataType == .float16 || c.dataType == .double ? c.dataType : .float32
            let arr = try MLMultiArray(shape: c.shape, dataType: type)
            let mean: [Float] = [0.485, 0.456, 0.406], std: [Float] = [0.229, 0.224, 0.225]
            var vals = [Float](repeating: 0, count: channels * n)
            for i in 0..<n {
                if channels == 1 {
                    let r: Float = 0.2126 * Float(rgba[i * 4]), g: Float = 0.7152 * Float(rgba[i * 4 + 1]), b: Float = 0.0722 * Float(rgba[i * 4 + 2])
                    vals[i] = (r + g + b) / 255
                } else {
                    for ch in 0..<3 { vals[ch * n + i] = (Float(rgba[i * 4 + ch]) / 255 - mean[ch]) / std[ch] }
                }
            }
            switch type {
            case .float16:
                let p = arr.dataPointer.assumingMemoryBound(to: Float16.self)
                for i in 0..<vals.count { p[i] = Float16(vals[i]) }
            case .double:
                let p = arr.dataPointer.assumingMemoryBound(to: Double.self)
                for i in 0..<vals.count { p[i] = Double(vals[i]) }
            default:
                let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
                for i in 0..<vals.count { p[i] = vals[i] }
            }
            value = MLFeatureValue(multiArray: arr)
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: [input: value])
        let result: MLFeatureProvider = try lock.withLock { try model.prediction(from: provider) }
        guard let out = result.featureValue(for: output) else { throw SubjectError.badResult("The model") }
        if let pb = out.imageBufferValue {
            return SubjectEngines.grey(CIImage(cvPixelBuffer: pb, options: [.colorSpace: NSNull()]))
        }
        guard let arr = out.multiArrayValue else { throw SubjectError.badResult("The model") }
        return try Self.mask(from: arr, logits: output.lowercased().contains("logit"))
    }

    /// The first plane of an [..., H, W] array as a grey mask: probabilities, 0…255 values or
    /// logits (with `logits`, or when anything is below 0).
    static func mask(from arr: MLMultiArray, logits: Bool) throws -> CGImage {
        let shape = arr.shape.map(\.intValue), strides = arr.strides.map(\.intValue)
        guard shape.count >= 2 else { throw SubjectError.badResult("The model") }
        let h = shape[shape.count - 2], w = shape[shape.count - 1]
        let sy = strides[strides.count - 2], sx = strides[strides.count - 1]
        func read(_ i: Int) -> Float {
            switch arr.dataType {
            case .float32: arr.dataPointer.assumingMemoryBound(to: Float.self)[i]
            case .float16: Float(arr.dataPointer.assumingMemoryBound(to: Float16.self)[i])
            case .double: Float(arr.dataPointer.assumingMemoryBound(to: Double.self)[i])
            default: arr[i].floatValue
            }
        }
        var v = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { v[y * w + x] = read(y * sy + x * sx) } }
        let lo = v.min() ?? 0, hi = v.max() ?? 0
        guard lo.isFinite, hi.isFinite else { throw SubjectError.failed("The model's answer wasn't a number (try reinstalling it).") }
        let toUnit: (Float) -> Float
        if logits || lo < -0.01 { toUnit = { 1 / (1 + exp(-$0)) } }
        else if hi > 1.5 { toUnit = { $0 / 255 } }
        else { toUnit = { $0 } }
        let bytes = v.map { UInt8(min(max(toUnit($0), 0), 1) * 255 + 0.5) }
        return SubjectEngines.greyImage(bytes, w, h)
    }
}

/// The downloaded model as a Select Subject engine (loads it on first use).
public struct SubjectModelEngine: SubjectEngine {
    public let id = "model"
    public var name: String { SubjectDeviceEngine.model.label }
    public let processing = SubjectProcessing.device
    /// The model stretches its input to its own square; no need to send more.
    public let maxInputEdge = 2048
    public init() {}

    public func mask(for image: CGImage) async throws -> CGImage {
        guard let runner = SubjectModel.engine() else {
            throw SubjectError.notConfigured(SubjectModel.isInstalled ? "The BiRefNet model couldn't be loaded (try reinstalling it)."
                                                                      : "The BiRefNet model isn't installed.")
        }
        return try runner.mask(for: image)
    }
}

/// Where the Select Subject model lives and how it gets there (like LaMa).
public enum SubjectModel {
    /// The default download: BiRefNet_lite converted to Core ML by metaclass (MIT, both the
    /// BiRefNet weights and the conversion), FP16 compute with FP32 input/output, pinned to a commit.
    public static let defaultRepo = "metaclass/birefnet-lite-coreml"
    public static let defaultRevision = "519543b900332b0fd834ab7a40a17099b2d2e7cb"
    public static let defaultPackage = "fp16compute-fp32io/r1/BiRefNetLite-1024-FP16Compute-FP32IO.mlpackage"
    public static let downloadSize = "about 95 MB"
    /// The conversion's author recommends running it on the CPU.
    nonisolated(unsafe) public static var computeUnits: MLComputeUnits = .cpuOnly

    /// Tests point this at a temporary folder.
    public static var folder: URL {
        get { EngineScope.current?.models ?? stored }
        set { stored = newValue }
    }
    nonisolated(unsafe) private static var stored: URL = LaMaModel.folder
    public static var compiled: URL { folder.appendingPathComponent("SubjectSegmentation.mlmodelc", isDirectory: true) }
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: compiled.path) }

    nonisolated(unsafe) private static var cached: SubjectModelRunner?
    nonisolated(unsafe) private static var failed = false
    nonisolated(unsafe) private static var cachedURL: URL?
    private static let lock = NSLock()

    /// The loaded model (loading takes a moment: call it off the main thread). A model that fails
    /// to load isn't retried until it's reinstalled.
    public static func engine() -> SubjectModelRunner? {
        guard isInstalled else { return nil }
        let url = compiled
        lock.lock(); defer { lock.unlock() }
        if let cached, cachedURL == url { return cached }
        guard !failed || cachedURL != url else { return nil }
        cachedURL = url
        guard let e = try? SubjectModelRunner(compiledModel: url) else { failed = true; cached = nil; return nil }
        cached = e; failed = false
        return e
    }

    /// Compiles a .mlpackage / .mlmodel the user chose (or downloaded), checks it, installs it.
    public static func install(package: URL) async throws {
        let c = try await MLModel.compileModel(at: package)
        do { _ = try SubjectModelRunner(compiledModel: c) }
        catch { try? FileManager.default.removeItem(at: c); throw error }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: compiled.path) { try FileManager.default.removeItem(at: compiled) }
        try FileManager.default.moveItem(at: c, to: compiled)
        reset()
    }

    public static func uninstall() throws {
        if FileManager.default.fileExists(atPath: compiled.path) { try FileManager.default.removeItem(at: compiled) }
        reset()
    }

    static func reset() { lock.withLock { cached = nil; failed = false; cachedURL = nil } }

    /// Downloads the default model from Hugging Face, then installs it.
    public static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        let tmp = try await HuggingFace.downloadFolder(repo: defaultRepo, revision: defaultRevision, path: defaultPackage, progress: progress)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await install(package: tmp.appendingPathComponent(defaultPackage))
    }
}

/// Downloads a folder (an .mlpackage) from a Hugging Face model repo, file by file.
enum HuggingFace {
    /// Returns a temporary folder holding `path` (the caller removes it).
    static func downloadFolder(repo: String, revision: String = "main", path: String,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        struct Entry: Decodable { let type: String; let path: String; let size: Int? }
        let api = URL(string: "https://huggingface.co/api/models/\(repo)/tree/\(revision)/\(path)?recursive=true")!
        let (listData, listResponse) = try await URLSession.shared.data(from: api)
        guard (listResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw InpaintError.engine("Hugging Face didn't list the model (status \((listResponse as? HTTPURLResponse)?.statusCode ?? 0)). Try again later.")
        }
        let files = try JSONDecoder().decode([Entry].self, from: listData).filter { $0.type == "file" }
        guard !files.isEmpty else { throw InpaintError.engine("Couldn't find the model files on Hugging Face.") }
        let total = Double(files.compactMap(\.size).reduce(0, +))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-model-\(UUID().uuidString)", isDirectory: true)
        do {
            var done = 0.0
            for f in files {
                let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(f.path)")!
                let (file, response) = try await URLSession.shared.download(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InpaintError.engine("Download failed for \(f.path).") }
                let dest = tmp.appendingPathComponent(f.path)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file, to: dest)
                done += Double(f.size ?? 0)
                progress(total > 0 ? done / total : 0)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        return tmp
    }
}
