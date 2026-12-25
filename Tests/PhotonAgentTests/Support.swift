import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonAgent
@testable import PhotonCore

/// Puts the agent layer in test mode: no Keychain, no model loading, no app settings.
enum Sandbox {
    static let ready: Void = {
        KeychainStore.service = "com.ishansachdeva.photon.tests"     // never the real keys
        CloudProvider.store = UserDefaults(suiteName: "com.ishansachdeva.photon.agent-tests")!
        Operations.engineCatalog = { [ContentAwareEngine()] }
        CleanupTools.fillEngine = { ContentAwareEngine() }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-agent-subject-\(UUID().uuidString)", isDirectory: true)
        SubjectMaskStore.folder = tmp.appendingPathComponent("masks")        // never the user's kept subjects
        SubjectModel.folder = tmp.appendingPathComponent("models")           // nor their installed model
        setenv("PHOTON_LIBRARY_DIR", tmp.appendingPathComponent("library").path, 1)   // nor their sort and User Order
        setenv("PHOTON_SUPPORT_DIR", tmp.appendingPathComponent("support").path, 1)   // nor their crop presets
        setenv("PHOTON_MODELS_DIR", tmp.appendingPathComponent("models").path, 1)     // nor their Enhance models
        setenv("PHOTON_SKIES_DIR", tmp.appendingPathComponent("skies").path, 1)       // nor their skies
        setenv("PHOTON_LUTS_DIR", tmp.appendingPathComponent("luts").path, 1)         // nor their LUTs
        Operations.presetStore = PresetStore(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("photon-agent-presets-\(UUID().uuidString)", isDirectory: true))   // never the user's presets
        ExportPresetTools.store = ExportPresetStore(folder: tmp.appendingPathComponent("export-presets"))      // nor their export presets
        CustomShapeLibrary.shared = CustomShapeLibrary(folder: tmp.appendingPathComponent("shapes"))   // never the user's custom shapes
        PatternLibrary.shared = PatternLibrary(folder: tmp.appendingPathComponent("patterns"))         // nor their patterns
        StylePresetLibrary.shared = StylePresetLibrary(file: tmp.appendingPathComponent("Styles.json"))        // nor their styles
        GradientPresetLibrary.shared = GradientPresetLibrary(file: tmp.appendingPathComponent("Gradients.json"))   // nor their gradients
        MeasurementLog.shared = MeasurementLog(file: tmp.appendingPathComponent("MeasurementLog.json"))       // nor their measurements
        SwatchLibrary.shared = SwatchLibrary(file: tmp.appendingPathComponent("Swatches.json"))         // nor their swatches
        BrushLibrary.shared = BrushLibrary(file: tmp.appendingPathComponent("Brushes.json"))            // nor their brushes
    }()

    static func dir() -> URL {
        _ = ready
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-agent-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// A small photo: a vertical gradient with a dark square in the middle, tinted by `tint`.
    @discardableResult
    static func photo(_ dir: URL, _ name: String = "a.jpg", w: Int = 96, h: Int = 64, tint: (Int, Int, Int) = (0, 0, 0)) -> URL {
        var data = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let inSquare = abs(x - w / 2) < w / 8 && abs(y - h / 2) < h / 6
            let v = inSquare ? 30 : 80 + y * 120 / h
            data[i] = UInt8(clamping: v + tint.0); data[i + 1] = UInt8(clamping: v + tint.1); data[i + 2] = UInt8(clamping: v + tint.2)
        } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                         provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let url = dir.appendingPathComponent(name)
        let type: UTType = url.pathExtension.lowercased() == "png" ? .png : .jpeg
        let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
        return url
    }

    static func call(_ tool: String, _ args: JSON) async throws -> JSON {
        try await Tools.call(tool, args).json
    }
}

/// Suites that say what a shared library (swatches, patterns, presets) holds take turns, so none sees another's halfway.
struct SharedLibraries: SuiteTrait, TestScoping {
    private actor Turns {
        static let shared = Turns()
        private var busy = false, waiting: [CheckedContinuation<Void, Never>] = []
        func enter() async { if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true } }
        func leave() { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
    }
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { test.isSuite ? self : nil }
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await Turns.shared.enter()
        do { try await function() } catch { await Turns.shared.leave(); throw error }
        await Turns.shared.leave()
    }
}
extension Trait where Self == SharedLibraries { static var sharedLibraries: Self { Self() } }
