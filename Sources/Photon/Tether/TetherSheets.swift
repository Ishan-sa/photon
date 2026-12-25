import AppKit
import PhotonCore
import SwiftUI

/// The dialogs of File ▸ Tethered Capture and File ▸ Auto Import.
struct TetherSheets: ViewModifier {
    let model: LibraryModel

    func body(content: Content) -> some View {
        content
            .sheet(item: Bindable(TetherController.shared).draft) { ArrivalSettingsSheet(draft: $0) }
            .sheet(item: Bindable(AutoImportController.shared).draft) { ArrivalSettingsSheet(draft: $0) }
            .sheet(isPresented: Bindable(TetherController.shared).askingShot) { NewShotSheet() }
            .onAppear { AutoImportController.shared.resume(model) }
    }
}

/// Tethered Capture Settings and Auto Import Settings.
struct ArrivalSettingsSheet: View {
    @State var draft: ArrivalDraft
    @State private var keywords = ""
    @State private var editingTemplate = false
    @State private var editingPresets = false
    @State private var presets = MetadataPresetStore().list()
    @Environment(\.dismiss) private var dismiss

    private var auto: Bool { draft.kind == .autoImport }
    private var problem: String? {
        if auto { return AutoImportController.problem(final, was: TetherPreferences.load().autoImport.folder) }
        return draft.options.problem
    }
    private var final: ArrivalDraft {
        var d = draft
        d.options.keywords = LibraryMetadata.parseKeywords(keywords)
        return d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(auto ? "Auto Import Settings" : "Tethered Capture Settings").font(.headline).padding([.horizontal, .top], 18)
            Form {
                if auto { watched } else { session }
                naming
                destination
                information
                if !auto {
                    Section { Toggle("Disable Auto Advance", isOn: Binding(get: { !draft.options.autoAdvance }, set: { draft.options.autoAdvance = !$0 })) } footer: {
                        Text("Off, each new photo is selected and shown as it arrives.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if let p = problem { Label(p, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") { finish() }.keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
            .padding([.horizontal, .bottom], 18).padding(.top, 8)
        }
        .frame(width: 560, height: auto ? 640 : 680)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(.dark)
        .onAppear { keywords = draft.options.keywords.joined(separator: ", ") }
        .sheet(isPresented: $editingTemplate) { FileNameTemplateSheet(template: draft.options.naming, example: example) { draft.options.naming = $0 } }
        .sheet(isPresented: $editingPresets, onDismiss: { presets = MetadataPresetStore().list() }) { MetadataPresetsSheet(chosen: $draft.options.metadataPreset) }
    }

    private func finish() {
        let d = final
        dismiss()
        if auto { AutoImportController.shared.use(d) } else { TetherController.shared.use(d.options) }
    }

    private var session: some View {
        Section("Session") {
            LabeledContent("Session Name") { TextField("", text: $draft.options.session).frame(width: 260).disabled(draft.kind == .tetherRunning) }
            Toggle("Segment Photos By Shots", isOn: $draft.options.segmentByShots)
            if draft.options.segmentByShots {
                LabeledContent("Shot Name") { TextField("", text: $draft.options.shot, prompt: Text("Shot 1")).frame(width: 260) }
            }
        }
    }

    private var watched: some View {
        Section("Watched Folder") {
            LabeledContent("Folder") {
                folderName(draft.watched)
                Button("Choose…") { pick("Choose an empty folder to watch. Photos saved there are moved to the destination.") { draft.watched = $0 } }
            }
            Text("Photos and clips are taken once they've finished arriving; subfolders are left alone. For a camera Photon can't trigger, have its own program (Sony's Imaging Edge, say) save here.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func folderName(_ u: URL?) -> some View {
        Text(u.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "None").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(u?.path ?? "")
    }

    private var naming: some View {
        Section("Naming") {
            let t = draft.options.naming
            Picker("Template", selection: Binding(get: { t.pattern }, set: { if $0.isEmpty { editingTemplate = true } else { draft.options.naming.pattern = $0 } })) {
                Text(auto ? "Subfolder Name - Sequence" : "Session Name - Sequence").tag(TetherController.sessionSequence)
                ForEach(FileNameTemplate.builtIns, id: \.pattern) { Text($0.name).tag($0.pattern) }
                if t.pattern != TetherController.sessionSequence, !FileNameTemplate.builtIns.contains(where: { $0.pattern == t.pattern }) { Text("Custom: \(t.pattern)").tag(t.pattern) }
                Divider()
                Text("Edit…").tag("")
            }
            if t.usesText { LabeledContent("Custom Text") { TextField("", text: $draft.options.naming.text).frame(width: 260) } }
            if t.usesSequence {
                LabeledContent("Start Number") {
                    TextField("", value: Binding(get: { t.start }, set: { draft.options.naming.start = max(0, $0) }), format: .number.grouping(.never)).frame(width: 70)
                }
            }
            LabeledContent("Sample") { Text(t.problem ?? example(t)).lineLimit(1).truncationMode(.middle).foregroundStyle(t.problem == nil ? Color.secondary : .orange) }
        }
    }

    private func example(_ t: FileNameTemplate) -> String {
        t.render(.init(name: "DSC00001", date: Date(), folder: draft.options.sessionFolder.lastPathComponent)) + ".ARW"
    }

    private var destination: some View {
        Section("Destination") {
            LabeledContent("Location") {
                folderName(draft.options.destination)
                Button("Choose…") { pick("Choose where the \(auto ? "imported photos go" : "session's folder is made").") { draft.options.destination = $0 } }.disabled(draft.kind == .tetherRunning)
            }
            if auto { LabeledContent("Subfolder Name") { TextField("", text: $draft.options.session, prompt: Text("none")).frame(width: 260) } }
        }
    }

    private var information: some View {
        Section("Information") {
            Picker("Develop Settings", selection: $draft.options.developPreset) {
                Text("None").tag(UUID?.none)
                ForEach(PresetLibrary.shared.sections(), id: \.name) { s in
                    Section(s.name) { ForEach(s.presets) { Text($0.name).tag(UUID?.some($0.id)) } }
                }
            }
            Picker("Metadata", selection: Binding(get: { draft.options.metadataPreset ?? "" }, set: { if $0 == "\u{1}" { editingPresets = true } else { draft.options.metadataPreset = $0.isEmpty ? nil : $0 } })) {
                Text("None").tag("")
                ForEach(presets) { Text($0.name).tag($0.name) }
                Divider()
                Text("Edit Presets…").tag("\u{1}")
            }
            LabeledContent("Keywords") { TextField("", text: $keywords, prompt: Text("separated by commas")).frame(width: 260) }
            if auto { Toggle("Select each new photo as it arrives", isOn: $draft.options.autoAdvance) }
        }
    }

    private func pick(_ message: String, _ done: (URL) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Choose"; p.message = message
        if p.runModal() == .OK, let u = p.url { done(u) }
    }
}

/// New Shot… (⇧⌘T): the name of the folder the next photos go in.
struct NewShotSheet: View {
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Shot").font(.headline)
            LabeledContent("Shot Name") { TextField("", text: $name).frame(width: 240) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") { TetherController.shared.startShot(name) }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(.dark)
        .onAppear { name = Self.next(TetherController.shared.options.shot) }
    }

    /// "Shot 1" → "Shot 2"; a name without a number gets one.
    static func next(_ shot: String) -> String {
        guard !shot.isEmpty else { return "Shot 1" }
        let digits = shot.reversed().prefix { $0.isASCII && $0.isNumber }
        guard let n = Int(String(digits.reversed())) else { return shot + " 2" }
        return shot.dropLast(digits.count) + String(n + 1)
    }
}

/// The metadata presets, one shown at a time.
struct MetadataPresetsSheet: View {
    @Binding var chosen: String?
    @State private var preset = MetadataPreset(name: "")
    @State private var keywords = ""
    @State private var problem: String?
    @State private var list = MetadataPresetStore().list()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit Metadata Presets").font(.headline)
            Picker("Preset", selection: Binding(get: { list.contains { $0.name == preset.name } ? preset.name : "" }, set: { show($0) })) {
                Text("New Preset").tag("")
                ForEach(list) { Text($0.name).tag($0.name) }
            }
            .frame(width: 320)
            Divider()
            field("Preset Name", $preset.name)
            ForEach(PhotoTexts.fields, id: \.name) { f in
                field(f.name, Binding(get: { preset.texts[keyPath: f.path] ?? "" }, set: { preset.texts[keyPath: f.path] = $0.isEmpty ? nil : $0 }))
            }
            field("Keywords", $keywords)
            Text("A field left empty stays as the photo's file has it.").font(.caption).foregroundStyle(.secondary)
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("Delete Preset") { remove() }.disabled(!list.contains { $0.id == preset.id })
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { save() }.keyboardShortcut(.defaultAction).disabled(preset.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(.dark)
        .onAppear { show(chosen ?? list.first?.name ?? "") }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        HStack { Text(name).frame(width: 100, alignment: .trailing).foregroundStyle(.secondary); TextField("", text: text) }
    }
    private func show(_ name: String) {
        preset = list.first { $0.name == name } ?? MetadataPreset(name: "")
        keywords = preset.keywords.joined(separator: ", ")
        problem = nil
    }
    private func save() {
        preset.keywords = LibraryMetadata.parseKeywords(keywords)
        do { try MetadataPresetStore().save(preset); MetadataPresetList.shared.reload(); chosen = preset.name.trimmingCharacters(in: .whitespacesAndNewlines); dismiss() } catch { problem = error.localizedDescription }
    }
    private func remove() {
        do {
            try MetadataPresetStore().delete(preset.name)
            if chosen?.lowercased() == preset.id { chosen = nil }
            MetadataPresetList.shared.reload()
            list = MetadataPresetStore().list()
            show("")
        } catch { problem = error.localizedDescription }
    }
}
