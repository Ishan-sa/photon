import AppKit
import Observation
import PhotonCore

// Owner: actions agent. Photoshop's Actions: the list (saved in Application Support/Photon/
// Actions.json, shared with photon-cli/MCP `doc action`), recording from the document's History
// steps (DocumentModel.stepObserver → DocActionRecorder), playing on the active document (each
// step one History step), Insert Stop / Export, and File ▸ Automate ▸ Batch.

@MainActor @Observable final class ActionsModel {
    static let shared = ActionsModel()

    private(set) var actions: [DocAction]
    var selectedActionID: UUID?
    var selectedStepID: UUID?
    /// Actions whose steps are shown.
    var expanded: Set<UUID> = []
    /// The action being recorded into, if any.
    private(set) var recordingID: UUID?
    private(set) var playing = false
    /// The step being played (highlighted in the panel).
    private(set) var playingStepID: UUID?
    /// Batch progress (done, total) while a batch runs.
    private(set) var batchProgress: (Int, Int)?
    @ObservationIgnored private var recorder = DocActionRecorder()
    @ObservationIgnored private var stopRequested = false

    /// Where the actions are kept; the harness uses its own file (or none) so it never touches the user's.
    @ObservationIgnored var storeURL: URL?
    /// What the file held when it was last read or saved, to keep what photon-cli changes meanwhile.
    @ObservationIgnored private var synced: [DocAction] = []

    init() {
        let harness = CommandLine.arguments.contains("--harness")
        storeURL = harness ? nil : DocActionStore.defaultURL
        actions = storeURL.map { DocActionStore.load(from: $0) } ?? DocActionStore.defaults
        synced = actions
        selectedActionID = actions.first?.id
    }

    func useStore(_ url: URL?) {
        storeURL = url
        actions = url.map { DocActionStore.load(from: $0) } ?? DocActionStore.defaults
        synced = actions
        selectedActionID = actions.first?.id
    }

    /// The file changed (Edit ▸ Presets): the list as it is now, with the selection where it was.
    func reload() {
        guard let storeURL, recordingID == nil, let disk = DocActionStore.read(from: storeURL) else { return }
        actions = disk
        synced = disk
        if selected == nil { selectedActionID = actions.first?.id; selectedStepID = nil }
    }

    private func save() {
        guard let storeURL else { return }
        do {
            try FileLock.hold(storeURL) {
                if let disk = DocActionStore.read(from: storeURL), disk != synced {
                    actions = DocActionStore.merged(base: synced, ours: actions, theirs: disk)
                }
                try DocActionStore.save(actions, to: storeURL)
                synced = actions
            }
        } catch {
            DocumentSession.shared.alert = "Couldn't save the actions: \(error.localizedDescription)"
        }
    }

    var selected: DocAction? { actions.first { $0.id == selectedActionID } }
    var isRecording: Bool { recordingID != nil }

    func action(_ id: UUID) -> DocAction? { actions.first { $0.id == id } }
    func action(named n: String) -> DocAction? { DocActionStore.find(n, in: actions) }

    private func modify(_ id: UUID, _ body: (inout DocAction) -> Void) {
        guard let i = actions.firstIndex(where: { $0.id == id }) else { return }
        body(&actions[i])
        save()
    }

    // MARK: Editing the list

    @discardableResult
    func newAction(named name: String, record: Bool = true) -> UUID {
        let a = DocAction(name: name)
        let i = selectedActionID.flatMap { id in actions.firstIndex { $0.id == id } }.map { $0 + 1 } ?? actions.endIndex
        actions.insert(a, at: i)
        selectedActionID = a.id
        expanded.insert(a.id)
        save()
        if record { startRecording(a.id) }
        return a.id
    }

    func nextActionName() -> String {
        var n = 1
        while actions.contains(where: { $0.name == "Action \(n)" }) { n += 1 }
        return "Action \(n)"
    }

    func rename(_ id: UUID, to name: String) { modify(id) { $0.name = name } }

    func duplicate(_ id: UUID) {
        guard let i = actions.firstIndex(where: { $0.id == id }) else { return }
        var c = actions[i]
        c.id = UUID()
        c.name += " copy"
        c.steps = c.steps.map { var s = $0; s.id = UUID(); return s }
        actions.insert(c, at: i + 1)
        selectedActionID = c.id
        save()
    }

    func delete(_ id: UUID) {
        if recordingID == id { stopRecording() }
        actions.removeAll { $0.id == id }
        if selectedActionID == id { selectedActionID = actions.first?.id }
        save()
    }

    func deleteStep(_ stepID: UUID) {
        for a in actions where a.steps.contains(where: { $0.id == stepID }) {
            modify(a.id) { $0.steps.removeAll { $0.id == stepID } }
        }
        if selectedStepID == stepID { selectedStepID = nil }
    }

    func toggleStep(_ stepID: UUID, in actionID: UUID) {
        modify(actionID) { a in
            if let i = a.steps.firstIndex(where: { $0.id == stepID }) { a.steps[i].enabled.toggle() }
        }
    }

    func moveStep(_ stepID: UUID, in actionID: UUID, by delta: Int) {
        modify(actionID) { a in
            guard let i = a.steps.firstIndex(where: { $0.id == stepID }) else { return }
            let j = min(max(i + delta, 0), a.steps.count - 1)
            a.steps.swapAt(i, j)
        }
    }

    /// Insert Stop / Insert Export…: after the selected step, or at the end.
    func insert(_ step: DocActionStep, into actionID: UUID? = nil) {
        guard let id = actionID ?? recordingID ?? selectedActionID else { NSSound.beep(); return }
        modify(id) { a in
            let at = selectedStepID.flatMap { s in a.steps.firstIndex { $0.id == s } }.map { $0 + 1 } ?? a.steps.endIndex
            a.steps.insert(step, at: at)
        }
        selectedStepID = step.id
    }

