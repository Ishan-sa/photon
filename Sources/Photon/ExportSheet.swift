import AppKit
import PhotonCore
import SwiftUI

struct ExportSheet: View {
    @Bindable var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportPreset") private var presetRaw = ExportPreset.mls.rawValue
    @AppStorage("mlsMaxKB") private var maxKB = 2000
    @State private var onlySelected = false
    @State private var confirmReplace = false
    @State private var running = false
    @State private var progress = (done: 0, total: 0)
    @State private var results: [ExportResult]?
    @State private var skipped: [String] = []
    @State private var problem: String?

    private var preset: ExportPreset { ExportPreset(rawValue: presetRaw) ?? .mls }
    private var scope: [PhotoItem] {
        onlySelected ? model.items.filter { model.selection.contains($0.id) } : model.items
    }
    private var destination: URL? { model.folder.map { ExportNaming.exportFolder(for: $0, preset: preset) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.title2.bold())
            if let results {
                summary(results)
            } else {
                form
            }
        }
        .padding(22)
        .frame(width: 480)
        .confirmationDialog("“\(destination?.lastPathComponent ?? "")” already exists", isPresented: $confirmReplace) {
            Button("Replace Files with the Same Name") { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Photos with the same name in that folder will be replaced. Other files are left alone.")
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Preset", selection: $presetRaw) {
                ForEach(ExportPreset.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup)
            Text(preset == .mls
                 ? "Your watermark logo bottom-right. Each file at most \(maxKB) KB at quality 80 or better; photos that can't fit are made a little smaller instead."
                 : "Full resolution, JPEG quality 95, colour profile and camera info kept.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Photos", selection: $onlySelected) {
                Text("All \(model.items.count) in this folder").tag(false)
                Text("Selected (\(model.selection.count))").tag(true)
            }
            .pickerStyle(.radioGroup)
            if let d = destination {
                LabeledContent("Saves to") { Text(d.lastPathComponent).lineLimit(1).truncationMode(.middle) }
            }
            if preset == .mls && LogoStore.ensureInstalled() == nil {
                Label("No watermark logo yet. Plug in the T7 or choose one in Settings (⌘,).", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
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
                    .disabled(running || scope.isEmpty || (preset == .mls && LogoStore.ensureInstalled() == nil))
            }
        }
    }

    private func summary(_ r: [ExportResult]) -> some View {
        let ok = r.filter { $0.error == nil }
        let failed = r.filter { $0.error != nil }
        let shrunk = ok.filter(\.shrunk)
        return VStack(alignment: .leading, spacing: 10) {
            Label("\(ok.count) photo\(ok.count == 1 ? "" : "s") exported to “\(destination?.lastPathComponent ?? "")”.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if !shrunk.isEmpty {
                Text("\(shrunk.count) made smaller to stay under \(maxKB) KB: " +
                     shrunk.map { "\($0.name) (\(Int($0.size.width)) px)" }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(failed) { f in
                Text("\(f.name): \(f.error ?? "")").font(.caption).foregroundStyle(.red)
            }
            ForEach(skipped, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Show in Finder") {
                    if let d = destination { NSWorkspace.shared.activateFileViewerSelecting([d]) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func begin() {
        model.flushSaves()
        if let d = destination, FileManager.default.fileExists(atPath: d.path) { confirmReplace = true } else { start() }
    }

    private func start() {
        guard let dest = destination else { return }
        let plan = ExportNaming.plan(scope)
        skipped = plan.skipped.map { "Skipped \($0.0.master.lastPathComponent): \($0.1)" }
        let jobs = plan.keep.map { ExportJob(item: $0, settings: model.settings(for: $0.id)) }
        let preset = preset, maxBytes = maxKB * 1000
        problem = nil
        running = true
        progress = (0, jobs.count)
        Task {
            do {
                let ex = try Exporter(preset: preset, logoURL: LogoStore.ensureInstalled(), maxBytes: maxBytes)
                let r = await ex.run(jobs, to: dest) { done, total in
                    Task { @MainActor in progress = (done, total) }
                }
                results = r
            } catch {
                problem = error.localizedDescription
            }
            running = false
        }
    }
}
