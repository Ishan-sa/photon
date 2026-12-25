import Foundation

/// File ▸ Automate ▸ Create Droplet: a small app that plays an action on the photos, documents and folders dropped on
/// it. It holds a copy of the action and Batch's settings; Photon does the work.
public struct Droplet: Codable, Equatable, Sendable {
    public var action: DocAction
    public var options: DocActionBatch.Options
    public init(action: DocAction, options: DocActionBatch.Options) { self.action = action; self.options = options }

    public static let settingsExtension = "photondroplet"
    static let settingsName = "Contents/Resources/Droplet.photondroplet"

    public enum Failure: LocalizedError, Equatable {
        case noHelper, notADroplet(String), signing(String)
        public var errorDescription: String? {
            switch self {
            case .noHelper: "The part droplets are made from (photon-droplet) isn't beside this program. Install Photon again."
            case .notADroplet(let n): "“\(n)” isn't a droplet, so it isn't replaced."
            case .signing(let m): "The droplet couldn't be signed: \(m)"
            }
        }
    }

    /// The droplet at a URL: the app, or the settings inside it. nil for anything else.
    public static func settings(at url: URL) -> URL? {
        if url.pathExtension.lowercased() == settingsExtension { return url }
        let inside = url.appendingPathComponent(settingsName)
        return FileManager.default.fileExists(atPath: inside.path) ? inside : nil
    }
    public init?(at url: URL) throws {
        guard let s = Self.settings(at: url) else { return nil }
        self = try JSONDecoder().decode(Droplet.self, from: Data(contentsOf: s))
    }

    /// The program droplets are copies of: beside Photon, photon-cli and photon-mcp.
    nonisolated(unsafe) static var helperOverride: URL?
    public static var helper: URL? {
        let beside = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("photon-droplet")
        return [helperOverride, beside, URL(fileURLWithPath: "/Applications/Photon.app/Contents/MacOS/photon-droplet")]
            .compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Makes the app at `url` (`.app` is added). Another droplet there is replaced, nothing else is. Returns where it is.
    @discardableResult public func write(to url: URL) throws -> URL {
        let fm = FileManager.default
        let app = url.pathExtension.lowercased() == "app" ? url : url.appendingPathExtension("app")
        let exists = fm.fileExists(atPath: app.path)
        if exists, Self.settings(at: app) == nil { throw Failure.notADroplet(app.lastPathComponent) }
        guard let helper = Self.helper else { throw Failure.noHelper }
        let work = fm.temporaryDirectory.appendingPathComponent("photon-droplet-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let made = work.appendingPathComponent(app.lastPathComponent)
        for d in ["MacOS", "Resources"] { try fm.createDirectory(at: made.appendingPathComponent("Contents/\(d)"), withIntermediateDirectories: true) }
        try fm.copyItem(at: helper, to: made.appendingPathComponent("Contents/MacOS/photon-droplet"))
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        try json.encode(self).write(to: made.appendingPathComponent(Self.settingsName))
        // …/Photon.app/Contents/MacOS/photon-droplet: this Photon, and its icon
        let photon = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var info: [String: Any] = [
            "CFBundleExecutable": "photon-droplet", "CFBundleIdentifier": "com.ishansachdeva.photon.droplet.\(UUID().uuidString)",
            "CFBundleName": app.deletingPathExtension().lastPathComponent, "CFBundlePackageType": "APPL", "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "LSMinimumSystemVersion": "15.0", "LSUIElement": true, "NSHighResolutionCapable": true,
            // any file or folder can be dropped on it, as on the system's own droplets
            "CFBundleDocumentTypes": [["CFBundleTypeExtensions": ["*"], "CFBundleTypeOSTypes": ["****"], "CFBundleTypeRole": "Viewer"] as [String: Any]],
        ]
        if photon.pathExtension == "app" {
            info["PhotonApp"] = photon.path
            let icon = photon.appendingPathComponent("Contents/Resources/AppIcon.icns")
            if fm.fileExists(atPath: icon.path) {
                try fm.copyItem(at: icon, to: made.appendingPathComponent("Contents/Resources/AppIcon.icns"))
                info["CFBundleIconFile"] = "AppIcon"
            }
        }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: made.appendingPathComponent("Contents/Info.plist"))
        try Self.sign(made)
        try fm.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        if exists { _ = try fm.replaceItemAt(app, withItemAt: made) } else { try fm.moveItem(at: made, to: app) }
        return app
    }

    /// macOS only starts signed programs; this signs it for this Mac.
    private static func sign(_ app: URL) throws {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["--force", "--sign", "-", app.path]
        p.standardError = pipe
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw Failure.signing(said.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
