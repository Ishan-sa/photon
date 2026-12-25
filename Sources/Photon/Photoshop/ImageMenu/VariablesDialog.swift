import AppKit
import PhotonCore
import SwiftUI

// Image ▸ Variables ▸ Define… and Data Sets…, one window with two pages, as Photoshop has it. The work is
// PhotonCore's Variables/.

/// A document as a data set would leave it, for the canvas while a dialog's Preview is on.
@MainActor @Observable final class DataSetPreview {
    static let shared = DataSetPreview()
    private var doc: UUID?
    private(set) var document: PhotonDocument?

    func shown(_ d: DocumentModel) -> PhotonDocument? { doc == d.id ? document : nil }
    func show(_ made: PhotonDocument?, for d: DocumentModel) {
        guard document != nil || made != nil else { return }
        document = made; doc = made == nil ? nil : d.id
        d.redraw()
    }
}

@MainActor @Observable final class VariablesModel {
    enum Page: String, CaseIterable { case define = "Define", dataSets = "Data Sets" }

    let doc: DocumentModel
    /// The document as the dialog has it: OK puts this in place.
    private(set) var work: PhotonDocument
    @ObservationIgnored private var opening: PhotonDocument
    /// The data sets Apply gave the layers, in turn.
    @ObservationIgnored private var applied: [DataSet] = []
    @ObservationIgnored private let pictures = DataSetPictures()
    @ObservationIgnored private var turn = 0

    private(set) var page: Page
    // Define
    private(set) var layer: UUID?
    var draft = LayerVariables() { didSet { if draft != oldValue { problem = check() } } }
    // Data Sets
    private(set) var set: UUID? { didSet { refresh() } }
    var variable: String?
    var preview = true { didSet { refresh() } }
    var problem: String?

    static var current: VariablesModel?

    init(_ doc: DocumentModel, page: Page) {
        self.doc = doc; work = doc.document; opening = doc.document; self.page = page
        let ids = layers.map(\.id)
        pick(doc.activeLayerID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first)
        if page == .dataSets { showSets() }
    }

    /// The Layer pop-up: every layer but the Background, from the top down.
    var layers: [DocLayer] { work.allLayers.reversed().filter { !$0.variableKinds.isEmpty } }
    var sets: [DataSet] { work.dataSets }
    var variables: [DocVariable] { work.variables }
    var current: DataSet? { self.set.flatMap(work.dataSet) }

    // MARK: Define

    func pick(_ id: UUID?) {
        guard store() else { return }
        layer = id
        draft = id.flatMap(work.layer)?.variables ?? LayerVariables()
        problem = nil
    }
    func step(_ by: Int) {
        let ids = layers.map(\.id)
        guard let i = layer.flatMap(ids.firstIndex), !ids.isEmpty else { return }
        pick(ids[(i + by + ids.count) % ids.count])
    }
    func has(_ k: LayerVariables.Kind) -> Bool { draft[k] != nil }
    func turn(_ k: LayerVariables.Kind, _ on: Bool) {
        if !on { draft[k] = nil; return }
        var d = work
        try? d.setVariables(draft, on: layer ?? UUID())
        draft[k] = (layer.flatMap(work.layer)?.variables?[k]) ?? d.freeVariableName(k)
    }

    private func check() -> String? {
        guard let layer else { return nil }
        var d = work
        do { try d.setVariables(draft, on: layer); return nil } catch { return error.localizedDescription }
    }
    /// The layer's variables as typed into the document; false when a name won't do.
    @discardableResult private func store() -> Bool {
        guard let layer, page == .define else { return true }
        do { try work.setVariables(draft, on: layer); problem = nil; return true } catch { problem = error.localizedDescription; return false }
    }

    // MARK: Data sets

