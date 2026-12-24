import AppKit
import PhotonCore

/// Bookkeeping behind the open documents' files (owner: files agent): autosave to recovery,
/// the watch for outside changes (photon-cli, agents), recent documents and untitled names.
@MainActor
final class DocumentFileState {
    static let shared = DocumentFileState()

    /// Automated runs never autosave, never offer recovery and clean up their untitled packages.
    static let isHarness = CommandLine.arguments.contains("--harness")
    static let autosaveInterval: TimeInterval = 30

    private var untitledCount = 0
    /// document.json's modification date when we last read or wrote it, per open document.
    private var known: [UUID: Date] = [:]
    /// The revision last written to recovery, per document.
    private var recovered: [UUID: Int] = [:]
    private var watcher: FolderWatcher?
    private var timer: Timer?
    private weak var session: DocumentSession?
    /// An outside change already asked about (so the question isn't repeated), per document.
    private var asked: [UUID: Date] = [:]

    /// What `nextUntitledName` will give (New Document's placeholder).
    func peekUntitledName() -> String { "Untitled-\(untitledCount + 1)" }

    func nextUntitledName() -> String {
        untitledCount += 1
        return "Untitled-\(untitledCount)"
    }

    // MARK: Open documents

    func didOpen(_ doc: DocumentModel, session: DocumentSession) {
        self.session = session
        noteWritten(doc)
        watch(session)
        startAutosave()
    }

    func didClose(_ doc: DocumentModel, session: DocumentSession) {
        known[doc.id] = nil
        recovered[doc.id] = nil
        asked[doc.id] = nil
        DocumentPackage.clearRecovery(documentID: doc.id)
    }

    /// After we wrote (or read) document.json: remember its date so our own save isn't taken
    /// for an outside change.
    func noteWritten(_ doc: DocumentModel) {
        known[doc.id] = Self.modified(doc.package.documentURL)
        recovered[doc.id] = nil
    }

    static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    // MARK: Outside changes

    /// Watches the saved documents' packages (document.json is replaced by rename, which the
    /// package folder sees) and checks again whenever the app becomes active.
    func watch(_ session: DocumentSession) {
        self.session = session
        if watcher == nil {
            watcher = FolderWatcher { [weak self] in self?.checkOutsideChanges() }
        }
        watcher?.watch(Set(session.documents.filter { $0.fileURL != nil }.map { $0.package.directory.standardizedFileURL }))
    }

    /// Reloads documents changed on disk: silently when they have no unsaved edits, otherwise
    /// after asking.
    func checkOutsideChanges() {
        guard let session else { return }
        for doc in session.documents where doc.fileURL != nil {
            guard let date = Self.modified(doc.package.documentURL), date != known[doc.id] else { continue }
            guard let fresh = try? doc.package.read() else { continue }
            if fresh == doc.document { known[doc.id] = date; continue }
            if !doc.isDirty {
                known[doc.id] = date
                doc.renderer.invalidate()
                doc.reload(fresh)
                FolderDocuments.shared.refresh()
            } else if asked[doc.id] != date {
                asked[doc.id] = date
                if Self.isHarness { print("ps-files: outside change to dirty", doc.title); continue }
                let a = NSAlert()
                a.messageText = "“\(doc.title)” was changed by another program."
                a.informativeText = "Reload it from disk? Your unsaved changes in Photon will be lost."
                a.addButton(withTitle: "Reload")
                a.addButton(withTitle: "Keep My Changes")
                if a.runModal() == .alertFirstButtonReturn {
                    known[doc.id] = date
                    doc.renderer.invalidate()
                    doc.reload(fresh)
                    DocumentPackage.clearRecovery(documentID: doc.id)
                }
            }
        }
    }

    // MARK: Autosave and recovery

