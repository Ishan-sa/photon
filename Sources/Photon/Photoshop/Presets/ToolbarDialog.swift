import PhotonCore
import SwiftUI

// Edit ▸ Toolbar… (and the bar's "…"): the tool bar on the left, the Extra Tools on the right. Drag tools
// between groups and lists, or pick them and use the buttons.

@MainActor enum ToolbarDialog {
    static private(set) var model: ToolbarModel?

    static func present() {
        let m = ToolbarModel()
        if PSDialog.present({ close in ToolbarView(model: m) { model = nil; close() } }) { model = m }
    }
    static func close() { model = nil; PSDialog.closeCurrent() }
}

@MainActor @Observable final class ToolbarModel {
    let sets = NamedSetModel(store: ToolBarLayout.store())
    var picked: Set<String> = []
    /// What a drag has hold of.
    @ObservationIgnored var dragged: [String] = []
    var layout: ToolBarLayout { sets.value }

    /// The picked tools of a list, in order.
    func chosen(_ l: ToolBarLayout.List) -> [String] { layout[l].flatMap { $0 }.filter(picked.contains) }

    func click(_ t: String, adding: Bool) {
        if adding { if picked.remove(t) == nil { picked.insert(t) } } else { picked = [t] }
    }

    func send(to l: ToolBarLayout.List) {
        let t = chosen(l == .extras ? .toolbar : .extras)
        sets.change { $0.send(t, to: l) }
    }
    /// The picked tools, in one group of their own where the first of them is.
    func group() {
        let order = (layout.toolbar + layout.extras).flatMap { $0 }.filter(picked.contains)
        sets.change { $0.group(order) }
    }

    enum Drop { case before(String), into(String), list(ToolBarLayout.List, before: String?) }
    @discardableResult func drop(_ d: Drop) -> Bool {
        let t = dragged
        dragged = []
        guard !t.isEmpty else { return false }
        sets.change {
            switch d {
            case .before(let x): $0.move(t, intoGroupOf: x, before: x)
            case .into(let x): $0.move(t, intoGroupOf: x)
            case .list(let l, let b): $0.move(t, to: l, before: b)
            }
        }
        return true
    }
    /// A drag of one of several picked tools takes them all.
    func drag(_ t: [String]) -> NSItemProvider {
        dragged = t.count == 1 && picked.contains(t[0]) ? (layout.toolbar + layout.extras).flatMap { $0 }.filter(picked.contains) : t
        let p = NSItemProvider()
        p.registerDataRepresentation(forTypeIdentifier: Self.type, visibility: .ownProcess) { done in done(Data([1]), nil); return nil }
        return p
    }
    nonisolated static let type = "com.photon.compose.tool"

    func askLoad() { if let u = PresetPanels.open("Choose a saved tool bar.", ["json"]) { load(u) } }
    func load(_ u: URL) { picked = []; sets.attempt { try $0.load(u) } }
    func askSave() { if let u = PresetPanels.save(sets.editor.setName + " Toolbar.json", ["json"]) { save(u) } }
    func save(_ u: URL) { sets.attempt { try NamedSetStore<ToolBarLayout>.data($0.value, name: $0.isUserSet ? $0.setName : u.deletingPathExtension().lastPathComponent).write(to: u, options: .atomic) } }

    func commit() -> Bool {
        guard sets.commit() else { return false }
        ToolBarSettings.shared.reload()
        return true
    }
}

