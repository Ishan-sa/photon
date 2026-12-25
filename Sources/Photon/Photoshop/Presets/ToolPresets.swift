import AppKit
import PhotonCore
import SwiftUI

// Window ▸ Tool Presets: where each option of `ToolSettings` lives in the app, and the presets.

@MainActor enum ToolOptions {
    struct Binding { let get: () -> PresetValue, set: (PresetValue) -> Void }

    private static func num<R: AnyObject>(_ r: R, _ k: ReferenceWritableKeyPath<R, Double>, _ scale: Double = 1) -> Binding {
        Binding(get: { .number(r[keyPath: k] * scale) }, set: { if let v = $0.number { r[keyPath: k] = v / scale } })
    }
    private static func int<R: AnyObject>(_ r: R, _ k: ReferenceWritableKeyPath<R, Int>) -> Binding {
        Binding(get: { .number(Double(r[keyPath: k])) }, set: { if let v = $0.number { r[keyPath: k] = Int(v.rounded()) } })
    }
    private static func flag<R: AnyObject>(_ r: R, _ k: ReferenceWritableKeyPath<R, Bool>) -> Binding {
        Binding(get: { .flag(r[keyPath: k]) }, set: { if let v = $0.flag { r[keyPath: k] = v } })
    }
    private static func choice<R: AnyObject, E: RawRepresentable>(_ r: R, _ k: ReferenceWritableKeyPath<R, E>) -> Binding where E.RawValue == String {
        Binding(get: { .text(r[keyPath: k].rawValue) }, set: { if let v = $0.text.flatMap(E.init(rawValue:)) { r[keyPath: k] = v } })
    }
    private static func whole<R: AnyObject, T: Codable>(_ r: R, _ k: ReferenceWritableKeyPath<R, T>) -> Binding {
        Binding(get: { PresetValue(encoding: r[keyPath: k]) }, set: { if let v: T = $0.decoded() { r[keyPath: k] = v } })
    }
    private static func paint(_ k: ReferenceWritableKeyPath<ShapeOptions, ShapePaint>) -> Binding {
        let o = ShapeOptions.shared
        return Binding(get: { o[keyPath: k].fill.map { PresetValue(encoding: $0) } ?? .null }, set: { v in o[keyPath: k] = ShapePaint(v == .null ? nil : v.decoded(FillContent.self)) })
    }

