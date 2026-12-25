import CoreGraphics
import Foundation
import ImageIO

// Presets in files. `.photonpresets` is Photon's own: one JSON file with any kinds in it and nothing
// rounded (docs/presets-format.md). Brushes, gradients and swatches also go in .abr, .grd, .ase and .aco,
// which Photoshop reads. A folder holds one file for each kind.

public enum PresetFile {
    public static let ext = "photonpresets"
    static let version = 1

    /// The files a kind can be loaded from and saved to.
    public static func extensions(_ k: PresetKind) -> [String] { k.formats + [ext] }
    public static let readable = PresetKind.allCases.flatMap(\.formats) + [ext]

    // MARK: Reading

    /// A file's presets, or those of every preset file in a folder. `grouped`: what's in no group in an
    /// .abr, .grd, .aco or .ase goes in one named after the file, as the panels' Import does.
    public static func read(_ url: URL, grouped: Bool = true) throws -> PresetSet {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) else { throw PresetProblem("There's no file at \(url.path).") }
        if folder.boolValue {
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { readable.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !files.isEmpty else { throw PresetProblem("There are no preset files in “\(url.lastPathComponent)”.") }
            var s = PresetSet()
            for f in files {
                do { s.append(try read(f, grouped: false)) } catch { s.notes.append(error.localizedDescription) }
            }
            guard !s.isEmpty else { throw PresetProblem(s.notes.joined(separator: " ")) }
            return s
        }
        let own = url.deletingPathExtension().lastPathComponent
        var s = PresetSet()
        switch url.pathExtension.lowercased() {
        case "abr":
            let c = try BrushFile.read(url)
            s.brushes = c.sheet
            if grouped, !s.brushes.loose.isEmpty { s.brushes.groups.insert(BrushGroup(own, s.brushes.loose), at: 0); s.brushes.loose = [] }
            s.tips = c.tips
            s.carried = c.patterns.map { PresetPattern(id: $0.id, name: $0.name, image: $0.image) }
            s.rounded = [.brushes]
            s.notes = [c.summary].compactMap { $0 }
        case "grd":
            let c = try GradientFile.read(url)
            s.gradients = c.gradients.map { var p = $0; if grouped { p.group = p.group ?? own }; return p }
            for g in s.gradients.compactMap(\.group) where !s.gradientGroups.contains(g) { s.gradientGroups.append(g) }
            s.rounded = [.gradients]
            s.notes = [c.summary].compactMap { $0 }
        case "aco", "ase":
            s.swatches = try SwatchFile.read(url)
            if grouped, !s.swatches.loose.isEmpty { s.swatches.groups.insert(SwatchGroup(own, s.swatches.loose), at: 0); s.swatches.loose = [] }
            s.rounded = [.swatches]
        case ext: s = try read(Data(contentsOf: url), name: url.lastPathComponent)
        default: throw PresetProblem("“\(url.lastPathComponent)” isn't a preset file Photon reads (\(readable.map { "." + $0 }.joined(separator: ", "))).")
        }
        return s
    }

