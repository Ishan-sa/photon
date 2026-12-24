import Foundation

/// One photo's undo/redo history for a session (Lightroom's History panel): every step is
/// named from what it changed, and any step can be jumped to with the later ones kept as redo.
public struct EditHistory: Equatable, Sendable {
    /// A state next to a step, and that step's name. In `undo` the state is the one before the
    /// step; in `redo` it's the one after it.
    public struct Entry: Equatable, Sendable {
        public var settings: EditSettings
        public var label: String
        /// When it was made, on the window's own count of changes (0: not counted): the steps a
        /// Sync or Paste made on many photos share one, so they can be undone together.
        public var stamp: Int
        public init(settings: EditSettings, label: String, stamp: Int = 0) { self.settings = settings; self.label = label; self.stamp = stamp }
    }

    /// A row of the History panel.
    public struct Step: Equatable, Identifiable, Sendable {
        /// 0 = how the photo was opened; then one per change, oldest first.
        public var index: Int
        public var label: String
        /// The state after this step.
        public var settings: EditSettings
        public var isCurrent: Bool
        /// Undone: reachable again with redo.
        public var isUndone: Bool
        public var id: Int { index }
    }

    public private(set) var undo: [Entry] = []
    public private(set) var redo: [Entry] = []
    /// The name of step 0.
    public var startLabel: String

    public init(startLabel: String = "Open") { self.startLabel = startLabel }

    public var canUndo: Bool { !undo.isEmpty }
    public var canRedo: Bool { !redo.isEmpty }
    public var isEmpty: Bool { undo.isEmpty && redo.isEmpty }
    /// The index of the current step.
    public var position: Int { undo.count }
    public var count: Int { undo.count + redo.count + 1 }

    /// Records a change from `before` to `after` (nothing when they're equal). Clears redo.
    public mutating func record(from before: EditSettings, to after: EditSettings, label: String? = nil, presets: [Preset] = [], stamp: Int = 0) {
        guard before != after else { return }
        undo.append(Entry(settings: before, label: label ?? HistoryLabel.describe(from: before, to: after, presets: presets), stamp: stamp))
        redo = []
    }

    /// Steps back from `current`; returns the state to show, or nil when there's nothing to undo.
    public mutating func undo(from current: EditSettings) -> EditSettings? {
        guard let e = undo.popLast() else { return nil }
        redo.append(Entry(settings: current, label: e.label, stamp: e.stamp))
        return e.settings
    }

    /// Steps forward from `current`; returns the state to show, or nil when there's nothing to redo.
    public mutating func redo(from current: EditSettings) -> EditSettings? {
        guard let e = redo.popLast() else { return nil }
        undo.append(Entry(settings: current, label: e.label, stamp: e.stamp))
        return e.settings
    }

    /// Moves to step `index` (as many undos or redos as it takes); returns the state to show.
    public mutating func jump(to index: Int, from current: EditSettings) -> EditSettings {
        var now = current
        let target = min(max(index, 0), count - 1)
        while position > target, let s = undo(from: now) { now = s }
        while position < target, let s = redo(from: now) { now = s }
        return now
    }

    /// Forgets every step; the current state becomes the new start.
    public mutating func clear() { undo = []; redo = [] }

    /// Lightroom's Clear History Above This Step: forgets the steps after the current one.
    public mutating func dropRedo() { redo = [] }

    /// Remove-fill images its steps use (kept while they can be gone back to).
    public var fills: Set<String> { Set((undo + redo).flatMap { DocumentFactory.fills(of: $0.settings) }) }

    /// Every step, oldest first, given the photo's current settings.
    public func steps(current: EditSettings) -> [Step] {
        var out: [Step] = []
        let start = undo.first?.settings ?? current
        out.append(Step(index: 0, label: startLabel, settings: start, isCurrent: undo.isEmpty, isUndone: false))
        for (i, e) in undo.enumerated() {
            let after = i + 1 < undo.count ? undo[i + 1].settings : current
            out.append(Step(index: i + 1, label: e.label, settings: after, isCurrent: i + 1 == undo.count, isUndone: false))
        }
        for (j, e) in redo.reversed().enumerated() {
            out.append(Step(index: undo.count + 1 + j, label: e.label, settings: e.settings, isCurrent: false, isUndone: true))
        }
        return out
    }
}

