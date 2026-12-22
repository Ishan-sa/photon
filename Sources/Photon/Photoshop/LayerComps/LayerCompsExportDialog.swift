import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// File ▸ Export ▸ Layer Comps to Files… and Layer Comps to PDF….

struct LayerCompsExportMenuItems: View {
    let doc: DocumentModel?
    var body: some View {
        let none = doc?.document.comps.isEmpty ?? true
        Button("Layer Comps to Files…") { if let d = doc { LayerCompsExportView.present(d, pdf: false) } }.disabled(none)
        Button("Layer Comps to PDF…") { if let d = doc { LayerCompsExportView.present(d, pdf: true) } }.disabled(none)
    }
}

struct LayerCompsExportView: View {
    static func present(_ doc: DocumentModel, pdf: Bool) {
        guard !doc.document.comps.isEmpty else { NSSound.beep(); return }
        PSDialog.present { close in LayerCompsExportView(doc: doc, pdf: pdf, close: close) }
    }

    @Bindable var doc: DocumentModel
    let pdf: Bool
    let close: () -> Void
    @State private var folder: URL?
    @State private var prefix = ""
    @State private var currentOnly = false
    @State private var type: ArtboardFileType = .jpeg
    /// Photoshop's JPEG quality, 0–12.
    @State private var quality: Double = 10
    @State private var running = false
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pdf ? "Layer Comps to PDF" : "Layer Comps to Files").font(.headline)
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Destination:")
                    HStack {
                        Text(folder?.path ?? "Choose a folder").lineLimit(1).truncationMode(.middle).frame(width: 200, alignment: .leading)
                            .foregroundStyle(folder == nil ? .secondary : .primary)
                        Button("Browse…") { browse() }
                    }
                }
                GridRow { Text(pdf ? "File Name:" : "File Name Prefix:"); TextField("", text: $prefix).frame(width: 200) }
                if !pdf {
                    GridRow {
                        Text("File Type:")
                        Picker("", selection: $type) { ForEach(ArtboardFileType.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 120)
                    }
                }
                if pdf || type == .jpeg {
                    GridRow {
                        Text("Quality:")
                        HStack { Slider(value: $quality, in: 0...12, step: 1).frame(width: 160); Text("\(Int(quality))").monospacedDigit().frame(width: 24) }
                    }
                }
            }
            Toggle("Current Layer Comp Only", isOn: $currentOnly).disabled(doc.document.currentComp == nil)
            Text(pdf ? "A page for each layer comp." : "A file for each layer comp, named after it.").font(.caption).foregroundStyle(.secondary)
            if let result { Text(result).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if running { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction).disabled(running)
                Button("Run") { run() }.keyboardShortcut(.defaultAction).disabled(running)
            }
        }
        .frame(width: 420)
        .onAppear { if folder == nil { prefix = doc.title; folder = DocumentSession.shared.defaultDirectory(for: doc) } }
    }

    private func browse() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = folder
        if p.runModal() == .OK, let u = p.url { folder = u; result = nil }
    }

    private func run() {
        guard let folder else { browse(); return }
        running = true; result = nil
        let ids = currentOnly ? [doc.document.currentComp].compactMap { $0 } : []
        let q = Int((quality / 12 * 100).rounded())
        Task {
            let r = await Self.export(doc, ids: ids, folder: folder, prefix: prefix, pdf: pdf, type: type, quality: q)
            running = false
            switch r {
            case .success: close()
            case .failure(let e): result = e.localizedDescription
            }
        }
    }

    /// Writes the files off the main thread. Nothing already there is written over: they're numbered.
    static func export(_ doc: DocumentModel, ids: [UUID], folder: URL, prefix: String, pdf: Bool, type: ArtboardFileType, quality: Int) async -> Result<[URL], Error> {
        let document = doc.document, renderer = doc.renderer
        return await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let work = folder.appendingPathComponent(".layercomps-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: work) }
                var made: [URL]
                if pdf {
                    let name = ArtboardOps.fileName(prefix.lowercased().hasSuffix(".pdf") ? String(prefix.dropLast(4)) : prefix)
                    made = [work.appendingPathComponent(name).appendingPathExtension("pdf")]
                    _ = try LayerCompExport.pdf(document, ids: ids, renderer: renderer, to: made[0], quality: quality)
                } else {
                    made = try LayerCompExport.files(document, ids: ids, renderer: renderer, to: work, prefix: prefix, type: type, quality: quality)
                }
                return .success(try made.map { u in
                    let stem = u.deletingPathExtension().lastPathComponent
                    var to = folder.appendingPathComponent(u.lastPathComponent), n = 2
                    while FileManager.default.fileExists(atPath: to.path) { to = folder.appendingPathComponent("\(stem)-\(n)").appendingPathExtension(u.pathExtension); n += 1 }
                    try FileManager.default.moveItem(at: u, to: to)
                    return to
                })
            } catch { return .failure(error) }
        }.value
    }
}
