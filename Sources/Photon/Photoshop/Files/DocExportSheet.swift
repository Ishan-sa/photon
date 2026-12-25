import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Export ▸ Export As… (⌥⇧⌘W): the flattened document as JPEG, PNG, TIFF or HEIC, or
/// (PSD agent) a layered Photoshop file.
struct DocExportSheet: View {
    @Bindable var doc: DocumentModel
    /// Layer ▸ Export As…: these layers, each as its own file, instead of the whole picture.
    var layers: [UUID] = []
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ps.exportOptions") private var optionsData = Data()
    @State private var options = ExportOptions()
    @State private var running = false
    @State private var problem: String?
    @State private var done: (url: URL, size: CGSize)?
    /// Export as a layered PSD (full size, the document's colour space) instead of `options.format`.
    @State private var psd = DocExportSheet.startWithPSD
    /// The harness opens the sheet with PSD chosen (not remembered, so it never sticks for the user).
    @MainActor static var startWithPSD = false
    /// The settings as the dialog opened (⌥ Reset).
    @State private var opening: (options: ExportOptions, psd: Bool)?
    /// Artboards: each one as its own file (Photoshop's Export As lists them; Artboards/).
    @State private var eachArtboard = true

    private var outputSize: CGSize { psd ? doc.document.size : options.targetSize(for: doc.document.size) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export As").font(.title2.bold())
            if let done { summary(done) } else { form }
        }
        .padding(22)
        .frame(width: 480)
        .onAppear {
            if let o = try? JSONDecoder().decode(ExportOptions.self, from: optionsData) { options = o }
            options.watermark = nil
            options.suffix = ""
            if !doc.document.canvas.isFloat {                                   // kept from a 32-bit document
                if options.format.isFloat { options.format = .jpeg }
                if options.bitDepth == 32 { options.bitDepth = nil }
            }
            if !layers.isEmpty { psd = false }
            if opening == nil { opening = (options, psd) }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Form {
                Section {
                    Picker("Format", selection: Binding(get: { psd ? "psd" : options.format.rawValue }, set: { v in
                        psd = v == "psd"
                        if let f = ExportOptions.Format(rawValue: v) { options.format = f }
                    })) {
                        ForEach(ExportOptions.Format.cases(for: doc.document.canvas), id: \.self) { Text($0.label).tag($0.rawValue) }
                        if layers.isEmpty { Text("PSD").tag("psd") }
                    }
                    .modifier(FormatPickerStyle(menu: doc.document.canvas.isFloat))
                    if psd {
                        Text("Layers, masks, groups and adjustment layers, at full size in the document's colour space.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if options.format.isLossy {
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
                    } else if doc.document.canvas.isFloat, options.format == .tiff {
                        Picker("Bit depth", selection: Binding(get: { options.bitDepth ?? 32 }, set: { options.bitDepth = $0 })) {
                            Text("32 bits/component").tag(32); Text("16 bits/component").tag(16); Text("8 bits/component").tag(8)
                        }
                    } else if options.format.isFloat {
                        Text(options.format == .exr ? "The light itself, 32-bit. Transparent areas stay transparent." : "The light itself, brighter than white too. Transparent areas become white.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(options.format == .png || options.format == .tiff ? "Transparent areas stay transparent." : "")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if doc.document.canvas.isGray, !psd {
                        LabeledContent("Colour") { Text(doc.document.canvas.colorSpace.profileName).foregroundStyle(.secondary) }      // one channel
                    } else if doc.document.canvas.isCMYK, options.format.holdsInk, !psd {
                        Picker("Colour", selection: Binding(get: { options.convertsInk == true ? options.colorProfile.rawValue : "" }, set: { v in
                            options.convertsInk = v.isEmpty ? nil : true
                            if let p = ExportOptions.ColorProfile(rawValue: v) { options.colorProfile = p }
                        })) {
                            Text(doc.document.canvas.colorSpace.profileName).tag("")                                                        // the inks as they are
                            ForEach(ExportOptions.ColorProfile.allCases, id: \.self) { Text("Convert to \($0.label)").tag($0.rawValue) }
                        }
                    } else if !psd, !options.format.isFloat {
                        Picker("Colour", selection: $options.colorProfile) {
                            ForEach(ExportOptions.ColorProfile.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                }
                if psd {
                    Section {
                        LabeledContent("Image size") {
                            Text("\(Int(outputSize.width)) × \(Int(outputSize.height)) px").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                } else {
                Section {
                    Picker("Size", selection: $options.resize) {
                        ForEach(ExportOptions.Resize.lengths, id: \.self) { Text($0.label).tag($0) }
                    }
                    if options.resize != .original {
                        LabeledContent("Pixels") {
                            TextField("", value: $options.resizeValue, format: .number.grouping(.never)).frame(width: 80)
                        }
                    }
                    if layers.isEmpty {
                        LabeledContent("Image size") {
                            Text("\(Int(outputSize.width)) × \(Int(outputSize.height)) px").monospacedDigit().foregroundStyle(.secondary)
                        }
                    } else {
                        LabeledContent(layers.count == 1 ? "Layer" : "\(layers.count) layers") {
                            Text(layers.compactMap { doc.document.layer($0)?.name }.joined(separator: ", ")).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                        }
                    }
                }
                }
            }
            .formStyle(.grouped)
            .frame(height: psd ? 200 : options.format.isLossy ? 330 : 280)
            if doc.document.hasArtboards, layers.isEmpty {                                          // artboards (Artboards/)
                Toggle("Export each artboard as its own file (\(doc.document.artboards.count))", isOn: $eachArtboard)
                    .help("Named after the artboards, into a folder you choose")
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.caption) }
            HStack {
                if running { ProgressView().controlSize(.small); Text("Exporting…").font(.caption) }
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: { if let o = opening { options = o.options; psd = o.psd; problem = nil } })
                    .disabled(running)
                Button("Export…") { export() }.keyboardShortcut(.defaultAction).disabled(running)
            }
        }
    }

    private func summary(_ d: (url: URL, size: CGSize)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Exported “\(d.url.lastPathComponent)” (\(Int(d.size.width)) × \(Int(d.size.height)) px).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if let problem { Text(problem).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([d.url]) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func export() {
        optionsData = (try? JSONEncoder().encode(options)) ?? Data()
        if !layers.isEmpty { exportLayers(); return }
        if doc.document.hasArtboards, eachArtboard { exportArtboards(); return }
        if psd { exportPSD(); return }
        let p = NSSavePanel()
        p.allowedContentTypes = [options.format.utType]
        p.nameFieldStringValue = doc.title + "." + options.format.fileExtension
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
        p.canCreateDirectories = true
        guard p.runModal() == .OK, let url = p.url else { return }
        let document = doc.document, renderer = doc.renderer, options = options
        running = true
        problem = nil
        Task {
            switch await DocExporter.export(document, renderer: renderer, options: options, to: url) {
            case .success(let size): done = (url, size)
            case .failure(let e): problem = e.localizedDescription
            }
            running = false
        }
    }

    /// Layers: one into a file, several into a chosen folder (Files/FileMenuActions.swift).
    private func exportLayers() {
        let options = options, ids = layers
        var url: URL?, folder: URL?
        if ids.count == 1 {
            let p = NSSavePanel()
            p.allowedContentTypes = [options.format.utType]
            p.nameFieldStringValue = ArtboardOps.fileName(doc.document.layer(ids[0])?.name ?? doc.title) + "." + options.format.fileExtension
            p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
            guard p.runModal() == .OK, let u = p.url else { return }
            url = u
        } else {
            guard let f = ArtboardExportAs.chooseFolder(doc) else { return }
            folder = f
        }
        running = true
        problem = nil
        Task {
            if let url {
                switch await DocumentSession.exportLayer(ids[0], of: doc, options: options, to: url) {
                case .success(let size): done = (url, size)
                case .failure(let e): problem = e.localizedDescription
                }
            } else if let folder {
                switch await DocumentSession.exportLayers(ids, of: doc, options: options, to: folder) {
                case .success(let files):
                    done = files.first
                    problem = "\(files.count) layer\(files.count == 1 ? "" : "s") exported to \(folder.lastPathComponent)."
                case .failure(let e): problem = e.localizedDescription
                }
            }
            running = false
        }
    }

    /// Artboards: each as its own file in a chosen folder (Artboards/ArtboardExportDialog.swift).
    private func exportArtboards() {
        guard let folder = ArtboardExportAs.chooseFolder(doc) else { return }
        let options = options, psd = psd
        running = true
        problem = nil
        Task {
            switch await ArtboardExportAs.run(doc, options: options, psd: psd, folder: folder) {
            case .success(let files):
                if let first = files.first { done = (first, doc.document.artboards.first?.artboardRect?.size ?? .zero) }
                problem = "\(files.count) artboard\(files.count == 1 ? "" : "s") exported to \(folder.lastPathComponent)."
            case .failure(let e): problem = e.localizedDescription
            }
            running = false
        }
    }

    /// PSD agent: Export As ▸ PSD.
    private func exportPSD() {
        let p = DocumentSession.shared.psdSavePanel(doc)
        guard p.runModal() == .OK, let url = p.url else { return }
        let document = doc.document, renderer = doc.renderer
        running = true
        problem = nil
        Task {
            switch await DocumentSession.writePSD(document, renderer: renderer, to: url) {
            case .success(let r):
                done = (url, CGSize(width: r.width, height: r.height))
                let note = DocumentSession.describe(r)
                if !note.isEmpty { problem = note }
            case .failure(let e): problem = e.localizedDescription
            }
            running = false
        }
    }
}

/// Side by side; a 32-bit document's formats don't fit that way, so they are a menu.
private struct FormatPickerStyle: ViewModifier {
    let menu: Bool
    func body(content: Content) -> some View {
        if menu { content.pickerStyle(.menu) } else { content.pickerStyle(.segmented) }
    }
}
