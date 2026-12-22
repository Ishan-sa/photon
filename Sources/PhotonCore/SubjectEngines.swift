import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import Vision

// Select Subject engines. Photoshop's Preferences ▸ Image Processing has "Select Subject and
// Remove Background: Cloud (Detailed results) / Device (Quicker results)"; Photon has the same
// choice, plus which service or model runs under each:
//
//   Device ▸ Apple Vision            always there (what Select Subject used before)
//   Device ▸ BiRefNet (downloaded)   a Core ML segmentation model, installed like LaMa
//   Cloud  ▸ fal.ai BiRefNet v2      with the user's fal key (the one Generative Fill uses)
//   Cloud  ▸ Replicate               851-labs/background-remover, with the user's token
//   Cloud  ▸ Leonardo.Ai remove-bg   remove.bg's API, now at Leonardo.Ai, with the user's key
//   Cloud  ▸ Your own server         POST {image} → {mask}
//
// Every engine answers with a greyscale mask (white = subject). Only the image is sent, scaled
// down to the service's size, to the service the user picked. A cloud engine that fails (offline,
// bad key, quota) falls back to the device engines, and the caller gets a notice saying why.

/// Cloud or Device, as Photoshop words it.
public enum SubjectProcessing: String, Codable, CaseIterable, Sendable {
    case cloud, device

    public var label: String {
        switch self {
        case .cloud: "Cloud (Detailed results)"
        case .device: "Device (Quicker results)"
        }
    }
}

/// What runs Select Subject on this Mac.
public enum SubjectDeviceEngine: String, CaseIterable, Sendable {
    case vision, model

    public var label: String {
        switch self {
        case .vision: "Apple Vision"
        case .model: "BiRefNet (downloaded model)"
        }
    }
}

/// Cloud services that return a subject matte.
public enum SubjectCloudService: String, CaseIterable, Sendable {
    case fal, replicate, leonardo, custom

    public var label: String {
        switch self {
        case .fal: "fal.ai (BiRefNet v2)"
        case .replicate: "Replicate (background-remover)"
        case .leonardo: "Leonardo.Ai remove-bg (remove.bg)"
        case .custom: "Your own server"
        }
    }

    /// The Keychain account holding this service's key (fal shares Generative Fill's).
    public var keyAccount: String {
        switch self {
        case .fal: CloudProvider.fal.rawValue
        case .replicate: "replicate"
        case .leonardo: "leonardo"
        case .custom: "subject-custom"
        }
    }

    public var keyHint: String {
        switch self {
        case .fal: "fal key"
        case .replicate: "Replicate API token (r8_…)"
        case .leonardo: "Leonardo.Ai API key"
        case .custom: "Optional bearer token"
        }
    }

    public var key: String? {
        get { KeychainStore.get(keyAccount).flatMap { $0.isEmpty ? nil : $0 } }
        nonmutating set { KeychainStore.set(newValue, for: keyAccount) }
    }

    /// Has what it needs to run: a key, or (your own server) a URL.
    public var isConfigured: Bool {
        switch self {
        case .custom: URL(string: SubjectSettings.customEndpoint)?.scheme?.hasPrefix("http") == true
        default: key != nil
        }
    }

    /// What's missing, for Settings and the agents' engine list.
    public var missing: String? {
        guard !isConfigured else { return nil }
        switch self {
        case .fal: return "Add your fal key (Settings ▸ AI & Remove)."
        case .replicate: return "Add your Replicate API token."
        case .leonardo: return "Add your Leonardo.Ai API key."
        case .custom: return "Set your server's URL."
        }
    }
}

/// The Select Subject settings (non-secret, beside the Remove engines' settings).
public enum SubjectSettings {
    static var store: UserDefaults { CloudProvider.store }

