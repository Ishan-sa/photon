import PhotonCore
import SwiftUI

/// Window ▸ Tool Presets.
struct ToolPresetsPanel: View {
    let session: DocumentSession
    var body: some View {
        PanelSection(title: "Tool Presets", accessory: AnyView(ToolPresetsMenu(session: session))) { ToolPresetsList(session: session, height: 220) }
    }
}

/// The list, in the panel and under the tool in the options bar.
struct ToolPresetsList: View {
    let session: DocumentSession
    let height: CGFloat
    var done: () -> Void = {}
    @Bindable private var m = ToolPresets.shared
    @State private var adding = false
    @State private var renaming: String?
    @State private var name = ""
    @FocusState private var typing: Bool

    var body: some View {
        let list = m.shown(for: session.tool)
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(list) { row($0) }
                    if list.isEmpty {
                        Text(ToolOptions.has(session.tool) ? "No presets for the \(session.tool.label) yet." : "The \(session.tool.label) has no options to keep.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                }
            }
            .frame(height: height)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 10) {
                Toggle("Current Tool Only", isOn: $m.currentOnly).toggleStyle(.checkbox).controlSize(.small).suiteSpot("Current Tool Only")
                Spacer(minLength: 0)
                Button { adding = true } label: { Image(systemName: "plus.square").suiteSpot("New tool preset") }
                    .buttonStyle(.plain).help("Create new tool preset").disabled(!ToolOptions.has(session.tool))
                    .popover(isPresented: $adding) { NewToolPresetForm { adding = false } }
                Button { if let p = own { m.delete(p) } } label: { Image(systemName: "trash").suiteSpot("Delete tool preset") }
                    .buttonStyle(.plain).help("Delete tool preset").disabled(own == nil)
            }
        }
        .font(.caption)
        .onAppear { m.reload() }
    }

    /// The picked one, when it's the user's and in the list.
    private var own: ToolPreset? { m.shown(for: session.tool).first { $0.id == m.picked && m.isOwn($0) } }

    private func row(_ p: ToolPreset) -> some View {
        let large = m.look == .large
        return HStack(spacing: 8) {
            if m.look != .text { Image(systemName: PSTool(rawValue: p.tool)?.symbol ?? "wrench").font(.system(size: large ? 16 : 11)).frame(width: large ? 24 : 16) }
            if renaming == p.id {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).controlSize(.small).focused($typing)
                    .onSubmit { m.rename(p, to: name); renaming = nil }
                    .onExitCommand { renaming = nil }
                    .onAppear { typing = true }
            } else { Text(p.name).lineLimit(1).truncationMode(.middle) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: large ? 32 : 21)
        .background(m.picked == p.id ? Color.accentColor.opacity(0.35) : .clear)
        .suiteSpot("Tool preset \(p.name)")
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if m.isOwn(p) { name = p.name; renaming = p.id } }
        .simultaneousGesture(TapGesture().onEnded { m.choose(p); done() })
        .allowsWindowActivationEvents(SuiteSpot.on)
        .contextMenu {
            Button("New Tool Preset…") { adding = true }.disabled(!ToolOptions.has(session.tool))
            Button("Rename Tool Preset…") { name = p.name; renaming = p.id }.disabled(!m.isOwn(p))
            Button("Delete Tool Preset") { m.delete(p) }.disabled(!m.isOwn(p))
        }
        .help(PSTool(rawValue: p.tool)?.label ?? "")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}

/// New Tool Preset: a name, and the colours for the tools that paint with them.
struct NewToolPresetForm: View {
    let close: () -> Void
    @State private var name = ToolPresets.shared.suggestedName
    @State private var color = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Tool Preset").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 230).onSubmit(save)
            if ToolSettings.colored.contains(DocumentSession.shared.tool.rawValue) { Toggle("Include Color", isOn: $color) }
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("OK") { save() }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
    }
    private func save() { if ToolPresets.shared.add(name, color: color) != nil { close() } }
}

/// The panel's menu.
struct ToolPresetsMenu: View {
    let session: DocumentSession
    @Bindable private var m = ToolPresets.shared

    var body: some View {
        Menu {
            Picker("", selection: $m.look) { ForEach(ToolPresets.Look.allCases) { Text($0.label).tag($0) } }.pickerStyle(.inline).labelsHidden()
            Divider()
            Toggle("Sort By Tool", isOn: $m.byTool)
            Toggle("Show Current Tool Presets", isOn: $m.currentOnly)
            Divider()
            ToolResetItems(session: session)
            Divider()
            Button("Preset Manager…") { PresetManagerDialog.present(.tools) }
        } label: { Image(systemName: "line.3.horizontal") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Tool Presets menu")
    }
}

struct ToolResetItems: View {
    let session: DocumentSession
    var body: some View {
        Button("Reset Tool") { ToolOptions.reset(session.tool) }.disabled(!ToolOptions.has(session.tool))
        Button("Reset All Tools") { ToolOptions.resetAll() }
    }
}

/// The tool at the left of the options bar: its presets, and Reset Tool by right-click.
struct ToolPresetButton: View {
    let session: DocumentSession
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: session.tool.symbol).font(.system(size: 13))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
            }
            .frame(width: 34, height: 24)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            .suiteSpot("Tool preset picker")
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(session.tool.label): click for its presets, right-click to reset it")
        .accessibilityLabel("Tool Preset picker")
        .contextMenu { ToolResetItems(session: session) }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .trailing, spacing: 6) {
                ToolPresetsMenu(session: session)
                ToolPresetsList(session: session, height: 200) { open = false }
            }
            .padding(10).frame(width: 260)
        }
    }
}