    func go(_ p: Page) {
        guard p != page, store() else { return }
        page = p; problem = nil
        if p == .dataSets { showSets() } else { DataSetPreview.shared.show(nil, for: doc); if let layer { draft = work.layer(layer)?.variables ?? LayerVariables() } }
    }
    private func showSets() {
        if variable == nil || !variables.contains(where: { $0.name == variable }) { variable = variables.first?.name }
        set = current?.id ?? work.appliedDataSet.flatMap(work.dataSet)?.id ?? sets.first?.id
    }
    func choose(_ id: UUID?) { set = id }
    func move(_ by: Int) {
        guard !sets.isEmpty else { return }
        let i = sets.firstIndex { $0.id == set } ?? 0
        set = sets[(i + by + sets.count) % sets.count].id
    }
    func newSet() {
        // the values the layers have, or the set's that is showing
        let s = DataSet(name: work.nextDataSetName(), values: current?.values ?? work.currentValues)
        work.dataSets.append(s)
        set = s.id
    }
    func deleteSet() {
        guard let i = sets.firstIndex(where: { $0.id == set }) else { return }
        work.dataSets.remove(at: i)
        set = sets.isEmpty ? nil : sets[min(i, sets.count - 1)].id
    }
    func edit(_ body: (inout DataSet) -> Void) {
        guard let i = sets.firstIndex(where: { $0.id == set }) else { return }
        body(&work.dataSets[i])
        refresh()
    }
    func value(_ name: String) -> String { current?.values[name] ?? "" }

    func add(_ made: PhotonDocument) {
        work.dataSets = made.dataSets
        set = made.dataSets.first { s in !opening.dataSets.contains(s) }?.id ?? made.dataSets.first?.id
    }

    /// Apply: the layers take the set's values; the dialog stays open.
    func apply() {
        guard let s = current else { return }
        do {
            work = try s.apply(to: work, package: doc.package, pictures: pictures)
            work.appliedDataSet = s.id
            applied.append(s)
            problem = nil
            refresh()
        } catch { problem = error.localizedDescription }
    }

    private(set) var working = false
    private func refresh() {
        turn += 1
        guard page == .dataSets, preview, let s = current else { return DataSetPreview.shared.show(page == .dataSets && !applied.isEmpty ? work : nil, for: doc) }
        let now = turn, from = work, package = doc.package, kept = pictures
        working = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try s.apply(to: from, package: package, pictures: kept) } }.value
            guard now == turn else { return }
            working = false
            switch r {
            case .success(let d): problem = nil; DataSetPreview.shared.show(d, for: doc)
            case .failure(let e): problem = e.localizedDescription
            }
        }
    }

    /// OK: one step. The window isn't modal, so what was done to the document meanwhile stays.
    func commit() -> Bool {
        guard store() else { return false }
        var made = work
        if doc.document != opening {
            made = doc.document
            for l in made.allLayers { let v = work.layer(l.id)?.variables; if l.variables != v { made.update(l.id) { $0.variables = v } } }
            made.dataSets = work.dataSets
            do { for s in applied { made = try s.apply(to: made, package: doc.package, pictures: pictures) } } catch { problem = error.localizedDescription; return false }
            made.appliedDataSet = work.appliedDataSet
        }
        guard made != doc.document else { return true }
        let label = applied.isEmpty ? (page == .define && made.dataSets == doc.document.dataSets ? "Define Variables" : "Data Sets") : "Apply Data Set"
        doc.change(label: label) { $0 = made }
        return true
    }
}

@MainActor enum VariablesDialog {
    static func canOpen(_ doc: DocumentModel?, _ page: VariablesModel.Page) -> Bool {
        guard let d = doc?.document, !d.canvas.isFlat, !AdjustPanel.isOpen else { return false }
        return page == .define ? d.allLayers.contains { !$0.variableKinds.isEmpty } : !d.variables.isEmpty
    }

    static func present(_ doc: DocumentModel, _ page: VariablesModel.Page) {
        guard VariablesModel.current == nil else { return }
        if doc.transformState.isActive { doc.commitTransform() }
        let m = VariablesModel(doc, page: page)
        VariablesModel.current = m
        if !AdjustPanel.present("Variables", cancel: { finish(false) }, { VariablesView(model: m, finish: { finish($0) }) }) { VariablesModel.current = nil }
    }