/// Names a change the way Lightroom's History does: "Exposure +0.35", "Tone Curve",
/// "Add Layer: Curves", "Mask: Sky", "Crop", "Preset: Moody".
public enum HistoryLabel {
    public static func describe(from a: EditSettings, to b: EditSettings, presets: [Preset] = []) -> String {
        if a == b { return "No Change" }
        if a.clip != b.clip {
            var same = a; same.video = b.video
            if same == b {
                if a.clip.trimStart == b.clip.trimStart, a.clip.trimEnd == b.clip.trimEnd { return "Set Poster Frame" }
                return b.clip.isTrimmed ? "Trim Video" : "Reset Trim"
            }
        }
        if b.isDefault { return "Reset All" }
        if let p = presets.first(where: { $0.isApplied(to: b) && !$0.isApplied(to: a) }) { return "Preset: \(p.name)" }
        if a.quarterTurns != b.quarterTurns {
            let d = ((b.quarterTurns - a.quarterTurns) % 4 + 4) % 4
            return d == 1 ? "Rotate Right" : d == 3 ? "Rotate Left" : "Rotate 180°"
        }
        if a.layers != b.layers {
            let rest = { (e: EditSettings) -> EditSettings in var e = e; e.layers = []; return e }
            let layers = layerChange(a.layers, b.layers)
            return rest(a) == rest(b) ? layers : "\(layers) + \(changedSections(rest(a), rest(b)).count) more"
        }
        let ja = flatten(a), jb = flatten(b)
        let sections = changedSections(a, b)
        guard sections.count == 1, let key = sections.first else {
            let names = sections.map(sectionName)
            return names.count <= 2 ? names.joined(separator: ", ") : "\(names[0]), \(names[1]) + \(names.count - 2) more"
        }
        let leaves = Set(ja.keys).union(jb.keys).filter { $0.hasPrefix(key + ".") && ja[$0] != jb[$0] }.sorted()
        switch key {
        case "crop": return leaves == ["crop.ratio"] ? "Crop Ratio: \(b.crop.ratio.label)" : (b.crop.isFull ? "Clear Crop" : "Crop")
        case "guides":
            return b.guides.count > a.guides.count ? "Add Guide" : b.guides.count < a.guides.count ? (b.guides.isEmpty ? "Clear Guides" : "Delete Guide") : "Move Guide"
        case "lensBlur":
            if leaves == ["lensBlur.active"] { return "Lens Blur \(b.lensBlur.active ? "On" : "Off")" }
            let (x, y) = (a.lensBlur, b.lensBlur)
            if x.strokes != y.strokes { return y.strokes.isEmpty ? "Reset Lens Blur Brushes" : y.strokes.count < x.strokes.count ? "Lens Blur Brush" : "\(y.strokes.last!.kind.label) Brush" }
            if x.range != y.range, leaves.allSatisfy({ $0.hasPrefix("lensBlur.range") }) { return y.range == nil ? "Subject Focus" : "Focal Range" }
            if x.shape != y.shape, leaves.count == 1 { return "Bokeh: \(y.shape.label)" }
        case "hdr":
            if leaves == ["hdr.enabled"] { return "HDR \(b.hdr.enabled ? "On" : "Off")" }
            if leaves.count == 1, leaves[0].hasPrefix("hdr.sdr.") { return field(String(leaves[0].dropFirst(8)), key: "sdr", from: ja[leaves[0]], to: jb[leaves[0]]) }
        default: break
        }
        if leaves.count == 1, let leaf = leaves.first {
            let path = leaf.split(separator: ".").map(String.init)
            if path.count == 2 { return field(path[1], key: key, from: ja[leaf], to: jb[leaf]) }
            // HSL: "Saturation Blue -40"
            if key == "hsl", path.count == 3, let i = Int(path[2]), let band = ColorBand(rawValue: i) {
                return field(path[1], key: key, from: ja[leaf], to: jb[leaf]).replacingOccurrences(
                    of: words(path[1]), with: "\(words(path[1])) \(band.label)")
            }
        }
        if isSectionDefault(b, key), leaves.count > 1 { return "Reset \(sectionName(key))" }
        if leaves.count > 1, leaves.allSatisfy({ $0.split(separator: ".").count == 2 }) {
            let names = leaves.map { title(String($0.split(separator: ".")[1]), key: key) }
            if names.count <= 2 { return names.joined(separator: ", ") }
        }
        return sectionName(key)
    }

