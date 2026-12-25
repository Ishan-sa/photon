import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Scripts ▸ Image Processor…, in Photoshop's four numbered parts.
@MainActor @Observable final class ImageProcessorModel {
    struct Settings: Codable, Equatable {
        var useOpen = false
        var subfolders = false
        var sameLocation = true
        var keepFolders = false
        var runAction = false
        var action: UUID?
        var options = ImageProcessor()
    }

    var s: Settings
    let opening: Settings
    let files = BatchFiles()
    let work = BatchWork()
    private(set) var from: URL?
    var to: URL?

    static let key = "ps.imageProcessor"
    static var current: ImageProcessorModel?

    init() {
        var v = BatchMemory.load(Self.key, Settings())
        if v.useOpen, DocumentSession.shared.documents.isEmpty { v.useOpen = false }
        s = v; opening = v
    }

    func use(folder: URL) { from = folder; s.useOpen = false; look() }
    func look() { if let from { files.add([from], subfolders: s.subfolders, replacing: true) } }

    var sources: [ContactSheet.Source] { s.useOpen ? BatchFiles.open : files.sources }
    var action: DocAction? { s.runAction ? ActionsModel.shared.actions.first { $0.id == s.action } : nil }

    var problem: String? {
        if let p = s.options.problem { return p }
        if !s.sameLocation, to == nil { return "Select the folder to save in." }
        if s.runAction, action == nil { return "Choose the action to run." }
        return nil
    }
    var note: String {
        if let problem { return problem }
        if files.looking { return "Looking…" }
        let n = sources.count
        if n == 0 { return s.useOpen ? "No document is open" : from == nil ? "Select a folder" : "No photos or documents there" }
        return "\(n) \(s.useOpen ? "document" : "file")\(n == 1 ? "" : "s"), saved in \(s.options.kinds.map(\.folder).joined(separator: ", "))"
    }
    var canRun: Bool { problem == nil && !files.looking && !sources.isEmpty }

    func run(close: @escaping () -> Void) {
        guard canRun else { return }
        BatchMemory.save(Self.key, s)
        let sources = sources, p = s.options, a = action
        let dest = ImageProcessor.Destination(s.sameLocation ? nil : to, keeping: s.keepFolders && !s.useOpen ? from : nil)
        work.start(sources.count) { try p.run(sources, to: dest, action: a, progress: $0) } then: { r in
            close()
            switch r {
            case .failure(let e): if !(e is CancellationError) { DocumentSession.shared.alert = e.localizedDescription }
            case .success(let made):
                if let t = BatchWork.say(made.compactMap { m in m.error.map { SourceFailure(file: m.source, why: $0) } }, "processed") { DocumentSession.shared.alert = t }
            }
        }
    }
}

struct ImageProcessorDialog: View {
    @Bindable var model: ImageProcessorModel
    let close: () -> Void

    static func present() {
        let m = ImageProcessorModel()
        if PSDialog.present({ close in ImageProcessorDialog(model: m) { ImageProcessorModel.current = nil; close() } }) { ImageProcessorModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Image Processor").font(.headline)
            VStack(alignment: .leading, spacing: 10) { source; location; type; preferences }.disabled(model.work.isRunning)
            Text(model.note).font(.caption).foregroundStyle(model.problem == nil ? Color.secondary : .orange)
            BatchButtons(work: model.work, ok: "Run", canRun: model.canRun, cancel: close, reset: { model.s = model.opening }) { model.run(close: close) }
        }
        .frame(width: 520)
    }

    private func path(_ u: URL?, _ none: String) -> some View {
        Text(u?.path ?? none).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }

    private var source: some View {
        GroupBox("1  Select the images to process") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Picker("", selection: $model.s.useOpen) { Text("Use Open Images").tag(true); Text("A folder:").tag(false) }.pickerStyle(.radioGroup).labelsHidden()
                    VStack(alignment: .leading) { Toggle("Include All sub-folders", isOn: Binding(get: { model.s.subfolders }, set: { model.s.subfolders = $0; model.look() })).disabled(model.s.useOpen) }
                }
                HStack {
                    Button("Select Folder…") { if let u = ActionsBatchDialog.pickFolder(prompt: "Select") { model.use(folder: u) } }
                    path(model.from, "No images have been selected")
                }
                .disabled(model.s.useOpen)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var location: some View {
        GroupBox("2  Select location to save processed images") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: $model.s.sameLocation) { Text("Save in Same Location").tag(true); Text("Another folder:").tag(false) }.pickerStyle(.radioGroup).labelsHidden()
                HStack {
                    Button("Select Folder…") { if let u = ActionsBatchDialog.pickFolder(prompt: "Select") { model.to = u } }
                    path(model.to, "No folder has been selected")
                    Spacer()
                    Toggle("Keep folder structure", isOn: $model.s.keepFolders).disabled(model.s.useOpen || !model.s.subfolders)
                }
                .disabled(model.s.sameLocation)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var type: some View {
        GroupBox("3  File Type") {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Toggle("Save as JPEG", isOn: $model.s.options.jpeg)
                    fit($model.s.options.jpegFit, model.s.options.jpeg)
                }
                GridRow {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("Quality:"); number($model.s.options.quality, 40); Text("0–12").font(.caption).foregroundStyle(.secondary) }
                        Toggle("Convert Profile to sRGB", isOn: $model.s.options.convertToSRGB)
                    }
                    .padding(.leading, 18).disabled(!model.s.options.jpeg)
                    size($model.s.options.jpegFit, model.s.options.jpeg)
                }
                Divider()
                GridRow {
                    Toggle("Save as PSD", isOn: $model.s.options.psd)
                    fit($model.s.options.psdFit, model.s.options.psd)
                }
                GridRow {
                    Toggle("Maximize Compatibility", isOn: $model.s.options.maximizeCompatibility).padding(.leading, 18).disabled(!model.s.options.psd)
                    size($model.s.options.psdFit, model.s.options.psd)
                }
                Divider()
                GridRow {
                    Toggle("Save as TIFF", isOn: $model.s.options.tiff)
                    fit($model.s.options.tiffFit, model.s.options.tiff)
                }
                GridRow {
                    Toggle("LZW Compression", isOn: $model.s.options.lzw).padding(.leading, 18).disabled(!model.s.options.tiff)
                    size($model.s.options.tiffFit, model.s.options.tiff)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var preferences: some View {
        GroupBox("4  Preferences") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("Run Action:", isOn: $model.s.runAction)
                    Picker("", selection: $model.s.action) {
                        Text("Choose an action").tag(UUID?.none)
                        ForEach(ActionsModel.shared.actions) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    .labelsHidden().frame(width: 220).disabled(!model.s.runAction)
                }
                HStack { Text("Copyright Info:"); TextField("", text: $model.s.options.copyright).labelsHidden() }
                Toggle("Include ICC Profile", isOn: $model.s.options.includeICC)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fit(_ f: Binding<ImageProcessor.Fit>, _ on: Bool) -> some View { Toggle("Resize to Fit", isOn: f.on).disabled(!on) }
    private func size(_ f: Binding<ImageProcessor.Fit>, _ on: Bool) -> some View {
        HStack { Text("W:"); number(f.width, 60); Text("H:"); number(f.height, 60); Text("px").foregroundStyle(.secondary) }.disabled(!on || !f.wrappedValue.on)
    }
    private func number(_ v: Binding<Int>, _ width: CGFloat) -> some View {
        TextField("", value: v, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: width)
    }
}
