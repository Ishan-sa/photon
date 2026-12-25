import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Image ▸ Analysis: the scale, the data points, Record Measurements and Place Scale Marker.

/// The Measurement Log as the app has it: the library's file, the rows picked and how they're sorted.
@MainActor @Observable final class MeasurementLogModel {
    static let shared = MeasurementLogModel()
    private(set) var sheet = MeasurementLog.shared.sheet
    var picked: Set<UUID> = []
    /// Label is `.some(nil)`; nil: as they were recorded.
    private(set) var sort: DataPoint??
    private(set) var ascending = true
    private var clicked: UUID?

    var rows: [MeasurementRow] { sort.map { sheet.sorted(by: $0, ascending: ascending) } ?? sheet.rows }
    var columns: [DataPoint] { sheet.columns }

    /// What photon-cli and other windows wrote.
    func reload() { let s = MeasurementLog.shared.sheet; if s != sheet { sheet = s; picked.formIntersection(s.rows.map(\.id)) } }

    @discardableResult
    func change<T>(_ body: (inout MeasurementSheet) throws -> T) -> T? {
        do {
            let r = try MeasurementLog.shared.change(body)
            reload()
            return r
        } catch { DocumentSession.shared.alert = error.localizedDescription; return nil }
    }

    /// A click on a column's name sorts by it; another turns it round.
    func sort(by p: DataPoint?) {
        if sort == .some(p) { ascending.toggle() } else { sort = .some(p); ascending = true }
    }

    /// A click on a row: ⌘ adds or takes away, ⇧ picks up to it.
    func click(_ id: UUID, _ flags: NSEvent.ModifierFlags = []) {
        if flags.contains(.command) { picked.formSymmetricDifference([id]) }
        else if flags.contains(.shift), let c = clicked, let a = rows.firstIndex(where: { $0.id == c }), let b = rows.firstIndex(where: { $0.id == id }) {
            picked = Set(rows[min(a, b)...max(a, b)].map(\.id)); return
        } else { picked = [id] }
        clicked = id
    }

    func deletePicked() {
        let gone = picked
        change { s in s.rows.removeAll { gone.contains($0.id) } }
        picked = []
    }

    /// The rows picked, or all of them, as they're sorted.
    var exported: [MeasurementRow] { picked.isEmpty ? rows : rows.filter { picked.contains($0.id) } }
    func export() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.plainText]
        p.nameFieldStringValue = "Measurements.txt"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try MeasurementSheet.export(exported, columns: columns, to: u) } catch { DocumentSession.shared.alert = error.localizedDescription }
    }
}

@MainActor enum MeasurementLogUI {
    static var isShowing: Bool { WorkspaceController.shared.layout.measurementLogVisible }
    static func toggle() { WorkspaceController.shared.update(animated: false) { $0.measurementLogVisible.toggle() } }
    static func show() { if !isShowing { toggle() } }
}

extension DocumentModel {
    /// What Record Measurements would measure: the Ruler's line or the counts while that tool is chosen,
    /// else the selection, else whichever there is.
    var measurementSource: MeasurementSource? {
        let tool = DocumentSession.shared.tool, counted = document.activeCountGroup?.markers.isEmpty == false
        if tool == .ruler, ruler != nil { return .ruler }
        if tool == .count, counted { return .count }
        return selection != nil ? .selection : ruler != nil ? .ruler : counted ? .count : nil
    }

    /// Image ▸ Analysis ▸ Record Measurements: into the log, which opens. The document doesn't change.
    func recordMeasurements() {
        guard let source = measurementSource else { return }
        if transformState.isActive { commitTransform() }
        let what: Measuring.What
        switch source {
        case .ruler: what = .ruler(ruler!)
        case .count: what = .count(document.activeCountGroup!.markers.count)
        case .selection:
            do {
                let a = try Measuring.areas(of: selection!, in: document, renderer: renderer)
                what = .areas(a.all, a.each)
            } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        }
        let name = title, scale = document.scale
        if let new = MeasurementLogModel.shared.change({ $0.record(what, document: name, scale: scale) }) { MeasurementLogModel.shared.picked = Set(new.map(\.id)) }
        MeasurementLogUI.show()
    }

    func setMeasurementScale(_ s: MeasurementScale) {
        guard s != document.scale else { return }
        change(label: "Measurement Scale") { $0.measurementScale = s == .standard ? nil : s }
    }
}

// MARK: Set Measurement Scale ▸ Custom…

