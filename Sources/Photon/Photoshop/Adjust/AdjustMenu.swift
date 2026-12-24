import AppKit
import PhotonCore
import SwiftUI

/// Image ▸ Adjustments ▸ Shadows/Highlights…, Match Color…, Replace Color… and Equalize, and Edit ▸
/// Sky Replacement… (none has a key in Photoshop's Mac defaults). Shadows/Highlights is a smart
/// filter (so on a smart object it stays editable); the other three change a pixel layer's pixels,
/// as in Photoshop, and offer to rasterize a smart object first.
struct ShadowsHighlightsMenuItem: View {
    let doc: DocumentModel?
    var body: some View {
        Button("Shadows/Highlights…") { SmartFilterDialog.open(.shadowsHighlights, in: doc, values: ShadowsHighlightsUI.shared.defaults) }
            .disabled(doc?.canAddSmartFilter != true || SmartFilterDialog.current != nil)
    }
}

struct PixelAdjustMenuItems: View {
    let doc: DocumentModel?
    var body: some View {
        let off = !PixelAdjustCommands.canRun(doc), gray = doc?.document.canvas.isGray == true
        Button("Match Color…") { PixelAdjustCommands.present(.match, doc) }.disabled(off || gray)
        Button("Replace Color…") { PixelAdjustCommands.present(.replace, doc) }.disabled(off || gray)
        Button("Equalize") { PixelAdjustCommands.present(.equalize, doc) }.disabled(off)
    }
}

@MainActor enum PixelAdjustCommands {
    enum Command: String { case match, replace, equalize }

    /// Enabled on one layer that has, or can be turned into, pixels.
    static func canRun(_ doc: DocumentModel?) -> Bool {
        guard let doc, doc.selectedLayerIDs.count == 1, let l = doc.activeLayer, !doc.transformState.isActive else { return false }
        switch PixelAdjust.blocker(l) {
        case nil, .smartObject, .mustRasterize: return true
        default: return false
        }
    }

    /// Answers the rasterize question without asking (the harness).
    static var rasterizeAnswer: Bool?

    /// True when the layer has pixels to work on, asking to rasterize one that doesn't.
    /// The dialogs then work as if it had been (`rasterize` on their final step).
    static func ready(_ doc: DocumentModel) -> (Bool, rasterize: Bool) {
        guard let l = doc.activeLayer else { return (false, false) }
        guard let b = PixelAdjust.blocker(l) else { return (true, false) }
        let what: String
        switch b {
        case .smartObject: what = b.localizedDescription + " Rasterize the smart object?"
        case .mustRasterize(_, let kind): what = "This \(kind) layer must be rasterized before proceeding. It will no longer be editable as \(kind == "type" ? "text" : "a \(kind)"). Rasterize the layer?"
        default:
            DocumentSession.shared.alert = b.localizedDescription
            return (false, false)
        }
        if let a = rasterizeAnswer { return (a, a) }
        let al = NSAlert()
        al.messageText = what
        al.addButton(withTitle: "OK")
        al.addButton(withTitle: "Cancel")
        let ok = al.runModal() == .alertFirstButtonReturn
        return (ok, ok)
    }

    static func present(_ c: Command, _ doc: DocumentModel?) {
        guard let doc, canRun(doc) else { NSSound.beep(); return }
        let (ok, rasterize) = ready(doc)
        guard ok else { return }
        switch c {
        case .match: MatchColorDialog.present(doc, rasterize: rasterize)
        case .replace: ReplaceColorDialog.present(doc, rasterize: rasterize)
        case .equalize:
            // Photoshop only asks when there is a selection
            if doc.selection == nil { run(.equalize(.selectedAreaOnly), doc, rasterize: rasterize) } else { EqualizeDialog.present(doc, rasterize: rasterize) }
        }
    }

    /// Set while a command works on the full-size pixels (the badge over the canvas).
    static var lastTask: Task<Void, Never>?

    /// The command on the active layer at full size: one History step.
    static func run(_ op: PixelAdjust.Operation, _ doc: DocumentModel, rasterize: Bool) {
        let sel = doc.selection, renderer = doc.renderer
        run(op.label, doc) { d, id in try PixelAdjust.apply(op, to: id, selection: sel, rasterize: rasterize, in: &d, renderer: renderer) }
    }

    /// `work` on a copy of the document, off the main thread; then the active layer it made, as one History step.
    static func run(_ label: String, _ doc: DocumentModel, _ work: @escaping @Sendable (inout PhotonDocument, UUID) throws -> Void) {
        guard let id = doc.activeLayerID else { return }
        let start = doc.document
        ContentAwareUI.shared.busy = label + "…"
        lastTask = Task {
            let r: Result<PhotonDocument, Error> = await Task.detached(priority: .userInitiated) {
                var d = start
                do { try work(&d, id); return .success(d) } catch { return .failure(error) }
            }.value
            ContentAwareUI.shared.busy = nil
            switch r {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(let d):
                // the document may have changed while it ran (an outside edit): only this layer is taken
                guard let l = d.layer(id), doc.document.layer(id) != nil else { return }
                doc.change(label: label) { $0.update(id) { $0 = l } }
            }
        }
    }
}

