import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Export… (⇧⌘E), as Lightroom Classic's: presets on the left, their settings on the right.
/// Clicking a preset shows its settings; ticking some exports all of them in one go, each into its
/// own folder.
struct ExportSheet: View {
    @Bindable var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var session = ExportSession()
    @State private var onlySelected = false
    @State private var naming: NameSheet?

    private struct NameSheet: Identifiable { let id = UUID(); var preset: ExportPreset?; var name: String }

    private var scope: [PhotoItem] { onlySelected ? model.items.filter { model.selection.contains($0.id) } : model.exportAll }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.title2.bold())
            if let o = session.outcomes { summary(o) } else {
                HStack(alignment: .top, spacing: 16) {
                    ExportPresetList(session: session, add: { naming = NameSheet(name: "") }, rename: { naming = NameSheet(preset: $0, name: $0.name) })
                        .frame(width: 250)
                    ExportForm(session: session, model: model, onlySelected: $onlySelected, scope: scope, editTemplate: { session.editingTemplate = true })
                }
                .frame(height: 560)
                .disabled(session.running)
                footer
            }
        }
        .padding(22)
        .frame(width: session.outcomes == nil ? 860 : 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { onlySelected = model.selection.count > 1 || model.catalog.takeExportSelected(); ExportHarness.session = session }   // Export Picks
        .confirmationDialog("Some of these files are there already", isPresented: Binding(get: { session.asking != nil }, set: { if !$0 { session.asking = nil } }), presenting: session.asking) { list in
            Button("Use Unique Names") { session.run(list, scope, model: model) }
            Button("Replace Them") { session.run(list, scope, existing: .replace, model: model) }
            Button("Skip") { session.run(list, scope, existing: .skip, model: model) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Unique names number the new files. Original photos, and photos with edits of their own, are never replaced.")
        }
        .sheet(item: $naming) { n in
            PresetNameSheet(title: n.preset == nil ? "New Preset" : "Rename Preset", name: n.name) { name in
                if let p = n.preset { session.rename(p, to: name) } else { session.add(name) }
            }
        }
        .sheet(isPresented: $session.editingTemplate) {
            FileNameTemplateSheet(template: session.options.naming ?? FileNameTemplate(), example: { t in
                var o = session.options
                o.naming = t
                guard let i = scope.first else { return "" }
                return t.render(ExportNaming.facts(i, options: o, total: scope.count))
            }) { session.options.naming = $0 }
        }
    }

    private var footer: some View {
        let n = session.ticked.count
        return HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                if let p = session.problem { Text(p).foregroundStyle(.red).font(.caption).fixedSize(horizontal: false, vertical: true) }
                if session.running {
                    ProgressView(value: Double(session.progress.done), total: Double(max(session.progress.total, 1))) {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            Text("Exporting \(session.progress.done) of \(session.progress.total)…" + (VideoExporter.current.map { "  \($0.name) \(Int($0.done * 100))%" } ?? "")).font(.caption).monospacedDigit()
                        }
                    }
                    .frame(width: 420)
                }
            }
            Spacer()
            Button("Cancel") { if session.running { session.cancel() } else { dismiss() } }.keyboardShortcut(.cancelAction)
            Button("Export \(VideoLibrary.count(scope))" + (n > 1 ? " × \(n) Presets" : "")) { session.begin(scope, model: model) }
                .keyboardShortcut(.defaultAction)
                .disabled(session.running || scope.isEmpty)
        }
        .frame(minHeight: 34)
    }

    private func summary(_ list: [ExportRun.Outcome]) -> some View {
        let failed = list.reduce(0) { $0 + $1.results.count - $1.exported }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(list) { o in
                let shrunk = o.results.filter { $0.error == nil && $0.shrunk }
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: o.exported == 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(o.exported == 0 ? Color.orange : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(VideoLibrary.count(files: o.results.filter { $0.error == nil }.map(\.name))) exported to “\(o.item.folder.lastPathComponent)”" + (list.count > 1 ? " · \(o.item.name)" : ""))
                        if !shrunk.isEmpty, let kb = o.item.options.maxKB {
                            Text("\(shrunk.count) made smaller to stay under \(kb) KB: " + shrunk.prefix(8).map { "\($0.name) (\(Int($0.size.width)) px)" }.joined(separator: ", ") + (shrunk.count > 8 ? "…" : ""))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if session.progress.done < session.progress.total { Text("Cancelled: \(session.progress.total - session.progress.done) not exported.").foregroundStyle(.secondary) }
            if failed > 0 {
                Text("\(failed) not exported:").font(.callout)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(list.flatMap { o in o.results.filter { $0.error != nil } }.enumerated()), id: \.offset) { _, f in
                            Text("\(f.name): \(f.error ?? "")").font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 160)
            }
            HStack {
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(list.map(\.item.folder)) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// The preset list: a tick to export with it, a click to see its settings.
private struct ExportPresetList: View {
    @Bindable var session: ExportSession
    let add: () -> Void
    let rename: (ExportPreset) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(ExportPreset.groups, id: \.name) { g in group(g.name, g.presets) }
                    group("User Presets", session.presets)
                    if session.presets.isEmpty { Text("Add keeps the settings on the right as a preset.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(6)
            }
            Divider()
            HStack(spacing: 8) {
                Button("Add…", action: add)
                Button("Remove") { if let p = session.shown.flatMap(session.preset) { session.remove(p) } }
                    .disabled(session.shown.flatMap(session.preset)?.isBuiltIn ?? true)
                Spacer()
                Button("Import…") { session.importPresets() }
            }
            .controlSize(.small).padding(8)
        }
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func group(_ name: String, _ list: [ExportPreset]) -> some View {
        Text(name).font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 8)
        ForEach(list) { p in
            let on = session.shown == p.id
            HStack(spacing: 6) {
                Toggle("Export with \(p.name)", isOn: Binding(get: { session.ticked.contains(p.id) }, set: { if $0 { session.ticked.insert(p.id) } else { session.ticked.remove(p.id) } }))
                    .toggleStyle(.checkbox).labelsHidden()
                Text(p.name + (on && session.edited ? " (edited)" : "")).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(on ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onTapGesture { session.show(p) }
            .help(p.destination.url(photos: URL(fileURLWithPath: "/…"))?.path.replacingOccurrences(of: "/…/", with: "") ?? p.destination.base.label)
            .contextMenu {
                if !p.isBuiltIn {
                    Button("Rename…") { rename(p) }
                    Button("Update with Current Settings") { session.update(p) }
                }
                Button("Export…") { session.export(p) }
                Button("Import…") { session.importPresets() }
                if !p.isBuiltIn {
                    Divider()
                    Button("Remove") { session.remove(p) }
                }
            }
        }
    }
}

/// The settings, section by section in Lightroom's order.
struct ExportForm: View {
    @Bindable var session: ExportSession
    let model: LibraryModel
    @Binding var onlySelected: Bool
    let scope: [PhotoItem]
    /// A publish service's settings: where it publishes to, and nothing about which photos.
    var publishing = false
    let editTemplate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !publishing {
                Picker("Photos", selection: $onlySelected) {
                    Text(model.exportAll.count == model.items.count ? "All \(model.items.count) in this folder" : "All \(model.exportAll.count) the filter shows").tag(false)
                    Text("Selected (\(model.selection.count))").tag(true)
                }
                .padding(.horizontal, 10)
            }
            if !session.ticked.isEmpty {
                Label("\(session.ticked.count) preset\(session.ticked.count == 1 ? " is" : "s are") ticked and \(session.ticked.count == 1 ? "exports with its" : "export with their") own settings. Untick to change these.", systemImage: "checkmark.square")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10)
            }
            Form {
                if publishing { publishLocation } else { location }
                fileNaming; video; fileSettings; sizing; sharpening; metadata; watermark
            }
            .formStyle(.grouped)
            .disabled(!session.ticked.isEmpty)
        }
    }

    private var location: some View {
        Section("Export Location") {
            Picker("Export to", selection: $session.destination.base) { ForEach(ExportDestination.Base.allCases, id: \.self) { Text($0.label).tag($0) } }
            if session.destination.base == .folder {
                LabeledContent("Folder") {
                    HStack {
                        Text(session.destination.path.isEmpty ? "None chosen" : session.destination.path).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                    }
                }
            }
            LabeledContent("Put in subfolder") { TextField("", text: $session.destination.subfolder, prompt: Text("none")).frame(width: 200) }
            if session.destination.base == .photos, session.destination.url(photos: URL(fileURLWithPath: "/a")) == URL(fileURLWithPath: "/a") {
                Text("Give a subfolder: exports never go in among the originals.").font(.caption).foregroundStyle(.orange)
            }
            Picker("Existing files", selection: $session.options.existing) { ForEach(ExportOptions.ExistingFiles.allCases, id: \.self) { Text($0.label).tag($0) } }
        }
    }

    private var publishLocation: some View {
        Section("Export Location") {
            LabeledContent("Folder") {
                HStack {
                    Text(session.destination.path.isEmpty ? "None chosen" : (session.destination.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                    Button("Choose…", action: chooseFolder)
                }
            }
            Text("Each published folder gets a folder of its own in it.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var fileNaming: some View {
        Section("File Naming") {
            Toggle("Rename to", isOn: Binding(get: { session.options.naming != nil }, set: { session.options.naming = $0 ? FileNameTemplate("{text}-{seq:3}") : nil }))
            if let t = session.options.naming {
                Picker("Template", selection: Binding(get: { t.pattern }, set: { if $0.isEmpty { editTemplate() } else { session.options.naming?.pattern = $0 } })) {
                    ForEach(FileNameTemplate.builtIns, id: \.pattern) { Text($0.name).tag($0.pattern) }
                    if !FileNameTemplate.builtIns.contains(where: { $0.pattern == t.pattern }) { Text("Custom: \(t.pattern)").tag(t.pattern) }
                    Divider()
                    Text("Edit…").tag("")
                }
                if t.usesText { LabeledContent("Custom text") { TextField("", text: Binding(get: { t.text }, set: { session.options.naming?.text = $0 }), prompt: Text("12-Maple-Street")).frame(width: 200) } }
                if t.usesSequence { LabeledContent("Start number") { TextField("", value: Binding(get: { t.start }, set: { session.options.naming?.start = max(0, $0) }), format: .number.grouping(.never)).frame(width: 70) } }
            }
            LabeledContent("Add to file names") { TextField("", text: $session.options.suffix, prompt: Text("e.g. -edit")).frame(width: 120) }
            Picker("Extensions", selection: $session.options.uppercaseExtension) { Text("Lowercase").tag(false); Text("Uppercase").tag(true) }
            LabeledContent("Example") {
                Text(session.options.naming?.problem ?? session.example(scope.first, of: scope.count)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(session.options.naming?.problem == nil ? Color.primary : .orange)
            }
        }
    }

    /// Lightroom's Video section, after File Naming.
    private var video: some View {
        Section("Video") {
            let clips = scope.filter(\.isVideo), v = session.options.video
            Toggle("Include Video Files", isOn: $session.options.video.include)
            if v.include {
                Picker("Video Format", selection: $session.options.video.format) { ForEach(VideoExportOptions.Format.allCases, id: \.self) { Text($0.label).tag($0) } }
                if v.format != .original {
                    Picker("Quality", selection: $session.options.video.quality) { ForEach(VideoExportOptions.Quality.allCases, id: \.self) { Text($0.label).tag($0) } }
                    Text(v.quality.note).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The file as it was recorded: without the trim or any settings.").font(.caption).foregroundStyle(.secondary)
                }
                if let c = clips.first(where: { model.photoInfo($0).video?.isPlayable == true }), let i = model.photoInfo(c).video {
                    LabeledContent("Source") { Text(VideoExportOptions.describe(size: i.size, frameRate: i.frameRate, bitRate: i.bitRate)).lineLimit(1) }
                    LabeledContent("Target") { Text(v.format == .original ? "The same" : v.target(for: i).label).lineLimit(1) }
                    if clips.count > 1 { Text("For \(c.displayName), the first of \(clips.count) clips.").font(.caption).foregroundStyle(.secondary) }
                }
            } else if !clips.isEmpty {
                Text("\(clips.count) clip\(clips.count == 1 ? " is" : "s are") left out.").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var fileSettings: some View {
        Section("File Settings") {
            Picker("Format", selection: $session.options.format) { ForEach(ExportOptions.Format.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
            HDRExportRow(options: $session.options)
            if session.options.format.isLossy {
                LabeledContent("Quality") {
                    HStack {
                        Slider(value: Binding(get: { Double(session.options.quality) }, set: { session.options.quality = Int($0) }), in: 40...100, step: 1)
                        Text("\(session.options.quality)").monospacedDigit().frame(width: 30)
                    }
                }
                Toggle("Limit file size", isOn: Binding(get: { session.options.maxKB != nil }, set: { session.options.maxKB = $0 ? 2000 : nil }))
                if let kb = session.options.maxKB {
                    LabeledContent("Max size") { number(Binding(get: { Double(kb) }, set: { session.options.maxKB = max(50, Int($0)) }), "KB") }
                }
            }
            Picker("Colour space", selection: $session.options.colorProfile) { ForEach(ExportOptions.ColorProfile.allCases, id: \.self) { Text($0.label).tag($0) } }
            if !session.options.format.isLossy {
                Picker("Bit depth", selection: Binding(get: { session.options.bitDepth ?? 16 }, set: { session.options.bitDepth = $0 })) {
                    Text("8 bits/component").tag(8)
                    Text("16 bits/component").tag(16)
                }
            }
        }
    }

    private var sizing: some View {
        Section("Image Sizing") {
            Picker("Resize to fit", selection: $session.options.resize) { ForEach(ExportOptions.Resize.allCases, id: \.self) { Text($0.label).tag($0) } }
            switch session.options.resize {
            case .original: EmptyView()
            case .megapixels: LabeledContent("Megapixels") { number($session.options.megapixels, "MP") }
            case .percentage: LabeledContent("Percentage") { number($session.options.percentage, "%") }
            case .widthHeight, .dimensions:
                LabeledContent("Pixels") {
                    HStack(spacing: 6) {
                        number(pixels(\.resizeValue)); Text("×").foregroundStyle(.secondary); number(pixels(\.resizeHeight), "px")
                    }
                }
            default: LabeledContent("Pixels") { number(pixels(\.resizeValue), "px") }
            }
            if session.options.resize != .original { Toggle("Don't enlarge", isOn: Binding(get: { !session.options.enlarge }, set: { session.options.enlarge = !$0 })) }
            LabeledContent("Resolution") { number(Binding(get: { session.options.resolution }, set: { session.options.resolution = min(4800, max(1, $0)) }), "pixels per inch") }
        }
    }

    private var sharpening: some View {
        Section("Output Sharpening") {
            Toggle("Sharpen", isOn: Binding(get: { session.options.sharpening != nil }, set: { session.options.sharpening = $0 ? OutputSharpening() : nil }))
            if let s = session.options.sharpening {
                Picker("Sharpen for", selection: Binding(get: { s.medium }, set: { session.options.sharpening?.medium = $0 })) { ForEach(OutputSharpening.Medium.allCases, id: \.self) { Text($0.label).tag($0) } }
                Picker("Amount", selection: Binding(get: { s.amount }, set: { session.options.sharpening?.amount = $0 })) { ForEach(OutputSharpening.Amount.allCases, id: \.self) { Text($0.label).tag($0) } }
            }
        }
    }

    private var metadata: some View {
        Section("Metadata") {
            Picker("Include", selection: $session.options.metadata) { ForEach(ExportMetadata.allCases, id: \.self) { Text($0.label).tag($0) } }
            Toggle("Remove person info", isOn: $session.options.removePeople)
            Toggle("Remove location info", isOn: $session.options.stripLocation)
        }
    }

    private var watermark: some View {
        Section("Watermarking") {
            Toggle("Watermark", isOn: Binding(get: { session.options.watermark != nil }, set: { if $0 { chooseWatermark() } else { session.options.watermark = nil } }))
            if let wm = session.options.watermark {
                LabeledContent("Image") {
                    HStack {
                        Text(URL(fileURLWithPath: wm.imagePath).lastPathComponent).lineLimit(1).foregroundStyle(.secondary)
                        Button("Change…") { chooseWatermark() }
                    }
                }
                Picker("Position", selection: Binding(get: { wm.corner }, set: { session.options.watermark?.corner = $0 })) { ForEach(WatermarkStyle.Corner.allCases, id: \.self) { Text($0.label).tag($0) } }
                LabeledContent("Size") { Slider(value: Binding(get: { wm.size * 100 }, set: { session.options.watermark?.size = $0 / 100 }), in: 2...50) }
                LabeledContent("Opacity") { Slider(value: Binding(get: { wm.opacity * 100 }, set: { session.options.watermark?.opacity = $0 / 100 }), in: 10...100) }
            }
        }
    }

    private func pixels(_ k: WritableKeyPath<ExportOptions, Int>) -> Binding<Double> {
        Binding(get: { Double(session.options[keyPath: k]) }, set: { session.options[keyPath: k] = Int(min(65000, max(16, $0))) })
    }

    private func number(_ v: Binding<Double>, _ unit: String = "") -> some View {
        HStack(spacing: 5) {
            TextField("", value: v, format: .number.grouping(.never).precision(.fractionLength(0...1))).frame(width: 70).multilineTextAlignment(.trailing)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
    }

    private func chooseWatermark() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .tiff, .jpeg, .image]
        p.message = "Choose a watermark image (a PNG with a transparent background works best)"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            let copy = try WatermarkStore.install(from: u)
            var style = session.options.watermark ?? WatermarkStyle(imagePath: copy.path)
            style.imagePath = copy.path
            session.options.watermark = style
            session.problem = nil
        } catch { session.problem = error.localizedDescription }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = publishing ? "Publish Here" : "Export Here"
        if p.runModal() == .OK, let u = p.url { session.destination.path = u.path }
    }
}

private struct PresetNameSheet: View {
    let title: String
    @State var name: String
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("Preset name", text: $name).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { dismiss(); done(name) }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
    }
}

/// Filename Template Editor: the pattern with its tokens, and what it makes of the first photo.
struct FileNameTemplateSheet: View {
    @State var template: FileNameTemplate
    let example: (FileNameTemplate) -> String
    let done: (FileNameTemplate) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let menus: [(String, [(String, String)])] = [
        ("Image Name", [("Original Name", "{name}"), ("Original File Number", "{number}"), ("Copy Name", "{copy}"), ("Folder Name", "{folder}")]),
        ("Numbering", [("Sequence # (1)", "{seq}"), ("Sequence # (01)", "{seq:2}"), ("Sequence # (001)", "{seq:3}"), ("Sequence # (0001)", "{seq:4}"), ("Total #", "{total}")]),
        ("Date", [("Date (YYYYMMDD)", "{date}"), ("Date (YYYY-MM-DD)", "{date:yyyy-MM-dd}"), ("Date (YYMMDD)", "{date:yyMMdd}"), ("Year (YYYY)", "{date:yyyy}"),
                  ("Month (MM)", "{date:MM}"), ("Day (DD)", "{date:dd}"), ("Time (HHMMSS)", "{date:HHmmss}")]),
        ("Image", [("Dimensions (W x H)", "{size}"), ("Width", "{width}"), ("Height", "{height}"), ("Rating", "{rating}")]),
        ("Custom", [("Custom Text", "{text}")]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Filename Template Editor").font(.headline)
            LabeledContent("Example:") { Text(template.problem ?? example(template)).foregroundStyle(template.problem == nil ? Color.primary : .orange).lineLimit(1).truncationMode(.middle) }
            TextField("Template", text: $template.pattern).font(.system(.body, design: .monospaced))
            HStack {
                ForEach(Self.menus, id: \.0) { m in
                    Menu(m.0) { ForEach(m.1, id: \.1) { t in Button(t.0) { template.pattern += t.1 } } }
                }
            }
            if template.usesText { LabeledContent("Custom text") { TextField("", text: $template.text).frame(width: 240) } }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { done(template); dismiss() }.keyboardShortcut(.defaultAction).disabled(template.problem != nil)
            }
        }
        .padding(18)
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
