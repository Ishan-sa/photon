import AppKit
import PhotonCore
import SwiftUI

/// Export dialog: format, size, quality, optional size cap and watermark, destination.
struct ExportSheet: View {
    @Bindable var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportOptions") private var optionsData = Data()
    @AppStorage("exportCustomFolder") private var customFolder = ""
    @State private var options = ExportOptions()
    @State private var onlySelected = false
    @State private var confirmReplace = false
    @State private var running = false
    @State private var progress = (done: 0, total: 0)
    @State private var results: [ExportResult]?
    @State private var problem: String?

    private var scope: [PhotoItem] {
        onlySelected ? model.items.filter { model.selection.contains($0.id) } : model.exportAll
    }
    private var destination: URL? {
        if !customFolder.isEmpty { return URL(fileURLWithPath: customFolder, isDirectory: true) }
        return model.folder.map(ExportNaming.defaultFolder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.title2.bold())
            if let results { summary(results) } else { form }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear {
            if let o = try? JSONDecoder().decode(ExportOptions.self, from: optionsData) { options = o }
            onlySelected = model.selection.count > 1 || model.catalog.takeExportSelected()   // Export Picks
        }
        .confirmationDialog("Some files in “\(destination?.lastPathComponent ?? "")” have the same names", isPresented: $confirmReplace) {
            Button("Replace Them") { start(replace: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Files with the same names will be replaced. Original photos, and photos with edits of their own, are never replaced.")
        }
    }

    private var form: some View {
        Form {
            Section {
                Picker("Format", selection: $options.format) {
                    ForEach(ExportOptions.Format.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if options.format.isLossy {
                    LabeledContent("Quality") {
                        HStack {
                            Slider(value: Binding(get: { Double(options.quality) }, set: { options.quality = Int($0) }), in: 40...100, step: 1)
                            Text("\(options.quality)").monospacedDigit().frame(width: 30)
                        }
                    }
                    Toggle("Limit file size", isOn: Binding(get: { options.maxKB != nil }, set: { options.maxKB = $0 ? 2000 : nil }))
                    if let kb = options.maxKB {
                        LabeledContent("Max size") {
                            HStack {
                                TextField("", value: Binding(get: { kb }, set: { options.maxKB = max(50, $0) }), format: .number).frame(width: 70)
                                Text("KB").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Picker("Colour", selection: $options.colorProfile) {
                    ForEach(ExportOptions.ColorProfile.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if !options.format.isLossy {
                    Picker("Bit Depth", selection: Binding(get: { options.bitDepth ?? 16 }, set: { options.bitDepth = $0 })) {
                        Text("8 bits/component").tag(8)
                        Text("16 bits/component").tag(16)
                    }
                }
            }
            Section {
                Picker("Size", selection: $options.resize) {
                    ForEach(ExportOptions.Resize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if options.resize != .original {
                    LabeledContent("Pixels") {
                        TextField("", value: $options.resizeValue, format: .number).frame(width: 80)
                    }
                }
            }
            Section {
                Toggle("Watermark", isOn: Binding(get: { options.watermark != nil }, set: { on in
                    if on { chooseWatermark() } else { options.watermark = nil }
                }))
                if let wm = options.watermark {
                    LabeledContent("Image") {
                        HStack {
                            Text(URL(fileURLWithPath: wm.imagePath).lastPathComponent).lineLimit(1).foregroundStyle(.secondary)
                            Button("Change…") { chooseWatermark() }
                        }
                    }
                    Picker("Position", selection: Binding(get: { wm.corner }, set: { options.watermark?.corner = $0 })) {
                        ForEach(WatermarkStyle.Corner.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Size") {
                        Slider(value: Binding(get: { wm.size * 100 }, set: { options.watermark?.size = $0 / 100 }), in: 2...50)
                    }
                    LabeledContent("Opacity") {
                        Slider(value: Binding(get: { wm.opacity * 100 }, set: { options.watermark?.opacity = $0 / 100 }), in: 10...100)
                    }
                }
                Toggle("Remove location info", isOn: $options.stripLocation)
                LabeledContent("Add to file names") {
                    TextField("e.g. -edit", text: $options.suffix).frame(width: 120)
                }
            }
            Section {
                Picker("Photos", selection: $onlySelected) {
                    Text(model.exportAll.count == model.items.count ? "All \(model.items.count) in this folder" : "All \(model.exportAll.count) the filter shows").tag(false)
                    Text("Selected (\(model.selection.count))").tag(true)
                }
                LabeledContent("Save to") {
                    HStack {
                        Text(destination?.path(percentEncoded: false) ?? "").lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                        if !customFolder.isEmpty { Button("Reset") { customFolder = "" }.help("Back to an Exports folder next to the photos") }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 470)
        .overlay(alignment: .bottom) { EmptyView() }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if let problem { Text(problem).foregroundStyle(.red).font(.caption) }
                if running {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                        Text("Exporting \(progress.done) of \(progress.total)…").font(.caption)
                    }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
                    Button("Export \(scope.count) Photo\(scope.count == 1 ? "" : "s")") { begin() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(running || scope.isEmpty)
                }
            }
            .padding(.top, 8)
        }
    }

    private func summary(_ r: [ExportResult]) -> some View {
        let ok = r.filter { $0.error == nil }
        let failed = r.filter { $0.error != nil }
        let shrunk = ok.filter(\.shrunk)
        return VStack(alignment: .leading, spacing: 10) {
            Label("\(ok.count) photo\(ok.count == 1 ? "" : "s") exported to “\(destination?.lastPathComponent ?? "")”.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if !shrunk.isEmpty, let kb = options.maxKB {
                Text("\(shrunk.count) made smaller to stay under \(kb) KB: " +
                     shrunk.map { "\($0.name) (\(Int($0.size.width)) px)" }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(failed) { f in Text("\(f.name): \(f.error ?? "")").font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Show in Finder") { if let d = destination { NSWorkspace.shared.activateFileViewerSelecting([d]) } }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func chooseWatermark() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .tiff, .jpeg, .image]
        p.message = "Choose a watermark image (a PNG with a transparent background works best)"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            let copy = try WatermarkStore.install(from: u)
            var style = options.watermark ?? WatermarkStyle(imagePath: copy.path)
            style.imagePath = copy.path
            options.watermark = style
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Export Here"
        if p.runModal() == .OK, let u = p.url { customFolder = u.path }
    }

    private func begin() {
        model.flushSaves()
        optionsData = (try? JSONEncoder().encode(options)) ?? Data()
        guard let d = destination else { return }
        let names = ExportNaming.names(for: scope, options: options)
        if names.contains(where: { FileManager.default.fileExists(atPath: d.appendingPathComponent($0).path) }) {
            confirmReplace = true
        } else { start() }
    }

    /// `replace`: the person said so in the question.
    private func start(replace: Bool = false) {
        guard let dest = destination else { return }
        let jobs = scope.map { ExportJob(item: $0, settings: model.settings(for: $0.id)) }
        let options = options
        problem = nil
        running = true
        progress = (0, jobs.count)
        Task {
            do {
                let ex = try Exporter(options: options)
                let r = await ex.run(jobs, to: dest, existing: replace ? .replace : .rename) { done, total in Task { @MainActor in progress = (done, total) } }
                results = r
            } catch {
                problem = error.localizedDescription
            }
            running = false
        }
    }
}
