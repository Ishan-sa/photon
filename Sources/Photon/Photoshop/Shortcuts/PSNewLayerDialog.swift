import AppKit
import PhotonCore
import SwiftUI

/// Layer ▸ New ▸ Layer… (⇧⌘N): Photoshop's New Layer dialog. ⌥⇧⌘N makes the layer without it.
/// ⌥-click on the Layers panel's New Layer button opens it too; ⌥⌘-click puts the layer below
/// the active one.
@MainActor enum PSNewLayerDialog {
    /// The values the dialog makes a layer from (also used by the harness).
    struct Values: Equatable {
        var name: String
        var clipToPrevious = false
        var color: LayerColorLabel = .none
        var mode: PhotonCore.BlendMode = .normal
        var opacity: Double = 100
    }

    static func present(_ doc: DocumentModel, below: Bool = false) {
        let v = Values(name: doc.document.nextLayerName())
        PSDialog.present { close in
            closeCurrent = { close(); closeCurrent = nil }
            return PSNewLayerView(values: v, close: { closeCurrent?() }) { make($0, in: doc, below: below) }
        }
    }

    /// Closes the open dialog (Cancel), if there is one.
    static var closeCurrent: (() -> Void)?

    /// An empty pixel layer above the active one (`below`: under it) with these settings; one
    /// History step.
    static func make(_ v: Values, in doc: DocumentModel, below: Bool = false) {
        let active = doc.activeLayerID
        var newID: UUID?
        doc.change(label: "New Layer") { d in
            var l = DocumentLayerOps.makePixelLayer(in: d)
            let n = v.name.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { l.name = n }
            l.colorLabel = v.color
            l.blend = v.mode
            l.opacity = min(max(v.opacity, 0), 100) / 100
            l.clipped = v.clipToPrevious
            newID = below ? DocumentLayerOps.insertNewBelow(l, active: active, in: &d) : DocumentLayerOps.insertNew(l, active: active, in: &d)
        }
        if let newID { doc.select([newID]); doc.targetsMask = false }
    }
}

/// ⌥-click on the Layers panel's New Group button: Photoshop's New Group dialog (Name, Color,
/// Mode with Pass Through, Opacity).
@MainActor enum PSNewGroupDialog {
    struct Values: Equatable {
        var name: String
        var color: LayerColorLabel = .none
        /// nil = Pass Through (a new group's default).
        var mode: PhotonCore.BlendMode?
        var opacity: Double = 100
    }

    static func present(_ doc: DocumentModel) {
        let v = Values(name: DocumentLayerOps.numberedName("Group", in: doc.document))
        PSDialog.present { close in
            closeCurrent = { close(); closeCurrent = nil }
            return PSNewGroupView(values: v, close: { closeCurrent?() }) { make($0, in: doc) }
        }
    }

    static var closeCurrent: (() -> Void)?

    /// An empty group above the active layer (inside an active group) with these settings.
    static func make(_ v: Values, in doc: DocumentModel) {
        let active = doc.activeLayerID
        var newID: UUID?
        doc.change(label: "New Group") { d in
            var g = DocumentLayerOps.makeGroup(in: d)
            let n = v.name.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { g.name = n }
            g.colorLabel = v.color
            if case .group(var c) = g.content { c.passThrough = v.mode == nil; g.content = .group(c) }
            if let m = v.mode { g.blend = m }
            g.opacity = min(max(v.opacity, 0), 100) / 100
            newID = DocumentLayerOps.insertNew(g, active: active, in: &d)
        }
        if let newID { doc.select([newID]); doc.targetsMask = false }
    }
}

struct PSNewGroupView: View {
    @State var values: PSNewGroupDialog.Values
    @State private var opening: PSNewGroupDialog.Values?
    let close: () -> Void
    let ok: (PSNewGroupDialog.Values) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Group").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    TextField("Name", text: $values.name).textFieldStyle(.roundedBorder).frame(width: 240)
                }
                GridRow {
                    Text("Color:")
                    Picker("", selection: $values.color) {
                        ForEach(LayerColorLabel.allCases, id: \.self) { Text($0 == .none ? "None" : $0.rawValue.capitalized).tag($0) }
                    }
                    .labelsHidden().frame(width: 140, alignment: .leading)
                }
                GridRow {
                    Text("Mode:")
                    HStack {
                        Picker("", selection: $values.mode) {
                            Text("Pass Through").tag(PhotonCore.BlendMode?.none)
                            ForEach(Array(BlendMenu.groups.enumerated()), id: \.offset) { _, g in
                                Divider()
                                ForEach(g, id: \.self) { m in Text(m.label).tag(PhotonCore.BlendMode?.some(m)) }
                            }
                        }
                        .labelsHidden().frame(width: 140, alignment: .leading)
                        Text("Opacity:")
                        TextField("", value: $values.opacity, format: .number).frame(width: 44)
                        Text("%")
                    }
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { if let o = opening { values = o } })
                Button("OK") { ok(values); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 440)
        .onAppear { if opening == nil { opening = values } }
    }
}

