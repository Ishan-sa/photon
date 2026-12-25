import AppKit
import PhotonCore
import SwiftUI

/// Photo ▸ Edit in Compose, and Photo ▸ Edit In ▸: the additional editor, the presets, another program.
struct EditInMenu: View {
    let model: LibraryModel

    var body: some View {
        let s = ExternalEditingStore().load(), off = model.current?.isVideo != false
        // ⌘E is Compose's until another program is chosen for it
        if let p = s.primary {
            Button("Edit in \(p.app.name)…") { model.editIn(p) }.keyboardShortcut("e").disabled(off)
            Button("Edit in Compose") { DocumentSession.shared.editInPhotoshop(from: model) }.disabled(model.source == nil)
        } else {
            Button("Edit in Compose") { DocumentSession.shared.editInPhotoshop(from: model) }   // switches mode with it open
                .keyboardShortcut("e").disabled(model.source == nil)
        }
        Menu("Edit In") {
            Button(s.additional.map { "Edit in \($0.app.name)…" } ?? "Edit in Other Application…") { model.editInAdditional() }
                .keyboardShortcut("e", modifiers: [.command, .option]).disabled(off)
            if !s.presets.isEmpty {
                Divider()
                ForEach(s.presets) { p in Button("\(p.name)") { model.editIn(p) }.disabled(off) }
            }
            if s.additional != nil {
                Divider()
                Button("Edit in Other Application…") { model.editInOtherApplication() }.disabled(off)
            }
        }
    }

    /// The same in the Grid's and filmstrip's context menu.
    @MainActor static func items(_ m: LibraryModel, enabled: Bool, prepare p: @escaping () -> Void) -> [LRMenuItem] {
        let s = ExternalEditingStore().load()
        var out: [LRMenuItem] = []
        if let e = s.primary { out.append(.action("Edit in \(e.app.name)…  (⌘E)", enabled: enabled) { p(); m.editIn(e) }) }
        out.append(.action((s.additional.map { "Edit in \($0.app.name)…" } ?? "Edit in Other Application…") + "  (⌥⌘E)", enabled: enabled) { p(); m.editInAdditional() })
        if !s.presets.isEmpty { out.append(.divider) }
        out += s.presets.map { e in .action("\(e.name)", enabled: enabled) { p(); m.editIn(e) } }
        return out
    }
}

struct ExternalEditSheets: ViewModifier {
    @Bindable var model: LibraryModel
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { model.externalEdit != nil }, set: { if !$0, model.externalEdit?.running != true { model.externalEdit = nil } })) {
            if let s = model.externalEdit { ExternalEditSheet(model: model, session: s) }
        }
    }
}

/// Lightroom's Edit Photo dialog.
struct ExternalEditSheet: View {
    @Bindable var model: LibraryModel
    @Bindable var session: ExternalEditSession
    @State var showsOptions = false

