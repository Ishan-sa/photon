import Foundation

// Plug-ins made for other programs, recognised from the outside: the folder's name and its Info.plist. Nothing
// in them is loaded or run.

public struct ForeignPlugIn: Sendable, Equatable {
    public enum Kind: String, Sendable { case photoshop, imageUnit = "image-unit", windows, other }
    public let kind: Kind
    public let url: URL
    public let name: String
    public let version: String?
    /// Why Photon can't run it.
    public let why: String

    /// nil when it isn't somebody else's plug-in.
    public static func look(at url: URL) -> ForeignPlugIn? {
        let ext = url.pathExtension.lowercased(), base = url.deletingPathExtension().lastPathComponent
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { return nil }
        func made(_ k: Kind, _ why: String, _ name: String = base, _ v: String? = nil) -> ForeignPlugIn { .init(kind: k, url: url, name: name, version: v, why: why) }
        if ext == "8bf", !dir.boolValue {
            // a Windows program file starts “MZ”
            let head = (try? FileHandle(forReadingFrom: url)).flatMap { h in defer { try? h.close() }; return try? h.read(upToCount: 2) }
            if head == Data("MZ".utf8) { return made(.windows, "“\(base)” is a Photoshop plug-in for Windows, so it can't run on a Mac at all.") }
            return made(.photoshop, photoshop(base))
        }
        guard dir.boolValue, ["plugin", "8bf", "8li", "8be", "8ba", "bundle"].contains(ext) else { return nil }
        let info = (try? PlugInFiles.read("Info.plist", in: url.appendingPathComponent("Contents"), max: 1 << 20)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        func text(_ k: String) -> String? { (info[k] as? String).flatMap { PlugInManifest.isPlain($0, 1...100) ? $0 : nil } }
        let name = text("CFBundleName") ?? base, version = text("CFBundleShortVersionString") ?? text("CFBundleVersion")
        if let list = info["CIPlugInFilterList"] as? [String: Any] {
            return made(.imageUnit, imageUnit(name, runsCode: text("CFBundleExecutable") != nil, filters: list.count), name, version)
        }
        let type = text("CFBundlePackageType") ?? ""
        if type.hasPrefix("8B") || text("CFBundleSignature") == "8BIM" || ext.hasPrefix("8b") || ext == "8li" { return made(.photoshop, photoshop(name), name, version) }
        return made(.other, "“\(name)” is a plug-in for another program. Photon runs its own kind: a folder with a plugin.json in it.", name, version)
    }

    /// Plug-ins in the folder Photoshop's makers share, by name, so that the Plug-ins window can say why they aren't
    /// in the Filter menu. Only names and Info.plists are read.
    static func photoshopPlugIns(in folder: URL, most: Int = 100) -> [ForeignPlugIn] {
        var out: [ForeignPlugIn] = [], seen = 0
        func walk(_ f: URL, _ depth: Int) {
            for n in ((try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? []).sorted() where !n.hasPrefix(".") {
                seen += 1
                guard out.count < most, seen < 5000 else { return }
                let u = f.appendingPathComponent(n)
                guard !PlugInFiles.isLink(u) else { continue }
                if let p = look(at: u) { if p.kind == .photoshop { out.append(p) } } else if u.pathExtension.isEmpty, depth < 4 { walk(u, depth + 1) }
            }
        }
        walk(folder, 0)
        return out
    }

    static func photoshop(_ n: String) -> String {
        "“\(n)” is a Photoshop plug-in. It's a program that only works inside Photoshop, talking to it through Adobe's own plug-in interface, which Photon doesn't have. If its maker has a standalone app, add that in Settings ▸ External Editing and use Photo ▸ Edit In."
    }

    static func imageUnit(_ n: String, runsCode: Bool, filters: Int) -> String {
        runsCode ? "“\(n)” is an Image Unit, a plug-in for Core Image. Put it in the Image Units folder of ~/Library/Graphics and it's listed in Filter ▸ Plug-ins…, where you can turn it on."
            : "“\(n)” is an Image Unit with only Core Image kernels in it. macOS no longer makes filters of those, so Photon can't run it."
    }
}
