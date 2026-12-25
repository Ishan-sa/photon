import AppKit
import PhotonCore

/// File ▸ Automate ▸ Create Droplet, and what dropping on one does: the droplet opens Photon with its settings and the
/// files, and they are processed here. One drop waits for the one before it.
@MainActor enum Droplets {
    private static var waiting: [(Droplet, [URL])] = []
    private(set) static var isRunning = false
    /// Told how each drop went instead of the person (checks).
    static var onDone: (([DocActionBatch.Result]) -> Void)?

    static func create(_ a: DocAction, options: DocActionBatch.Options, at url: URL) {
        do {
            let app = try Droplet(action: a, options: options).write(to: url)
            DocumentSession.shared.showNotice("Made the droplet “\(app.deletingPathExtension().lastPathComponent)”. Drop photos or folders on it.")
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }

    /// Takes a droplet's settings, and everything opened with them, out of files the system asked Photon to open.
    static func take(_ urls: [URL]) -> [URL] {
        guard let s = urls.first(where: { $0.pathExtension.lowercased() == Droplet.settingsExtension }) else { return urls }
        do {
            guard let d = try Droplet(at: s) else { return urls }
            var files = urls.filter { $0 != s }
            if files.isEmpty { files = choose(d.action.name) }
            if !files.isEmpty { waiting.append((d, files)); next() }
        } catch { ActionsModel.say("The droplet couldn't be read: \(error.localizedDescription)") }
        return []
    }

    /// Opened by itself, a droplet asks for files.
    private static func choose(_ name: String) -> [URL] {
        guard !QuietRun.on else { return [] }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.message = "Photos, documents or folders to play “\(name)” on"
        p.prompt = "Play"
        return p.runModal() == .OK ? p.urls : []
    }

    private static func next() {
        guard !isRunning, !waiting.isEmpty else { return }
        isRunning = true
        let (d, files) = waiting.removeFirst()
        let total = DocActionBatch.inputs(files, subfolders: d.options.subfolders).count
        ActionsModel.shared.batch(d.action, inputs: files, options: d.options) { results in
            isRunning = false
            if let onDone { onDone(results) }
            else if total == 0 { ActionsModel.say("There are no photos or documents in what was dropped.") }
            else { ActionsModel.report(results, of: total, action: d.action.name) }
            next()
        }
    }
}