    /// For this run only (the app's harness flag, tests): what `auto` means instead of the settings.
    public static var sessionOverride: SubjectEngineChoice? {
        get { EngineScope.current.map(\.subjectOverride) ?? storedOverride }
        set { storedOverride = newValue }
    }
    nonisolated(unsafe) private static var storedOverride: SubjectEngineChoice?

    /// Cloud or Device; nil = automatic (Cloud when a cloud service is set up, else Device).
    public static var processing: SubjectProcessing? {
        get { store.string(forKey: "subject.processing").flatMap(SubjectProcessing.init) }
        set { store.set(newValue?.rawValue, forKey: "subject.processing") }
    }
    /// Which device engine; nil = the downloaded model when it's installed, else Apple Vision.
    public static var device: SubjectDeviceEngine? {
        get { store.string(forKey: "subject.device").flatMap(SubjectDeviceEngine.init) }
        set { store.set(newValue?.rawValue, forKey: "subject.device") }
    }
    /// Which cloud service; nil = the first one that's set up.
    public static var cloud: SubjectCloudService? {
        get { store.string(forKey: "subject.cloud").flatMap(SubjectCloudService.init) }
        set { store.set(newValue?.rawValue, forKey: "subject.cloud") }
    }

    public static let defaultFalModel = "General Use (Light)"
    public static let falModels = ["General Use (Light)", "General Use (Light 2K)", "General Use (Heavy)", "General Use (Dynamic)", "Portrait", "Matting"]
    /// fal's BiRefNet variant ("General Use (Light)", "Portrait", "Matting"…).
    public static var falModel: String {
        get { store.string(forKey: "subject.fal.model").flatMap { $0.isEmpty ? nil : $0 } ?? defaultFalModel }
        set { store.set(newValue, forKey: "subject.fal.model") }
    }

    /// 851-labs/background-remover, pinned (Replicate runs community models by version).
    public static let defaultReplicateVersion = "a029dff38972b5fda4ec5d75d7d1cd25aeff621d2cf4946a41055d7db66b80bc"
    public static var replicateVersion: String {
        get { store.string(forKey: "subject.replicate.version").flatMap { $0.isEmpty ? nil : $0 } ?? defaultReplicateVersion }
        set { store.set(newValue, forKey: "subject.replicate.version") }
    }

    /// Your own server: where to POST {image} (base64 PNG); it answers {mask} (base64 PNG).
    public static var customEndpoint: String {
        get { store.string(forKey: "subject.custom.endpoint") ?? "" }
        set { store.set(newValue, forKey: "subject.custom.endpoint") }
    }
}

/// A Select Subject engine: an image in, a greyscale mask (white = subject) out, at any size.
public protocol SubjectEngine: Sendable {
    /// "vision", "model", "fal", "replicate", "leonardo" or "custom".
    var id: String { get }
    var name: String { get }
    var processing: SubjectProcessing { get }
    /// Longest edge the engine is given (the image is scaled down to it first).
    var maxInputEdge: Int { get }
    func mask(for image: CGImage) async throws -> CGImage
}

public enum SubjectError: Error, LocalizedError, Equatable {
    case notConfigured(String)
    case failed(String)
    case badResult(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let m), .failed(let m): m
        case .badResult(let service): "\(service) answered with something that isn't a mask."
        }
    }
}

/// Which engine to use: the settings, Cloud or Device as set up, or one engine by id.
public enum SubjectEngineChoice: Equatable, Sendable {
    case auto, cloud, device
    case engine(String)

    /// `auto` (or `settings`), `cloud`, `device`, or an engine id.
    public init?(_ s: String) {
        switch s.lowercased() {
        case "auto", "settings", "default", "": self = .auto
        case "cloud": self = .cloud
        case "device", "local": self = .device
        case let id where SubjectEngines.ids.contains(id): self = .engine(id)
        case "removebg", "remove.bg", "remove-bg": self = .engine("leonardo")
        case "birefnet", "coreml": self = .engine("model")
        default: return nil
        }
    }