    static func finish(_ ok: Bool) {
        guard let m = VariablesModel.current else { return }
        if ok, !m.commit() { return }
        VariablesModel.current = nil
        AdjustPanel.close()
        DataSetPreview.shared.show(nil, for: m.doc)
    }
}

struct VariablesView: View {
    @Bindable var model: VariablesModel
    let finish: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: Binding(get: { model.page }, set: { model.go($0) })) {
                    ForEach(VariablesModel.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().frame(width: 140, alignment: .leading)
                if model.page == .define { DefineVariablesPage(model: model) } else { DataSetsPage(model: model) }
                Spacer(minLength: 0)
                Text(model.problem ?? " ").font(.caption).foregroundStyle(.orange).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 440, height: 440, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90).disabled(model.page == .define && model.problem != nil)
                Button("Cancel") { finish(false) }.keyboardShortcut(.cancelAction).frame(width: 90)
                if model.page == .define {
                    Button("Previous") { model.step(-1) }.frame(width: 90).disabled(model.layers.count < 2 || model.problem != nil)
                    Button("Next") { model.step(1) }.frame(width: 90).disabled(model.layers.count < 2 || model.problem != nil)
                } else {
                    Button("Apply") { model.apply() }.frame(width: 90).disabled(model.current == nil)
                    Button("Import…") { ImportDataSetsDialog.present(into: model) }.frame(width: 90).disabled(model.variables.isEmpty)
                    Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
                    if model.working { ProgressView().controlSize(.small) }
                }
            }
        }
    }
}

private struct DefineVariablesPage: View {
    @Bindable var model: VariablesModel

    var body: some View {
        let l = model.layer.flatMap(model.work.layer), kinds = l?.variableKinds ?? []
        HStack {
            Text("Layer:")
            Picker("", selection: Binding(get: { model.layer }, set: { model.pick($0) })) {
                // Photoshop marks the layers that have variables with an asterisk
                ForEach(model.layers) { l in Text(l.name + ((l.id == model.layer ? !model.draft.isEmpty : l.variables != nil) ? "*" : "")).tag(Optional(l.id)) }
            }
            .labelsHidden().frame(width: 300, alignment: .leading)
        }
        GroupBox("Variable Type") {
            VStack(alignment: .leading, spacing: 12) {
                row(.visibility)
                if kinds.contains(.pixels) {
                    row(.pixels)
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            Text("Method:").gridColumnAlignment(.trailing)
                            Picker("", selection: $model.draft.method) { ForEach(LayerVariables.Method.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 130, alignment: .leading)
                        }
                        GridRow {
                            Text("Alignment:")
                            AnchorGrid(anchor: $model.draft.alignment).disabled(model.draft.method == .conform)
                        }
                        GridRow {
                            Text("")
                            Toggle("Clip to Bounding Box", isOn: $model.draft.clip).disabled(!model.draft.method.clips)
                        }
                    }
                    .padding(.leading, 22)
                    .disabled(!model.has(.pixels))
                    .opacity(model.has(.pixels) ? 1 : 0.45)
                }
                if kinds.contains(.text) { row(.text) }
            }
            .toggleStyle(.checkbox)
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ k: LayerVariables.Kind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(k.label, isOn: Binding(get: { model.has(k) }, set: { model.turn(k, $0) }))
            HStack {
                Text("Name:")
                TextField("", text: Binding(get: { model.draft[k] ?? "" }, set: { if model.has(k) { model.draft[k] = $0 } })).frame(width: 230)
                // the document's other variables of this kind: the same name makes it the same variable
                Menu("") { ForEach(model.variables.filter { $0.kind == k }) { v in Button(v.name) { model.draft[k] = v.name } } }
                    .menuStyle(.borderlessButton).frame(width: 18).disabled(!model.variables.contains { $0.kind == k })
            }
            .padding(.leading, 22).disabled(!model.has(k)).opacity(model.has(k) ? 1 : 0.45)
        }
    }
}

