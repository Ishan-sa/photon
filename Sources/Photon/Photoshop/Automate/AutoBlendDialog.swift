import AppKit
import PhotonCore
import SwiftUI

/// Edit ▸ Auto-Blend Layers…: masks on the selected layers, as one History step.
@MainActor @Observable final class AutoBlendModel {
    var options: AutoBlend.Options
    let opening: AutoBlend.Options
    private(set) var running = false
    let doc: DocumentModel
    @ObservationIgnored private var task: Task<Void, Never>?
    static var current: AutoBlendModel?

    init(_ d: DocumentModel) {
        doc = d
        opening = AutoBlend.Options(method: AutoBlend.suggested(d.selectedLayers.map(\.id), in: d.document))
        options = opening
    }

    static func canRun(_ d: DocumentModel?) -> Bool {
        guard let d, d.editsWholePicture, !PSDialog.isOpen else { return false }
        return AutoBlend.refusal(d.selectedLayers.map(\.id), in: d.document) == nil
    }

    func run(close: @escaping () -> Void) {
        guard !running else { return }
        running = true
        let doc = doc, before = doc.document, package = doc.package, ids = doc.selectedLayers.map(\.id), o = options
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var d = before
            let result = Result { try AutoBlend.blend(ids, options: o, in: &d, renderer: DocumentRenderer(package: package), cancelled: { Task.isCancelled }) }
            let after = d
            await MainActor.run {
                self?.running = false
                close()
                switch result {
                case .failure(let e): if !(e is CancellationError) { DocumentSession.shared.alert = e.localizedDescription }
                case .success(let r):
                    guard doc.document == before else { DocumentSession.shared.alert = "The document changed while the layers were being blended. Nothing was done."; return }
                    doc.change(label: "Auto-Blend Layers") { $0 = after }
                    if let f = r.filled { doc.selectedLayerIDs = [f]; doc.selection = r.selection }
                }
            }
        }
    }

    func stop() { task?.cancel() }
}

struct AutoBlendDialog: View {
    @Bindable var model: AutoBlendModel
    let close: () -> Void

    static func present(_ d: DocumentModel) {
        if d.transformState.isActive { d.commitTransform() }
        let m = AutoBlendModel(d)
        if PSDialog.present({ close in AutoBlendDialog(model: m) { AutoBlendModel.current = nil; close() } }) { AutoBlendModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Auto-Blend Layers").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Blend Method") {
                    Picker("", selection: $model.options.method) {
                        ForEach(AutoBlend.Method.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.radioGroup).labelsHidden().padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(model.options.method == .panorama ? "Hides the edges between pictures that overlap." : "Shows the sharpest layer at each place: focus stacking.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Seamless Tones and Colors", isOn: $model.options.seamlessTones)
                    .help("Evens out the layers' brightness and colour. Smart objects it changes become pixel layers.")
                Toggle("Content Aware Fill Transparent Areas", isOn: $model.options.fill)
                    .help("Adds a merged layer on top with the canvas's empty edges filled.")
            }
            .disabled(model.running)
            HStack {
                if model.running { ProgressView().controlSize(.small); Text("Blending…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if model.running {
                    Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    PSCancelButton(cancel: close, reset: { model.options = model.opening })
                }
                Button("OK") { model.run(close: close) }.keyboardShortcut(.defaultAction).disabled(model.running)
            }
        }
        .frame(width: 330)
    }
}
