import CoreGraphics
import CoreML
import Foundation

/// SFace, a small network trained to tell people apart whatever the light, the hair or the year. It isn't part of
/// Photon: scripts/face-model/install.sh gets it into Photon's Models folder. It runs on this Mac.
public final class ModelFacePrints: FacePrintEngine, @unchecked Sendable {
    public let id = "sface-1", name: String
    public let view = FaceView.aligned
    /// On family pictures one person came out at 0.47 to 0.99 and strangers under 0.35, but brothers and sisters at up
    /// to 0.55: a stack has to be surer than a suggestion, which somebody looks at.
    public let together: Float = 0.5, suggest: Float = 0.45
    static let length = 128
    private let model: MLModel, input: String, output: String, constraint: MLImageConstraint

    init(compiled: URL, name: String) throws {
        self.name = name
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndGPU                              // tiny: a turn on the Neural Engine isn't worth waiting for
        model = try MLModel(contentsOf: compiled, configuration: c)
        guard let i = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .image }), let k = i.value.imageConstraint, k.pixelsWide == 112, k.pixelsHigh == 112,
              let o = model.modelDescription.outputDescriptionsByName.first(where: { $0.value.type == .multiArray }) else { throw FaceModel.Failure.notAFaceModel }
        input = i.key; constraint = k; output = o.key
    }

    public func print(_ face: CGImage) -> [Float]? {
        guard let v = try? MLFeatureValue(cgImage: face, constraint: constraint), let p = try? MLDictionaryFeatureProvider(dictionary: [input: v]),
              let a = try? model.prediction(from: p).featureValue(for: output)?.multiArrayValue, a.count == Self.length else { return nil }
        let out = (0..<a.count).map { a[$0].floatValue }
        return out.allSatisfy(\.isFinite) ? out : nil
    }
}

/// Where People's face model lives (with the other optional ones), and how it gets there.
public enum FaceModel {
    public static let modelName = "SFace", license = "Apache-2.0", downloadSize = "39 MB"
    public static let installHint = "Install it with scripts/face-model/install.sh (downloads SFace from OpenCV Zoo, 39 MB, Apache-2.0, and converts it to Core ML), or `photon-cli install-face-model SFace.mlpackage`."

    public enum Failure: LocalizedError {
        case notAFaceModel
        public var errorDescription: String? { "This isn't a model that describes a face: it should take a 112 × 112 picture and give 128 numbers." }
    }

    static var compiled: URL { EnhanceModels.folder.appendingPathComponent("FaceRecognition.mlmodelc", isDirectory: true) }
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: compiled.path) }
    public static var path: String { compiled.path }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: (path: String, engine: ModelFacePrints)?

    static func engine() -> ModelFacePrints? {
        let url = compiled
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return lock.withLock {
            if let c = cache, c.path == url.path { return c.engine }
            guard let e = try? ModelFacePrints(compiled: url, name: modelName) else { return nil }
            cache = (url.path, e)
            return e
        }
    }

    /// Compiles a .mlpackage or .mlmodel, tries it, and installs it in place of an older one.
    public static func install(package: URL) async throws {
        let c = try await MLModel.compileModel(at: package)
        do {
            let e = try ModelFacePrints(compiled: c, name: modelName)
            guard e.print(SubjectEngines.greyImage((0..<112 * 112).map { UInt8($0 % 251) }, 112, 112)) != nil else { throw Failure.notAFaceModel }
        } catch { try? FileManager.default.removeItem(at: c); throw error }
        try FileManager.default.createDirectory(at: EnhanceModels.folder, withIntermediateDirectories: true)
        let dest = compiled
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: c, to: dest)
        lock.withLock { cache = nil }
    }

    public static func uninstall() throws {
        if isInstalled { try FileManager.default.removeItem(at: compiled) }
        lock.withLock { cache = nil }
    }
}
