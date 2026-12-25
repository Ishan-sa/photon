import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Scripts ▸ Statistics…: files as one smart object with a stack mode, in a new document.
@MainActor @Observable final class StatisticsModel {
    struct Settings: Codable, Equatable {
        var mode = StackMode.mean
        var align = false
    }

    var s: Settings
    let opening: Settings
    let files = BatchFiles()
    let work = BatchWork()

    static let key = "ps.statistics"
    static var current: StatisticsModel?

    init() { let v = BatchMemory.load(Self.key, Settings()); s = v; opening = v }

    var canRun: Bool { !files.looking && files.items.count > 1 }

    func run(close: @escaping () -> Void) {
        guard canRun else { return }
        BatchMemory.save(Self.key, s)
        let sources = files.sources, script = StackStatistics(s.mode, align: s.align)
        let package: DocumentPackage
        do { package = try DocumentPackage.newUntitled() } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        work.start(sources.count) { try script.run(sources, into: package, progress: $0) } then: { r in
            close()
            let session = DocumentSession.shared
            switch r {
            case .failure(let e):
                try? FileManager.default.removeItem(at: package.directory)               // its own new, unnamed package
                if !(e is CancellationError) { session.alert = e.localizedDescription }
            case .success(let made):
                let m = session.open(made.document, in: package, named: "\(script.mode.label)")
                m.selectedLayerIDs = [made.layer]
                session.showPhotoshopMode()
                if let t = BatchWork.say(made.failed, "read and \(made.failed.count == 1 ? "isn't" : "aren't") in the stack") { session.alert = t }
            }
        }
    }
}

struct StatisticsDialog: View {
    @Bindable var model: StatisticsModel
    let close: () -> Void

    static func present() {
        let m = StatisticsModel()
        if PSDialog.present({ close in StatisticsDialog(model: m) { StatisticsModel.current = nil; close() } }) { StatisticsModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Image Statistics").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                Picker("Choose Stack Mode:", selection: $model.s.mode) { ForEach(StackMode.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 300)
                GroupBox("Source Files") { BatchFilesList(files: model.files).frame(maxWidth: .infinity, alignment: .leading) }
                Toggle("Attempt to Automatically Align Source Images", isOn: $model.s.align)
            }
            .disabled(model.work.isRunning)
            Text(model.files.items.count == 1 ? "Add another file: a stack needs two or more." : "The files open as one smart object, and Layer ▸ Smart Objects ▸ Stack Mode changes the mode.").font(.caption).foregroundStyle(.secondary)
            BatchButtons(work: model.work, canRun: model.canRun, cancel: close, reset: { model.s = model.opening }) { model.run(close: close) }
        }
        .frame(width: 470)
    }
}
