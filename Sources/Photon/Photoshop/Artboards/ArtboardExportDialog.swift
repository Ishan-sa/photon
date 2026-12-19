import AppKit
import PhotonCore
import SwiftUI

// File ▸ Export ▸ Artboards to Files…: every artboard (or the selected ones) as its own file.

@MainActor enum ArtboardsToFilesDialog {
    static func present(_ doc: DocumentModel) {
        guard doc.document.hasArtboards else { NSSound.beep(); return }
        PSDialog.present { close in ArtboardsToFilesView(doc: doc, close: close) }
    }

    /// Writes the files off the main thread.
    static func run(_ doc: DocumentModel, ids: [UUID], folder: URL, prefix: String, type: ArtboardFileType, quality: Int,
                    scope: ArtboardOps.ExportScope) async -> Result<[URL], Error> {
        let document = doc.document, renderer = doc.renderer
        return await Task.detached(priority: .userInitiated) {
            do {
                return .success(try ArtboardOps.exportFiles(document, ids: ids, renderer: renderer, to: folder, prefix: prefix, type: type,
                                                            quality: quality, options: scope))
            } catch { return .failure(error) }
        }.value
    }
}

/// Photoshop's Artboards to Files dialog: Destination, File Name Prefix, Export Selected
/// Artboards, Include Overlapping Areas / Artboard Content Only, Include Background in Export,
/// then the file type and its options.
struct ArtboardsToFilesView: View {
    @Bindable var doc: DocumentModel
    let close: () -> Void
    @State private var folder: URL?
    @State private var prefix = ""
    @State private var selectedOnly = false
    @State private var overlapping = false
    @State private var background = true
    @State private var type: ArtboardFileType = .jpeg
    /// Photoshop's JPEG quality, 0–12.
    @State private var quality: Double = 8
    @State private var running = false
    @State private var result: String?
    @State private var opening: (String, Bool, Bool, Bool, ArtboardFileType, Double)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Artboards to Files").font(.headline)
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Destination:")
                    HStack {
                        Text(folder?.path ?? "Choose a folder").lineLimit(1).truncationMode(.middle).frame(width: 200, alignment: .leading)
                            .foregroundStyle(folder == nil ? .secondary : .primary)
                        Button("Browse…") { browse() }
                    }
                }
                GridRow {
                    Text("File Name Prefix:")
                    TextField("", text: $prefix).frame(width: 200)
                }
            }
            Toggle("Export Selected Artboards", isOn: $selectedOnly).disabled(doc.selectedArtboardIDs.isEmpty)
            Picker("", selection: $overlapping) {
                Text("Include Overlapping Areas").tag(true)
                Text("Artboard Content Only").tag(false)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Toggle("Include Background in Export", isOn: $background)
            Divider()
            HStack {
                Text("File Type:")
                Picker("", selection: $type) { ForEach(ArtboardFileType.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().frame(width: 120)
            }
            if type == .jpeg {
                HStack {
                    Text("Quality:")
                    Slider(value: $quality, in: 0...12, step: 1).frame(width: 160)
                    Text("\(Int(quality))").monospacedDigit().frame(width: 24)
                }
            }
            if let result { Text(result).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if running { ProgressView().controlSize(.small) }
                Spacer()
                PSCancelButton(cancel: close, reset: {
                    if let o = opening { prefix = o.0; selectedOnly = o.1; overlapping = o.2; background = o.3; type = o.4; quality = o.5 }
                })
                .disabled(running)
                Button("Run") { run() }.keyboardShortcut(.defaultAction).disabled(running)
            }
        }
        .frame(width: 420)
        .onAppear {
            if opening == nil {
                prefix = doc.title + "_"
                folder = DocumentSession.shared.defaultDirectory(for: doc)
                opening = (prefix, selectedOnly, overlapping, background, type, quality)
            }
        }
    }

    private func browse() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = folder
        if p.runModal() == .OK, let u = p.url { folder = u }
    }

    private func run() {
        guard let folder else { browse(); return }
        let ids = selectedOnly ? doc.selectedArtboardIDs : []
        running = true
        result = nil
        let q = Int((quality / 12 * 100).rounded())
        let scope = ArtboardOps.ExportScope(includeOverlapping: overlapping, includeBackground: background)
        Task {
            switch await ArtboardsToFilesDialog.run(doc, ids: ids, folder: folder, prefix: prefix, type: type, quality: q, scope: scope) {
            case .success(let files):
                running = false
                if files.isEmpty { result = "No artboards to export." } else { close() }
            case .failure(let e):
                running = false
                result = e.localizedDescription
            }
        }
    }
}

// MARK: - Export As, per artboard

/// Export As with artboards: like Photoshop's Export As, each artboard becomes its own file
/// (named after it), with the dialog's format, quality, size and colour settings.
@MainActor enum ArtboardExportAs {
    static func run(_ doc: DocumentModel, options: ExportOptions, psd: Bool, folder: URL) async -> Result<[URL], Error> {
        let document = doc.document, renderer = doc.renderer
        return await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var out: [URL] = []
                for ab in document.artboards {
                    guard let d = ArtboardOps.document(for: ab.id, in: document) else { continue }
                    let ext = psd ? "psd" : options.format.fileExtension
                    var url = folder.appendingPathComponent(ArtboardOps.fileName(ab.name)).appendingPathExtension(ext)
                    var n = 2
                    while out.contains(url) { url = folder.appendingPathComponent(ArtboardOps.fileName(ab.name) + "-\(n)").appendingPathExtension(ext); n += 1 }
                    if psd { _ = try PSDExport.write(d, renderer: renderer, to: url) } else { try DocExporter.write(d, renderer: renderer, options: options, to: url) }
                    out.append(url)
                }
                return .success(out)
            } catch { return .failure(error) }
        }.value
    }

    static func chooseFolder(_ doc: DocumentModel) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Export"
        p.message = "Each artboard is saved as its own file, named after it."
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
        return p.runModal() == .OK ? p.url : nil
    }
}