    /// The file as it's written.
    private struct Document: Codable {
        struct Pattern: Codable { var id: String, name: String, files: [String: Data]; var needed: Bool? }
        var format = "photon-presets"
        var version = PresetFile.version
        var brushes: BrushSheet?
        var tips: [String: Data]?
        var swatches: SwatchSheet?
        var gradients: [GradientPreset]?
        var gradientGroups: [String]?
        var styles: [StylePreset]?
        var patterns: [Pattern]?
        var shapes: [CustomShape]?
        var crops: [CropPreset]?
        var toning: [HDRToningPreset]?
        var actions: [DocAction]?
        var tools: [ToolPreset]?

        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            format = try c.decode(String.self, forKey: .format)
            version = try c.decode(Int.self, forKey: .version)
            func some<T: Decodable>(_ k: CodingKeys, _: T.Type) -> T? {
                guard c.contains(k) else { return nil }
                if let v = try? c.decode(T.self, forKey: k) { return v }
                (d.userInfo[DecodeLosses.key] as? DecodeLosses)?.n += 1
                return nil
            }
            func list<T: Decodable>(_ k: CodingKeys) -> [T]? { some(k, LossyArray<T>.self)?.values }
            brushes = some(.brushes, BrushSheet.self); tips = some(.tips, [String: Data].self); swatches = some(.swatches, SwatchSheet.self)
            gradients = list(.gradients); gradientGroups = some(.gradientGroups, [String].self); styles = list(.styles); patterns = list(.patterns)
            shapes = list(.shapes); crops = list(.crops); toning = list(.toning); actions = list(.actions); tools = list(.tools)
        }
    }

    static func read(_ data: Data, name: String) throws -> PresetSet {
        struct Head: Decodable { var format: String, version: Int }
        guard let head = try? JSONDecoder().decode(Head.self, from: data), head.format == "photon-presets" else { throw PresetProblem("“\(name)” isn't a Photon presets file, or it's damaged.") }
        guard head.version <= version else { throw PresetProblem("“\(name)” was made by a newer Photon. Update Photon to read it.") }
        guard let (d, whole) = try? LibraryFile.decode(Document.self, data) else { throw PresetProblem("“\(name)” is damaged and can't be read.") }
        var s = PresetSet()
        var lost = !whole
        for (id, png) in d.tips ?? [:] {
            guard let t = BrushTips.read(png), t.id == id else { lost = true; continue }
            s.tips[id] = t
        }
        s.brushes = d.brushes ?? BrushSheet()
        s.swatches = d.swatches ?? SwatchSheet()
        s.gradients = d.gradients ?? []
        s.gradientGroups = d.gradientGroups ?? []
        for g in s.gradients.compactMap(\.group) where !s.gradientGroups.contains(g) { s.gradientGroups.append(g) }
        s.styles = d.styles ?? []
        for p in d.patterns ?? [] {
            guard let x = PresetPattern(id: p.id, name: p.name, files: p.files.filter { $0.key == "png" || PresetPattern.inkNames.contains($0.key) }) else { lost = true; continue }
            if p.needed == true { s.carried.append(x) } else { s.patterns.append(x) }
        }
        s.shapes = d.shapes ?? []
        s.crops = d.crops ?? []
        s.toning = (d.toning ?? []).map { HDRToningPreset(name: $0.name, toning: $0.toning.clamped) }
        s.actions = d.actions ?? []
        s.tools = d.tools ?? []
        if lost { s.notes.append("Some of “\(name)” couldn't be read.") }
        guard !s.isEmpty else { throw PresetProblem(lost ? "None of the presets in “\(name)” could be read." : "“\(name)” has no presets in it.") }
        return s
    }

    // MARK: Writing

    public static func data(_ s: PresetSet) throws -> Data {
        guard !s.isEmpty else { throw PresetProblem("There are no presets to save.") }
        var d = Document()
        if !s.brushes.all.isEmpty {
            d.brushes = s.brushes
        }
        if !s.tools.isEmpty { d.tools = s.tools }
        // Photon's own tips are in every Photon
        let t = s.tips.filter { BuiltInBrushTip.find($0.key) == nil }.compactMapValues { $0.image.flatMap(PNGWriter.data) }
        if !t.isEmpty { d.tips = t }
        if !s.swatches.all.isEmpty { d.swatches = s.swatches }
        if !s.gradients.isEmpty { d.gradients = s.gradients; d.gradientGroups = s.gradientGroups }
        if !s.styles.isEmpty { d.styles = s.styles }
        func pattern(_ p: PresetPattern, needed: Bool) -> Document.Pattern? {
            var f = p.files
            if f.isEmpty { f["png"] = PNGWriter.data(p.image) }
            return f["png"] == nil ? nil : Document.Pattern(id: p.id, name: p.name, files: f, needed: needed ? true : nil)
        }
        let p = s.patterns.compactMap { pattern($0, needed: false) } + s.carried.compactMap { pattern($0, needed: true) }
        if !p.isEmpty { d.patterns = p }
        if !s.shapes.isEmpty { d.shapes = s.shapes }
        if !s.crops.isEmpty { d.crops = s.crops }
        if !s.toning.isEmpty { d.toning = s.toning }
        if !s.actions.isEmpty { d.actions = s.actions }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(d)
    }

    /// One file; its name's ending says which format.
    public static func write(_ s: PresetSet, to url: URL) throws {
        let x = url.pathExtension.lowercased()
        guard x != ext else {
            let d = try data(s)
            return try SafeFiles.replacing(url) { try d.write(to: $0) }
        }
        guard let k = PresetKind.allCases.first(where: { $0.formats.contains(x) }) else {
            throw PresetProblem("Name the file .\(ext)\(s.kinds.count == 1 ? s.kinds[0].formats.map { " or ." + $0 }.joined() : "").")
        }
        guard !s.items(k).isEmpty else { throw PresetProblem("An .\(x) file holds \(k.label.lowercased()), and there are none to save.") }
        guard s.kinds == [k] else { throw PresetProblem("An .\(x) file holds only \(k.label.lowercased()). Save the rest in a .\(ext) file.") }
        switch k {
        case .brushes: try BrushFile.write(s.brushes, to: url)
        case .gradients: try GradientFile.write(s.gradients, to: url)
        default: try SwatchFile.write(s.swatches, to: url, as: SwatchFile.Format(rawValue: x)!)
        }
    }

    /// One file for each kind in `folder`, in the kind's common format when it has one. Files that are
    /// there already stay. Returns what was written.
    @discardableResult
    public static func write(_ s: PresetSet, toFolder folder: URL) throws -> [URL] {
        guard !s.isEmpty else { throw PresetProblem("There are no presets to save.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        return try s.kinds.map { k in
            let x = k.formats.first ?? ext
            let u = folder.appendingPathComponent(SafeFiles.uniqueName(k.label, ext: x, taken: &taken) + "." + x)
            try write(s.only([k]), to: u)
            return u
        }
    }
}