private struct DataSetsPage: View {
    @Bindable var model: VariablesModel

    var body: some View {
        GroupBox("Data Sets") {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Data Set:").gridColumnAlignment(.trailing)
                    HStack(spacing: 6) {
                        Picker("", selection: Binding(get: { model.set }, set: { model.choose($0) })) {
                            if model.sets.isEmpty { Text("None").tag(UUID?.none) }
                            ForEach(model.sets) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden().frame(width: 190, alignment: .leading).disabled(model.sets.isEmpty)
                        icon("arrowtriangle.left.fill", "Go to the previous data set") { model.move(-1) }.disabled(model.sets.count < 2)
                        icon("arrowtriangle.right.fill", "Go to the next data set") { model.move(1) }.disabled(model.sets.count < 2)
                        icon("plus.square", "Create a new data set based on the current data set") { model.newSet() }.disabled(model.variables.isEmpty)
                        icon("trash", "Delete this data set") { model.deleteSet() }.disabled(model.current == nil)
                    }
                }
                GridRow {
                    Text("Name:")
                    TextField("", text: Binding(get: { model.current?.name ?? "" }, set: { n in model.edit { $0.name = n } })).frame(width: 190).disabled(model.current == nil)
                }
            }
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
        GroupBox("Variables") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Name:")
                    Picker("", selection: $model.variable) { ForEach(model.variables) { Text($0.name).tag(Optional($0.name)) } }.labelsHidden().frame(width: 230, alignment: .leading)
                }
                if let v = model.variables.first(where: { $0.name == model.variable }) { VariableValue(model: model, variable: v).frame(height: 62, alignment: .topLeading).disabled(model.current == nil) }
                Table(model.variables, selection: $model.variable) {
                    TableColumn("Name") { Text($0.name).lineLimit(1) }
                    TableColumn("Value") { v in Text(shown(v)).lineLimit(1).truncationMode(v.kind == .pixels ? .middle : .tail) }
                    TableColumn("Layer") { v in Text(v.layers.compactMap { model.work.layer($0)?.name }.joined(separator: ", ")).lineLimit(1) }
                }
                .tableStyle(.bordered).frame(height: 140)
            }
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func shown(_ v: DocVariable) -> String {
        guard model.current != nil else { return "" }
        let s = model.value(v.name)
        switch v.kind {
        case .visibility: return DataSet.visible(s) == false ? "Invisible" : "Visible"
        case .pixels: return s.isEmpty ? "Do Not Replace" : (s as NSString).lastPathComponent
        case .text: return s.replacingOccurrences(of: "\n", with: " ")
        }
    }
    private func icon(_ s: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: s).frame(width: 16, height: 14) }.help(help)
    }
}

private struct VariableValue: View {
    @Bindable var model: VariablesModel
    let variable: DocVariable

    private func set(_ s: String) { model.edit { $0.values[variable.name] = s } }

    var body: some View {
        let s = model.value(variable.name)
        HStack(alignment: .top) {
            Text("Value:")
            switch variable.kind {
            case .visibility:
                Picker("", selection: Binding(get: { DataSet.visible(s) ?? true }, set: { set($0 ? "true" : "false") })) { Text("Visible").tag(true); Text("Invisible").tag(false) }
                    .pickerStyle(.radioGroup).labelsHidden()
            case .pixels:
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Select File…") { choose() }
                        Button("Do Not Replace") { set("") }.disabled(s.isEmpty)
                    }
                    Text(s.isEmpty ? "Do Not Replace" : s).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(width: 340, alignment: .leading).help(s)
                }
            case .text:
                TextEditor(text: Binding(get: { s }, set: { set($0) })).font(.body).frame(width: 340, height: 56).border(Color.secondary.opacity(0.4))
            }
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: model.doc)
        guard p.runModal() == .OK, let u = p.url else { return }
        if SourceFiles.opens(u) { set(u.path) } else { model.problem = "\(u.lastPathComponent) isn't a picture Photon opens." }
    }
}

// MARK: - Apply Data Set