    // MARK: Settings as flat JSON

    enum Leaf: Equatable {
        case number(Double), bool(Bool), string(String), null
    }

    /// Every leaf value of the settings' JSON by dotted path ("light.exposure", "hsl.hue.3").
    static func flatten(_ e: EditSettings) -> [String: Leaf] {
        let encoder = JSONEncoder()
        encoder.userInfo[EditSettings.writesAll] = true
        guard let data = try? encoder.encode(e), let obj = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var out: [String: Leaf] = [:]
        func walk(_ v: Any, _ path: String) {
            switch v {
            case let d as [String: Any]: for (k, x) in d { walk(x, path.isEmpty ? k : path + "." + k) }
            case let a as [Any]:
                out[path + ".count"] = .number(Double(a.count))
                for (i, x) in a.enumerated() { walk(x, path + ".\(i)") }
            case let n as NSNumber:
                out[path] = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
            case let s as String: out[path] = .string(s)
            default: out[path] = .null
            }
        }
        walk(obj, "")
        return out
    }

    /// Top-level settings keys whose values differ, in a stable order.
    static func changedSections(_ a: EditSettings, _ b: EditSettings) -> [String] {
        let ja = flatten(a), jb = flatten(b)
        var keys: [String] = []
        for k in Set(ja.keys).union(jb.keys).sorted() where ja[k] != jb[k] {
            let top = String(k.split(separator: ".").first ?? "")
            if top != "version", !keys.contains(top) { keys.append(top) }
        }
        let order = sectionOrder
        return keys.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
    }

    static let sectionOrder = ["light", "hdr", "toneCurve", "hsl", "pointColor", "colorGrading", "detail", "lens", "transform",
                               "lensBlur", "effects", "calibration", "crop", "guides", "quarterTurns", "layers"]

    static func sectionName(_ key: String) -> String {
        switch key {
        case "light": "Basic"
        case "toneCurve": "Tone Curve"
        case "hsl": "HSL / Color"
        case "pointColor": "Point Color"
        case "colorGrading": "Color Grading"
        case "detail": "Detail"
        case "lens": "Lens Corrections"
        case "transform": "Transform"
        case "effects": "Effects"
        case "lensBlur": "Lens Blur"
        case "hdr": "HDR"
        case "calibration": "Calibration"
        case "crop": "Crop"
        case "guides": "Guides"
        case "quarterTurns": "Rotate"
        case "layers": "Layers"
        default: words(key)
        }
    }

    static func isSectionDefault(_ e: EditSettings, _ key: String) -> Bool {
        let d = flatten(EditSettings()), f = flatten(e)
        return Set(d.keys).union(f.keys).filter { $0.hasPrefix(key + ".") }.allSatisfy { d[$0] == f[$0] }
    }

    /// "sharpenAmount" → "Sharpen Amount"; a few Lightroom names where the field name differs.
    static func title(_ field: String, key: String) -> String {
        switch (key, field) {
        case ("transform", "rotate"): return "Rotate"
        case ("transform", "vertical"): return "Vertical"
        case ("transform", "horizontal"): return "Horizontal"
        case ("detail", "noiseLuminance"): return "Luminance Noise Reduction"
        case ("detail", "noiseColor"): return "Color Noise Reduction"
        case ("lens", "profile"): return "Lens Profile"
        case ("lensBlur", "amount"): return "Blur Amount"
        case ("lensBlur", "boost"): return "Bokeh Boost"
        case ("hdr", "limit"): return "HDR Limit"
        case ("sdr", "saturation"): return "SDR Color Saturation"
        case ("sdr", _): return "SDR " + words(field)
        case ("toneCurve", _): return "Curve " + words(field)
        default: return words(field)
        }
    }

    static func words(_ s: String) -> String {
        var out = ""
        for c in s {
            if c.isUppercase, !out.isEmpty { out += " " }
            out.append(out.isEmpty ? Character(c.uppercased()) : c)
        }
        return out
    }