    private func startAutosave() {
        guard timer == nil, Self.keepsRecovery else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.autosaveInterval, repeats: true) { _ in
            MainActor.assumeIsolated { DocumentFileState.shared.autosave() }
        }
    }

    /// Writes each dirty document's state to Recovery (once per change), and clears it for clean ones.
    func autosave() {
        guard let session, Self.keepsRecovery else { return }
        GreysWork.shared.land()
        for doc in session.documents {
            if doc.isDirty {
                guard recovered[doc.id] != doc.revision else { continue }
                do {
                    try doc.package.writeRecovery(doc.document, documentID: doc.id)
                    recovered[doc.id] = doc.revision
                } catch {}
            } else if recovered[doc.id] != nil {
                DocumentPackage.clearRecovery(documentID: doc.id)
                recovered[doc.id] = nil
            }
        }
    }

    /// Automated runs keep and offer recovery only in a support folder of their own.
    private static var keepsRecovery: Bool { !isHarness || ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil }

    /// At launch: offers to restore documents that had unsaved changes when Photon last quit.
    func offerRecovery(session: DocumentSession) {
        guard Self.keepsRecovery else { return }
        self.session = session
        let fm = FileManager.default
        let found = DocumentPackage.findRecovery()
        cleanUpUntitled(keeping: Set(found.offered.map { $0.entry.packagePath }).union(found.needed))
        for f in found.stale { try? fm.removeItem(at: f) }
        let usable = found.offered
        guard !usable.isEmpty else { return }
        let names = usable.map { e -> String in
            let u = URL(fileURLWithPath: e.entry.packagePath)
            return u.path.hasPrefix(DocumentPackage.untitledDirectory.path) ? "an untitled document" : "“\(u.deletingPathExtension().lastPathComponent)”"
        }
        let a = NSAlert()
        a.messageText = usable.count == 1 ? "Photon quit before \(names[0]) was saved." : "Photon quit before \(usable.count) documents were saved."
        a.informativeText = "Recover the unsaved changes? They open as unsaved documents."
        a.addButton(withTitle: "Recover")
        a.addButton(withTitle: "Discard")
        // the harness answers with PHOTON_RECOVER=discard (anything else: recover)
        let recover = Self.isHarness ? ProcessInfo.processInfo.environment["PHOTON_RECOVER"] != "discard" : a.runModal() == .alertFirstButtonReturn
        if recover {
            for e in usable { session.restore(e.entry) }
            autosave()          // each has a recovery file of its own again before the old one goes
            let safe = Set(session.documents.filter { recovered[$0.id] != nil }.map(\.package.directory.path))
            for e in usable where safe.contains(URL(fileURLWithPath: e.entry.packagePath, isDirectory: true).path) { try? fm.removeItem(at: e.file) }
        } else {
            for e in usable {
                if e.entry.packagePath.hasPrefix(DocumentPackage.untitledDirectory.path) { try? fm.removeItem(atPath: e.entry.packagePath) }
                try? fm.removeItem(at: e.file)
            }
        }
    }

    /// Untitled working packages left by a crash that nothing will recover (older than a day, so a
    /// second running copy of Photon keeps its own).
    private func cleanUpUntitled(keeping: Set<String>) {
        let fm = FileManager.default
        let dir = DocumentPackage.untitledDirectory
        let open = Set(session?.documents.map { $0.package.directory.standardizedFileURL.path } ?? [])
        let old = Date().addingTimeInterval(-24 * 3600)
        for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let p = u.standardizedFileURL.path
            guard !keeping.contains(u.path), !keeping.contains(p), !open.contains(p),
                  let d = Self.modified(u), d < old else { continue }
            try? fm.removeItem(at: u)
        }
    }

    // MARK: Harness clean-up

    /// Untitled packages made by an automated run are deleted when it exits.
    nonisolated(unsafe) static var harnessUntitled: [String] = []
    private var exitHookInstalled = false

    func noteCreatedUntitled(_ package: DocumentPackage) {
        guard Self.isHarness else { return }
        Self.harnessUntitled.append(package.directory.path)
        if !exitHookInstalled {
            exitHookInstalled = true
            atexit {
                for p in DocumentFileState.harnessUntitled { try? FileManager.default.removeItem(atPath: p) }
            }
        }
    }

    // MARK: Recent documents

    private static let recentKey = "ps.recentDocuments"

    var recentDocuments: [URL] {
        (UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func noteRecent(_ url: URL) {
        guard !Self.isHarness, !url.path.hasPrefix(DocumentPackage.untitledDirectory.path) else { return }
        var list = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(20)), forKey: Self.recentKey)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
}
