import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Select Subject in the cloud, with the user's own key. Only the image goes out (scaled down to
/// the service's size), to the service the user picked; the answer is a matte (or a cutout whose
/// alpha is one).
public struct CloudSubjectEngine: SubjectEngine {
    public let service: SubjectCloudService
    public var id: String { service.rawValue }
    public var name: String { service.label }
    public var processing: SubjectProcessing { .cloud }
    public var maxInputEdge: Int {
        switch service {
        case .fal: 2048          // BiRefNet v2 works at up to 2048² ("operating_resolution")
        case .replicate: 1024    // sent inline as a data URL, which Replicate keeps small
        case .leonardo: 2048
        case .custom: 2048
        }
    }

    public init(service: SubjectCloudService) { self.service = service }

    public func mask(for image: CGImage) async throws -> CGImage {
        switch service {
        case .fal: return try await fal(image)
        case .replicate: return try await replicate(image)
        case .leonardo: return try await leonardo(image)
        case .custom: return try await custom(image)
        }
    }

    // MARK: fal.ai

    /// The fal model id.
    public static let falEndpoint = "fal-ai/birefnet/v2"

    /// BiRefNet v2 through fal's queue: submit, poll the status URL it returns, fetch the result.
    /// `mask_only` asks for the matte itself; `output_mask` also returns it beside a cutout.
    func fal(_ image: CGImage) async throws -> CGImage {
        guard let key = service.key else { throw SubjectError.notConfigured("Add your fal key in Settings ▸ AI & Remove.") }
        let body: [String: Any] = [
            "image_url": "data:image/jpeg;base64," + Self.jpeg(image).base64EncodedString(),
            "model": SubjectSettings.falModel,
            "operating_resolution": max(image.width, image.height) > 1024 ? "2048x2048" : "1024x1024",
            "output_format": "png",
            "mask_only": true,
            "output_mask": true,
            "refine_foreground": false,
        ]
        let result = try await CloudEngine.falQueue(model: Self.falEndpoint, body: body, key: key, service: "fal")
        let file = (result["mask_image"] as? [String: Any]) ?? (result["image"] as? [String: Any])
        guard let url = file?["url"] as? String else { throw SubjectError.badResult("fal") }
        return try await Self.fetchImage(url, service: "fal")
    }

    // MARK: Replicate

