import CoreImage
import Foundation

// The process an Image Unit runs in: `photon-cli unit-host <unit>` under macOS's sandbox. The request (a line of
// JSON, then pixels) comes in on standard input and the answer goes out the same way. Both are files that have no
// name any more, so neither side waits for the other and nothing is left behind.

/// Who runs a unit's code. A test and an automated run have a stand-in, so that nothing is started.
protocol ImageUnitRunner: Sendable {
    func describe(_ u: ImageUnit) throws -> ImageUnitHost.Described
    func render(_ u: ImageUnit, _ className: String, _ values: [String: Double], _ img: CIImage, _ ext: CGRect, scale: CGFloat) throws -> CIImage
}

struct ImageUnitProcess: ImageUnitRunner {
    func describe(_ u: ImageUnit) throws -> ImageUnitHost.Described { try ImageUnitHost.describe(u) }
    func render(_ u: ImageUnit, _ c: String, _ v: [String: Double], _ img: CIImage, _ ext: CGRect, scale: CGFloat) throws -> CIImage { try ImageUnitHost.render(u, c, v, img, ext, scale: scale) }
}

/// Turns the picture's colours round and starts nothing.
public struct ImageUnitStub: ImageUnitRunner {
    public init() {}
    func describe(_ u: ImageUnit) throws -> ImageUnitHost.Described {
        .init(filters: u.filters.map { .init(className: $0, name: "Stub " + $0, parameters: [PlugInParameter("radius", "Radius", 0, 20, 5, unit: "px")]) }, left: [])
    }
    func render(_ u: ImageUnit, _ c: String, _ v: [String: Double], _ img: CIImage, _ ext: CGRect, scale: CGFloat) throws -> CIImage { img.applyingFilter("CIColorInvert").cropped(to: ext) }
}

public enum ImageUnitHost {
    struct Filter: Codable { var className: String; var name: String; var parameters: [PlugInParameter] }
    struct Described: Codable { var filters: [Filter] = []; var left: [String] = [] }
    private struct Request: Codable {
        var className: String?
        var values: [String: Double] = [:]
        var width = 0, height = 0
        var scale = 1.0
    }
    private struct Answer: Codable { var problem: String?; var described: Described?; var pixels = 0 }

    public static let command = "unit-host"
    static let describeSeconds = 30.0, renderSeconds = 30.0

    /// photon-cli, which is beside Photon (and is itself on the command line).
    static let tool: URL? = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("photon-cli")

    // MARK: Photon's side