    var body: some View {
        let one = session.targets.count == 1
        VStack(alignment: .leading, spacing: 12) {
            Text(one ? "Edit Photo with \(session.editor.app.name)" : "Edit \(session.targets.count) Photos with \(session.editor.app.name)").font(.headline)
            Text("What to Edit").font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                ForEach(ExternalEditWhat.allCases, id: \.self) { w in
                    let on = session.choices.contains(w)
                    Button { session.what = w } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: session.what == w ? "largecircle.fill.circle" : "circle").foregroundStyle(session.what == w ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(w.label)
                                Text(w.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!on || session.running).opacity(on ? 1 : 0.45)
                }
            }
            if session.hasRAW { Text("A camera RAW is never handed to another program: only a copy with its adjustments.").font(.caption).foregroundStyle(.secondary) }
            Toggle("Stack With Original", isOn: $session.stack).toggleStyle(.checkbox).disabled(session.what == .original || session.running)
            DisclosureGroup("Copy File Options", isExpanded: $showsOptions) {
                Form { ExternalFileOptionsRows(options: $session.options) }.formStyle(.columns).padding(.top, 6)
            }
            .disabled(session.what != .copyWithAdjustments || session.running)
            if session.what == .copyWithAdjustments, !showsOptions { Text(session.options.summary).font(.caption).foregroundStyle(.secondary) }
            if session.running, !one { ProgressView(value: session.progress) }
            HStack {
                Spacer()
                if session.running, one { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { if session.running { session.cancel() } else { model.externalEdit = nil } }.keyboardShortcut(.cancelAction)
                Button("Edit") { session.run(model: model) { model.externalEdit = nil } }.keyboardShortcut(.defaultAction).disabled(session.running)
            }
        }
        .padding(20).frame(width: 500)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// File Format, Color Space, Bit Depth, Resolution, Compression and File Naming, for the dialog and Settings.
struct ExternalFileOptionsRows: View {
    @Binding var options: ExternalFileOptions

    var body: some View {
        Picker("File Format", selection: $options.format) { ForEach(ExternalFileOptions.Format.allCases, id: \.self) { Text($0.label).tag($0) } }
        Picker("Color Space", selection: $options.colorSpace) {
            ForEach([ExportOptions.ColorProfile.proPhotoRGB, .adobeRGB, .displayP3, .sRGB], id: \.self) { Text($0.label).tag($0) }
        }
        Picker("Bit Depth", selection: Binding(get: { options.bits }, set: { options.bitDepth = $0 })) {
            Text("16 bits/component").tag(16)
            Text("8 bits/component").tag(8)
        }
        .disabled(options.format == .jpeg)
        TextField("Resolution", value: $options.resolution, format: .number.precision(.fractionLength(0...2)))
        if options.format == .tiff {
            Picker("Compression", selection: $options.compression) { ForEach(ExternalFileOptions.Compression.allCases, id: \.self) { Text($0.label).tag($0) } }
        }
        if options.format == .jpeg {
            LabeledContent("Quality") {
                HStack { Slider(value: Binding(get: { Double(options.quality) }, set: { options.quality = Int($0.rounded()) }), in: 0...100); Text("\(options.quality)").monospacedDigit().frame(width: 30, alignment: .trailing) }
            }
        }
        TextField("File Naming", text: $options.naming.pattern)
        if options.naming.usesText { TextField("Custom Text", text: $options.naming.text) }
        if let p = options.naming.problem { Text(p).font(.caption).foregroundStyle(.red) }
    }
}

/// Settings ▸ External Editing, below Edit in Compose: ⌘E's program, the additional editor, presets.
struct ExternalEditorsSettings: View {
    @State private var settings = ExternalEditingStore().load()
    @State private var options = ExternalEditingStore().load().additional?.options ?? ExternalFileOptions()
    @State private var presetName = ""
    @State private var problem: String?

    private func change(_ body: @escaping (inout ExternalEditingSettings) throws -> Void) {
        do { settings = try ExternalEditingStore().change(body); problem = nil } catch { problem = error.localizedDescription }
    }

    var body: some View {
        Section {
            LabeledContent("Editor") {
                HStack {
                    Text(settings.primary?.app.name ?? "Compose")
                    Button("Choose…") {
                        if let a = ExternalAppPicker.choose(title: "Primary External Editor", prompt: "Choose", failed: { problem = $0 }) {
                            change { $0.primary = ExternalEditor(app: a, options: $0.primary?.options ?? options) }
                        }
                    }
                    if settings.primary != nil { Button("Use Compose") { change { $0.primary = nil } } }
                }
            }
        } header: { Text("Edit in (⌘E)") } footer: {
            Text("Compose is Photon's own Photoshop side. Another program gets a file instead, as set below when it's chosen.").font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Picker("Preset", selection: Binding(get: { settings.presets.first { $0.app == settings.additional?.app && $0.options == options }?.id }, set: { id in
                guard let p = settings.presets.first(where: { $0.id == id }) else { return }
                options = p.options; change { $0.additional = p }
            })) {
                Text("Custom").tag(UUID?.none)
                ForEach(settings.presets) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            LabeledContent("Application") {
                HStack {
                    Text(settings.additional?.app.name ?? "None").foregroundStyle(settings.additional == nil ? .secondary : .primary)
                    Button("Choose…") {
                        if let a = ExternalAppPicker.choose(title: "Additional External Editor", prompt: "Choose", failed: { problem = $0 }) {
                            change { $0.additional = ExternalEditor(app: a, options: options) }
                        }
                    }
                    if settings.additional != nil { Button("Clear") { change { $0.additional = nil } } }
                }
            }
            ExternalFileOptionsRows(options: $options)
                .onChange(of: options) { _, o in if settings.additional != nil, o.naming.problem == nil { change { $0.additional?.options = o } } }
            HStack {
                TextField("Preset Name", text: $presetName, prompt: Text("Name")).labelsHidden()
                Button("Save as New Preset") {
                    if let a = settings.additional?.app { change { try $0.save(ExternalEditor(name: presetName, app: a, options: options)) }; if problem == nil { presetName = "" } }
                }
                .disabled(settings.additional == nil || presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(settings.presets) { p in
                HStack {
                    VStack(alignment: .leading) { Text(p.name); Text("\(p.app.name): \(p.options.summary)").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Delete Preset") { change { $0.presets.removeAll { $0.id == p.id } } }
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        } header: { Text("Additional External Editor (⌥⌘E)") } footer: {
            Text("Saved presets are listed in Photo ▸ Edit In. Camera RAWs are never handed over: the program gets a copy with Photon's adjustments.").font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Toggle("Stack With Original", isOn: Binding(get: { settings.stackWithOriginal }, set: { v in change { $0.stackWithOriginal = v } })).toggleStyle(.checkbox)
        }
    }
}
