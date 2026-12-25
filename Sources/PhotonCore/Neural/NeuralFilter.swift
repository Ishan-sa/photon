import CoreGraphics
import Foundation

// Filter ▸ Neural Filters…: Photoshop's workspace, with the filters this Mac can do itself: by what macOS sees in
// a picture (faces, skin, the subject), by a picture's own colours, and by the models a person has installed for
// Enhance and Lens Blur. The others are listed with the model they would need, and can't be run. Nothing here
// sends a picture anywhere.
//
// A filter is a kind and its settings. NeuralEngine.swift runs them on pixels, NeuralOutput.swift puts what comes
// out into the document.

/// The filters of the workspace, in the order and groups Photoshop lists them.
public enum NeuralKind: String, Codable, CaseIterable, Hashable, Sendable {
    case skinSmoothing = "skin-smoothing", smartPortrait = "smart-portrait", makeupTransfer = "makeup-transfer"
    case landscapeMixer = "landscape-mixer", styleTransfer = "style-transfer"
    case harmonization, colorTransfer = "color-transfer", colorize
    case superZoom = "super-zoom", depthBlur = "depth-blur"
    case jpegArtifacts = "jpeg-artifacts-removal", photoRestoration = "photo-restoration"

    public var label: String {
        switch self {
        case .skinSmoothing: "Skin Smoothing"
        case .smartPortrait: "Smart Portrait"
        case .makeupTransfer: "Makeup Transfer"
        case .landscapeMixer: "Landscape Mixer"
        case .styleTransfer: "Style Transfer"
        case .harmonization: "Harmonization"
        case .colorTransfer: "Color Transfer"
        case .colorize: "Colorize"
        case .superZoom: "Super Zoom"
        case .depthBlur: "Depth Blur"
        case .jpegArtifacts: "JPEG Artifacts Removal"
        case .photoRestoration: "Photo Restoration"
        }
    }

    public var group: String {
        switch self {
        case .skinSmoothing, .smartPortrait, .makeupTransfer: "Portraits"
        case .landscapeMixer, .styleTransfer: "Creative"
        case .harmonization, .colorTransfer, .colorize: "Color"
        case .superZoom, .depthBlur: "Photography"
        case .jpegArtifacts, .photoRestoration: "Restoration"
        }
    }

    /// Photon has no engine for it: it waits for a model.
    public var isWaiting: Bool { [.smartPortrait, .makeupTransfer, .landscapeMixer, .styleTransfer, .colorize].contains(self) }

    /// What Photon does, in a line: where it isn't a network, that's said.
    public var about: String {
        switch self {
        case .skinSmoothing: "Evens out the skin of the faces macOS finds, and leaves eyes, brows, lips and hair alone."
        case .harmonization: "Moves the layer's tones and colors towards a reference layer's, measured from both. It works by their statistics, not by a network, and adds no shadows."
        case .colorTransfer: "Gives the layer another picture's colors, by their statistics."
        case .superZoom: "Enlarges with Enhance's Super Resolution model."
        case .depthBlur: "Blurs by distance, with Lens Blur's depth model."
        case .jpegArtifacts: "Takes out JPEG's blocks and rings with Enhance's Denoise model."
        case .photoRestoration: "Brings back faded tones, fills thin scratches and specks, and takes out grain with Enhance's Denoise model."
        case .smartPortrait: "Changes a face's expression, age, gaze and light."
        case .makeupTransfer: "Puts one face's makeup on another."
        case .landscapeMixer: "Changes a landscape's season, time of day and surroundings."
        case .styleTransfer: "Repaints a picture in the style of another."
        case .colorize: "Gives a black-and-white picture colors."
        }
    }

    /// Needs colours, so not in a Grayscale document.
    public var needsColor: Bool { [.harmonization, .colorTransfer, .colorize, .makeupTransfer, .landscapeMixer, .styleTransfer].contains(self) }
    /// Its reference is another picture or layer.
    public var takesReference: Bool { self == .harmonization || self == .colorTransfer }
    /// It works on what is around each pixel, at 100% only: a small copy wouldn't show what it does.
    public var worksOnDetail: Bool { [.jpegArtifacts, .photoRestoration, .superZoom].contains(self) }