/// The Measurement Scale window: floating, so the Ruler can draw along something whose length is known.
@MainActor @Observable final class MeasurementScaleModel {
    let doc: DocumentModel
    var scale: MeasurementScale
    private var ruler: RulerMeasure?
    static var current: MeasurementScaleModel?

    init(_ doc: DocumentModel) { self.doc = doc; scale = doc.document.scale; ruler = doc.ruler; if let r = doc.ruler { take(r) } }

    /// The Ruler's line is the pixel length.
    func take(_ r: RulerMeasure) { scale.pixelLength = max(1, (r.length * 100).rounded() / 100) }
    var presets: [MeasurementSheet.ScalePreset] { MeasurementLogModel.shared.sheet.presets }
    var preset: String { scale == .standard ? "Default" : presets.first { $0.scale == scale }?.name ?? "Custom" }
    func pick(_ name: String) {
        if name == "Default" { scale = .standard } else if let p = presets.first(where: { $0.name == name }) { scale = p.scale }
    }
    func save(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces), s = scale
        guard !n.isEmpty, !["Default", "Custom"].contains(n), s.problem == nil else { return }
        MeasurementLogModel.shared.change { $0.presets.removeAll { $0.name == n }; $0.presets.append(.init(name: n, scale: s)) }
    }
    func deletePreset() { let n = preset; MeasurementLogModel.shared.change { $0.presets.removeAll { $0.name == n } } }
}

@MainActor enum MeasurementScaleDialog {
    static func canOpen(_ doc: DocumentModel?) -> Bool { doc != nil && !AdjustPanel.isOpen && MeasurementScaleModel.current == nil }
    static func present(_ doc: DocumentModel) {
        guard canOpen(doc) else { return }
        MeasurementLogModel.shared.reload()
        let m = MeasurementScaleModel(doc)
        MeasurementScaleModel.current = m
        DocumentSession.shared.tool = .ruler
        if !AdjustPanel.present("Measurement Scale", cancel: { finish(false) }, { MeasurementScaleView(model: m, finish: { finish($0) }) }) { MeasurementScaleModel.current = nil }
    }
    static func finish(_ ok: Bool) {
        guard let m = MeasurementScaleModel.current, !ok || m.scale.problem == nil else { return }
        MeasurementScaleModel.current = nil
        AdjustPanel.close()
        if ok { m.doc.setMeasurementScale(m.scale) }
    }
}

private struct MeasurementScaleView: View {
    @Bindable var model: MeasurementScaleModel
    let finish: (Bool) -> Void
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                row("Presets:") {
                    Picker("", selection: Binding(get: { model.preset }, set: { model.pick($0) })) {
                        if model.preset == "Custom" { Text("Custom").tag("Custom") }
                        Text("Default").tag("Default")
                        ForEach(model.presets, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden().frame(width: 180, alignment: .leading)
                }
                row("Pixel Length:") { TextField("", value: $model.scale.pixelLength, format: .number.precision(.fractionLength(0...4)).grouping(.never)).frame(width: 100) }
                row("Logical Length:") { TextField("", value: $model.scale.logicalLength, format: .number.precision(.fractionLength(0...6)).grouping(.never)).frame(width: 100) }
                row("Logical Units:") { TextField("", text: $model.scale.units).frame(width: 180) }
                Text(model.scale.problem ?? model.scale.text).font(.caption).foregroundStyle(model.scale.problem == nil ? Color.secondary : .orange)
                Text("Drag with the Ruler along something whose length you know to set the pixel length.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .textFieldStyle(.roundedBorder).frame(width: 300, alignment: .leading)
            VStack(spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).disabled(model.scale.problem != nil)
                Button("Cancel") { finish(false) }.keyboardShortcut(.cancelAction)
                Button("Save Preset…") { name = ""; naming = true }.disabled(model.scale.problem != nil || model.preset != "Custom")
                    .popover(isPresented: $naming) {
                        HStack {
                            TextField("Preset name", text: $name).textFieldStyle(.roundedBorder).frame(width: 160)
                            Button("Save") { model.save(name); naming = false }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .padding(12)
                    }
                Button("Delete Preset") { model.deletePreset() }.disabled(["Custom", "Default"].contains(model.preset))
            }
            .fixedSize()
        }
        .onChange(of: model.doc.ruler) { _, r in if let r { model.take(r) } }
    }

    private func row<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View {
        HStack { Text(t).frame(width: 100, alignment: .trailing); v() }
    }
}

// MARK: Select Data Points ▸ Custom…

struct DataPointsDialog: View {
    let close: () -> Void
    @State private var on: [MeasurementSource: Set<DataPoint>] = Self.start()

