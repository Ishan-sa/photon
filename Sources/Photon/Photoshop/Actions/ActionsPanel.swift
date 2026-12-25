import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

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

/// File ▸ Automate ▸ Batch…: an action, a source folder, and where the results go. Create Droplet… is the same with
/// a place for the droplet instead of a source.
struct ActionsBatchDialog: View {
    @Bindable var model: ActionsModel
    let close: () -> Void
    @State var actionID: UUID?
    var droplet = false
    @State private var form = Form()
    /// The action the dialog opened on (⌥ Reset puts it and the defaults back).
    @State private var openingAction: UUID??

    struct Form {
        var source: URL?
        var app: URL?
        var destination: URL?
        var subfolders = false
        var format = ExportOptions.Format.jpeg
        var quality = 90.0
        var longEdge = ""
        var saveDocuments = false
        var naming = BatchNaming.standard + ["", "", "", "", ""]
        var serial = "1"
        var stops = true
        var log: URL?

        var options: DocActionBatch.Options {
            var o = DocActionBatch.Options(folder: destination, format: format, quality: Int(quality), longEdge: Int(longEdge), saveDocuments: saveDocuments)
            o.subfolders = subfolders
            o.naming = naming.filter { !$0.isEmpty }
            o.serial = Int(serial) ?? 1
            o.stopsForErrors = stops
            o.errorLog = stops ? nil : log
            return o
        }
        /// Something has to come of it: a folder, documents, or files the action itself exports.
        func isReady(_ a: DocAction?, droplet: Bool) -> Bool {
            guard let a, droplet ? app != nil : source != nil else { return false }
            return destination != nil || saveDocuments || a.steps.contains { if case .export = $0.command { $0.enabled } else { false } }
        }
    }

    static func present(action: UUID?, droplet: Bool = false) {
        PSDialog.present { close in ActionsBatchDialog(model: .shared, close: close, actionID: action ?? ActionsModel.shared.selectedActionID, droplet: droplet) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(droplet ? "Create Droplet" : "Batch").font(.headline)
            if droplet {
                GroupBox("Save Droplet In") {
                    path(form.app, "Where the droplet goes") { if let u = Self.pickFile("Droplet.app", type: "app") { form.app = u } }
                }
            }
            Picker("Action:", selection: $actionID) {
                ForEach(model.actions) { a in Text(a.name).tag(Optional(a.id)) }
            }
            .frame(width: 400)
            GroupBox(droplet ? "Play" : "Source") {
                VStack(alignment: .leading, spacing: 6) {
                    if !droplet { path(form.source, "Choose a folder of photos or .photon documents") { form.source = Self.pickFolder(prompt: "Choose") ?? form.source } }
                    Toggle("Include All Subfolders", isOn: $form.subfolders)
                }
                .frame(width: 400, alignment: .leading)
            }
            GroupBox("Destination") { destination.frame(width: 400, alignment: .leading) }
            GroupBox("File Naming") { naming.frame(width: 400, alignment: .leading) }
            GroupBox("Errors") {
                HStack {
                    Picker("Errors", selection: $form.stops) {
                        Text("Stop for Errors").tag(true)
                        Text("Log Errors to File").tag(false)
                    }
                    .labelsHidden().frame(width: 160)
                    if !form.stops {
                        Text(form.log?.lastPathComponent ?? "No file chosen").font(.caption).foregroundStyle(form.log == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Save As…") { form.log = Self.pickFile("Batch Errors.txt", type: "txt") ?? form.log }
                    }
                }
                .frame(width: 400, alignment: .leading)
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: {
                    if let a = openingAction { actionID = a }
                    form = Form()
                })
                Button("OK") { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.isReady(actionID.flatMap(model.action), droplet: droplet) || (!form.stops && form.log == nil))
            }
        }
        .onAppear { if openingAction == nil { openingAction = .some(actionID) } }
    }

    private func run() {
        guard let a = actionID.flatMap(model.action) else { return }
        close()
        if droplet, let app = form.app { Droplets.create(a, options: form.options, at: app) }
        else if let src = form.source { model.batch(a, inputs: [src], options: form.options) }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 8) {
            path(form.destination, "Folder for the results") { form.destination = Self.pickFolder(prompt: "Choose") ?? form.destination }
            HStack {
                Picker("Format:", selection: $form.format) {
                    Text("JPEG").tag(ExportOptions.Format.jpeg)
                    Text("PNG").tag(ExportOptions.Format.png)
                    Text("TIFF").tag(ExportOptions.Format.tiff)
                    Text("HEIC").tag(ExportOptions.Format.heic)
                }
                .frame(width: 150)
                if form.format == .jpeg || form.format == .heic {
                    Text("Quality \(Int(form.quality))").font(.caption).frame(width: 70)
                    Slider(value: $form.quality, in: 10...100, step: 1).frame(width: 90)
                }
            }
            HStack {
                Text("Long edge:")
                TextField("full size", text: $form.longEdge).frame(width: 80)
                Text("px").foregroundStyle(.secondary)
            }
            Toggle("Also save each as a .photon document", isOn: $form.saveDocuments)
            Text("When the action has its own Export steps, they write here instead\(droplet ? ", or beside each photo when no folder is chosen" : "").")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Six parts: one of Photoshop's, or any text.
    private var naming: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Example: \(BatchNaming.name(form.options.naming, document: "MyFile", serial: form.options.serial)).\(form.format.fileExtension)").font(.caption)
            ForEach([0, 3], id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row..<row + 3, id: \.self) { i in
                        TextField("", text: $form.naming[i]).font(.caption).frame(width: 96)
                        Menu("") {
                            Button("None") { form.naming[i] = "" }
                            ForEach(BatchNaming.parts, id: \.self) { p in Button(p) { form.naming[i] = p } }
                        }
                        .menuStyle(.borderlessButton).frame(width: 16)
                        if i % 3 < 2 { Text("+").foregroundStyle(.secondary) }
                    }
                }
            }
            HStack {
                Text("Starting serial#:")
                TextField("1", text: $form.serial).frame(width: 50)
            }
        }
    }

    private func path(_ u: URL?, _ none: String, choose: @escaping () -> Void) -> some View {
        HStack {
            Text(u?.path ?? none).font(.caption).foregroundStyle(u == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Choose…", action: choose)
        }
        .frame(width: 400)
    }

    static func pickFolder(prompt: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = prompt
        return p.runModal() == .OK ? p.url : nil
    }

    static func pickFile(_ name: String, type: String) -> URL? {
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.allowedContentTypes = [UTType(filenameExtension: type) ?? .data]
        return p.runModal() == .OK ? p.url : nil
    }
}
