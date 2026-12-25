import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Automate ▸ Lens Correction…
@MainActor @Observable final class LensCorrectionBatchModel {
    var b: LensCorrectionBatch
    let opening: LensCorrectionBatch
    let files = BatchFiles()
    let work = BatchWork()
    var folder: URL?

    static let key = "ps.lensCorrectionBatch"
    static var current: LensCorrectionBatchModel?

    init() { let v = BatchMemory.load(Self.key, LensCorrectionBatch()); b = v; opening = v }

    var problem: String? { b.problem ?? (folder == nil ? "Choose the destination folder." : nil) }
    var canRun: Bool { !files.looking && !files.items.isEmpty && problem == nil }

    func run(close: @escaping () -> Void) {
        guard canRun, let folder else { return }
        BatchMemory.save(Self.key, b)
        let sources = files.sources, b = b
        work.start(sources.count) { try b.run(sources, to: folder, progress: $0) } then: { r in
            close()
            switch r {
            case .failure(let e): if !(e is CancellationError) { DocumentSession.shared.alert = e.localizedDescription }
            case .success(let made):
                if let t = BatchWork.say(made.compactMap { m in m.error.map { SourceFailure(file: m.source, why: $0) } }, "corrected") { DocumentSession.shared.alert = t }
            }
        }
    }
}

struct LensCorrectionBatchDialog: View {
    @Bindable var model: LensCorrectionBatchModel
    let close: () -> Void

    static func present() {
        let m = LensCorrectionBatchModel()
        if PSDialog.present({ close in LensCorrectionBatchDialog(model: m) { LensCorrectionBatchModel.current = nil; close() } }) { LensCorrectionBatchModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lens Correction").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Source Files") { BatchFilesList(files: model.files, height: 130).frame(maxWidth: .infinity, alignment: .leading) }
                destination
                options
            }
            .disabled(model.work.isRunning)
            Text(model.problem ?? "Each file is corrected with the profile of the camera and lens it was taken with.").font(.caption).foregroundStyle(model.problem == nil ? Color.secondary : .orange)
            BatchButtons(work: model.work, canRun: model.canRun, cancel: close, reset: { model.b = model.opening }) { model.run(close: close) }
        }
        .frame(width: 470)
    }

    private var destination: some View {
        GroupBox("Destination Folder") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Choose…") { if let u = ActionsBatchDialog.pickFolder(prompt: "Choose") { model.folder = u } }
                    Text(model.folder?.path ?? "No folder has been chosen").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Picker("File Type:", selection: $model.b.type) { ForEach([ImageProcessor.Kind.psd, .tiff, .jpeg], id: \.self) { Text($0.folder).tag($0) } }.frame(width: 170)
                    if model.b.type == .jpeg {
                        Text("Quality:")
                        TextField("", value: $model.b.quality, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 40)
                        Text("0–12").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var options: some View {
        GroupBox("Auto Correction Options") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Geometric Distortion", isOn: $model.b.geometric)
                Toggle("Chromatic Aberration", isOn: $model.b.chromatic)
                Toggle("Vignette", isOn: $model.b.vignette)
                Toggle("Auto Scale Images", isOn: $model.b.autoScale)
                Picker("Edge:", selection: $model.b.edge) { ForEach(LensCorrectionBatch.Edge.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 220)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