    /// The path as the sandbox sees it (Foundation's own answer leaves out “/private”).
    static func real(_ u: URL) -> String { realpath(u.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? u.path }

    /// What the unit's process may do: compute. It can't write, reach the network, start a program, use the clipboard
    /// or Keychain, or read the person's folders, apart from the unit itself.
    static func profile(unit: URL, tool: URL) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write-data (literal "/dev/null"))
        (deny appleevent-send)
        (deny process-fork)
        (deny process-exec*)
        (allow process-exec (literal \(q(real(tool)))))
        (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.pasteboard.1") (global-name "com.apple.coreservices.launchservicesd"))
        (deny file-read-data (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders"))
        (allow file-read-data (subpath \(q(real(unit)))) (literal \(q(real(tool)))))
        """
    }

    private static func nameless(_ d: Data? = nil) throws -> FileHandle {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-unit-\(UUID().uuidString)")
        let fd = open(u.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PlugInError("there's no room for its picture.") }
        unlink(u.path)
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if let d { try h.write(contentsOf: d); try h.seek(toOffset: 0) }
        return h
    }

    private static func ask(_ u: URL, _ r: Request, pixels: Data = Data(), seconds: Double) throws -> (Answer, Data) {
        guard let tool, FileManager.default.isExecutableFile(atPath: tool.path) else { throw PlugInError("photon-cli, which runs Image Units for Photon, isn't beside it.") }
        var head = try JSONEncoder().encode(r); head.append(10); head.append(pixels)
        let input = try nameless(head), output = try nameless()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", profile(unit: u, tool: tool), real(tool), command, real(u)]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "TMPDIR": "/var/empty"]       // (nothing of Photon's own, such as a key)
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { throw PlugInError("its process couldn't be started.") }
        guard done.wait(timeout: .now() + seconds) == .success else {
            kill(p.processIdentifier, SIGKILL)
            throw PlugInError("it took more than \(Int(seconds)) seconds, so it was stopped.")
        }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else { throw PlugInError("it crashed.") }
        try output.seek(toOffset: 0)
        let all = try output.readToEnd() ?? Data()
        guard let nl = all.firstIndex(of: 10), let a = try? JSONDecoder().decode(Answer.self, from: all[..<nl]) else { throw PlugInError("it gave no answer.") }
        if let why = a.problem { throw PlugInError(why) }
        return (a, Data(all[(nl + 1)...]))
    }

    static func describe(_ u: ImageUnit) throws -> Described {
        guard let d = try ask(u.url, Request(), seconds: describeSeconds).0.described else { throw PlugInError("it gave no answer.") }
        return d
    }

    /// The filter over the picture: rendered here, filtered there. Lengths are in px at 100%.
    static func render(_ u: ImageUnit, _ className: String, _ values: [String: Double], _ img: CIImage, _ ext: CGRect, scale: CGFloat) throws -> CIImage {
        let w = Int(ext.width.rounded()), h = Int(ext.height.rounded())
        guard w > 0, h > 0, w * h <= 200_000_000 else { throw PlugInError("the layer is too big for it.") }
        var px = Data(count: w * h * 8)
        px.withUnsafeMutableBytes { DocumentRenderer.context.render(img, toBitmap: $0.baseAddress!, rowBytes: w * 8, bounds: ext, format: .RGBAh, colorSpace: nil) }
        let (_, out) = try ask(u.url, Request(className: className, values: values, width: w, height: h, scale: Double(scale)), pixels: px, seconds: renderSeconds)
        guard out.count == w * h * 8 else { throw PlugInError("it gave no picture.") }
        return CIImage(bitmapData: clean(out), bytesPerRow: w * 8, size: CGSize(width: w, height: h), format: .RGBAh, colorSpace: nil).transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
    }

    /// Numbers a picture can have: nothing below 0, over its opacity, or not a number.
    static func clean(_ d: Data) -> Data {
        var d = d
        d.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Float16.self)
            DispatchQueue.concurrentPerform(iterations: 8) { part in
                let n = p.count / 4
                for i in (n * part / 8)..<(n * (part + 1) / 8) {
                    let a = p[i * 4 + 3], al: Float16 = a > 0 ? Swift.min(a, 1) : 0
                    p[i * 4 + 3] = al
                    for c in 0..<3 { let v = p[i * 4 + c]; p[i * 4 + c] = v > 0 ? Swift.min(v, al) : 0 }
                }
            }
        }
        return d
    }

    // MARK: The unit's side (photon-cli)

    /// `photon-cli unit-host <unit>`: loads the unit, answers one request and ends.
    public static func serve(_ args: [String]) -> Int32 {
        // the unit may print; its words mustn't end up in the answer
        let out = dup(1); dup2(2, 1)
        let input = FileHandle.standardInput.readDataToEndOfFile()
        func answer(_ a: Answer, _ px: Data = Data()) -> Int32 {
            var d = (try? JSONEncoder().encode(a)) ?? Data("{}".utf8); d.append(10); d.append(px)
            return (try? FileHandle(fileDescriptor: out).write(contentsOf: d)) == nil ? 1 : 0
        }
        guard args.count == 1, let nl = input.firstIndex(of: 10), let r = try? JSONDecoder().decode(Request.self, from: input[..<nl]) else { return 2 }
        let url = URL(fileURLWithPath: args[0], isDirectory: true)
        guard let b = Bundle(url: url) else { return answer(Answer(problem: "it isn't a bundle.")) }
        // (the bundle first, for the reason when macOS refuses it)
        do { try b.loadAndReturnError() } catch { return answer(Answer(problem: why(error as NSError))) }
        CIPlugIn.load(url, allowExecutableCode: true)
        let classes = (b.object(forInfoDictionaryKey: "CIPlugInFilterList") as? [String: Any])?.keys.sorted() ?? []
        guard let c = r.className else {
            var d = Described()
            for c in classes {
                guard let f = CIFilter(name: c) else { d.left.append("\(c): macOS made no filter of it."); continue }
                if let why = refusal(f) { d.left.append("\(c): \(why)"); continue }
                d.filters.append(Filter(className: c, name: f.attributes[kCIAttributeFilterDisplayName] as? String ?? c, parameters: inputs(f).map(\.parameter)))
            }
            return answer(Answer(described: d))
        }
        let w = r.width, h = r.height, px = input[(nl + 1)...]
        guard classes.contains(c), let f = CIFilter(name: c), w > 0, h > 0, px.count == w * h * 8 else { return answer(Answer(problem: "macOS made no filter of it.")) }
        let img = CIImage(bitmapData: Data(px), bytesPerRow: w * 8, size: CGSize(width: w, height: h), format: .RGBAh, colorSpace: nil)
        f.setDefaults()
        for k in f.inputKeys where kind(f, k) == kCIAttributeTypePosition { f.setValue(CIVector(x: CGFloat(w) / 2, y: CGFloat(h) / 2), forKey: k) }
        for i in inputs(f) {
            var v = r.values[i.parameter.key] ?? i.parameter.defaultValue
            if i.kind == kCIAttributeTypeAngle { v = v * .pi / 180 }
            if i.kind == kCIAttributeTypeDistance { v *= r.scale }
            f.setValue(NSNumber(value: v), forKey: i.input)
        }
        f.setValue(img, forKey: kCIInputImageKey)
        guard let o = f.outputImage else { return answer(Answer(problem: "it gave no picture.")) }
        var data = Data(count: w * h * 8)
        data.withUnsafeMutableBytes { CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false]).render(o, toBitmap: $0.baseAddress!, rowBytes: w * 8, bounds: img.extent, format: .RGBAh, colorSpace: nil) }
        return answer(Answer(pixels: w * h), data)
    }

    private static func why(_ e: NSError) -> String {
        let all = e.localizedDescription + " " + e.userInfo.values.map { "\($0)" }.joined(separator: " ")
        if all.contains("code signature") || all.contains("Team ID") { return "macOS doesn't let this copy of Photon load it. A copy signed for distribution only loads programs signed by its own maker or by Apple." }
        if e.code == NSExecutableArchitectureMismatchError || all.contains("architecture") { return "it was made for another kind of Mac processor." }
        return "macOS can't load it."
    }

    private static func attributes(_ f: CIFilter, _ k: String) -> [String: Any] { f.attributes[k] as? [String: Any] ?? [:] }
    private static func kind(_ f: CIFilter, _ k: String) -> String { attributes(f, k)[kCIAttributeType] as? String ?? "" }

    private static func refusal(_ f: CIFilter) -> String? {
        guard f.inputKeys.contains(kCIInputImageKey) else { return "it makes a picture instead of changing one." }
        let more = f.inputKeys.contains { $0 != kCIInputImageKey && ["CIImage", "CISampler"].contains(attributes(f, $0)[kCIAttributeClass] as? String ?? "") }
        return more ? "it needs a second picture." : nil
    }

    /// The numbers a filter can be given. Its colors, and places other than the middle, keep the unit's own values.
    private static func inputs(_ f: CIFilter) -> [(input: String, kind: String, parameter: PlugInParameter)] {
        var used = Set<String>()
        return f.inputKeys.compactMap { k in
            let a = attributes(f, k), t = a[kCIAttributeType] as? String ?? ""
            guard (a[kCIAttributeClass] as? String) == "NSNumber" else { return nil }
            func n(_ keys: String...) -> Double? { keys.lazy.compactMap { (a[$0] as? NSNumber)?.doubleValue }.first { $0.isFinite && abs($0) <= 1e6 } }
            let turn = t == kCIAttributeTypeAngle ? 180 / Double.pi : 1
            let def = (n(kCIAttributeDefault) ?? 0) * turn, lo = (n(kCIAttributeSliderMin, kCIAttributeMin) ?? min(0, def / turn)) * turn
            var hi = (n(kCIAttributeSliderMax, kCIAttributeMax) ?? max(1, abs(def / turn) * 4)) * turn
            if hi <= lo { hi = lo + 1 }
            var key = String((k.hasPrefix("input") ? String(k.dropFirst(5)) : k).lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(24))
            if key.first?.isLetter != true { key = "v" + key }
            if PlugInSource.isTaken(key) || PlugInParameter.filterKeys.contains(key) { key += "value" }
            guard used.insert(key).inserted else { return nil }
            let shown = a[kCIAttributeDisplayName] as? String ?? "", label = PlugInManifest.isPlain(shown, 1...60) ? shown : key.capitalized
            if t == kCIAttributeTypeBoolean { return (k, t, PlugInParameter(key, label, 0, 1, def >= 0.5 ? 1 : 0, toggle: true)) }
            let whole = t == kCIAttributeTypeInteger || t == kCIAttributeTypeCount
            let p = PlugInParameter(key, label, lo, hi, min(max(def, lo), hi), unit: t == kCIAttributeTypeAngle ? "°" : t == kCIAttributeTypeDistance ? "px" : nil, decimals: whole ? 0 : hi - lo <= 20 ? 2 : 1)
            return p.problem == nil ? (k, t, p) : nil
        }
    }
}