    static func start() -> [MeasurementSource: Set<DataPoint>] {
        MeasurementLogModel.shared.reload()
        return Dictionary(uniqueKeysWithValues: MeasurementSource.allCases.map { ($0, MeasurementLogModel.shared.sheet.points($0)) })
    }
    static func present() { PSDialog.present { close in DataPointsDialog(close: close) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Select Data Points").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                box("Common") { ForEach(MeasurementSource.common, id: \.self) { p in toggle(p, MeasurementSource.allCases) } }
                ForEach(MeasurementSource.allCases, id: \.self) { s in
                    box(s == .selection ? "Selections" : s.label) { ForEach(s.points, id: \.self) { p in toggle(p, [s]) } }
                }
            }
            Text("Common turns a data point on or off for all three.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Check All") { on = Dictionary(uniqueKeysWithValues: MeasurementSource.allCases.map { ($0, Set($0.points)) }) }
                Spacer()
                PSCancelButton(cancel: close, reset: { on = Self.start() })
                Button("OK") { let on = on; MeasurementLogModel.shared.change { s in for (k, v) in on { s.setPoints(v, for: k) } }; close() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func box<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(t).font(.system(size: 11, weight: .semibold)); v() }.frame(width: 160, alignment: .leading)
    }
    private func toggle(_ p: DataPoint, _ s: [MeasurementSource]) -> some View {
        Toggle(p.label, isOn: Binding(get: { s.allSatisfy { on[$0]?.contains(p) == true } }, set: { v in for k in s { if v { on[k, default: []].insert(p) } else { on[k]?.remove(p) } } })).font(.system(size: 11))
    }
}

// MARK: Place Scale Marker…

struct ScaleMarkerDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var m = BatchMemory.load(Self.key, ScaleMarker())
    @State private var replace = true

    static let key = "ps.scaleMarker"
    static func present(_ doc: DocumentModel) { PSDialog.present { close in ScaleMarkerDialog(doc: doc, close: close) } }

    var body: some View {
        let problem = m.problem(doc.document), old = !ScaleMarker.markers(in: doc.document).isEmpty, family = TypeFonts.family(of: m.font)
        VStack(alignment: .leading, spacing: 12) {
            Text("Measurement Scale Marker").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    Text("Length:").gridColumnAlignment(.trailing)
                    HStack { number($m.length); Text(doc.document.scale.units) }
                }
                GridRow {
                    Text("Font:")
                    HStack {
                        FontFamilyPopup(family: family, width: 150) { f in if let ps = TypeFonts.font(family: f, style: TypeFonts.style(of: m.font)) { m.font = ps } }
                        FontStylePopup(family: family, style: TypeFonts.style(of: m.font)) { m.font = $0 }
                    }
                }
                GridRow { Text("Font Size:"); HStack { number($m.fontSize); Text("pt") } }
                GridRow { Text(""); Toggle("Display Text", isOn: $m.displayText) }
                GridRow {
                    Text("Text Position:")
                    Picker("", selection: $m.textOnTop) { Text("Bottom").tag(false); Text("Top").tag(true) }.pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden().disabled(!m.displayText)
                }
                GridRow {
                    Text("Color:")
                    Picker("", selection: $m.white) { Text("Black").tag(false); Text("White").tag(true) }.pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                }
                if old { GridRow { Text(""); Toggle("Remove the marker that's there", isOn: $replace) } }
            }
            Text(problem ?? "\(Int(m.pixels(doc.document).rounded())) pixels long: \(doc.document.scale.text).").font(.caption).foregroundStyle(problem == nil ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { m = BatchMemory.load(Self.key, ScaleMarker()) })
                Button("OK") { BatchMemory.save(Self.key, m); close(); doc.placeScaleMarker(m, replacing: replace) }.keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .frame(width: 400)
    }
    private func number(_ v: Binding<Double>) -> some View {
        TextField("", value: v, format: .number.precision(.fractionLength(0...4)).grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 80).multilineTextAlignment(.trailing)
    }
}

extension DocumentModel {
    func placeScaleMarker(_ m: ScaleMarker, replacing: Bool) {
        if transformState.isActive { commitTransform() }
        var d = document
        do {
            let id = try m.place(in: &d, replacing: replacing)
            change(label: "Scale Marker") { $0 = d }
            selectedLayerIDs = [id]
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }
}
