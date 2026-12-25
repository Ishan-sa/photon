import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Automate ▸ Photomerge…: a layout, the source files, and the panorama opens as a document of masked layers.
@MainActor @Observable final class PhotomergeModel {
    let files = StackFiles(), run = StackRun()
    var options = Photomerge.Options()
    static var current: PhotomergeModel?
    var ready: Bool { files.entries.count > 1 && !files.looking }

    func start(close: @escaping () -> Void) {
        guard ready else { return }
        let s = files.sources, o = options
        run.start(s.count, named: Photomerge.name, failed: "The panorama couldn't be made.", close: close) { package, progress in
            try Photomerge.make(s, options: o, package: package, progress: progress)
        }
    }
}

struct PhotomergeDialog: View {
    @Bindable var model: PhotomergeModel
    let close: () -> Void

    static func present() {
        let m = PhotomergeModel()
        if PSDialog.present({ close in PhotomergeDialog(model: m) { PhotomergeModel.current = nil; close() } }) { PhotomergeModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Photomerge").font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    GroupBox("Layout") { LayoutChoice(choice: $model.options.layout, columns: 1).padding(4) }
                    StackFilesView(files: model.files)
                }
                Toggle("Blend Images Together", isOn: $model.options.blend)
                Toggle("Content-Aware Fill Transparent Areas", isOn: $model.options.fill)
            }
            .disabled(model.run.done != nil)
            StackRunButtons(run: model.run, ready: model.ready, ok: { model.start(close: close) }, cancel: close,
                            reset: { model.files.entries = []; model.options = .init() })
        }
    }
}
