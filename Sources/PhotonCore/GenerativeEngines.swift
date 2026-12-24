import CoreGraphics
import Foundation

// What Generative Fill, Generative Expand and Generate Image need from an engine beyond
// `InpaintEngine`: several results for one request, a picture from words alone, and where the
// picture area goes. Each is a protocol of its own, so an engine without it is as good as before.

/// An engine that gives different results for the same request.
public protocol VariedInpaintEngine: InpaintEngine {
    /// The most it's asked for at once.
    var maxVariations: Int { get }
    /// Up to `count` results, at least one.
    func inpaint(image: CGImage, mask: CGImage, prompt: String?, count: Int) async throws -> [CGImage]
}

/// An engine that draws a picture from words (Generate Image).
public protocol TextToImageEngine: Sendable {
    var id: String { get }
    var name: String { get }
    /// Up to `count` pictures, at least one, near the shape of `width`×`height` and at the engine's own size.
    func generate(prompt: String, width: Int, height: Int, count: Int) async throws -> [CGImage]
}

/// An engine that sends the picture somewhere.
public protocol RemoteEngine: Sendable {
    /// Where, as a sentence says it: "OpenAI", "your server (host)".
    var destination: String { get }
}

public enum GenerativeEngines {
    /// What Photoshop makes at a time.
    public static let usual = 3

    /// How many variations one Generate can ask `e` for. LaMa always gives the same answer, so one.
    public static func limit(_ e: InpaintEngine) -> Int {
        e is ContentAwareEngine ? 3 : max(1, (e as? VariedInpaintEngine)?.maxVariations ?? 1)
    }

    /// Where the picture area goes, or nil when it stays on this Mac.
    public static func destination(_ e: Any) -> String? { (e as? RemoteEngine)?.destination }

    /// The engines that take a prompt.
    public static func prompted(_ all: [InpaintEngine]) -> [InpaintEngine] { all.filter(\.acceptsPrompt) }

    /// The engines that make a picture from words.
    public static func drawing(from all: [InpaintEngine]) -> [TextToImageEngine] { all.compactMap { $0 as? TextToImageEngine } }

    /// Up to `count` results of `e`.
    static func run(_ e: InpaintEngine, image: CGImage, mask: CGImage, prompt: String?, count: Int) async throws -> [CGImage] {
        let n = min(max(1, count), limit(e))
        guard let v = e as? VariedInpaintEngine else { return [try await e.inpaint(image: image, mask: mask, prompt: prompt)] }
        let out = try await v.inpaint(image: image, mask: mask, prompt: prompt, count: n)
        guard !out.isEmpty else { throw InpaintError.badResult }
        return Array(out.prefix(n))
    }
}

// MARK: - The cloud engines

extension CloudEngine: VariedInpaintEngine, TextToImageEngine, RemoteEngine {
    public var maxVariations: Int { 4 }

    public var destination: String {
        switch provider {
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .fal: "fal.ai"
        case .custom: URL(string: provider.endpoint)?.host.map { "your server (\($0))" } ?? "your server"
        }
    }

    /// One request per result, side by side: for services that give one picture at a time. What
    /// came back is kept when another failed (it's paid for); the first reason when none did.
    static func several(_ n: Int, _ one: @escaping @Sendable () async throws -> CGImage) async throws -> [CGImage] {
        guard n > 1 else { return [try await one()] }
        return try await withThrowingTaskGroup(of: Swift.Result<CGImage, Error>.self) { g in
            for _ in 0..<n { g.addTask { do { return .success(try await one()) } catch { return .failure(error) } } }
            var out: [CGImage] = [], failure: Error?
            for try await r in g {
                switch r {
                case .success(let cg): out.append(cg)
                case .failure(let e): failure = failure ?? e
                }
            }
            try Task.checkCancellation()
            guard !out.isEmpty else { throw failure ?? InpaintError.badResult }
            return out
        }
    }

    // MARK: A picture from words

    /// OpenAI's model when none is named in Settings: its generations want one by name.
    static let openAIImageModel = "gpt-image-2.6-sunburst"
    /// fal's Settings model fills; pictures from words come from this one.
    static let falTextModel = "fal-ai/flux-pro/v1.1"