// MARK: - Equalize

@MainActor enum EqualizeDialog {
    static func present(_ doc: DocumentModel, rasterize: Bool) {
        PSDialog.present { close in
            EqualizeView { area in
                close()
                if let area { PixelAdjustCommands.run(.equalize(area), doc, rasterize: rasterize) }
            }
        }
    }
}

struct EqualizeView: View {
    let finish: (EqualizeArea?) -> Void
    @State private var area: EqualizeArea = .selectedAreaOnly

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Equalize").font(.headline)
                Picker("", selection: $area) { ForEach(EqualizeArea.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .pickerStyle(.radioGroup).labelsHidden()
            }
            VStack(spacing: 8) {
                Button("OK") { finish(area) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(nil) }, reset: { area = .selectedAreaOnly }).frame(width: 90)
            }
        }
    }
}

// MARK: - Shadows/Highlights in the smart filter dialog

/// What the Shadows/Highlights dialog remembers: Show More Options, and the values Save Defaults keeps.
@MainActor @Observable final class ShadowsHighlightsUI {
    static let shared = ShadowsHighlightsUI()
    private static var quiet: Bool { CommandLine.arguments.contains("--harness") }

    var showMore: Bool = quiet ? false : UserDefaults.standard.bool(forKey: "shadowsHighlights.more") {
        didSet { if !Self.quiet { UserDefaults.standard.set(showMore, forKey: "shadowsHighlights.more") } }
    }
    /// The dialog opens with these (Photoshop's until Save Defaults changes them).
    var defaults: [String: Double] = {
        let base = SmartFilterKind.shadowsHighlights.defaults
        if quiet { return base }
        return base.merging(UserDefaults.standard.dictionary(forKey: "shadowsHighlights.defaults") as? [String: Double] ?? [:]) { $1 }
    }() {
        didSet { if !Self.quiet { UserDefaults.standard.set(defaults, forKey: "shadowsHighlights.defaults") } }
    }
}

/// The settings part of the dialog, as Photoshop groups it: Shadows and Highlights with just their
/// Amounts, or (Show More Options) Amount, Tone and Radius each, and Adjustments.
struct ShadowsHighlightsSettings: View {
    @Binding var filter: SmartFilter
    @Bindable private var ui = ShadowsHighlightsUI.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            group("Shadows", ["shadows"], more: ["shadowtone", "shadowradius"])
            group("Highlights", ["highlights"], more: ["highlighttone", "highlightradius"])
            if ui.showMore { group("Adjustments", ["color", "midtone", "blackclip", "whiteclip"], more: []) }
            HStack {
                if ui.showMore {
                    Button("Save Defaults") { ui.defaults = filter.values }.controlSize(.small)
                        .help("The dialog opens with these values from now on (⇧-click: Photoshop's own again)")
                        .simultaneousGesture(TapGesture().modifiers(.shift).onEnded { ui.defaults = SmartFilterKind.shadowsHighlights.defaults })
                }
                Spacer()
                Toggle("Show More Options", isOn: $ui.showMore).toggleStyle(.checkbox)
            }
        }
    }

    private func group(_ title: String, _ keys: [String], more: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(white: 0.75))
            ForEach(keys + (ui.showMore ? more : []), id: \.self) { k in
                if let p = SmartFilterKind.shadowsHighlights.param(k) { row(p, short: p.label.replacingOccurrences(of: title + " ", with: "")) }
            }
        }
    }

    private func row(_ p: SmartFilterParam, short: String) -> some View {
        AdjustRow(title: short, value: Binding(get: { filter.value(p.key) }, set: { filter[p.key] = $0 }), range: p.min...p.max, unit: p.unit,
                  decimals: p.decimals, reset: p.defaultValue, curved: p.isPixels || p.key.hasSuffix("clip"))
    }
}

/// A dialog row: name, slider, number, unit. Double-click the slider to reset; ↑ / ↓ step the number.
struct AdjustRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = ""
    var decimals = 0
    var reset: Double = 0
    var labelWidth: CGFloat = 78
    /// Small values get most of the slider (radii, clips).
    var curved = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(title + ":").frame(width: labelWidth, alignment: .trailing)
            Slider(value: Binding(get: { t(value) }, set: { value = round(v($0)) }), in: 0...1).controlSize(.small)
                .resetsOnDoubleClick { value = reset }
            TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number.precision(.fractionLength(0...decimals)).grouping(.never))
                .textFieldStyle(.roundedBorder).frame(width: 58).multilineTextAlignment(.trailing).focused($focused)
                .psArrowSteps(focused: focused) { up, shift in value = FieldStepping.arrow(value, up: up, shift: shift, in: range) }
            Text(unit).foregroundStyle(.secondary).frame(width: 18, alignment: .leading)
        }
    }

    private func t(_ v: Double) -> Double {
        let x = min(max((v - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
        return curved ? pow(x, 1.0 / 3) : x
    }
    private func v(_ t: Double) -> Double { range.lowerBound + (curved ? t * t * t : t) * (range.upperBound - range.lowerBound) }
    private func round(_ v: Double) -> Double { let k = pow(10, Double(decimals)); return (v * k).rounded() / k }
}
