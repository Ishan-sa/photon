import AppKit
import PhotonCore
import SwiftUI

// Owner: actions agent. Photoshop's Actions panel (⌥F9): the actions with their steps (tick to
// include a step), and Stop / Record / Play / New Action / Delete along the bottom, like Photoshop.

struct DocActionsPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Actions") {
            ActionsPanelBody(model: .shared, session: session)
        }
    }
}

struct ActionsPanelBody: View {
    @Bindable var model: ActionsModel
    let session: DocumentSession

    var body: some View {
        VStack(spacing: 6) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.actions) { a in
                        actionRow(a)
                        if model.expanded.contains(a.id) {
                            ForEach(a.steps) { s in stepRow(s, in: a) }
                            if a.steps.isEmpty {
                                Text(model.recordingID == a.id ? "Recording: edit the document…" : "No steps yet. Record some.")
                                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 44).frame(height: 20)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 300)
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            if let p = model.batchProgress {
                ProgressView(value: Double(p.0), total: Double(max(p.1, 1))) { Text("Batch: \(p.0) of \(p.1)").font(.caption2) }
                    .controlSize(.small)
            }
            bottomBar
        }
    }

    // MARK: Rows

    private func actionRow(_ a: DocAction) -> some View {
        let selected = model.selectedActionID == a.id && model.selectedStepID == nil
        let open = model.expanded.contains(a.id)
        return HStack(spacing: 4) {
            Image(systemName: "checkmark").font(.system(size: 9)).frame(width: 16)
                .foregroundStyle(a.steps.allSatisfy(\.enabled) ? Color(white: 0.8) : Color(white: 0.4))
            Button {
                if open { model.expanded.remove(a.id) } else { model.expanded.insert(a.id) }
            } label: {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 14, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Image(systemName: "list.bullet.rectangle").font(.system(size: 10)).foregroundStyle(.secondary)
            Text(a.name).font(.system(size: 12)).lineLimit(1)
            Spacer()
            if model.recordingID == a.id { Circle().fill(Color.red).frame(width: 7, height: 7).help("Recording") }
        }
        .padding(.trailing, 8).frame(height: 24)
        .background(selected ? DocLayerRow.selection : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { rename(a) }
        .onTapGesture { model.selectedActionID = a.id; model.selectedStepID = nil }
        .contextMenu { actionMenu(a) }
    }

    private func stepRow(_ s: DocActionStep, in a: DocAction) -> some View {
        let selected = model.selectedStepID == s.id
        let playing = model.playingStepID == s.id
        let unsupported: Bool = { if case .unsupported = s.command { return true }; return false }()
        return HStack(spacing: 4) {
            Button { model.toggleStep(s.id, in: a.id) } label: {
                Image(systemName: s.enabled ? "checkmark.square.fill" : "square")
                    .font(.system(size: 10)).frame(width: 16, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(s.enabled ? Color(white: 0.8) : Color(white: 0.45))
            .help("Include this step when the action plays")
            Color.clear.frame(width: 14)
            Image(systemName: Self.symbol(s.command)).font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 14)
            Text(s.title).font(.system(size: 11)).lineLimit(1)
                .foregroundStyle(unsupported ? Color(white: 0.45) : s.enabled ? Color(white: 0.88) : Color(white: 0.5))
                .help(s.command.summary)
            Spacer()
        }
        .padding(.leading, 10).padding(.trailing, 8).frame(height: 20)
        .background(playing ? Color.accentColor.opacity(0.35) : selected ? DocLayerRow.selection : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedActionID = a.id; model.selectedStepID = s.id }
        .contextMenu {
            Button("Play From Here") { if let d = session.active { model.play(a.id, on: d, fromStep: s.id) } }.disabled(session.active == nil)
            Button("Play This Step") { if let d = session.active { try? model.run(s, on: d) } }.disabled(session.active == nil || unsupported)
            Divider()
            Button("Move Up") { model.moveStep(s.id, in: a.id, by: -1) }
            Button("Move Down") { model.moveStep(s.id, in: a.id, by: 1) }
            Divider()
            Button("Delete Step") { model.deleteStep(s.id) }
        }
    }

    static func symbol(_ c: DocActionCommand) -> String {
        switch c {
        case .addLayer: "plus.square"
        case .selectLayer: "cursorarrow.click"
        case .duplicateLayer: "plus.square.on.square"
        case .deleteLayer: "trash"
        case .moveLayer: "arrow.up.arrow.down"
        case .setLayer, .setProperties: "slider.horizontal.3"
        case .imageSize, .canvasSize: "arrow.up.left.and.arrow.down.right"
        case .rotateCanvas: "rotate.right"
        case .flatten, .mergeVisible, .stampVisible: "square.stack"
        case .export: "square.and.arrow.up"
        case .stop: "hand.raised"
        case .unsupported: "questionmark.square.dashed"
        }
    }

    // MARK: Menus and buttons

    @ViewBuilder private func actionMenu(_ a: DocAction) -> some View {
        Button("Play") { if let d = session.active { model.play(a.id, on: d) } }.disabled(session.active == nil)
        Button("Start Recording") { model.startRecording(a.id) }.disabled(model.isRecording)
        Button("Rename…") { rename(a) }
        Button("Duplicate") { model.duplicate(a.id) }
        Divider()
        Button("Insert Stop…") { insertStop(into: a.id) }
        Menu("Insert Export") {
            ForEach(["jpeg", "png", "tiff", "heic"], id: \.self) { f in
                Button(f.uppercased()) { model.insert(DocActionStep(.export(format: f, quality: 90, longEdge: nil)), into: a.id) }
            }
        }
        Button("Batch…") { ActionsBatchDialog.present(action: a.id) }
        Divider()
        Button("Delete Action") { model.delete(a.id) }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button { model.requestStop() } label: { Image(systemName: "stop.fill") }
                .help("Stop playing/recording")
                .disabled(!model.isRecording && !model.playing)
            Button { model.isRecording ? model.stopRecording() : model.startRecording() } label: {
                Image(systemName: "record.circle").foregroundStyle(model.isRecording ? Color.red : Color.primary)
            }
            .help(model.isRecording ? "Stop recording" : "Begin recording")
            .disabled(model.selected == nil)
            Button {
                guard let d = session.active, let a = model.selectedActionID else { return }
                model.play(a, on: d, fromStep: model.selectedStepID)
            } label: { Image(systemName: "play.fill") }
            .help("Play selection (from the selected step)")
            .disabled(session.active == nil || model.selected == nil || model.isRecording)
            Spacer()
            Menu {
                Button("Insert Stop…") { insertStop(into: nil) }
                Menu("Insert Export") {
                    ForEach(["jpeg", "png", "tiff", "heic"], id: \.self) { f in
                        Button(f.uppercased()) { model.insert(DocActionStep(.export(format: f, quality: 90, longEdge: nil))) }
                    }
                }
                Divider()
                Button("Batch…") { ActionsBatchDialog.present(action: model.selectedActionID) }
                Button("Reset Actions") { model.resetToDefaults() }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            Button {
                guard let name = HistoryActions.askName(title: "New Action", value: model.nextActionName()) else { return }
                model.newAction(named: name)
            } label: { Image(systemName: "plus.square") }
            .help("Create new action (starts recording)")
            Button {
                if let s = model.selectedStepID { model.deleteStep(s) } else if let a = model.selectedActionID { model.delete(a) }
            } label: { Image(systemName: "trash") }
            .help("Delete")
            .disabled(model.selected == nil)
        }
        .buttonStyle(.borderless)
    }

    private func rename(_ a: DocAction) {
        guard let n = HistoryActions.askName(title: "Rename Action", value: a.name) else { return }
        model.rename(a.id, to: n)
    }

    private func insertStop(into id: UUID?) {
        guard let m = HistoryActions.askName(title: "Insert Stop: the message to show", value: "") else { return }
        model.insert(DocActionStep(.stop(m)), into: id)
    }
}

// MARK: - Batch

/// File ▸ Automate ▸ Batch…: an action, a source folder, and where the results go.
struct ActionsBatchDialog: View {
    @Bindable var model: ActionsModel
    let close: () -> Void
    @State var actionID: UUID?
    @State private var source: URL?
    @State private var destination: URL?
    @State private var format: ExportOptions.Format = .jpeg
    @State private var quality = 90.0
    @State private var longEdge = ""
    @State private var saveDocuments = false
    /// The action the dialog opened on (⌥ Reset puts it and the defaults back).
    @State private var openingAction: UUID??

    static func present(action: UUID?) {
        PSDialog.present { close in ActionsBatchDialog(model: .shared, close: close, actionID: action ?? ActionsModel.shared.selectedActionID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Batch").font(.headline)
            Picker("Action:", selection: $actionID) {
                ForEach(model.actions) { a in Text(a.name).tag(Optional(a.id)) }
            }
            .frame(width: 380)
            GroupBox("Source") {
                HStack {
                    Text(source?.path ?? "Choose a folder of photos or .photon documents")
                        .font(.caption).foregroundStyle(source == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { source = Self.pickFolder(prompt: "Choose") }
                }
                .frame(width: 360)
            }
            GroupBox("Destination") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(destination?.path ?? "Folder for the results")
                            .font(.caption).foregroundStyle(destination == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { destination = Self.pickFolder(prompt: "Choose") }
                    }
                    HStack {
                        Picker("Format:", selection: $format) {
                            Text("JPEG").tag(ExportOptions.Format.jpeg)
                            Text("PNG").tag(ExportOptions.Format.png)
                            Text("TIFF").tag(ExportOptions.Format.tiff)
                            Text("HEIC").tag(ExportOptions.Format.heic)
                        }
                        .frame(width: 150)
                        if format == .jpeg || format == .heic {
                            Text("Quality \(Int(quality))").font(.caption).frame(width: 70)
                            Slider(value: $quality, in: 10...100, step: 1).frame(width: 90)
                        }
                    }
                    HStack {
                        Text("Long edge:")
                        TextField("full size", text: $longEdge).frame(width: 80)
                        Text("px").foregroundStyle(.secondary)
                    }
                    Toggle("Also save each as a .photon document", isOn: $saveDocuments)
                    Text("When the action has its own Export steps, they write here instead.").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 360, alignment: .leading)
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: {
                    if let a = openingAction { actionID = a }
                    source = nil; destination = nil; format = .jpeg; quality = 90; longEdge = ""; saveDocuments = false
                })
                Button("OK") {
                    guard let a = actionID, let src = source else { return }
                    let o = DocActionBatch.Options(folder: destination, format: format, quality: Int(quality),
                                                   longEdge: Int(longEdge), saveDocuments: saveDocuments)
                    close()
                    model.batch(a, inputs: [src], options: o)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(actionID == nil || source == nil || (destination == nil && !saveDocuments))
            }
        }
        .onAppear { if openingAction == nil { openingAction = .some(actionID) } }
    }

    static func pickFolder(prompt: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = prompt
        return p.runModal() == .OK ? p.url : nil
    }
}