    /// Where `key` of `t` is kept; nil: nowhere (`missing` says so in the suite).
    static func binding(_ key: String, for t: PSTool) -> Binding? {
        let session = DocumentSession.shared, p = PaintSettings.shared, sel = SelectionUI.shared, smart = SmartSelectionState.shared
        let e = EraserSettings.shared, x = PixelBrushSettings.shared, sh = ShapeOptions.shared, path = PathOptions.shared, crop = CropToolOptions.shared
        let ca = ContentAwareUI.shared, type = TypeEditor.shared, lasso = MagneticLassoUI.shared
        switch key {
        case "size": return num(session, \.brushSize)
        case "hardness": return num(session, \.brushHardness)
        case "opacity": return num(session, \.brushOpacity)
        case "flow": return num(session, \.brushFlow)
        case "brush": return Binding(get: { PresetValue(encoding: Brushes.shared.settings) }, set: { if let b: BrushSettings = $0.decoded() { Brushes.shared.settings = b } })
        case "spacing": return num(p, \.spacing)
        case "smoothing": return num(p, \.smoothing)
        case "pressureSize": return flag(p, \.pressureSize)
        case "pressureOpacity": return flag(p, \.pressureOpacity)
        case "pressureFlow": return flag(p, \.pressureFlow)
        case "eraserMode": return choice(p, \.eraserMode)
        case "eraseToHistory": return flag(p, \.eraseToHistory)
        case "range": return choice(p, \.toneRange)
        case "mode":
            if [.blur, .sharpen, .smudge].contains(t) {
                return Binding(get: { .text(x.mode(t).rawValue) }, set: { if let m = $0.text.flatMap(PhotonCore.BlendMode.init(rawValue:)) { x.modes[t] = m } })
            }
            return Binding(get: { switch p[mode: t] { case .blend(let m): .text(m.rawValue); case .behind: .text("behind"); case .clear: .text("clear") } },
                           set: { v in
                               guard let n = v.text else { return }
                               if n == "behind" { p[mode: t] = .behind } else if n == "clear" { p[mode: t] = .clear } else if let m = PhotonCore.BlendMode(rawValue: n) { p[mode: t] = .blend(m) }
                           })
        case "strength": return Binding(get: { .number(x.strength(t)) }, set: { if let v = $0.number { x.setStrength(t, v) } })
        case "protectDetail": return flag(x, \.protectDetail)
        case "fingerPainting": return flag(x, \.fingerPainting)
        case "wet": return num(x, \.mixer.wet, 100)
        case "load": return num(x, \.mixer.load, 100)
        case "mix": return num(x, \.mixer.mix, 100)
        case "mixerFlow": return num(x, \.mixer.flow, 100)
        case "loadAfterStroke": return flag(x, \.loadAfterStroke)
        case "cleanAfterStroke": return flag(x, \.cleanAfterStroke)
        case "loadSolidColorsOnly": return flag(x, \.loadSolidColorsOnly)
        case "sampleAllLayers":
            switch t {
            case .magicWand: return flag(smart, \.sampleAllLayers)
            case .magicEraser: return flag(e, \.sampleAll)
            case .paintBucket: return flag(p, \.bucketSampleAll)
            default: return Binding(get: { .flag(x.sampleAll.contains(t)) }, set: { if $0.flag == true { x.sampleAll.insert(t) } else { x.sampleAll.remove(t) } })
            }
        case "tolerance": return t == .magicWand ? num(smart, \.tolerance) : t == .magicEraser ? num(e, \.magicTolerance) : t == .paintBucket ? num(p, \.bucketTolerance) : num(e, \.tolerance)
        case "antiAlias": return t == .magicWand ? flag(smart, \.antiAlias) : t == .magicEraser ? flag(e, \.antiAlias) : flag(p, \.bucketAntiAlias)
        case "contiguous": return t == .magicWand ? flag(smart, \.contiguous) : t == .magicEraser ? flag(e, \.contiguous) : flag(p, \.bucketContiguous)
        case "fillOpacity": return t == .gradient ? num(p, \.gradientOpacity) : t == .magicEraser ? num(e, \.magicOpacity) : num(p, \.bucketOpacity)
        case "sampling": return choice(e, \.sampling)
        case "limits": return choice(e, \.limits)
        case "protectForeground": return flag(e, \.protectForeground)
        case "gradient": return Binding(get: { ToolGradient.value(p.gradient) }, set: { if let g = ToolGradient.choice($0) { p.gradient = g } })
        case "gradientStyle": return choice(p, \.gradientStyle)
        case "reverse": return flag(p, \.gradientReverse)
        case "transparency": return flag(p, \.gradientTransparency)
        case "aligned": return flag(CloneSources.shared, \.aligned)
        case "autoSelect": return flag(session, \.autoSelect)
        case "alignToCanvas": return flag(MoveToolSettings.shared, \.alignToCanvas)
        case "selection": return t == .magicWand ? choice(smart, \.wandMode) : t == .quickSelection ? choice(smart, \.quickMode) : t == .objectSelection ? choice(smart, \.objectMode) : choice(sel, \.options.mode)
        case "feather": return num(sel, \.options.feather)
        case "style": return choice(sel, \.options.style)
        case "ratioWidth": return num(sel, \.options.ratioW)
        case "ratioHeight": return num(sel, \.options.ratioH)
        case "width": return t == .magneticLasso ? num(lasso, \.options.width) : num(sel, \.options.fixedW)
        case "height": return num(sel, \.options.fixedH)
        case "contrast": return num(lasso, \.options.contrast)
        case "frequency": return num(lasso, \.options.frequency)
        case "tabletPressure": return flag(lasso, \.options.tabletPressure)
        case "crop": return whole(crop, \.settings.spec)
        case "deleteCroppedPixels": return flag(crop, \.settings.deletePixels)
        case "cropFill": return choice(crop, \.settings.fill)
        case "patch": return whole(ca, \.patch)
        case "contentAwareMove": return whole(ca, \.move)
        case "pupilSize": return num(ca, \.pupilSize)
        case "darken": return num(ca, \.darken)
        case "character": return whole(type, \.defaultRun)
        case "paragraph": return whole(type, \.defaultParagraph)
        case "shape": return flag(sh, \.penShape)
        case "operation": return choice(path, \.operation)
        case "autoAddDelete": return flag(path, \.autoAddDelete)
        case "rubberBand": return flag(path, \.rubberBand)
        case "curveFit": return num(path, \.curveFit)
        case "shapeMode": return choice(sh, \.mode)
        case "combine":
            return Binding(get: { if case .op(let o) = sh.combine { .text(o.rawValue) } else { .text("newLayer") } },
                           set: { v in if let n = v.text { sh.combine = PathOperation(rawValue: n).map { .op($0) } ?? .newLayer } })
        case "fill": return paint(\.fill)
        case "stroke": return paint(\.strokePaint)
        case "strokeWidth": return num(sh, \.strokeWidth)
        case "strokeAlign": return choice(sh, \.strokeAlign)
        case "strokeCaps": return choice(sh, \.strokeCap)
        case "strokeCorners": return choice(sh, \.strokeJoin)
        case "strokeDash": return whole(sh, \.strokeDash)
        case "cornerRadius": return t == .triangle ? num(CustomShapeSettings.shared, \.triangleCorner) : t == .polygon ? num(sh, \.polygonCorner) : num(sh, \.cornerRadius)
        case "sides": return int(sh, \.sides)
        case "starRatio": return num(sh, \.starRatio)
        case "weight": return num(sh, \.lineWeight)
        case "arrowheads": return whole(sh, \.arrows)
        case "customShape": return Binding(get: { .text(CustomShapeSettings.shared.shapeID) }, set: { if let v = $0.text { CustomShapeSettings.shared.shapeID = v } })
        case "sizing": return choice(CustomShapeSettings.shared, \.sizing)
        default: return nil
        }
    }