    public func generate(prompt: String, width: Int, height: Int, count: Int) async throws -> [CGImage] {
        let n = min(max(1, count), maxVariations)
        switch provider {
        case .openai: return try await openAIText(prompt, width, height, n)
        case .gemini: return try await Self.several(n) { try await geminiText(prompt, width, height) }
        case .fal: return try await falText(prompt, width, height, n)
        case .custom: return try await Self.several(n) { try await customText(prompt, width, height) }
        }
    }

    func openAIText(_ prompt: String, _ w: Int, _ h: Int, _ n: Int) async throws -> [CGImage] {
        guard let key = provider.key else { throw InpaintError.engine("Add your OpenAI API key in Settings.") }
        let model = provider.model.isEmpty ? Self.openAIImageModel : provider.model
        let free = model.contains("sunburst") || model.contains("flare")        // the ones that take any size
        let s = free ? Self.openAISize(width: w, height: h) : Self.closest([(1024, 1024), (1536, 1024), (1024, 1536)], to: w, h)
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "prompt": prompt, "n": n, "size": "\(s.0)x\(s.1)"] as [String: Any])
        req.timeoutInterval = 180
        return try await Self.openAIPictures(try await Self.json(req, service: "OpenAI"))
    }

    func geminiText(_ prompt: String, _ w: Int, _ h: Int) async throws -> CGImage {
        let r = Self.closest([(1, 1), (2, 3), (3, 2), (3, 4), (4, 3), (4, 5), (5, 4), (9, 16), (16, 9), (21, 9)], to: w, h)
        return try await geminiPicture(parts: [["text": prompt]], config: ["imageConfig": ["aspectRatio": "\(r.0):\(r.1)"]])
    }

    func falText(_ prompt: String, _ w: Int, _ h: Int, _ n: Int) async throws -> [CGImage] {
        let s = Self.size(width: w, height: h, area: 1024 * 1024, multiple: 32, longest: 1440, ratio: 4)
        return try await falPictures(model: Self.falTextModel, body: ["prompt": prompt, "image_size": ["width": s.0, "height": s.1], "num_images": n, "output_format": "png"])
    }

    func customText(_ prompt: String, _ w: Int, _ h: Int) async throws -> CGImage {
        try await customPicture(["prompt": prompt, "width": w, "height": h])
    }

    // MARK: Sizes

    /// The one of `list` nearest the shape of `w`×`h`.
    static func closest(_ list: [(Int, Int)], to w: Int, _ h: Int) -> (Int, Int) {
        let want = log(Double(max(w, 1)) / Double(max(h, 1)))
        return list.min { abs(log(Double($0.0) / Double($0.1)) - want) < abs(log(Double($1.0) / Double($1.1)) - want) }!
    }

    /// A size of about `area` px shaped like `w`×`h` (no longer than `ratio`:1), each side a
    /// `multiple` and at most `longest`.
    static func size(width w: Int, height h: Int, area: Double, multiple m: Int, longest: Int, ratio: Double) -> (Int, Int) {
        let a = min(max(Double(max(w, 1)) / Double(max(h, 1)), 1 / ratio), ratio)
        var x = (area * a).squareRoot(), y = (area / a).squareRoot()
        let k = min(1, Double(longest) / max(x, y))
        x *= k; y *= k
        let long = a >= 1
        // the long side rounded down and the short one up, so the shape never goes past the ratio
        func fit(_ v: Double, _ up: Bool) -> Int { min(longest, max(m, Int((up ? (v / Double(m)).rounded(.up) : (v / Double(m)).rounded(.down))) * m)) }
        return (fit(x, !long), fit(y, long))
    }

    /// A size OpenAI's current models take: sides in 16s, up to 3 : 1, and enough pixels.
    static func openAISize(width w: Int, height h: Int) -> (Int, Int) {
        size(width: w, height: h, area: 1024 * 1024, multiple: 16, longest: 3840, ratio: 3)
    }
}