/// Image ▸ Apply Data Set…: the document's data sets, the picked one on the canvas while Preview is on.
@MainActor @Observable final class ApplyDataSetModel {
    let doc: DocumentModel
    var set: UUID? { didSet { if set != oldValue { refresh() } } }
    var preview = true { didSet { refresh() } }
    private(set) var problem: String?
    @ObservationIgnored private let pictures = DataSetPictures()
    @ObservationIgnored private var turn = 0
    static var current: ApplyDataSetModel?

    init(_ doc: DocumentModel) {
        self.doc = doc
        set = doc.document.appliedDataSet.flatMap(doc.document.dataSet)?.id ?? doc.document.dataSets.first?.id
        refresh()
    }

    func refresh() {
        turn += 1
        guard preview, let s = set.flatMap(doc.document.dataSet) else { return DataSetPreview.shared.show(nil, for: doc) }
        let now = turn, from = doc.document, package = doc.package, kept = pictures
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try s.apply(to: from, package: package, pictures: kept) } }.value
            guard now == turn, Self.current === self else { return }
            switch r {
            case .success(let d): problem = nil; DataSetPreview.shared.show(d, for: doc)
            case .failure(let e): problem = e.localizedDescription; DataSetPreview.shared.show(nil, for: doc)
            }
        }
    }

    func apply() -> Bool {
        guard let s = set.flatMap(doc.document.dataSet) else { return false }
        if let e = doc.applyDataSet(s, pictures: pictures) { problem = e; return false }
        return true
    }
}

extension DocumentModel {
    /// Gives the layers a data set's values, in one step. What went wrong, or nil.
    @discardableResult
    func applyDataSet(_ s: DataSet, pictures: DataSetPictures = DataSetPictures()) -> String? {
        if transformState.isActive { commitTransform() }
        do {
            var made = try s.apply(to: document, package: package, pictures: pictures)
            made.appliedDataSet = s.id
            if made != document { change(label: "Apply Data Set") { $0 = made } }
            return nil
        } catch { return error.localizedDescription }
    }

    /// File ▸ Import ▸ Variable Data Sets….
    @discardableResult
    func importDataSets(_ file: URL, _ o: ImportDataSetsDialog.Options) -> String? {
        var d = document
        do { try d.importDataSets(file, encoding: o.encoding, firstColumn: o.firstColumn, replacing: o.replace) } catch { return error.localizedDescription }
        let made = d
        change(label: "Import Data Sets") { $0 = made }
        return nil
    }
}

@MainActor enum ApplyDataSetDialog {
    static func canOpen(_ doc: DocumentModel?) -> Bool { doc?.document.dataSets.isEmpty == false && !(doc?.document.canvas.isFlat ?? true) && !AdjustPanel.isOpen }

    static func present(_ doc: DocumentModel) {
        guard ApplyDataSetModel.current == nil else { return }
        let m = ApplyDataSetModel(doc)
        ApplyDataSetModel.current = m
        if !AdjustPanel.present("Apply Data Set", cancel: { finish(false) }, { ApplyDataSetView(model: m, finish: { finish($0) }) }) { ApplyDataSetModel.current = nil }
    }

    static func finish(_ ok: Bool) {
        guard let m = ApplyDataSetModel.current else { return }
        if ok, !m.apply() { return }
        ApplyDataSetModel.current = nil
        AdjustPanel.close()
        DataSetPreview.shared.show(nil, for: m.doc)
    }
}

struct ApplyDataSetView: View {
    @Bindable var model: ApplyDataSetModel
    let finish: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                List(selection: $model.set) { ForEach(model.doc.document.dataSets) { Text($0.name).tag($0.id) } }
                    .listStyle(.bordered).frame(width: 260, height: 220)
                Text(model.problem ?? " ").font(.caption).foregroundStyle(.orange).lineLimit(3).frame(width: 260, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("Apply") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90).disabled(model.set == nil)
                Button("Cancel") { finish(false) }.keyboardShortcut(.cancelAction).frame(width: 90)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
    }
}