    public var params: [SmartFilterParam] {
        typealias P = SmartFilterParam
        switch self {
        case .skinSmoothing:
            return [P("blur", "Blur", 0, 100, 50), P("smoothness", "Smoothness", -50, 50, 0)]
        case .harmonization:
            return [P("strength", "Strength", 0, 100, 50),
                    P("cyanred", "Cyan / Red", -50, 50, 0), P("magentagreen", "Magenta / Green", -50, 50, 0), P("yellowblue", "Yellow / Blue", -50, 50, 0),
                    P("saturation", "Saturation", -50, 50, 0), P("brightness", "Brightness", -50, 50, 0)]
        case .colorTransfer:
            return [P("luminance", "Preserve Luminance", 0, 1, 1, toggle: true),
                    P("strength", "Color Strength", 0, 100, 100), P("saturation", "Saturation", -50, 50, 0), P("brightness", "Brightness", -50, 50, 0)]
        case .superZoom:
            return [P("zoom", "Zoom", 1, 8, 2, unit: "x", decimals: 1),
                    P("centerx", "Center X", 0, 100, 50, unit: "%"), P("centery", "Center Y", 0, 100, 50, unit: "%"),
                    P("jpeg", "Remove JPEG Artifacts", 0, 1, 0, toggle: true),
                    P("noise", "Noise Reduction", 0, 100, 0), P("sharpen", "Sharpen", 0, 100, 0)]
        case .depthBlur:
            return [P("strength", "Blur Strength", 0, 100, 50), P("subject", "Focus Subject", 0, 1, 1, toggle: true),
                    P("distance", "Focal Distance", 0, 100, 50), P("range", "Focal Range", 0, 100, 50),
                    P("haze", "Haze", 0, 100, 0), P("depthmap", "Output Depth Map Only", 0, 1, 0, toggle: true)]
        case .jpegArtifacts:
            return [P("strength", "Strength", 0, 2, 1, choices: ["Low", "Medium", "High"])]
        case .photoRestoration:
            return [P("enhancement", "Photo Enhancement", 0, 100, 50), P("scratches", "Scratch Reduction", 0, 100, 0),
                    P("noise", "Noise Reduction", 0, 100, 0), P("colornoise", "Color Noise Reduction", 0, 100, 0)]
        default: return []
        }
    }
    public func param(_ key: String) -> SmartFilterParam? { params.first { $0.key == key } }

    /// By its name in any spelling: “Skin Smoothing”, skin-smoothing, jpeg.
    public static func named(_ s: String) -> NeuralKind? {
        let k = s.lowercased().filter { $0.isLetter }
        let short: [String: NeuralKind] = ["jpeg": .jpegArtifacts, "jpegartifacts": .jpegArtifacts, "restoration": .photoRestoration, "harmonize": .harmonization, "colourtransfer": .colorTransfer, "skin": .skinSmoothing]
        return allCases.first { $0.rawValue.filter(\.isLetter) == k } ?? short[k]
    }
}

/// A model a filter needs: what it is, who made it and what it may be used for.
public struct NeuralModel: Equatable, Sendable {
    public let name: String, source: String, license: String, size: String
    /// How to get it into Photon; nil when Photon can't use it yet.
    public let install: String?

    public static let scunet = NeuralModel(name: "SCUNet (scunet_color_real_psnr)", source: "github.com/cszn/SCUNet", license: "Apache-2.0", size: "38 MB installed", install: EnhanceModels.installHint)
    public static let swinIR = NeuralModel(name: "SwinIR-S ×2 (lightweight)", source: "github.com/JingyunLiang/SwinIR", license: "Apache-2.0", size: "4 MB installed", install: EnhanceModels.installHint)
    public static let depth = NeuralModel(name: "Depth Anything V2 Small", source: "huggingface.co/apple/coreml-depth-anything-v2-small", license: "Apache-2.0", size: DepthModel.downloadSize, install: DepthModel.installHint)