    public static let help = "auto (Photon's setting), cloud, device, vision, model, fal, replicate, leonardo or custom"
}

/// The engines to try, in order, and why the first one isn't what was asked for (if it isn't).
public struct SubjectPlan: Sendable {
    public let engines: [SubjectEngine]
    public let note: String?
    public var primary: SubjectEngine { engines[0] }
    /// True when only Apple Vision would run: callers can keep the synchronous path.
    public var isVisionOnly: Bool { primary.id == "vision" }
}

/// What a run produced.
public struct SubjectRun: Sendable {
    /// Greyscale, the size of the image given.
    public let mask: CGImage
    public let engineID: String
    public let engineName: String
    /// Set when a fallback ran (or the setting couldn't be honoured): say it to the user.
    public let notice: String?
}

/// One engine's readiness, for Settings and `list_subject_engines`.
public struct SubjectEngineStatus: Sendable {
    public let id: String
    public let name: String
    public let processing: SubjectProcessing
    public let ready: Bool
    public let detail: String
}

public enum SubjectEngines {
    public static let ids = ["vision", "model"] + SubjectCloudService.allCases.map(\.rawValue)

    /// An engine by id (the model engine is nil until the model is installed).
    public static func engine(_ id: String) -> SubjectEngine? {
        switch id {
        case "vision": return VisionSubjectEngine()
        case "model": return SubjectModel.isInstalled ? SubjectModelEngine() : nil
        default: return SubjectCloudService(rawValue: id).map { CloudSubjectEngine(service: $0) }
        }
    }

    /// The device engine the settings ask for, and why it isn't that one (if it isn't).
    static func deviceEngine(_ wanted: SubjectDeviceEngine?) -> (SubjectEngine, String?) {
        switch wanted {
        case .vision: return (VisionSubjectEngine(), nil)
        case .model:
            if let m = engine("model") { return (m, nil) }
            return (VisionSubjectEngine(), "The BiRefNet model isn't installed, so Select Subject used Apple Vision.")
        case nil:
            return (engine("model") ?? VisionSubjectEngine(), nil)
        }
    }

    /// The cloud service the settings ask for (or the first one that's set up).
    public static var cloudService: SubjectCloudService? {
        if let s = SubjectSettings.cloud { return s }
        return SubjectCloudService.allCases.first(where: \.isConfigured)
    }

    /// Cloud or Device, as the settings resolve: automatic means Cloud only when a cloud
    /// service is set up.
    public static var effectiveProcessing: SubjectProcessing {
        if let p = SubjectSettings.processing { return p }
        return SubjectCloudService.allCases.contains(where: \.isConfigured) ? .cloud : .device
    }

    /// The engines to try for `choice`, in order (always ending with Apple Vision).
    public static func plan(_ choice: SubjectEngineChoice = .auto) -> SubjectPlan {
        if choice == .auto, let o = SubjectSettings.sessionOverride, o != .auto { return plan(o) }
        var note: String?
        var first: SubjectEngine
        switch choice {
        case .engine(let id):
            if let e = engine(id) { first = e }
            else {
                (first, _) = deviceEngine(nil)
                note = id == "model" ? "The BiRefNet model isn't installed, so Select Subject used \(first.name)." : nil
            }
        case .device:
            (first, note) = deviceEngine(SubjectSettings.device)
        case .cloud, .auto:
            let wantsCloud = choice == .cloud || effectiveProcessing == .cloud
            if !wantsCloud {
                (first, note) = deviceEngine(SubjectSettings.device)
            } else if let s = cloudService, s.isConfigured {
                first = CloudSubjectEngine(service: s)
            } else {
                (first, _) = deviceEngine(SubjectSettings.device)
                let what = cloudService.map { "\($0.label) isn't set up" } ?? "No cloud service is set up"
                note = "\(what), so Select Subject ran on this Mac (\(first.name)). Set one up in Settings ▸ AI & Remove."
            }
        }
        // behind a cloud engine: the device engine; behind everything: Apple Vision
        var list = [first]
        if first.processing == .cloud { list.append(deviceEngine(SubjectSettings.device).0) }
        list.append(VisionSubjectEngine())
        var seen = Set<String>()
        return SubjectPlan(engines: list.filter { seen.insert($0.id).inserted }, note: note)
    }