    static func has(_ t: PSTool) -> Bool { ToolSettings.table[t.rawValue] != nil }

    static func read(_ t: PSTool) -> [String: PresetValue] {
        var out: [String: PresetValue] = [:]
        for s in ToolSettings.of(t.rawValue) { out[s.key] = binding(s.key, for: t)?.get() }
        return out
    }

    static func write(_ v: [String: PresetValue], to t: PSTool) {
        // in the table's order: a brush first, then its size and hardness
        for s in ToolSettings.of(t.rawValue) { if let x = v[s.key].flatMap(s.fitted) { binding(s.key, for: t)?.set(x) } }
    }

    /// Reset Tool.
    static func reset(_ t: PSTool) {
        for s in ToolSettings.of(t.rawValue) {
            if let d = s.standard { binding(s.key, for: t)?.set(d) }
            else if s.key == "character" { TypeEditor.shared.defaultRun = TypeEditor.standardRun }
            else if s.key == "paragraph" { TypeEditor.shared.defaultParagraph = TypeEditor.standardParagraph }
        }
    }
    static func resetAll() { for t in PSTool.allCases { reset(t) } }
}

/// The presets, for the panel and the options bar's picker.
@MainActor @Observable final class ToolPresets {
    static let shared = ToolPresets()
    private static let onlyKey = "ps.toolPresets.currentToolOnly", sizeKey = "ps.toolPresets.view"
    enum Look: String, CaseIterable, Identifiable {
        case text, small, large
        var id: String { rawValue }
        var label: String { switch self { case .text: "Text Only"; case .small: "Small List"; case .large: "Large List" } }
    }

    private(set) var saved: [ToolPreset] = ToolPresetLibrary.shared.saved
    /// The preset picked last.
    var picked: String?
    var currentOnly: Bool { didSet { UserDefaults.standard.set(currentOnly, forKey: Self.onlyKey) } }
    var look: Look { didSet { UserDefaults.standard.set(look.rawValue, forKey: Self.sizeKey) } }
    /// Sort By Tool; off, the user's come in the order they were made.
    var byTool = false

    private init() {
        currentOnly = UserDefaults.standard.object(forKey: Self.onlyKey) as? Bool ?? true
        look = UserDefaults.standard.string(forKey: Self.sizeKey).flatMap(Look.init) ?? .small
    }

    func reload() {
        saved = ToolPresetLibrary.shared.saved
        if let p = picked, !(saved + ToolPreset.builtIn).contains(where: { $0.id == p }) { picked = nil }
    }

    func shown(for t: PSTool) -> [ToolPreset] {
        let all = saved + ToolPreset.builtIn
        if currentOnly { return all.filter { $0.tool == t.rawValue } }
        guard byTool else { return all }
        let order = PSTool.groups.flatMap { $0 }.map(\.rawValue)
        return order.flatMap { t in all.filter { $0.tool == t } }
    }
    func isOwn(_ p: ToolPreset) -> Bool { saved.contains { $0.id == p.id } }

    /// Takes the tool in hand with a preset's options.
    func choose(_ p: ToolPreset) {
        guard let t = PSTool(rawValue: p.tool) else { return }
        let s = DocumentSession.shared
        if s.tool != t { s.tool = t }
        ToolOptions.write(p.settings, to: t)
        if let c = p.foreground { s.foreground = c }
        if let c = p.background { s.background = c }
        picked = p.id
    }

    @discardableResult func add(_ name: String, color: Bool) -> ToolPreset? {
        let s = DocumentSession.shared, t = s.tool, c = color && ToolSettings.colored.contains(t.rawValue)
        return attempt {
            let p = try ToolPresetLibrary.shared.add(ToolPreset(name, tool: t.rawValue, ToolOptions.read(t), foreground: c ? s.foreground : nil, background: c ? s.background : nil))
            reload()
            picked = p.id
            return p
        }
    }
    func rename(_ p: ToolPreset, to n: String) { attempt { try PresetLibraries.rename(.tools, p.id, to: n) }; reload() }
    func delete(_ p: ToolPreset) { attempt { try PresetLibraries.delete(.tools, [p.id]) }; reload() }

    @discardableResult private func attempt<T>(_ body: () throws -> T) -> T? {
        do { return try body() } catch { DocumentSession.shared.alert = error.localizedDescription; return nil }
    }

    var suggestedName: String { ToolPreset.suggestedName(DocumentSession.shared.tool.rawValue, among: (saved + ToolPreset.builtIn).map(\.name)) }
}