    /// 851-labs/background-remover (transparent-background / InSPyReNet, MIT) by version:
    /// POST /v1/predictions with `Prefer: wait`, then poll `urls.get` until it's done.
    func replicate(_ image: CGImage) async throws -> CGImage {
        guard let key = service.key else { throw SubjectError.notConfigured("Add your Replicate API token in Settings ▸ AI & Remove.") }
        let body: [String: Any] = [
            "version": SubjectSettings.replicateVersion,
            "input": [
                "image": "data:image/jpeg;base64," + Self.jpeg(image, under: 250_000).base64EncodedString(),
                "format": "png", "background_type": "rgba", "threshold": 0,
            ] as [String: Any],
        ]
        var req = URLRequest(url: URL(string: "https://api.replicate.com/v1/predictions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("wait=60", forHTTPHeaderField: "Prefer")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 90
        var p = try await CloudEngine.json(req, service: "Replicate")
        for _ in 0..<180 {
            let status = (p["status"] as? String ?? "").lowercased()
            if status == "succeeded" { break }
            if ["failed", "canceled", "cancelled"].contains(status) {
                let why = (p["error"] as? String).map { ": \($0)" } ?? ""
                throw SubjectError.failed("Replicate couldn't finish (\(status)\(why)).")
            }
            guard let get = (p["urls"] as? [String: Any])?["get"] as? String, let u = URL(string: get) else { throw SubjectError.badResult("Replicate") }
            try await Task.sleep(for: .seconds(1))
            guard let r = CloudEngine.follow(u, domain: "replicate.com", authorization: "Bearer \(key)") else { throw SubjectError.badResult("Replicate") }
            p = try await CloudEngine.json(r, service: "Replicate")
        }
        let out = p["output"]
        guard let url = (out as? String) ?? (out as? [String])?.last ?? ((out as? [String: Any])?["url"] as? String) else {
            throw SubjectError.badResult("Replicate")
        }
        return try await Self.fetchImage(url, service: "Replicate")
    }

    // MARK: Leonardo.Ai (remove.bg)

    /// remove.bg's background removal, which moved to Leonardo.Ai on 1 December 2026: the
    /// synchronous generations endpoint with model "remove-bg" and `channels: alpha` (the matte).
    func leonardo(_ image: CGImage) async throws -> CGImage {
        guard let key = service.key else { throw SubjectError.notConfigured("Add your Leonardo.Ai API key in Settings ▸ AI & Remove.") }
        let body: [String: Any] = [
            "model": "remove-bg", "ephemeral": true, "base64": true,
            "parameters": [
                "size": "auto", "format": "png", "channels": "alpha",
                "guidances": ["image_reference": [["image": ["type": "BASE64", "data": Self.jpeg(image).base64EncodedString()]]]],
            ] as [String: Any],
        ]
        var req = URLRequest(url: URL(string: "https://cloud.leonardo.ai/api/rest/v2/generationssync")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 120
        let j = try await CloudEngine.json(req, service: "Leonardo.Ai")
        // errors can come back with status 200
        if let e = (j["errors"] as? [[String: Any]])?.first {
            let msg = e["message"] as? String ?? "unknown error"
            let code = (e["extensions"] as? [String: Any])?["code"] as? String
            let auth = code.map { $0.lowercased().contains("auth") || $0.lowercased().contains("access") } ?? false
            throw SubjectError.failed("Leonardo.Ai said: \(msg)\(auth ? " Check the API key in Settings." : "")")
        }
        let first = ((j["generateSync"] as? [String: Any])?["results"] as? [[String: Any]])?.first
        if let b64 = first?["dataB64"] as? String, let d = Data(base64Encoded: Self.stripDataURL(b64)), let cg = CloudEngine.decode(d) { return cg }
        if let u = first?["url"] as? String { return try await Self.fetchImage(u, service: "Leonardo.Ai") }
        throw SubjectError.badResult("Leonardo.Ai")
    }

    // MARK: Your own server

    /// POST {"image": base64 PNG} (with your bearer token, if set) → {"mask": base64 PNG},
    /// white = subject. A plain image as the reply works too.
    func custom(_ image: CGImage) async throws -> CGImage {
        guard let url = URL(string: SubjectSettings.customEndpoint), url.scheme?.hasPrefix("http") == true else {
            throw SubjectError.notConfigured("Set your Select Subject server's URL in Settings ▸ AI & Remove.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = service.key { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["image": CloudEngine.png(image).base64EncodedString()])
        req.timeoutInterval = 300
        let (data, response) = try await CloudHTTP.session.data(for: req)
        try CloudEngine.check(response, data, service: "Your server", sent: req)
        if let cg = CloudEngine.decode(data) { return cg }
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let b64 = (j["mask"] ?? j["image"]) as? String,
           let d = Data(base64Encoded: Self.stripDataURL(b64)), let cg = CloudEngine.decode(d) { return cg }
        throw SubjectError.badResult("Your server")
    }

    // MARK: Helpers

    /// An image from a URL or a data: URL. Result files live on the services' own file hosts;
    /// no key is sent there.
    static func fetchImage(_ s: String, service: String) async throws -> CGImage {
        let data: Data
        if s.hasPrefix("data:") {
            data = Data(base64Encoded: stripDataURL(s)) ?? Data()
        } else {
            guard let u = URL(string: s) else { throw SubjectError.badResult(service) }
            let (d, response) = try await CloudHTTP.session.data(from: u)
            try CloudEngine.check(response, d, service: service)
            data = d
        }
        guard let cg = CloudEngine.decode(data) else { throw SubjectError.badResult(service) }
        return cg
    }

    static func stripDataURL(_ s: String) -> String {
        guard s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") else { return s }
        return String(s[s.index(after: comma)...])
    }

    /// JPEG bytes; with `under`, shrinks the quality (then the size) until it fits.
    static func jpeg(_ cg: CGImage, quality: Double = 0.9, under limit: Int? = nil) -> Data {
        func encode(_ img: CGImage, _ q: Double) -> Data {
            let d = NSMutableData()
            let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
            CGImageDestinationFinalize(dest)
            return d as Data
        }
        var img = cg, q = quality
        var out = encode(img, q)
        guard let limit else { return out }
        while out.count > limit {
            if q > 0.55 { q -= 0.1 } else {
                let edge = Int(Double(max(img.width, img.height)) * 0.8)
                guard edge >= 256 else { break }
                img = SubjectEngines.scaled(img, maxEdge: edge)
            }
            out = encode(img, q)
        }
        return out
    }
}

extension CloudEngine {
    /// Runs a model through fal's queue: submit, poll its status URL, fetch the result JSON.
    static func falQueue(model: String, body: [String: Any], key: String, service: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://queue.fal.run/\(model)")!)
        req.httpMethod = "POST"
        req.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let submitted = try await json(req, service: service)
        guard let requestID = submitted["request_id"] as? String else { throw InpaintError.badResult }
        let statusURL = (submitted["status_url"] as? String).flatMap(URL.init) ?? URL(string: "https://queue.fal.run/\(model)/requests/\(requestID)/status")!
        let resultURL = (submitted["response_url"] as? String).flatMap(URL.init) ?? URL(string: "https://queue.fal.run/\(model)/requests/\(requestID)")!
        func get(_ u: URL) throws -> URLRequest {
            guard let r = follow(u, domain: "fal.run", authorization: "Key \(key)") else { throw InpaintError.badResult }
            return r
        }
        for _ in 0..<180 {
            let s = try await json(get(statusURL), service: service)
            let status = (s["status"] as? String ?? "").uppercased()
            if status == "COMPLETED" { break }
            if ["FAILED", "ERROR", "CANCELLED"].contains(status) {
                throw InpaintError.engine("\(service) couldn't finish (\(status.lowercased())).")
            }
            try await Task.sleep(for: .seconds(1))
        }
        return try await json(get(resultURL), service: service)
    }
}