    /// Runs the plan on `image`: the first engine that works wins. Never throws: Apple Vision
    /// is the last resort (an empty mask when it finds nothing).
    public static func run(_ image: CGImage, plan: SubjectPlan) async -> SubjectRun {
        var failures: [String] = []
        for e in plan.engines {
            do {
                let input = scaled(image, maxEdge: e.maxInputEdge)
                let raw = try await e.mask(for: input)
                let m = fit(matte(raw), to: image)
                var notice = plan.note
                if !failures.isEmpty {
                    notice = "Select Subject: " + failures.joined(separator: " ") + " Used \(e.name) instead."
                }
                return SubjectRun(mask: m, engineID: e.id, engineName: e.name, notice: notice)
            } catch is CancellationError {
                break
            } catch {
                var why = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                while why.hasSuffix(".") { why.removeLast() }
                if case SubjectError.notConfigured = error { failures.append("\(e.name) isn't set up (\(why)).") }
                else { failures.append("\(e.name) failed (\(why)).") }
            }
        }
        // only reachable if Vision itself threw or the task was cancelled
        let empty = blank(image.width, image.height)
        return SubjectRun(mask: empty, engineID: "vision", engineName: VisionSubjectEngine().name,
                          notice: failures.isEmpty ? nil : "Select Subject: " + failures.joined(separator: " "))
    }

    public static func run(_ image: CGImage, choice: SubjectEngineChoice = .auto) async -> SubjectRun {
        await run(image, plan: plan(choice))
    }

    /// Every engine and whether it's ready.
    public static func statuses() -> [SubjectEngineStatus] {
        var out = [SubjectEngineStatus(id: "vision", name: VisionSubjectEngine().name, processing: .device, ready: true,
                                       detail: "Built in, works offline.")]
        out.append(SubjectEngineStatus(id: "model", name: SubjectDeviceEngine.model.label, processing: .device, ready: SubjectModel.isInstalled,
                                       detail: SubjectModel.isInstalled ? "Installed (runs on this Mac, offline)."
                                           : "Not installed: Settings ▸ AI & Remove ▸ Download, or `photon-cli install-subject-model`."))
        for s in SubjectCloudService.allCases {
            out.append(SubjectEngineStatus(id: s.rawValue, name: s.label, processing: .cloud, ready: s.isConfigured,
                                           detail: s.missing ?? "Set up (sends the image to \(s.label) with your key)."))
        }
        return out
    }

    // MARK: Images

    /// Scaled down (never up) so the long edge is at most `maxEdge`.
    public static func scaled(_ cg: CGImage, maxEdge: Int) -> CGImage {
        let long = max(cg.width, cg.height)
        guard long > maxEdge, maxEdge > 0 else { return cg }
        let k = Double(maxEdge) / Double(long)
        let w = max(1, Int((Double(cg.width) * k).rounded())), h = max(1, Int((Double(cg.height) * k).rounded()))
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    /// A service's answer as a grey matte: the alpha of a cutout (when it has transparency),
    /// otherwise the image's own grey.
    public static func matte(_ cg: CGImage) -> CGImage {
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let hasAlpha = cg.alphaInfo != .none && cg.alphaInfo != .noneSkipLast && cg.alphaInfo != .noneSkipFirst
            && stride(from: 3, to: px.count, by: 4).contains { px[$0] < 250 }
        var grey = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            if hasAlpha { grey[i] = px[i * 4 + 3] }
            else {
                let l = 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
                grey[i] = UInt8(min(255, l.rounded()))
            }
        }
        return greyImage(grey, w, h)
    }