struct ToolbarView: View {
    @Bindable var model: ToolbarModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Customize Toolbar").font(.headline)
            NamedSetRow(model: model.sets)
            HStack(alignment: .top, spacing: 14) {
                column(.toolbar)
                column(.extras)
                buttons.frame(width: 170)
            }
            .frame(height: 440)
            HStack(spacing: 10) {
                Text("Show:")
                ForEach(ToolBarWidget.allCases, id: \.self) { w in
                    Toggle(Self.short(w), isOn: Binding(get: { model.layout.widgets.contains(w) }, set: { on in model.sets.change { if on { $0.widgets.insert(w) } else { $0.widgets.remove(w) } } }))
                        .help(w.label)
                }
                Spacer()
                Toggle("Disable Shortcuts for Hidden Toolbar Extras", isOn: Binding(get: { model.layout.disablesExtraShortcuts }, set: { on in model.sets.change { $0.disablesExtraShortcuts = on } }))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let p = model.sets.problem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(p).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Drag tools between the lists and the groups; drag to a gap for a group of its own. The Extra Tools are behind the bar's “…”.").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.callout).frame(minHeight: 18, alignment: .topLeading)
            HStack {
                Spacer()
                PSCancelButton(cancel: { if model.sets.naming != nil { model.sets.naming = nil } else { close() } }, reset: { model.picked = []; model.sets.reset() })
                Button("Done") { if model.commit() { close() } }.keyboardShortcut(.defaultAction).disabled(model.sets.naming != nil)
            }
        }
        .frame(width: 760)
    }

    private static func short(_ w: ToolBarWidget) -> String {
        switch w {
        case .editToolbar: "“…”"
        case .colors: "Colors"
        case .quickMask: "Quick Mask"
        case .screenMode: "Screen Mode"
        }
    }

    private func column(_ l: ToolBarLayout.List) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l.label).fontWeight(.semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.layout[l], id: \.self) { g in
                        ToolGap(model: model, drop: .list(l, before: g[0]))
                        group(g)
                    }
                    ToolGap(model: model, drop: .list(l, before: nil), fills: true)
                }
                .padding(.horizontal, 6)
            }
            .overlay { if model.layout[l].isEmpty { Text(l == .extras ? "Drag tools here to put them away" : "No tools").foregroundStyle(.secondary).allowsHitTesting(false) } }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
        }
        .frame(maxWidth: .infinity)
    }

    private func group(_ g: [String]) -> some View {
        HStack(spacing: 0) {
            // the handle drags the whole group
            Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 18).frame(maxHeight: .infinity).contentShape(Rectangle())
                .onTapGesture { model.picked = Set(g) }
                .onDrag { model.drag(g) }
                .help("Drag to move the group")
            VStack(alignment: .leading, spacing: 0) { ForEach(g, id: \.self) { row($0) } }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private func row(_ t: String) -> some View {
        let tool = PSTool(rawValue: t), on = model.picked.contains(t)
        return HStack(spacing: 8) {
            Image(systemName: tool?.symbol ?? "questionmark").frame(width: 18)
            Text(tool?.label ?? t).lineLimit(1)
            Spacer(minLength: 4)
            Text(tool?.keyLabel ?? "").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6).frame(height: 22)
        .background(on ? Color.accentColor.opacity(0.3) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.click(t, adding: !NSEvent.modifierFlags.isDisjoint(with: [.command, .shift])) }
        .onDrag { model.drag([t]) }
        .onDrop(of: [ToolbarModel.type], isTargeted: nil) { _ in model.drop(.before(t)) }
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            Spacer().frame(height: 18)
            wide("Move to Extra Tools") { model.send(to: .extras) }.disabled(model.chosen(.toolbar).isEmpty)
            wide("Move to Toolbar") { model.send(to: .toolbar) }.disabled(model.chosen(.extras).isEmpty)
            wide("Group Selected") { model.group() }.disabled(model.picked.isEmpty).help("Put the selected tools in one group")
            Spacer().frame(height: 10)
            wide("Undo") { model.sets.attempt { $0.undo() } }.disabled(!model.sets.editor.canUndo)
            wide("Restore Defaults") { model.picked = []; model.sets.attempt { $0.restoreDefaults() } }
            wide("Clear Tools") { model.sets.change { $0.clear() } }.disabled(model.layout.toolbar.isEmpty).help("Put every tool in Extra Tools")
            Spacer().frame(height: 10)
            wide("Save Preset…") { model.askSave() }.help("Save this tool bar in a file")
            wide("Load Preset…") { model.askLoad() }.help("Add a tool bar from a file to your sets")
            Spacer()
        }
    }

    private func wide(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).frame(maxWidth: .infinity) }
    }
}

/// Between two groups: a drop here makes a new one.
private struct ToolGap: View {
    let model: ToolbarModel
    let drop: ToolbarModel.Drop
    var fills = false
    @State private var over = false
    var body: some View {
        Rectangle().fill(over ? Color.accentColor : .clear).frame(height: 3).frame(height: fills ? 40 : 9, alignment: fills ? .top : .center).padding(.top, fills ? 3 : 0)
            .contentShape(Rectangle())
            .onDrop(of: [ToolbarModel.type], isTargeted: $over) { _ in model.drop(drop) }
    }
}
