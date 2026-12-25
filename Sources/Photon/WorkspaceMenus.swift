import AppKit
import PhotonCore
import SwiftUI

private func functionKey(_ k: Int) -> KeyEquivalent { KeyEquivalent(Character(UnicodeScalar(k)!)) }

/// The workspaces of each mode, with a check on the active one, and the workspace commands.
struct WorkspaceMenuItems: View {
    var body: some View {
        let ws = WorkspaceController.shared
        ForEach(WorkspaceMode.allCases, id: \.self) { m in
            Section(m.label) {
                ForEach(ws.store.names(m), id: \.self) { name in
                    Toggle(name, isOn: Binding(get: { ws.mode == m && ws.current == name },
                                               set: { _ in ws.switchTo(name, mode: m) }))
                }
            }
        }
        Divider()
        Button("Reset \(ws.current)") { ws.resetCurrent() }
        Button("New Workspace…") { ws.sheet = .new }
        Button("Delete Workspace…") { ws.sheet = .delete }.disabled(ws.customNames(ws.mode).isEmpty)
    }
}

/// The toolbar's workspace switcher (Photoshop's, top right).
struct WorkspaceMenu: View {
    var body: some View {
        Menu {
            WorkspaceMenuItems()
        } label: {
            Label(WorkspaceController.shared.current, systemImage: "rectangle.3.group")
        }
        .help("Workspace: \(WorkspaceController.shared.current)")
    }
}

/// Window menu, Photoshop-style: the mode, workspaces, every panel with a check, and the chrome.
struct WorkspaceCommands: Commands {
    var body: some Commands {
        CommandGroup(before: .windowArrangement) {
            let ws = WorkspaceController.shared
            Toggle("Photos Mode", isOn: Binding(get: { ws.mode == .lightroom }, set: { _ in ws.switchMode(.lightroom) }))
                .keyboardShortcut("l", modifiers: [.control, .command])
            Toggle("Compose Mode", isOn: Binding(get: { ws.mode == .photoshop }, set: { _ in ws.switchMode(.photoshop) }))
                .keyboardShortcut("p", modifiers: [.control, .command])
            if ws.mode == .photoshop { Menu("Arrange") { ArrangeMenuItems(session: .shared) } }
            Menu("Workspace") { WorkspaceMenuItems() }
            Divider()
            // each mode lists only its own panels: Photoshop mode never offers the Camera Raw sliders
            ForEach(PanelID.panels(for: ws.mode), id: \.self) { id in
                let command = ws.mode == .photoshop ? PSCommandTable.command(panel: id) : ""
                Toggle(isOn: Binding(get: { ws.layout.isShowing(id) }, set: { _ in ws.toggle(id) })) { MenuLabel(command, PanelRegistry.title(id)) }
                    .psKey(ws.mode == .photoshop ? "window.\(id)" : "").hiddenByMenus(command)
            }
            Divider()
            Toggle(isOn: Binding(get: { ws.layout.toolBarVisible }, set: { v in ws.update(animated: false) { $0.toolBarVisible = v } })) { MenuLabel("window.toolBar", "Tool Bar") }
                .psKey(ws.mode == .photoshop ? "window.toolBar" : "")
            Toggle(isOn: Binding(get: { ws.layout.optionsBarVisible }, set: { v in ws.update(animated: false) { $0.optionsBarVisible = v } })) { MenuLabel("window.optionsBar", "Options Bar") }
                .psKey(ws.mode == .photoshop ? "window.optionsBar" : "")
            if ws.mode == .photoshop {
                Toggle(isOn: Binding(get: { ws.layout.timelineVisible }, set: { _ in TimelineUI.toggle() })) { MenuLabel("window.timeline", "Timeline") }.psKey("window.timeline")
                Toggle(isOn: Binding(get: { ws.layout.measurementLogVisible }, set: { _ in MeasurementLogUI.toggle() })) { MenuLabel("window.measurementLog", "Measurement Log") }.psKey("window.measurementLog")
            }
            if ws.mode == .lightroom {
                Toggle("Filmstrip", isOn: Binding(get: { ws.layout.filmstripVisible }, set: { v in ws.update(animated: false) { $0.filmstripVisible = v } }))
                    .keyboardShortcut(functionKey(NSF6FunctionKey), modifiers: [])
            }
            // F7 / F8 are Lightroom's; in Photoshop mode they're Layers and Info (Photoshop/Chrome/PSCommands.swift)
            Toggle("Left Panel", isOn: Binding(get: { ws.layout.left.visible }, set: { _ in ws.toggleDock(.left) }))
                .keyboardShortcut(ws.mode == .lightroom ? KeyboardShortcut(functionKey(NSF7FunctionKey), modifiers: []) : nil)
            Toggle("Right Panel", isOn: Binding(get: { ws.layout.right.visible }, set: { _ in ws.toggleDock(.right) }))
                .keyboardShortcut(ws.mode == .lightroom ? KeyboardShortcut(functionKey(NSF8FunctionKey), modifiers: []) : nil)
            Button(ws.chrome == .docksHidden ? "Show Panels  (Tab)" : "Hide Panels  (Tab)") { ws.toggleChrome(.docksHidden) }
            Button(ws.chrome == .allHidden ? "Show Everything  (⇧Tab)" : "Hide Everything  (⇧Tab)") { ws.toggleChrome(.allHidden) }
            Divider()
        }
    }
}

/// New Workspace… (a name) and Delete Workspace… (a custom one of this mode).
struct WorkspaceNameSheet: View {
    let kind: WorkspaceSheet
    @State private var name = ""
    @State private var pick = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ws = WorkspaceController.shared
        VStack(alignment: .leading, spacing: 14) {
            if kind == .new {
                Text("New \(ws.mode.label) Workspace").font(.headline)
                Text("Saves the panels, their places and sizes, and what's showing. Changes you make later are kept in it; Reset goes back to how it is now.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
                if ws.store.isBuiltIn(ws.mode, trimmed) {
                    Text("“\(trimmed)” is a built-in workspace. Pick another name.").font(.caption).foregroundStyle(.orange)
                } else if ws.store.exists(ws.mode, trimmed) {
                    Text("Replaces your workspace “\(trimmed)”.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Delete Workspace").font(.headline)
                Picker("Workspace", selection: $pick) {
                    ForEach(ws.customNames(ws.mode), id: \.self) { Text($0).tag($0) }
                }
                Text("Built-in workspaces can't be deleted, only reset.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if kind == .new {
                    Button("Save", action: save).keyboardShortcut(.defaultAction)
                        .disabled(trimmed.isEmpty || ws.store.isBuiltIn(ws.mode, trimmed))
                } else {
                    Button("Delete", role: .destructive) { ws.delete(pick); dismiss() }.keyboardShortcut(.defaultAction)
                        .disabled(pick.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { pick = ws.customNames(ws.mode).first ?? "" }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        let ws = WorkspaceController.shared
        guard !trimmed.isEmpty, !ws.store.isBuiltIn(ws.mode, trimmed) else { return }
        ws.saveNew(trimmed)
        dismiss()
    }
}
