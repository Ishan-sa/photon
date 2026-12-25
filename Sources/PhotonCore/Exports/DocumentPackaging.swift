import CoreGraphics
import Foundation

/// File ▸ Package…: a folder with a copy of the document, copies of the files it links to (in Links,
/// with their Photon edits) and a report, to hand over or keep. The originals are only read.
///
///     poster Folder/
///       poster.photon     linked to the copies in Links
///       Links/            photo.jpg, logo.photon… and what those link to
///       poster Report.txt
///
/// Links hold whole paths, and on another Mac (or once the folder has moved) those are gone: a document
/// whose linked file is missing takes the one of that name in the Links folder beside it.
public enum DocumentPackaging {
    public static let links = "Links"

    public struct Made: Sendable {
        public var folder: URL
        public var document: URL
        public var report: URL
        /// Copied into Links.
        public var linked: [URL] = []
        /// Linked files that aren't where they should be: the path each layer has.
        public var missing: [String] = []
        public var missingFonts: [String] = []
    }

    private struct Link { var name: String, layers: [String], bytes: Int, inside: String? }

    public static func run(_ doc: PhotonDocument, package: DocumentPackage, preview: CGImage? = nil, name: String, to parent: URL, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        let fm = FileManager.default, stem = ArtboardOps.fileName(name)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        // never over a folder that is there
        var folder = parent.appendingPathComponent("\(stem) Folder", isDirectory: true), n = 2
        while fm.fileExists(atPath: folder.path) { folder = parent.appendingPathComponent("\(stem) Folder \(n)", isDirectory: true); n += 1 }
        let tmp = parent.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        let copies = tmp.appendingPathComponent(links, isDirectory: true), final = folder.appendingPathComponent(links, isDirectory: true)
        let file = "\(stem).\(DocumentPackage.pathExtension)"

        var made: [String: (name: String, modified: Date?)] = [:], list: [Link] = [], missing: [String] = [], taken = Set<String>(), count = 0
        /// Copies what `d`'s layers link to and points them at the copies. Documents inside documents too.
        func bring(_ d: inout PhotonDocument, _ p: DocumentPackage, inside: String?, depth: Int) throws {
            for l in d.allLayers {
                guard case .image(var i) = l.content else { continue }
                guard let path = i.linkedPath else {
                    // a smart object's own document, in the copy of the package already
                    let u = p.assetURL(i.assetID)
                    if depth < 5, DocumentPackage.isDocument(u) {
                        let q = DocumentPackage(directory: u)
                        guard var inner = try? q.read(), !q.isPartlyRead else { continue }
                        let before = inner, current = LinkedAssets.state(i, package: p) != .modified
                        try bring(&inner, q, inside: l.name, depth: depth + 1)
                        guard inner != before else { continue }
                        try q.write(inner)
                        if current { i.linkedModified = LinkedAssets.modified(u); d.update(l.id) { $0.content = .image(i) } }
                    }
                    continue
                }
                let from = URL(fileURLWithPath: path)
                let state = LinkedAssets.state(i, package: p)
                guard state != .missing else { if !missing.contains(path) { missing.append(path) }; continue }
                if let m = made[path] {
                    if let k = list.firstIndex(where: { $0.name == m.name }), !list[k].layers.contains(l.name) { list[k].layers.append(l.name) }
                } else {
                    guard progress(count) else { throw CancellationError() }
                    count += 1
                    try fm.createDirectory(at: copies, withIntermediateDirectories: true)
                    let ext = from.pathExtension, stem = SafeFiles.uniqueName(from.deletingPathExtension().lastPathComponent, ext: ext, taken: &taken)
                    let name = ext.isEmpty ? stem : stem + "." + ext, copy = copies.appendingPathComponent(name)
                    try fm.copyItem(at: from, to: copy)
                    let edits = Sidecar.url(for: from)
                    if !DocumentPackage.isDocument(from), fm.fileExists(atPath: edits.path) { try fm.copyItem(at: edits, to: Sidecar.url(for: copy)) }
                    made[path] = (name, nil)                                    // before its own links: one may lead back here
                    list.append(Link(name: name, layers: [l.name], bytes: bytes(copy), inside: inside))
                    if depth < 5, DocumentPackage.isDocument(copy) {
                        let q = DocumentPackage(directory: copy)
                        if var inner = try? q.read(), !q.isPartlyRead {
                            let before = inner
                            try bring(&inner, q, inside: name, depth: depth + 1)
                            if inner != before { try q.write(inner) }
                        }
                    }
                    made[path] = (name, LinkedAssets.modified(copy))
                }
                guard let m = made[path] else { continue }
                i.linkedPath = final.appendingPathComponent(m.name).path
                i.assetID = i.linkedPath!
                // a layer that hadn't been brought up to date still isn't
                if state == .linked, let date = m.modified { i.linkedModified = date }
                d.update(l.id) { $0.content = .image(i) }
            }
        }

        do {
            guard progress(0) else { throw CancellationError() }
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            var copy = doc
            let p = try package.saveAs(to: tmp.appendingPathComponent(file), doc, preview: preview)
            try bring(&copy, p, inside: nil, depth: 0)
            copy.source = nil                                                   // a path on this Mac
            try p.write(copy)
            let fonts = DocumentFonts.used(in: doc)
            let reportName = "\(stem) Report.txt"
            try Data(report(doc, name: file, fonts: fonts, links: list, missing: missing).utf8).write(to: tmp.appendingPathComponent(reportName))
            try fm.moveItem(at: tmp, to: folder)
            _ = progress(count)
            return Made(folder: folder, document: folder.appendingPathComponent(file), report: folder.appendingPathComponent(reportName),
                        linked: list.map { final.appendingPathComponent($0.name) }, missing: missing, missingFonts: fonts.filter { !$0.isHere }.map(\.font))
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    private static func bytes(_ u: URL) -> Int {
        let fm = FileManager.default
        func size(_ u: URL) -> Int { ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int) ?? 0 }
        guard DocumentPackage.isDocument(u), let e = fm.enumerator(at: u, includingPropertiesForKeys: nil) else { return size(u) }
        return e.reduce(0) { $0 + (($1 as? URL).map(size) ?? 0) }
    }

    private static func report(_ doc: PhotonDocument, name: String, fonts: [DocumentFonts.Use], links list: [Link], missing: [String]) -> String {
        let c = doc.canvas, f = DateFormatter(), size = ByteCountFormatter()
        f.dateStyle = .long; f.timeStyle = .short
        var out = ["\(name)", "Packaged with Photon, \(f.string(from: Date()))", "",
                   "Size: \(c.width) × \(c.height) px, \(String(format: "%g", c.ppi)) ppi",
                   "Colour: \(c.colorSpace.label), \(c.bitDepth) bits/channel",
                   "Layers: \(doc.allLayers.count)", "", "FONTS"]
        out += fonts.isEmpty ? ["None"] : fonts.map { "\($0.font)\($0.isHere ? "" : "  (not on this Mac)")" }
        if !fonts.isEmpty { out.append("Fonts aren't copied: their licences decide where they may go.") }
        out += ["", "LINKED FILES"]
        out += list.isEmpty && missing.isEmpty ? ["None"] : list.map { "\(links)/\($0.name)  (\(size.string(fromByteCount: Int64($0.bytes)))): \($0.layers.map { "“\($0)”" }.joined(separator: ", "))\($0.inside.map { ", in “\($0)”" } ?? "")" }
        if !missing.isEmpty { out += ["", "MISSING FILES"] + missing.map { ($0 as NSString).abbreviatingWithTildeInPath } }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: Finding them again

    /// The Links folder of a packaged document. A document nested in another, or in Links itself, has the same one.
    static func linksFolder(of package: DocumentPackage) -> URL? {
        var u = package.directory.standardizedFileURL
        // nested: <outer>.photon/assets/<this>.photon
        while u.deletingLastPathComponent().lastPathComponent == "assets", case let outer = u.deletingLastPathComponent().deletingLastPathComponent(), outer.pathExtension.lowercased() == DocumentPackage.pathExtension { u = outer }
        let dir = u.deletingLastPathComponent(), beside = dir.lastPathComponent == links ? dir : dir.appendingPathComponent(links, isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: beside.path, isDirectory: &isDir) && isDir.boolValue ? beside : nil
    }

    /// Points links whose file is gone at the one of that name in Links.
    static func find(_ doc: inout PhotonDocument, package: DocumentPackage) {
        let fm = FileManager.default
        let gone = doc.allLayers.filter { if case .image(let i) = $0.content, let p = i.linkedPath { return !fm.fileExists(atPath: p) }; return false }
        guard !gone.isEmpty, let folder = linksFolder(of: package) else { return }
        for l in gone {
            guard case .image(var i) = l.content, let p = i.linkedPath else { continue }
            let u = folder.appendingPathComponent(URL(fileURLWithPath: p).lastPathComponent)
            guard fm.fileExists(atPath: u.path) else { continue }
            i.linkedPath = u.path; i.assetID = u.path
            i.linkedModified = LinkedAssets.modified(u)                         // a copy's date can be anything
            doc.update(l.id) { $0.content = .image(i) }
        }
    }
}