struct PSNewLayerView: View {
    @State var values: PSNewLayerDialog.Values
    let close: () -> Void
    let ok: (PSNewLayerDialog.Values) -> Void
    /// The values the dialog opened with (⌥ Reset).
    @State private var opening: PSNewLayerDialog.Values?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Layer").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    TextField("Name", text: $values.name).textFieldStyle(.roundedBorder).frame(width: 240)
                }
                GridRow {
                    Text("")
                    Toggle("Use Previous Layer to Create Clipping Mask", isOn: $values.clipToPrevious).toggleStyle(.checkbox)
                }
                GridRow {
                    Text("Color:")
                    Picker("", selection: $values.color) {
                        ForEach(LayerColorLabel.allCases, id: \.self) { Text($0 == .none ? "None" : $0.rawValue.capitalized).tag($0) }
                    }
                    .labelsHidden().frame(width: 140, alignment: .leading)
                }
                GridRow {
                    Text("Mode:")
                    HStack {
                        Picker("", selection: $values.mode) {
                            BlendModePickerItems()
                        }
                        .labelsHidden().frame(width: 140, alignment: .leading)
                        Text("Opacity:")
                        TextField("", value: $values.opacity, format: .number).frame(width: 44)
                        Text("%")
                    }
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { if let o = opening { values = o } })
                Button("OK") { ok(values); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 440)
        .onAppear { if opening == nil { opening = values } }
    }
}

// MARK: - Edit ▸ Keyboard Shortcuts (⌥⇧⌘K)

/// A read-only, searchable list of Photoshop mode's shortcuts, made from `PSShortcutTable`.
@MainActor enum PSShortcutsWindow {
    private static var window: NSWindow?

    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
        w.title = "Keyboard Shortcuts"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: PSShortcutsView())
        PSPreferencesWindow.place(w)
        window = w
        w.orderFront(nil)
        if !CommandLine.arguments.contains("--harness") { w.makeKey() }
    }

    static var isOpen: Bool { window?.isVisible == true }
    static func close() { window?.close(); window = nil }
    static func owns(_ w: NSWindow?) -> Bool { w != nil && w === window }
    static var harnessSearch: String?
}

struct PSShortcutsView: View {
    @State private var search = PSShortcutsWindow.harnessSearch ?? ""

    private var matches: [PSShortcut] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return PSShortcutTable.all }
        return PSShortcutTable.all.filter { x in
            x.title.lowercased().contains(q) || x.section.lowercased().contains(q) || x.row.lowercased().contains(q)
                || x.combos.contains { $0.symbol.lowercased() == q || $0.symbol.lowercased().contains(q) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search commands or keys (e.g. Levels, ⌘L)", text: $search)
                .textFieldStyle(.roundedBorder).padding(10)
            Divider()
            List {
                ForEach(PSShortcutTable.sections, id: \.self) { s in
                    let rows = matches.filter { $0.section == s }
                    if !rows.isEmpty {
                        Section(s) {
                            ForEach(rows) { x in
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(x.title)
                                        if !x.note.isEmpty, x.status != .works {
                                            Text(x.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    .opacity(x.status == .notApplicable ? 0.5 : 1)
                                    Spacer(minLength: 12)
                                    Text(keys(x)).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.trailing)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            Text("\(matches.count) of \(PSShortcutTable.all.count) · Photoshop's Mac defaults")
                .font(.caption).foregroundStyle(.secondary).padding(6)
        }
        .frame(minWidth: 520, minHeight: 400)
    }

    /// Mouse gestures show their row text; keys their symbols (digit runs collapsed to "1–0").
    private func keys(_ x: PSShortcut) -> String {
        if x.combos.isEmpty || x.combos.count >= 8 { return x.row }
        return x.combos.map(\.symbol).joined(separator: "  ")
    }
}

// MARK: - View ▸ New Guide…

@MainActor enum PSNewGuideDialog {
    static func present(_ doc: DocumentModel) {
        PSDialog.present { close in PSNewGuideView(close: close) { vertical, pos in add(doc, vertical: vertical, position: pos) } }
    }

    static func add(_ doc: DocumentModel, vertical: Bool, position: Double) {
        doc.change(label: "New Guide") { $0.guides.append(DocGuide(vertical: vertical, position: position)) }
        PSViewOptions.shared.guides = true
        PSViewOptions.shared.extras = true
    }
}

struct PSNewGuideView: View {
    let close: () -> Void
    let ok: (Bool, Double) -> Void
    @State private var vertical = true
    @State private var position: Double = 0
    @State private var opening: (vertical: Bool, position: Double)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Guide").font(.headline)
            Picker("Orientation", selection: $vertical) {
                Text("Horizontal").tag(false)
                Text("Vertical").tag(true)
            }
            .pickerStyle(.radioGroup)
            HStack {
                Text("Position:")
                TextField("", value: $position, format: .number).frame(width: 80)
                Text("px").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { if let o = opening { vertical = o.vertical; position = o.position } })
                Button("OK") { ok(vertical, position); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 280)
        .onAppear { if opening == nil { opening = (vertical, position) } }
    }
}
