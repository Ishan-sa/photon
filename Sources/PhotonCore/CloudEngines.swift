import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

// MARK: - Keys

/// API keys live in the macOS Keychain (never in sidecars, settings files or the repo).
public enum KeychainStore {
    /// Tests point this at their own service so they never touch real keys.
    nonisolated(unsafe) public static var service = "com.ishansachdeva.photon.api-keys"
    nonisolated(unsafe) private static var memo: [String: String?] = [:]
    private static let lock = NSLock()

    public static func get(_ account: String) -> String? {
        if let keys = EngineScope.current?.keys { return keys[account] }
        let k = service + "/" + account
        lock.lock(); if let hit = memo[k] { lock.unlock(); return hit }; lock.unlock()
        let v = read(account)
        lock.lock(); memo[k] = .some(v); lock.unlock()
        return v
    }

    static func read(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func set(_ value: String?, for account: String) {
        if let keys = EngineScope.current?.keys { keys[account] = value?.isEmpty == false ? value : nil; return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        lock.lock(); memo[service + "/" + account] = .some(value?.isEmpty == false ? value : nil); lock.unlock()
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Providers

/// A cloud (or self-hosted) image-editing service. Each has a key and an editable model id,
/// because providers rename models often.
public enum CloudProvider: String, CaseIterable, Codable, Sendable {
    case openai, gemini, fal, custom

    /// The app's bundle id: its settings domain.
    public static let appDomain = "com.ishansachdeva.photon"
    /// Where the non-secret settings live. The command-line tools point this at the app's
    /// domain so they see the engines turned on in Settings.
    public static var store: UserDefaults {
        get { EngineScope.current?.store ?? stored }
        set { stored = newValue }
    }
    nonisolated(unsafe) private static var stored: UserDefaults = .standard
    /// Reads the app's settings from a helper tool (no-op inside the app itself).
    public static func useAppSettings() {
        if Bundle.main.bundleIdentifier != appDomain, let d = UserDefaults(suiteName: appDomain) { store = d }
    }

    public var label: String {
        switch self {
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .fal: "fal.ai (FLUX Fill)"
        case .custom: "Custom server"
        }
    }
    public var defaultModel: String {
        switch self {
        case .openai: ""          // blank = OpenAI picks its current default image model
        case .gemini: "gemini-2.5-flash-image"
        case .fal: "fal-ai/flux-pro/v1/fill"
        case .custom: ""
        }
    }
    /// What goes in the key field for this provider.
    public var keyHint: String {
        switch self {
        case .openai: "sk-…"
        case .gemini: "Google AI Studio API key"
        case .fal: "fal key"
        case .custom: "Optional bearer token"
        }
    }

    // settings (non-secret) live in UserDefaults
    public var model: String {
        get { CloudProvider.store.string(forKey: "cloud.\(rawValue).model").flatMap { $0.isEmpty ? nil : $0 } ?? defaultModel }
        nonmutating set { CloudProvider.store.set(newValue, forKey: "cloud.\(rawValue).model") }
    }
    public var enabled: Bool {
        get { CloudProvider.store.bool(forKey: "cloud.\(rawValue).enabled") }
        nonmutating set { CloudProvider.store.set(newValue, forKey: "cloud.\(rawValue).enabled") }
    }
    /// Custom server only: where to POST.
    public var endpoint: String {
        get { CloudProvider.store.string(forKey: "cloud.\(rawValue).endpoint") ?? "" }
        nonmutating set { CloudProvider.store.set(newValue, forKey: "cloud.\(rawValue).endpoint") }
    }
    public var key: String? {
        get { KeychainStore.get(rawValue) }
        nonmutating set { KeychainStore.set(newValue, for: rawValue) }
    }

    public var isConfigured: Bool {
        guard enabled else { return false }
        return self == .custom ? URL(string: endpoint)?.scheme?.hasPrefix("http") == true : (key?.isEmpty == false)
    }
}

public enum CloudEngines {
    /// Engines the user turned on and gave a key (or an endpoint).
    public static func configured() -> [InpaintEngine] {
        CloudProvider.allCases.filter(\.isConfigured).map { CloudEngine(provider: $0) }
    }
}

/// Session used for cloud calls (swappable in tests).
public enum CloudHTTP {
    public static var session: URLSession {
        get { EngineScope.current?.session ?? stored }
        set { stored = newValue }
    }
    nonisolated(unsafe) private static var stored: URLSession = .shared
}

/// Overrides for one task and everything it awaits (`EngineScope.$current.withValue`): the
/// settings, keys (in memory, never the Keychain), network session and model / subject folders
/// the AI engines use. Tests run in their own scope, so tests running in parallel never see each
/// other's settings or fake servers.
public struct EngineScope: @unchecked Sendable {
    /// Keys by account, instead of the Keychain.
    public final class Keys: @unchecked Sendable {
        private var values: [String: String] = [:]
        private let lock = NSLock()
        public init(_ values: [String: String] = [:]) { self.values = values }
        public subscript(account: String) -> String? {
            get { lock.withLock { values[account] } }
            set { lock.withLock { values[account] = newValue } }
        }
    }

    public var keys: Keys?
    public var store: UserDefaults?
    public var session: URLSession?
    public var subjectMasks: URL?
    public var models: URL?
    /// What Select Subject's `auto` means here (`SubjectSettings.sessionOverride` is ignored in a scope).
    public var subjectOverride: SubjectEngineChoice?
    /// Lens Blur's depth maps, and what estimates depth instead of the installed model.
    public var depthMaps: URL?
    public var depth: (any DepthEngine)?

    public init(keys: Keys? = Keys(), store: UserDefaults? = nil, session: URLSession? = nil, subjectMasks: URL? = nil, models: URL? = nil,
                subjectOverride: SubjectEngineChoice? = nil) {
        self.keys = keys; self.store = store; self.session = session; self.subjectMasks = subjectMasks; self.models = models
        self.subjectOverride = subjectOverride
    }

    @TaskLocal public static var current: EngineScope?
}

public struct CloudEngine: InpaintEngine {
    public let provider: CloudProvider
    public var id: String { "cloud-" + provider.rawValue }
    public var name: String { provider.label + (provider == .custom ? "" : " (cloud)") }
    public var acceptsPrompt: Bool { true }
    public var workingSize: Int { 1024 }
    public var needsExactSize: Bool { true }

    public init(provider: CloudProvider) { self.provider = provider }

    public func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
        // services want a square-ish image: pad to a square, run, then cut the area back out
        let side = max(image.width, image.height)
        let sqImage = Self.pad(image, to: side, fill: nil)
        let sqMask = Self.pad(mask, to: side, fill: 0)
        let text = (prompt?.isEmpty == false ? prompt! : "Remove the object in the masked area and fill it so it matches the surroundings naturally. Keep everything else unchanged.")
        let result: CGImage
        switch provider {
        case .openai: result = try await openAI(sqImage, sqMask, text)
        case .gemini: result = try await gemini(sqImage, sqMask, text)
        case .fal: result = try await fal(sqImage, sqMask, text)
        case .custom: result = try await custom(sqImage, sqMask, prompt)
        }
        // scale the result to the padded square, then crop the original area
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(result, in: CGRect(x: 0, y: CGFloat(image.height - side), width: CGFloat(side), height: CGFloat(side)))
        return ctx.makeImage()!
    }

    // MARK: Providers

    /// OpenAI Images edits: multipart, the mask is a PNG whose transparent pixels are the area to change.
    func openAI(_ image: CGImage, _ mask: CGImage, _ prompt: String) async throws -> CGImage {
        guard let key = provider.key else { throw InpaintError.engine("Add your OpenAI API key in Settings.") }
        var form = Multipart()
        if !provider.model.isEmpty { form.add("model", provider.model) }
        form.add("prompt", prompt)
        form.add("n", "1")
        form.add("size", "1024x1024")
        form.addFile("image[]", "image.png", "image/png", Self.png(Self.resized(image, 1024)))
        form.addFile("mask", "mask.png", "image/png", Self.png(Self.alphaMask(Self.resized(mask, 1024))))
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/images/edits")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        req.httpBody = form.finish()
        req.timeoutInterval = 180
        let json = try await Self.json(req, service: "OpenAI")
        let first = (json["data"] as? [[String: Any]])?.first
        if let b64 = first?["b64_json"] as? String, let data = Data(base64Encoded: b64), let cg = Self.decode(data) { return cg }
        // older image models answer with a link instead of the bytes
        if let s = first?["url"] as? String, let url = URL(string: s),
           let cg = Self.decode(try await CloudHTTP.session.data(from: url).0) { return cg }
        throw InpaintError.badResult
    }

    /// Gemini image editing: the photo plus a black/white mask and an instruction.
    func gemini(_ image: CGImage, _ mask: CGImage, _ prompt: String) async throws -> CGImage {
        guard let key = provider.key else { throw InpaintError.engine("Add your Gemini API key in Settings.") }
        let body: [String: Any] = [
            "contents": [["parts": [
                ["text": "\(prompt)\nThe second image is a mask: change only the area that is white in the mask. Return the full edited photo at the same framing."],
                ["inline_data": ["mime_type": "image/png", "data": Self.png(image).base64EncodedString()]],
                ["inline_data": ["mime_type": "image/png", "data": Self.png(mask).base64EncodedString()]],
            ]]],
            "generationConfig": ["responseModalities": ["TEXT", "IMAGE"]],
        ]
        let model = provider.model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? provider.model
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 180
        let json = try await Self.json(req, service: "Gemini")
        let parts = ((json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        for p in parts {
            let inline = (p["inline_data"] ?? p["inlineData"]) as? [String: Any]
            if let b64 = inline?["data"] as? String, let d = Data(base64Encoded: b64), let cg = Self.decode(d) { return cg }
        }
        let said = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
        throw InpaintError.engine(said.isEmpty ? "Gemini didn't return an image." : "Gemini didn't return an image: \(said)")
    }

    /// fal.ai FLUX Fill through fal's queue: submit, poll, fetch the image.
    func fal(_ image: CGImage, _ mask: CGImage, _ prompt: String) async throws -> CGImage {
        guard let key = provider.key else { throw InpaintError.engine("Add your fal key in Settings.") }
        let model = provider.model
        let body: [String: Any] = [
            "prompt": prompt,
            "image_url": "data:image/png;base64," + Self.png(image).base64EncodedString(),
            "mask_url": "data:image/png;base64," + Self.png(mask).base64EncodedString(),
            "output_format": "png",
        ]
        let result = try await Self.falQueue(model: model, body: body, key: key, service: "fal")
        guard let urlString = (result["images"] as? [[String: Any]])?.first?["url"] as? String, let url = URL(string: urlString) else {
            throw InpaintError.badResult
        }
        let data: Data
        if urlString.hasPrefix("data:"), let comma = urlString.firstIndex(of: ",") {
            data = Data(base64Encoded: String(urlString[urlString.index(after: comma)...])) ?? Data()
        } else {
            data = try await CloudHTTP.session.data(from: url).0
        }
        guard let cg = Self.decode(data) else { throw InpaintError.badResult }
        return cg
    }

    /// Your own server: POST JSON {image, mask, prompt} as base64 PNGs (white = fill);
    /// the reply is the image itself, or JSON with a base64 "image".
    func custom(_ image: CGImage, _ mask: CGImage, _ prompt: String?) async throws -> CGImage {
        guard let url = URL(string: provider.endpoint) else { throw InpaintError.engine("Set your server's URL in Settings.") }
        var body: [String: Any] = ["image": Self.png(image).base64EncodedString(), "mask": Self.png(mask).base64EncodedString()]
        if let prompt { body["prompt"] = prompt }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = provider.key, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 300
        let (data, response) = try await CloudHTTP.session.data(for: req)
        try Self.check(response, data, service: "Your server", sent: req)
        if let cg = Self.decode(data) { return cg }
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], var b64 = j["image"] as? String {
            if let comma = b64.firstIndex(of: ","), b64.hasPrefix("data:") { b64 = String(b64[b64.index(after: comma)...]) }
            if let d = Data(base64Encoded: b64), let cg = Self.decode(d) { return cg }
        }
        throw InpaintError.badResult
    }

    // MARK: Helpers

    /// The text without the keys `req` carried: a service (or your own server) may repeat the
    /// request in its error, and errors are shown, and returned to agents.
    static func redacted(_ text: String, _ req: URLRequest?) -> String {
        var out = text
        for h in ["Authorization", "x-goog-api-key"] {
            guard let v = req?.value(forHTTPHeaderField: h) else { continue }
            let key = v.split(separator: " ").last.map(String.init) ?? v        // without "Bearer" or "Key"
            if key.count >= 4 { out = out.replacingOccurrences(of: key, with: "•••") }
        }
        return out
    }

    /// A request for an address a service answered with. The key goes along only over HTTPS to the
    /// service's own hosts (`domain` or one under it): anywhere else it isn't theirs to have.
    static func follow(_ u: URL, domain: String, authorization: String) -> URLRequest? {
        guard u.scheme == "https", let h = u.host?.lowercased(), h == domain || h.hasSuffix("." + domain) else { return nil }
        var r = URLRequest(url: u)
        r.setValue(authorization, forHTTPHeaderField: "Authorization")
        return r
    }

    static func check(_ response: URLResponse, _ data: Data, service: String, sent: URLRequest? = nil) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            var msg = String(data: data.prefix(400), encoding: .utf8) ?? ""
            if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let e = j["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
                else if let m = j["detail"] as? String ?? j["message"] as? String { msg = m }
            }
            let hint = http.statusCode == 401 || http.statusCode == 403 ? " Check the API key in Settings." : ""
            throw InpaintError.engine("\(service) said \(http.statusCode): \(redacted(msg, sent))\(hint)")
        }
    }

    static func json(_ req: URLRequest, service: String) async throws -> [String: Any] {
        let (data, response) = try await CloudHTTP.session.data(for: req)
        try check(response, data, service: service, sent: req)
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw InpaintError.badResult }
        return j
    }

    static func png(_ cg: CGImage) -> Data {
        let d = NSMutableData()
        let dest = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return d as Data
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func resized(_ cg: CGImage, _ n: Int) -> CGImage {
        guard cg.width != n || cg.height != n else { return cg }
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        return ctx.makeImage()!
    }

    /// Pads to a `side`×`side` square at the top-left (image rows from the top), extending the
    /// edge pixels, or with a flat grey level for masks.
    static func pad(_ cg: CGImage, to side: Int, fill: CGFloat?) -> CGImage {
        guard cg.width != side || cg.height != side else { return cg }
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let r = CGRect(x: 0, y: CGFloat(side - cg.height), width: CGFloat(cg.width), height: CGFloat(cg.height))
        if let fill {
            ctx.setFillColor(gray: fill, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        } else {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))     // stretched copy as a soft backdrop
        }
        ctx.draw(cg, in: r)
        return ctx.makeImage()!
    }

    /// OpenAI's mask: transparent where the image should change (our mask is white there).
    static func alphaMask(_ mask: CGImage) -> CGImage {
        let w = mask.width, h = mask.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(mask, in: CGRect(x: 0, y: 0, width: w, height: h))
        for i in 0..<(w * h) {
            let fillHere = px[i * 4] > 127
            px[i * 4] = fillHere ? 0 : 255; px[i * 4 + 1] = fillHere ? 0 : 255; px[i * 4 + 2] = fillHere ? 0 : 255
            px[i * 4 + 3] = fillHere ? 0 : 255
        }
        let out = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return out.makeImage()!
    }
}

/// Minimal multipart/form-data builder.
struct Multipart {
    let boundary = "photon-\(UUID().uuidString)"
    var body = Data()
    var contentType: String { "multipart/form-data; boundary=\(boundary)" }
    mutating func add(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }
    mutating func addFile(_ name: String, _ filename: String, _ type: String, _ data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }
    mutating func finish() -> Data {
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }
}