    func resetToDefaults() {
        stopRecording()
        actions = DocActionStore.defaults
        selectedActionID = actions.first?.id
        save()
    }

    // MARK: Recording

    func startRecording(_ id: UUID? = nil) {
        guard let id = id ?? selectedActionID, action(id) != nil, !playing else { NSSound.beep(); return }
        recordingID = id
        selectedActionID = id
        expanded.insert(id)
        recorder = DocActionRecorder()
        DocumentModel.stepObserver = { [weak self] doc, label, before, after, active in
            MainActor.assumeIsolated { self?.record(label: label, before: before, after: after, active: active) }
        }
    }

    func stopRecording() {
        guard recordingID != nil else { return }
        recordingID = nil
        DocumentModel.stepObserver = nil
        save()
    }

    private func record(label: String, before: PhotonDocument, after: PhotonDocument, active: UUID?) {
        guard let id = recordingID, !playing else { return }
        let n = recorder.steps.count
        recorder.record(label: label, before: before, after: after, activeBefore: active)
        let new = Array(recorder.steps[n...])
        guard !new.isEmpty else { return }
        modify(id) { $0.steps += new }
        selectedStepID = new.last?.id
    }

    // MARK: Playing

    /// Plays the action on `doc` (from `fromStep` when given, as Photoshop plays from the selected
    /// step); each step is one History step. Stops ask to continue; errors ask too.
    func play(_ id: UUID, on doc: DocumentModel, fromStep: UUID? = nil, interactive: Bool = true) {
        guard let a = action(id), !playing else { return }
        if recordingID == id { NSSound.beep(); return }
        playing = true
        stopRequested = false
        defer { playing = false; playingStepID = nil }
        let start = fromStep.flatMap { s in a.steps.firstIndex { $0.id == s } } ?? 0
        for step in a.steps[start...] where step.enabled {
            if stopRequested { break }
            playingStepID = step.id
            if case .stop(let message) = step.command {
                guard !interactive || Self.ask(message, title: "Stop", continueTitle: "Continue") else { break }
                continue
            }
            do { try run(step, on: doc) } catch {
                let msg = "The command “\(step.title)” is not currently available.\n\(error.localizedDescription)"
                guard interactive, Self.ask(msg, title: "Continue", continueTitle: "Continue") else {
                    if !interactive { DocumentSession.shared.alert = msg }
                    break
                }
            }
        }
    }

    func requestStop() {
        if isRecording { stopRecording() } else { stopRequested = true }
    }

    /// One step on the document, as a History step named after it.
    func run(_ step: DocActionStep, on doc: DocumentModel) throws {
        var err: Error?
        var newActive: UUID?
        var exported: [URL] = []
        let package = doc.package, renderer = doc.renderer, active = doc.activeLayerID
        let folder = doc.fileURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        doc.change(label: step.title) { d in
            var ctx = DocActionContext(doc: d, active: active, package: package, renderer: renderer, exportFolder: folder, exportName: doc.title)
            do {
                try DocActionPlayer.apply(step.command, &ctx)
                d = ctx.doc
                newActive = ctx.active
                exported = ctx.exported
            } catch { err = error }
        }
        if let err { throw err }
        if let a = newActive, doc.document.layer(a) != nil { doc.selectedLayerIDs = [a]; doc.targetsMask = false }
        if !exported.isEmpty { print("actions: exported", exported.map(\.path)) }
    }

    static func ask(_ message: String, title: String, continueTitle: String) -> Bool {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: continueTitle)
        a.addButton(withTitle: "Stop")
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: Batch

    /// Runs an action on every photo/document in `inputs`, off the main thread; then reports.
    func batch(_ a: DocAction, inputs: [URL], options: DocActionBatch.Options, done: (([DocActionBatch.Result]) -> Void)? = nil) {
        let files = DocActionBatch.inputs(inputs, subfolders: options.subfolders)
        guard !files.isEmpty else { if let done { done([]) } else { Self.say("There are no photos or documents to process there.") }; return }
        batchProgress = (0, files.count)
        Task.detached(priority: .userInitiated) {
            let results = DocActionBatch.run(a, inputs: files, options: options) { d, n in
                Task { @MainActor in ActionsModel.shared.batchProgress = (d, n) }
            }
            await MainActor.run {
                ActionsModel.shared.batchProgress = nil
                if let done { done(results) } else { ActionsModel.report(results, of: files.count, action: a.name) }
            }
        }
    }

    static func report(_ results: [DocActionBatch.Result], of total: Int, action: String) {
        let failed = results.filter { $0.error != nil }
        let outputs = results.flatMap(\.outputs).count
        var msg = "Batch “\(action)”: \(results.count - failed.count) of \(total) files done, \(outputs) exported."
        if !failed.isEmpty {
            msg += "\n" + failed.prefix(5).map { "\($0.input.lastPathComponent): \($0.error ?? "")" }.joined(separator: "\n")
        }
        if results.count < total { msg += "\nIt stopped at the error." }
        for n in Set(results.flatMap(\.notes)).filter({ $0.hasPrefix("The errors couldn't") }) { msg += "\n" + n }
        say(msg)
    }

    /// In whichever workspace is open: a droplet can be used from Photos too.
    static func say(_ text: String) {
        if WorkspaceController.shared.mode == .photoshop { DocumentSession.shared.alert = text } else { AppDelegate.model?.alert = text }
    }
}
