import CoreGraphics
import Foundation

// Photoshop's Generative Layer: what Generative Fill, Generative Expand and Generate Image make. It
// is a pixel layer whose pixels are one of several variations, each an embedded bitmap of the same
// size; the layer mask is the selection it was made with. Everything that works on pixel layers
// (moving, masks, blending, export) works on it as it is.

public struct GenerativeLayer: Codable, Equatable, Hashable, Sendable {
    /// Which command made it.
    public enum Kind: String, Codable, Sendable { case fill, expand, image }

    public struct Variation: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        /// Its pixels, in the package's assets.
        public var assetID: String
        /// What was asked for; nil = nothing (removed, or filled to match).
        public var prompt: String?
        /// The engine that made it (`InpaintEngine.id`).
        public var engine: String

        public init(assetID: String, prompt: String?, engine: String) { self.assetID = assetID; self.prompt = prompt; self.engine = engine }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            assetID = try c.decode(String.self, forKey: .assetID)
            id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
            prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
            engine = (try? c.decodeIfPresent(String.self, forKey: .engine)) ?? ""
        }
    }

    public var kind: Kind
    /// In the order they were made.
    public var variations: [Variation]

    public init(kind: Kind, variations: [Variation]) { self.kind = kind; self.variations = variations }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .fill
        variations = (try? c.decodeIfPresent(LossyArray<Variation>.self, forKey: .variations))?.values ?? []
    }

    /// The variations' bitmaps rewritten (another depth or profile), as the layer's own is.
    mutating func rewriteAssets(_ new: (String) throws -> String) rethrows {
        for i in variations.indices { variations[i].assetID = try new(variations[i].assetID) }
    }
}

extension DocLayer {
    /// Which variation the layer shows. Nil for any other layer, and for one whose pixels were
    /// replaced since (a filter, a merge): that's an ordinary pixel layer now.
    public var variationIndex: Int? {
        guard let g = generative, case .paint(let p) = content, let a = p.bitmapAssetID else { return nil }
        return g.variations.firstIndex { $0.assetID == a }
    }
    public var isGenerative: Bool { variationIndex != nil }
    /// The variation it shows.
    public var variation: GenerativeLayer.Variation? { variationIndex.flatMap { generative?.variations[$0] } }
}

public enum GenerativeError: Error, LocalizedError, Equatable {
    case noSelection, noEngine
    /// The document's colour mode.
    case mode(String)
    case noPrompt(String)
    case needsPrompt(String)
    case notGenerative(String)
    case bent(String)
    case lastVariation
    case noVariation(Int)

    public var errorDescription: String? {
        switch self {
        case .noSelection: "Make a selection first: Generative Fill works inside it."
        case .noEngine: "Choose what makes the picture first."
        case .mode(let m): "Generative tools work in RGB Color and Grayscale documents. This one is \(m): choose Image ▸ Mode ▸ RGB Color first."
        case .noPrompt(let e): "\(e) doesn't take a prompt. Leave it empty, or set up an engine that does in Settings ▸ AI & Remove."
        case .needsPrompt(let what): "\(what) needs a prompt: say what to make."
        case .notGenerative(let n): "“\(n)” isn't a Generative Layer."
        case .bent(let n): "“\(n)” is warped or distorted, so nothing new can be generated in its place. Rasterize it, or undo the warp."
        case .lastVariation: "A Generative Layer keeps one variation. To be rid of it, delete the layer."
        case .noVariation(let n): "There's no variation \(n)."
        }
    }
}

/// How Generative Fill, Expand and "generate more" are asked for.
public struct GenerativeRequest: Sendable {
    public var engine: any InpaintEngine
    /// Nil or empty: fill to match the surroundings.
    public var prompt: String?
    public var count: Int

    public init(engine: any InpaintEngine, prompt: String? = nil, count: Int = GenerativeEngines.usual) {
        let t = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.engine = engine; self.prompt = t?.isEmpty == false ? t : nil; self.count = max(1, count)
    }

    /// Refuses a prompt the engine would ignore.
    func check() throws { if prompt != nil, !engine.acceptsPrompt { throw GenerativeError.noPrompt(engine.name) } }
}