    static func field(_ name: String, key: String, from a: Leaf?, to b: Leaf?) -> String {
        let t = title(name, key: key)
        switch (a, b) {
        case (.number(let x)?, .number(let y)?):
            let d = key == "transform" && name == "vertical" ? x - y : y - x          // (the slider's way round)
            if key == "light" && name == "exposure" { return "\(t) \(String(format: "%+.2f", d))" }
            if abs(d - d.rounded()) < 0.005 { return "\(t) \(String(format: "%+d", Int(d.rounded())))" }
            return "\(t) \(String(format: "%+.1f", d))"
        case (_, .bool(let on)?): return "\(t) \(on ? "On" : "Off")"
        case (_, .string(let s)?): return "\(t): \(words(s))"
        default: return t
        }
    }

    // MARK: Layers

    static func layerChange(_ a: [Layer], _ b: [Layer]) -> String {
        let aIDs = Set(a.map(\.id)), bIDs = Set(b.map(\.id))
        let added = b.filter { !aIDs.contains($0.id) }, removed = a.filter { !bIDs.contains($0.id) }
        if added.count == 1, removed.isEmpty { return "Add Layer: \(added[0].name)" }
        if added.count > 1, removed.isEmpty { return "Add \(added.count) Layers" }
        if removed.count == 1, added.isEmpty { return "Delete Layer: \(removed[0].name)" }
        if removed.count > 1, added.isEmpty { return "Delete \(removed.count) Layers" }
        if !added.isEmpty || !removed.isEmpty { return "Layers" }
        if a.map(\.id) != b.map(\.id) {
            let sa = a.sorted { $0.id.uuidString < $1.id.uuidString }, sb = b.sorted { $0.id.uuidString < $1.id.uuidString }
            if sa == sb { return "Reorder Layers" }
        }
        let byID = Dictionary(a.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let changed = b.filter { byID[$0.id] != $0 }
        guard changed.count == 1, let new = changed.first, let old = byID[new.id] else { return "Layers" }
        return layerEdit(old, new)
    }

    static func layerEdit(_ old: Layer, _ new: Layer) -> String {
        var o = old
        o.mask = new.mask
        if o == new { return maskChange(old.mask, new.mask, layer: new.name) }
        o = old; o.visible = new.visible
        if o == new { return "\(new.visible ? "Show" : "Hide") Layer: \(new.name)" }
        o = old; o.name = new.name
        if o == new { return "Rename Layer: \(new.name)" }
        o = old; o.opacity = new.opacity
        if o == new { return "Opacity: \(new.name) \(Int((new.opacity * 100).rounded()))%" }
        o = old; o.blend = new.blend
        if o == new { return "Blend Mode: \(new.blend.label)" }
        if case .retouch(let ro) = old.adjustment, case .retouch(let rn) = new.adjustment {
            if rn.fills.count > ro.fills.count { return "Remove" }
            if rn.strokes.count > ro.strokes.count { return rn.strokes.last?.heal == true ? "Heal" : "Clone" }
            return "Retouch"
        }
        return new.name
    }

    static func maskChange(_ a: Mask?, _ b: Mask?, layer: String) -> String {
        guard let b else { return "Delete Mask: \(layer)" }
        let before = a?.items ?? []
        if b.items.count > before.count, let last = b.items.last, Array(b.items.prefix(before.count)) == before || before.isEmpty {
            return "\(last.intersects ? "Intersect Mask" : "Mask"): \(shapeName(last.shape))"
        }
        if b.items.count < before.count { return b.items.isEmpty ? "Clear Mask: \(layer)" : "Delete Mask Item" }
        if b.items.count == before.count, let i = before.indices.first(where: { before[$0] != b.items[$0] }) {
            return before[i].join != b.items[i].join ? "Mask: \(shapeName(b.items[i].shape)) \(b.items[i].join.rawValue.capitalized)"
                : before[i].inverted != b.items[i].inverted ? "Invert Mask: \(shapeName(b.items[i].shape))"
                : "Mask: \(shapeName(b.items[i].shape))"
        }
        if (a?.invert ?? false) != b.invert { return "Invert Mask: \(layer)" }
        if (a?.density ?? 1) != b.density { return "Mask Density: \(layer)" }
        return "Mask: \(layer)"
    }

    static func shapeName(_ s: MaskShape) -> String {
        switch s {
        case .stroke: "Brush"
        case .linear: "Linear Gradient"
        case .radial: "Radial Gradient"
        case .subject: "Subject"
        case .luminance: "Luminance Range"
        case .colorRange: "Color Range"
        case .sky: "Sky"
        case .background: "Background"
        case .people: "People"
        case .object: "Object"
        case .path: "Selection"
        case .raster: "Mask"
        }
    }
}
