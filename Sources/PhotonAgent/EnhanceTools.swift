import Foundation
import PhotonCore

/// Lightroom's Photo ▸ Enhance… for agents: Denoise, Raw Details and Super Resolution make a new
/// photo beside the original (a linear DNG for RAWs, a 16-bit TIFF for Super Resolution on other
/// photos) that keeps the original's settings, rating and keywords, optionally stacked with it.
///
///     photon-cli enhance a.ARW --denoise 50 --super-resolution --stack
///     photon-cli enhance a.ARW --raw-details
///     photon-cli enhance a.jpg --super-resolution
///     photon-cli install-enhance-models ~/Downloads/enhance-models     (converted .mlpackage files)
enum EnhanceTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_enhance", command: "enhance",
             summary: "Lightroom's Photo ▸ Enhance… (⌃⌥I) on a photo: denoise (Amount 0–100, Lightroom's default 50; RAW only, includes Raw Details), raw_details (RAW only: Apple's demosaic with no noise reduction or sharpening, as a linear DNG), super_resolution (2× width and height; any photo). With none named, Denoise at 50. Writes “<name>-Enhanced-NR.dng” (-RD, -SR, -NR-SR; a JPEG/TIFF's Super Resolution is a 16-bit .tif) beside the original, with the original's develop settings (Denoise sets manual Noise Reduction to 0), rating, label and keywords; stack groups it with the original, the new photo on top. Needs the models (photon_install_enhance_models) for Denoise and Super Resolution. Returns the new file, its size and the time taken.",
             properties: [
                "photo": prop("string", "Path to a photo, or a virtual copy's id (its settings are carried over)."),
                "denoise": prop("number", "Denoise with this Amount (0–100)."),
                "raw_details": prop("boolean", "Raw Details (implied by denoise)."),
                "super_resolution": prop("boolean", "Super Resolution: 2× each side."),
                "stack": prop("boolean", "Stack the new photo with the original (Create Stack)."),
                "out": prop("string", "Write here instead of beside the original (the name Lightroom would use is the default)."),
             ],
             required: ["photo"], positionals: ["photo"], aliases: ["sr": "super_resolution", "rd": "raw_details"], run: enhance),
        Tool(name: "photon_install_enhance_models", command: "install-enhance-models",
             summary: "Enhance's on-device models: with a path (a folder of converted .mlpackage files, or one package), compiles and installs them into Photon's Models folder (a name with SCUNet/denoise is Denoise's, SwinIR/super/x2 Super Resolution's). Without one, says what's installed and how to get the models: scripts/enhance-models/install.sh downloads SCUNet (Apache-2.0) and SwinIR-S ×2 (Apache-2.0) from their authors' GitHub releases, converts them to Core ML and installs them.",
             properties: ["path": prop("string", "A folder of .mlpackage files, or one .mlpackage / .mlmodel."),
                          "kind": prop("string", "With a single package: which model it is.", ["enum": ["denoise", "super-resolution"]])],
             required: [], positionals: ["path"], aliases: [:], run: install),
    ]

    static func status() -> JSON {
        .array(EnhanceModelKind.allCases.map { k in
            .object(["model": .string(k == .denoise ? "denoise" : "super-resolution"), "installed": .bool(EnhanceModels.isInstalled(k)),
                     "path": .string(EnhanceModels.compiled(k).path), "default": .string(k.defaultModel)])
        })
    }

    static func install(_ a: Arguments) async throws -> ToolOutput {
        guard let p = try a.optString("path") else {
            return ToolOutput(["models": status(), "howToInstall": .string(EnhanceModels.installHint)])
        }
        let url = Operations.path(p)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw AgentError.notFound("No file at \(url.path).") }
        var done: [EnhanceModelKind] = []
        if isDir.boolValue && !["mlpackage", "mlmodelc"].contains(url.pathExtension.lowercased()) {
            done = try await EnhanceModels.install(folder: url)
        } else {
            let k: EnhanceModelKind
            switch try a.optString("kind") {
            case "denoise": k = .denoise
            case "super-resolution", "super_resolution", "sr": k = .superResolution
            case nil:
                guard let g = EnhanceModels.kind(forFileNamed: url.lastPathComponent) else {
                    throw AgentError.badArgument("Say which model this is: --kind denoise or --kind super-resolution.")
                }
                k = g
            case let s?: throw AgentError.badArgument("The kind is denoise or super-resolution, not “\(s)”.")
            }
            try await EnhanceModels.install(k, package: url)
            done = [k]
        }
        return ToolOutput(["installed": .array(done.map { .string($0 == .denoise ? "denoise" : "super-resolution") }), "models": status()])
    }

    static func options(_ a: Arguments) throws -> EnhanceOptions {
        let amount = try a.optDouble("denoise")
        if let amount, !(0...100).contains(amount) { throw AgentError.badArgument("Denoise's Amount is 0–100.") }
        var o = EnhanceOptions(denoise: amount != nil, amount: amount ?? 50, rawDetails: try a.bool("raw_details"),
                               superResolution: try a.bool("super_resolution"), createStack: try a.bool("stack"))
        if o.isEmpty { o.denoise = true }
        return o
    }

    static func enhance(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let requested = try options(a)
        let isRAW = ref.item.isRAW
        let avail = Enhance.availability(ref.master, isRAW: isRAW)
        guard avail.any else { throw AgentError.badArgument(avail.note ?? "This photo can't be enhanced.") }
        if !isRAW, requested.denoise || requested.rawDetails, !requested.superResolution {
            throw AgentError.badArgument("Denoise and Raw Details need a RAW photo; \(ref.master.lastPathComponent) takes only super_resolution.")
        }
        let o = requested.fitted(isRAW: isRAW)
        let e = try ref.settings()
        let out = try a.optString("out").map(Operations.path)
        let r = try await Task.detached(priority: .userInitiated) {
            try Enhance.enhance(photo: ref.master, isRAW: isRAW, settings: e, options: o, output: out)
        }.value
        try Enhance.finish(r, original: ref.id, settings: e)
        var fields: [String: JSON] = [
            "output": .string(r.output.path), "width": .number(Double(r.width)), "height": .number(Double(r.height)),
            "seconds": .number((r.seconds * 10).rounded() / 10), "suffix": .string(o.suffix), "stacked": .bool(o.createStack),
        ]
        if requested != o, !isRAW { fields["notice"] = "Only Super Resolution applies to a non-RAW photo." }
        return ToolOutput(Operations.result(ref, fields))
    }
}
