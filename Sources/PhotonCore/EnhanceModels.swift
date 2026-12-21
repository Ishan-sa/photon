import CoreML
import Foundation

/// Something that turns one tile into its enhanced version: planar RGB, `tile`² pixels in,
/// (`tile`·`scale`)² out, values in display-referred 0…1 (what the networks were trained on).
/// The Core ML models are one; tests use small Swift ones.
public protocol EnhanceTileModel: Sendable {
    var tile: Int { get }
    var scale: Int { get }
    /// Workers that can run tiles at the same time (one per compute unit for Core ML).
    var workers: Int { get }
    /// Runs one tile on worker `worker` (0..<workers): `input` holds 3·tile² floats, `output`
    /// gets 3·(tile·scale)².
    func run(worker: Int, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) throws
    /// Whether worker `worker` can take tiles yet (a compute unit whose model is still compiling
    /// joins when it's ready; one that failed never does).
    func state(worker: Int) -> EnhanceWorkerState
}

public enum EnhanceWorkerState: Sendable { case loading, ready, failed }

extension EnhanceTileModel {
    public func state(worker: Int) -> EnhanceWorkerState { .ready }
}

public enum EnhanceModelKind: String, CaseIterable, Sendable {
    case denoise, superResolution

    public var label: String { self == .denoise ? "Denoise" : "Super Resolution" }
    var fileName: String { self == .denoise ? "EnhanceDenoise.mlmodelc" : "EnhanceSuperResolution.mlmodelc" }
    var scale: Int { self == .denoise ? 1 : 2 }
    /// What the default download is, for messages.
    public var defaultModel: String {
        self == .denoise ? "SCUNet (scunet_color_real_psnr, Apache-2.0)" : "SwinIR-S ×2 (002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2, Apache-2.0)"
    }
    /// The Neural Engine and the GPU run Denoise's tiles side by side (the Neural Engine loads first:
    /// loading it while the GPU works takes far longer); SwinIR's attention is
    /// slow on the Neural Engine, so Super Resolution runs on the GPU.
    var computeUnits: [MLComputeUnits] {
        if let s = ProcessInfo.processInfo.environment["PHOTON_ENHANCE_UNITS"] {
            return s.split(separator: ",").compactMap { ["gpu": .cpuAndGPU, "ane": .cpuAndNeuralEngine, "cpu": .cpuOnly, "all": .all][String($0)] }
        }
        return self == .denoise ? [.cpuAndNeuralEngine, .cpuAndGPU] : [.cpuAndGPU]
    }
}

public enum EnhanceModelError: Error, LocalizedError {
    case notInstalled(EnhanceModelKind)
    case unusable(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let k):
            "The \(k.label) model isn't installed. \(EnhanceModels.installHint)"
        case .unusable(let s): s
        }
    }
}

/// A Core ML model that takes [1, 3, T, T] and returns [1, 3, T·s, T·s], one loaded copy per
/// compute unit.
public final class CoreMLTileModel: EnhanceTileModel, @unchecked Sendable {
    public let tile: Int, scale: Int
    private var models: [MLModel?]
    private var failed: Set<Int> = []
    private let lock = NSLock()
    let input: String, output: String
    public var workers: Int { models.count }