    /// What the filters without an engine would need. Not in Photon: named so that a person can judge.
    public static func wanted(for k: NeuralKind) -> NeuralModel? {
        switch k {
        case .smartPortrait: NeuralModel(name: "LivePortrait", source: "github.com/KlingTeam/LivePortrait", license: "MIT; the face detector it comes with (InsightFace) is for non-commercial research only", size: "about 500 MB", install: nil)
        case .makeupTransfer: NeuralModel(name: "PSGAN", source: "github.com/wtjiang98/PSGAN", license: "MIT; trained on pictures collected for research", size: "about 50 MB", install: nil)
        case .landscapeMixer: NeuralModel(name: "Stable Diffusion 1.5 (image to image)", source: "huggingface.co/stable-diffusion-v1-5/stable-diffusion-v1-5", license: "CreativeML Open RAIL-M", size: "about 2 GB", install: nil)
        case .styleTransfer: NeuralModel(name: "Fast Neural Style", source: "github.com/pytorch/examples (fast_neural_style)", license: "BSD-3-Clause", size: "about 7 MB for each style", install: nil)
        case .colorize: NeuralModel(name: "DDColor (tiny)", source: "github.com/piddnad/DDColor", license: "Apache-2.0", size: "about 220 MB", install: nil)
        default: nil
        }
    }

    public var text: String { "\(name), from \(source), \(license), \(size)" }
}

/// Where Harmonization's and Color Transfer's colours come from.
public struct NeuralReference: Codable, Equatable, Hashable, Sendable {
    /// The file's or the layer's name.
    public var name: String
    public var statistics: ColorStatistics
    public init(name: String, statistics: ColorStatistics) { self.name = name; self.statistics = statistics }
}

/// One filter that is on, with its settings.
public struct NeuralFilter: Codable, Equatable, Hashable, Sendable {
    public var kind: NeuralKind
    public var values: [String: Double]
    public var reference: NeuralReference?

    public init(_ kind: NeuralKind, _ values: [String: Double] = [:], reference: NeuralReference? = nil) {
        self.kind = kind; self.reference = reference
        self.values = Dictionary(kind.params.map { ($0.key, $0.clamp(values[$0.key] ?? $0.defaultValue)) }) { a, _ in a }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(NeuralKind.self, forKey: .kind), (try? c.decodeIfPresent([String: Double].self, forKey: .values)) ?? [:],
                  reference: (try? c.decodeIfPresent(NeuralReference.self, forKey: .reference)) ?? nil)
    }

    public subscript(_ key: String) -> Double {
        get { kind.param(key).map { $0.clamp(values[key] ?? $0.defaultValue) } ?? 0 }
        set { if let p = kind.param(key) { values[key] = p.clamp(newValue) } }
    }
    func on(_ key: String) -> Bool { self[key] >= 0.5 }

    /// “Blur: 50, Smoothness: 0”.
    public var summary: String {
        ((reference.map { ["Reference: \($0.name)"] } ?? []) + kind.params.map { "\($0.label): \($0.format(self[$0.key]))" }).joined(separator: ", ")
    }

    /// The models these settings need.
    public var models: [NeuralModel] {
        switch kind {
        case .superZoom: (self["zoom"] > 1 ? [.swinIR] : []) + (on("jpeg") || self["noise"] > 0 ? [.scunet] : [])
        case .depthBlur: [.depth]
        case .jpegArtifacts: [.scunet]
        case .photoRestoration: self["noise"] > 0 ? [.scunet] : []
        default: NeuralModel.wanted(for: kind).map { [$0] } ?? []
        }
    }
}

public enum NeuralError: LocalizedError, Equatable {
    case waiting(NeuralKind)
    case needs(NeuralKind, NeuralModel)
    case noReference(NeuralKind)
    case noFaces
    case mode
    case tooBig(String)
    case alone(NeuralKind)
    case nothingOn
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .waiting(let k): "\(k.label) needs a model that Photon doesn't have yet: \(NeuralModel.wanted(for: k)?.text ?? "")."
        case .needs(let k, let m): "\(k.label) needs \(m.text), which isn't installed. \(m.install ?? "")"
        case .noReference(let k): "\(k.label) needs a reference: a layer of this document or a picture file."
        case .noFaces: "macOS found no face with skin on this layer, so there's nothing to smooth."
        case .mode: "Neural Filters work in RGB and Grayscale documents. Change this one's mode in Image ▸ Mode first."
        case .tooBig(let s): s
        case .alone(let k): "\(k.label) can't be combined with other filters: turn them off, or run it on its own."
        case .nothingOn: "Turn on a filter first."
        case .failed(let s): s
        }
    }
}