    /// The mask at exactly the image's size: an edge-preserving upsample guided by the image
    /// when it's much smaller (the AI masks' placement), a plain resample otherwise.
    public static func fit(_ mask: CGImage, to image: CGImage) -> CGImage {
        let W = image.width, H = image.height
        if mask.width == W && mask.height == H { return mask }
        let m = CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
        let sx = CGFloat(W) / CGFloat(mask.width), sy = CGFloat(H) / CGFloat(mask.height)
        let rect = CGRect(x: 0, y: 0, width: W, height: H)
        let out: CIImage
        if max(sx, sy) > 1.5 {
            let guide = CIImage(cgImage: image)
            out = guide.applyingFilter("CIEdgePreserveUpsampleFilter", parameters: [
                "inputSmallImage": m, "inputSpatialSigma": 3.0, "inputLumaSigma": 0.15,
            ])
        } else {
            out = m.clampedToExtent().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        return grey(out.cropped(to: rect))
    }

    static func greyImage(_ bytes: [UInt8], _ w: Int, _ h: Int) -> CGImage {
        CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// A grey CIImage (value in red, extent at the origin) as an 8-bit grey CGImage.
    static func grey(_ m: CIImage) -> CGImage {
        let rect = m.extent.integral
        let W = max(1, Int(rect.width)), H = max(1, Int(rect.height))
        var px = [UInt8](repeating: 0, count: W * H * 4)
        AIMasks.ctx.render(m, toBitmap: &px, rowBytes: W * 4, bounds: CGRect(x: rect.minX, y: rect.minY, width: CGFloat(W), height: CGFloat(H)),
                           format: .RGBA8, colorSpace: nil)
        var g = [UInt8](repeating: 0, count: W * H)
        for i in 0..<(W * H) { g[i] = px[i * 4] }
        return greyImage(g, W, H)
    }

    /// 8-bit grey pixels of an image, row 0 = top.
    public static func greyBytesOf(_ cg: CGImage) -> [UInt8] { cg.greyBytes() }

    static func blank(_ w: Int, _ h: Int) -> CGImage { greyImage([UInt8](repeating: 0, count: max(1, w * h)), max(1, w), max(1, h)) }

    /// A grey mask as the CIImage the renderers use (value in r, g and b; not colour managed).
    public static func ciImage(_ mask: CGImage) -> CIImage { CIImage(cgImage: mask, options: [.colorSpace: NSNull()]) }

    /// A CIImage (any extent) as an sRGB CGImage, at most `maxEdge` on the long side.
    public static func cgImage(_ image: CIImage, maxEdge: CGFloat) -> CGImage? {
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite else { return nil }
        let k = min(1, maxEdge / max(e.width, e.height))
        let small = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
        let r = CGRect(x: 0, y: 0, width: max(1, (e.width * k).rounded()), height: max(1, (e.height * k).rounded()))
        return AIMasks.ctx.createCGImage(small.cropped(to: r), from: r, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

// MARK: - Apple Vision

/// Apple Vision's foreground mask: today's Select Subject. Always available, works offline.
public struct VisionSubjectEngine: SubjectEngine {
    public let id = "vision"
    public let name = "Apple Vision"
    public let processing = SubjectProcessing.device
    public let maxInputEdge = 1536
    public init() {}

    /// An empty (black) mask when there's no subject.
    public func mask(for image: CGImage) async throws -> CGImage {
        guard let m = SubjectMasker.vision(image) else { return SubjectEngines.blank(image.width, image.height) }
        return SubjectEngines.grey(m)
    }
}

extension CGImage {
    /// 8-bit grey pixels, row 0 = top.
    func greyBytes() -> [UInt8] {
        var g = [UInt8](repeating: 0, count: width * height)
        let ctx = CGContext(data: &g, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return g
    }
}

// MARK: - Keys and the store

/// Identifies a photo and its geometry for Select Subject: stable across launches, so a subject
/// computed by a cloud or model engine can be kept on disk and found again.
public enum SubjectKey {
    /// `lens`: what of it moves the picture (Distortion; for a RAW, its profile switched off). The
    /// defaults add nothing, so subjects stored before it was part of the key are still found.
    public static func photo(url: URL, quarterTurns: Int, transform: TransformParams, lens: LensParams = LensParams()) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var d = Data(url.standardizedFileURL.path.utf8)
        d.append(Data("|\(quarterTurns)|".utf8))
        d.append((try? enc.encode(transform)) ?? Data())
        if lens.distortion != 0 { d.append(Data("|distortion \(lens.distortion)".utf8)) }
        if !lens.profile, PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()) { d.append(Data("|no lens profile".utf8)) }
        return "photo-" + SHA256.hash(data: d).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Subjects that a cloud or model engine computed, kept per photo key so renders (and later
/// launches, and the command-line tools) use them instead of Apple Vision.
public enum SubjectMaskStore {
    /// Where they live (tests point this at a temporary folder).
    public static var folder: URL {
        get { EngineScope.current?.subjectMasks ?? stored }
        set { stored = newValue }
    }
    nonisolated(unsafe) private static var stored: URL = DocumentPackage.supportDirectory.appendingPathComponent("SubjectMasks", isDirectory: true)

    static func files(_ key: String) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(key + "--") && $0.pathExtension == "png" }
    }

    /// The stored subject for `key` and the engine that made it.
    public static func load(_ key: String) -> (mask: CIImage, engine: String)? {
        guard !key.isEmpty, let f = files(key).first, let cg = CloudEngine.decode((try? Data(contentsOf: f)) ?? Data()) else { return nil }
        let engine = String(f.deletingPathExtension().lastPathComponent.dropFirst(key.count + 2))
        return (SubjectEngines.ciImage(SubjectEngines.greyImage(cg.greyBytes(), cg.width, cg.height)), engine)
    }

    /// Which engine made the stored subject for `key`, if there is one.
    public static func engine(for key: String) -> String? {
        guard !key.isEmpty, let f = files(key).first else { return nil }
        return String(f.deletingPathExtension().lastPathComponent.dropFirst(key.count + 2))
    }

    public static func save(_ mask: CGImage, key: String, engine: String) throws {
        guard !key.isEmpty else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        remove(key)
        try CloudEngine.png(mask).write(to: folder.appendingPathComponent("\(key)--\(engine).png"), options: .atomic)
    }

    public static func remove(_ key: String) {
        for f in files(key) { try? FileManager.default.removeItem(at: f) }
    }
}

extension SubjectMasker {
    /// Runs the chosen engine on `base` and makes its result the subject for `key`, so the
    /// synchronous renderers (and Select Background) use it. With `persist`, it's also kept on
    /// disk for later launches. A Vision-only plan computes nothing here (the renderers run
    /// Vision as before) and clears any stored subject so Vision's is used.
    /// Returns the engine that ran and a notice for the user, if any.
    @discardableResult
    public static func prepare(base: CIImage, key: String, choice: SubjectEngineChoice = .auto, persist: Bool = false,
                               maxEdge: CGFloat = 2048) async -> (engine: String, notice: String?) {
        let plan = SubjectEngines.plan(choice)
        if plan.isVisionOnly {
            if persist { SubjectMaskStore.remove(key) }
            forget(key)
            return (plan.primary.name, plan.note)
        }
        guard let cg = SubjectEngines.cgImage(base, maxEdge: maxEdge) else { return (plan.primary.name, plan.note) }
        let run = await SubjectEngines.run(cg, plan: plan)
        prime(key, SubjectEngines.ciImage(run.mask))
        if persist {
            if run.engineID == "vision" { SubjectMaskStore.remove(key) }
            else { try? SubjectMaskStore.save(run.mask, key: key, engine: run.engineID) }
        }
        return (run.engineName, run.notice)
    }
}