    /// Loads the model for the first compute unit now; the others (the Neural Engine takes a while
    /// to compile a big model the first time) load in the background and join when ready.
    public init(compiled url: URL, scale expected: Int, units requested: [MLComputeUnits]) throws {
        let units = requested.isEmpty ? [.cpuAndGPU] : requested
        func load(_ u: MLComputeUnits) throws -> MLModel {
            let c = MLModelConfiguration()
            c.computeUnits = u
            return try MLModel(contentsOf: url, configuration: c)
        }
        let first = try load(units[0])
        models = [first] + [MLModel?](repeating: nil, count: units.count - 1)
        let d = first.modelDescription
        guard let (iname, i) = d.inputDescriptionsByName.first(where: { $0.value.multiArrayConstraint != nil }),
              let ishape = i.multiArrayConstraint?.shape.map(\.intValue), ishape.count == 4, ishape[1] == 3, ishape[2] == ishape[3] else {
            throw EnhanceModelError.unusable("This model doesn't take a [1, 3, N, N] picture.")
        }
        guard let (oname, o) = d.outputDescriptionsByName.first(where: { $0.value.multiArrayConstraint != nil }) else {
            throw EnhanceModelError.unusable("This model has no picture output.")
        }
        input = iname; output = oname
        tile = ishape[2]
        if let os = o.multiArrayConstraint?.shape.map(\.intValue), os.count == 4, os[3] > 0 {
            scale = os[3] / tile
            guard scale == expected, os[2] == tile * scale, os[1] == 3 else {
                throw EnhanceModelError.unusable("This model returns \(os) for \(ishape); expected ×\(expected).")
            }
        } else {
            scale = expected
        }
        for (i, u) in units.enumerated().dropFirst() {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let t = Date()
                let m = try? load(u)
                if ProcessInfo.processInfo.environment["PHOTON_ENHANCE_LOG"] != nil {
                    FileHandle.standardError.write("enhance load worker \(i): \(String(format: "%.2f", Date().timeIntervalSince(t))) s\(m == nil ? " (failed)" : "")\n".data(using: .utf8)!)
                }
                guard let self else { return }
                self.lock.withLock { if let m { self.models[i] = m } else { self.failed.insert(i) } }
            }
        }
    }

    public func state(worker: Int) -> EnhanceWorkerState {
        lock.withLock { models[worker] != nil ? .ready : failed.contains(worker) ? .failed : .loading }
    }

    public func run(worker: Int, input src: UnsafePointer<Float>, output dst: UnsafeMutablePointer<Float>) throws {
        let n = 3 * tile * tile
        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: tile), NSNumber(value: tile)], dataType: .float32)
        arr.dataPointer.assumingMemoryBound(to: Float.self).update(from: src, count: n)
        let p = try MLDictionaryFeatureProvider(dictionary: [input: MLFeatureValue(multiArray: arr)])
        guard let model = lock.withLock({ models[worker] }) else { throw EnhanceModelError.unusable("The model isn't loaded yet.") }
        let r = try model.prediction(from: p)
        guard let out = r.featureValue(for: output)?.multiArrayValue else { throw EnhanceModelError.unusable("The model gave no picture.") }
        let m = 3 * tile * scale * tile * scale
        guard out.count == m else { throw EnhanceModelError.unusable("The model's answer has the wrong size.") }
        // the answer may be float16 or strided: read it element by element in its own layout
        let shape = out.shape.map(\.intValue), strides = out.strides.map(\.intValue)
        let ts = tile * scale
        let contiguous = strides == [3 * ts * ts, ts * ts, ts, 1]
        switch out.dataType {
        case .float32 where contiguous:
            dst.update(from: out.dataPointer.assumingMemoryBound(to: Float.self), count: m)
        case .float16 where contiguous:
            let p = out.dataPointer.assumingMemoryBound(to: Float16.self)
            for i in 0..<m { dst[i] = Float(p[i]) }
        default:
            _ = shape
            for c in 0..<3 { for y in 0..<ts { for x in 0..<ts {
                let k = c * strides[1] + y * strides[2] + x * strides[3]
                let v: Float = switch out.dataType {
                case .float16: Float(out.dataPointer.assumingMemoryBound(to: Float16.self)[k])
                case .double: Float(out.dataPointer.assumingMemoryBound(to: Double.self)[k])
                default: out.dataPointer.assumingMemoryBound(to: Float.self)[k]
                }
                dst[c * ts * ts + y * ts + x] = v
            } } }
        }
    }
}

/// Where Enhance's models live (with LaMa and BiRefNet, in Photon's Models folder) and how they
/// get there. They aren't part of Photon: `scripts/enhance-models/install.sh` downloads the
/// authors' weights, converts them to Core ML and runs `photon-cli install-enhance-models`.
public enum EnhanceModels {
    public static let installHint = "Install the models with scripts/enhance-models/install.sh (downloads SCUNet and SwinIR from their authors' GitHub releases and converts them), or `photon-cli install-enhance-models <folder>` with converted .mlpackage files."

    /// Tests point this at a temporary folder (`EngineScope.models`); PHOTON_MODELS_DIR moves it.
    public static var folder: URL {
        if let m = EngineScope.current?.models { return m }
        if let d = ProcessInfo.processInfo.environment["PHOTON_MODELS_DIR"] { return URL(fileURLWithPath: d, isDirectory: true) }
        return LaMaModel.folder
    }

    public static func compiled(_ k: EnhanceModelKind) -> URL { folder.appendingPathComponent(k.fileName, isDirectory: true) }
    public static func isInstalled(_ k: EnhanceModelKind) -> Bool { FileManager.default.fileExists(atPath: compiled(k).path) }

    nonisolated(unsafe) private static var cache: [String: CoreMLTileModel] = [:]
    private static let lock = NSLock()

    /// The loaded model (loading takes a few seconds the first time: call it off the main thread).
    public static func model(_ k: EnhanceModelKind) throws -> CoreMLTileModel {
        let url = compiled(k)
        guard FileManager.default.fileExists(atPath: url.path) else { throw EnhanceModelError.notInstalled(k) }
        let key = url.path + "|" + k.computeUnits.map { String($0.rawValue) }.joined(separator: ",")
        return try lock.withLock {
            if let m = cache[key] { return m }
            let t = Date()
            let m = try CoreMLTileModel(compiled: url, scale: k.scale, units: k.computeUnits)
            if ProcessInfo.processInfo.environment["PHOTON_ENHANCE_LOG"] != nil {
                FileHandle.standardError.write("enhance load \(k.rawValue): \(String(format: "%.2f", Date().timeIntervalSince(t))) s\n".data(using: .utf8)!)
            }
            cache[key] = m
            return m
        }
    }

    /// Compiles a .mlpackage / .mlmodel, checks it fits `k`, and installs it in place of any older one.
    public static func install(_ k: EnhanceModelKind, package: URL) async throws {
        let c = try await MLModel.compileModel(at: package)
        do { _ = try CoreMLTileModel(compiled: c, scale: k.scale, units: [.cpuOnly]) }
        catch { try? FileManager.default.removeItem(at: c); throw error }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = compiled(k)
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: c, to: dest)
        lock.withLock { cache = cache.filter { !$0.key.hasPrefix(dest.path + "|") } }
    }

    /// Installs what a folder holds: a package whose name says denoise / SCUNet becomes Denoise,
    /// one that says SwinIR / super / SR / x2 becomes Super Resolution. Returns what was installed.
    @discardableResult
    public static func install(folder src: URL) async throws -> [EnhanceModelKind] {
        let items = try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil)
            .filter { ["mlpackage", "mlmodel"].contains($0.pathExtension.lowercased()) }
        var done: [EnhanceModelKind] = []
        for u in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let k = kind(forFileNamed: u.lastPathComponent), !done.contains(k) else { continue }
            try await install(k, package: u)
            done.append(k)
        }
        guard !done.isEmpty else { throw EnhanceModelError.unusable("No Enhance models in \(src.path) (looked for *.mlpackage named SCUNet… / SwinIR…).") }
        return done
    }

    public static func kind(forFileNamed n: String) -> EnhanceModelKind? {
        let s = n.lowercased()
        if s.contains("scunet") || s.contains("denoise") { return .denoise }
        if s.contains("swinir") || s.contains("super") || s.contains("-sr") || s.contains("x2") { return .superResolution }
        return nil
    }

    public static func uninstall(_ k: EnhanceModelKind) throws {
        let u = compiled(k)
        if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
        lock.withLock { cache = cache.filter { !$0.key.hasPrefix(u.path + "|") } }
    }
}
